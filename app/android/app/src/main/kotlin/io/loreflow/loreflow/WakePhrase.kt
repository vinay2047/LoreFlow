package io.loreflow.loreflow

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.speech.SpeechRecognizer
import android.util.Log
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.KeywordSpotter
import com.k2fsa.sherpa.onnx.KeywordSpotterConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executors

/** Main-thread wake lifecycle with one worker for model initialization and decoding. */
internal class WakePhrase(
    context: Context,
    private val canListen: (String) -> Boolean,
    private val emit: (Map<String, Any>) -> Unit,
) {
    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val configured by lazy {
        try {
            val files = app.assets.list(MODEL_DIR).orEmpty().toSet()
            files.containsAll(modelChecksums.keys)
        } catch (_: IOException) {
            false
        }
    }
    private var spotter: KeywordSpotter? = null // Worker thread only.

    private fun createSpotter(): KeywordSpotter {
        // Reject corrupted assets before handing them to native code.
        val valid = modelChecksums.all { (file, expected) ->
            val digest = MessageDigest.getInstance("SHA-256")
            app.assets.open("$MODEL_DIR/$file").use { input ->
                val buffer = ByteArray(8192)
                while (true) {
                    val count = input.read(buffer)
                    if (count == -1) break
                    digest.update(buffer, 0, count)
                }
            }
            digest.digest().joinToString("") { "%02x".format(it) } == expected
        }
        check(valid) { "Unexpected wake model or keyword data" }
        return KeywordSpotter(
            assetManager = app.assets,
            config = KeywordSpotterConfig(
                featConfig = FeatureConfig(sampleRate = SAMPLE_RATE, featureDim = 80),
                modelConfig = OnlineModelConfig(
                    transducer = OnlineTransducerModelConfig(
                        encoder = "$MODEL_DIR/$ENCODER",
                        decoder = "$MODEL_DIR/$DECODER",
                        joiner = "$MODEL_DIR/$JOINER",
                    ),
                    tokens = "$MODEL_DIR/$TOKENS",
                    modelType = "zipformer2",
                    numThreads = 1,
                ),
                keywordsFile = "$MODEL_DIR/$KEYWORDS",
                keywordsScore = 1.25f,
                keywordsThreshold = 0.18f,
                numTrailingBlanks = 1,
            ),
        )
    }
    private var session: String? = null
    private var visible = false
    private var failed = false
    private var nextRun = 0
    private var run: CaptureRun? = null
    private var detected = false
    private var lastEvent: Map<String, Any>? = null

    fun isSupported() = configured && SpeechRecognizer.isOnDeviceRecognitionAvailable(app)

    fun configure(id: String, enabled: Boolean, visible: Boolean) {
        if (session != id || !enabled) {
            invalidate()
            failed = false
            lastEvent = null
        }
        session = id.takeIf { enabled }
        this.visible = visible
        refresh()
    }

    private fun available() = !failed && isSupported() &&
        app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun eligible(id: String) = visible && canListen(id)

    fun refresh() {
        val id = session ?: return
        val available = visible && available()
        if (!available || !eligible(id)) {
            invalidate()
            publish(id, if (visible && !available) "unavailable" else "idle")
        } else if (run == null) {
            val capture = CaptureRun(++nextRun)
            run = capture
            publish(id, "starting", capture.token)
            worker.execute { listen(id, capture) }
        }
    }

    private fun listen(id: String, capture: CaptureRun) {
        if (capture.cancelled) return
        try {
            val model = spotter ?: createSpotter().also { spotter = it }
            if (!capture.cancelled && spot(id, capture, model)) {
                main.post { detect(id, capture) }
            }
        } catch (error: Exception) {
            reportFailure(id, capture, error)
        } catch (error: LinkageError) {
            reportFailure(id, capture, error)
        }
    }

    private fun spot(id: String, capture: CaptureRun, spotter: KeywordSpotter): Boolean {
        val stream = spotter.createStream()
        try {
            if (!capture.startRecording()) return false
            main.post {
                if (run === capture) publish(id, "listening", capture.token)
            }
            val pcm = ShortArray(SAMPLE_RATE / 50)
            val waveform = FloatArray(pcm.size)
            while (!capture.cancelled) {
                val count = capture.read(pcm)
                check(count >= 0) { "Wake microphone read failed ($count)" }
                if (count == 0) {
                    Thread.sleep(10)
                    continue
                }
                for (i in 0 until count) waveform[i] = pcm[i] / 32768f
                stream.acceptWaveform(if (count == pcm.size) waveform else waveform.copyOf(count), SAMPLE_RATE)
                while (!capture.cancelled && spotter.isReady(stream)) {
                    spotter.decode(stream)
                    val keyword = spotter.getResult(stream).keyword
                    if (keyword == WAKE_KEYWORD) return true
                    // Competing phrases share the search graph and never open Ask.
                    if (keyword.isNotEmpty()) spotter.reset(stream)
                }
            }
            return false
        } finally {
            try {
                capture.stopRecording()
            } finally {
                stream.release()
            }
        }
    }

    private fun detect(id: String, capture: CaptureRun) {
        if (run !== capture || detected) return
        if (!eligible(id) || !available()) {
            refresh()
            return
        }
        detected = true
        publish(id, "detected", capture.token)
        // Rearm if the UI disappears or does not accept this detection.
        main.postDelayed({
            if (run === capture) {
                invalidate()
                refresh()
            }
        }, 2000)
    }

    fun takeDetection(id: String, token: Int): Boolean {
        if (session != id || run?.token != token || !detected || !eligible(id) || !available()) return false
        invalidate()
        return true
    }

    private fun reportFailure(id: String, capture: CaptureRun, error: Throwable) {
        main.post {
            if (run !== capture) return@post
            Log.w(TAG, "Wake phrase capture unavailable", error)
            failed = true
            invalidate()
            publish(id, "unavailable")
        }
    }

    fun invalidate() {
        val previous = run
        run = null
        detected = false
        previous?.cancel()
    }

    private fun publish(id: String, status: String, token: Int? = null) {
        val event = buildMap<String, Any> {
            put("sessionId", id)
            put("status", status)
            token?.let { put("run", it) }
        }
        if (lastEvent != event) {
            lastEvent = event
            if (status == "detected") Log.d(TAG, "Wake phrase detected")
            emit(event)
        }
    }

    fun replayStatus() {
        lastEvent?.takeUnless { it["status"] == "detected" }?.let(emit)
    }

    fun destroy() {
        session = null
        invalidate()
        worker.execute { spotter?.release() }
        worker.shutdown()
    }

    /** Nonblocking reads let the main thread release the microphone before tap-to-ask starts. */
    private class CaptureRun(val token: Int) {
        @Volatile
        var cancelled = false
            private set
        private var recorder: AudioRecord? = null

        @Synchronized
        @SuppressLint("MissingPermission")
        fun startRecording(): Boolean {
            if (cancelled) return false
            val channel = AudioFormat.CHANNEL_IN_MONO
            val encoding = AudioFormat.ENCODING_PCM_16BIT
            val minBytes = AudioRecord.getMinBufferSize(SAMPLE_RATE, channel, encoding)
            check(minBytes > 0) { "16 kHz mono PCM capture is unavailable" }
            val record = AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION, SAMPLE_RATE, channel, encoding,
                maxOf(minBytes, SAMPLE_RATE / 5),
            )
            recorder = record
            check(record.state == AudioRecord.STATE_INITIALIZED) { "Wake microphone initialization failed" }
            record.startRecording()
            check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "Wake microphone did not start" }
            return true
        }

        @Synchronized
        fun read(pcm: ShortArray): Int =
            recorder?.read(pcm, 0, pcm.size, AudioRecord.READ_NON_BLOCKING) ?: 0

        @Synchronized
        fun stopRecording() {
            val record = recorder ?: return
            recorder = null
            try {
                if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) record.stop()
            } finally {
                record.release()
            }
        }

        @Synchronized
        fun cancel() {
            cancelled = true
            try {
                stopRecording()
            } catch (error: RuntimeException) {
                Log.w(TAG, "Error stopping the wake microphone", error)
            }
        }
    }

    private companion object {
        const val TAG = "LoreFlowWake"
        const val SAMPLE_RATE = 16000
        const val MODEL_DIR = "wake-model"
        const val MODEL_SUFFIX = "epoch-12-avg-2-chunk-16-left-64.int8.onnx"
        const val ENCODER = "encoder-$MODEL_SUFFIX"
        const val DECODER = "decoder-$MODEL_SUFFIX"
        const val JOINER = "joiner-$MODEL_SUFFIX"
        const val TOKENS = "tokens.txt"
        const val KEYWORDS = "keywords.txt"
        const val WAKE_KEYWORD = "HEY BRAMBLE"
        val modelChecksums = mapOf(
            ENCODER to "1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678",
            DECODER to "e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a",
            JOINER to "eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c",
            TOKENS to "fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53",
            KEYWORDS to "01c7ac473aef5548f3d15a36afb011fbab69cd5c887381491519e6eafc210c2f",
        )
    }
}
