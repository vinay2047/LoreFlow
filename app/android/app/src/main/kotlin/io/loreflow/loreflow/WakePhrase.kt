package io.loreflow.loreflow

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.speech.SpeechRecognizer
import android.util.Log
import java.io.IOException
import java.nio.FloatBuffer
import java.security.MessageDigest
import java.util.concurrent.Executors

/** Main-thread wake lifecycle with one worker for openWakeWord ONNX initialization and decoding. */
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
    private var engine: OpenWakeWordEngine? = null // Worker thread only.

    private fun createEngine(): OpenWakeWordEngine {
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
        check(valid) { "Unexpected openWakeWord model data" }
        fun loadBytes(file: String): ByteArray =
            app.assets.open("$MODEL_DIR/$file").use { it.readBytes() }
        val env = OrtEnvironment.getEnvironment()
        return OpenWakeWordEngine(
            env = env,
            melSession = env.createSession(loadBytes(MEL_MODEL)),
            embeddingSession = env.createSession(loadBytes(EMBEDDING_MODEL)),
            wakeSession = env.createSession(loadBytes(WAKE_MODEL)),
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
            val wakeEngine = engine ?: createEngine().also { engine = it }
            if (!capture.cancelled && spot(id, capture, wakeEngine)) {
                main.post { detect(id, capture) }
            }
        } catch (error: Exception) {
            reportFailure(id, capture, error)
        } catch (error: LinkageError) {
            reportFailure(id, capture, error)
        }
    }

    private fun spot(id: String, capture: CaptureRun, wakeEngine: OpenWakeWordEngine): Boolean {
        wakeEngine.reset()
        try {
            if (!capture.startRecording()) return false
            main.post {
                if (run === capture) publish(id, "listening", capture.token)
            }
            val chunk = ShortArray(CHUNK_SAMPLES)
            var filled = 0
            while (!capture.cancelled) {
                val count = capture.read(chunk, filled, CHUNK_SAMPLES - filled)
                check(count >= 0) { "Wake microphone read failed ($count)" }
                if (count == 0) {
                    Thread.sleep(10)
                    continue
                }
                filled += count
                if (filled == CHUNK_SAMPLES) {
                    filled = 0
                    val score = wakeEngine.processChunk(chunk)
                    if (score >= WAKE_THRESHOLD) return true
                }
            }
            return false
        } finally {
            capture.stopRecording()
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
        main.postDelayed({
            if (run === capture) {
                invalidate()
                refresh()
            }
        }, 2000)
    }

    private fun reportFailure(id: String, capture: CaptureRun, error: Throwable) {
        Log.e(TAG, "Wake detection failed", error)
        main.post {
            if (run === capture) {
                run = null
                failed = true
                if (session == id) publish(id, "unavailable")
            }
        }
    }

    fun takeDetection(id: String, token: Int): Boolean {
        val active = run
        if (!detected || session != id || active?.token != token || !eligible(id) || !available()) {
            return false
        }
        invalidate()
        return true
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
        worker.execute { engine?.release() }
        worker.shutdown()
    }

    private class OpenWakeWordEngine(
        private val env: OrtEnvironment,
        private val melSession: OrtSession,
        private val embeddingSession: OrtSession,
        private val wakeSession: OrtSession,
    ) {
        private val audioTail = FloatArray(MEL_CONTEXT_SAMPLES)
        private val melInput = FloatArray(MEL_CONTEXT_SAMPLES + CHUNK_SAMPLES)
        private val melBuffer = FloatArray(EMBEDDING_WINDOW_FRAMES * MEL_BINS)
        private val embeddingBuffer = FloatArray(WAKE_EMBEDDING_FRAMES * EMBEDDING_DIM)
        private var embeddingCount = 0

        fun reset() {
            audioTail.fill(0f)
            melBuffer.fill(0f)
            embeddingBuffer.fill(0f)
            embeddingCount = 0
        }

        fun processChunk(pcm: ShortArray): Float {
            System.arraycopy(audioTail, 0, melInput, 0, MEL_CONTEXT_SAMPLES)
            for (i in 0 until CHUNK_SAMPLES) {
                melInput[MEL_CONTEXT_SAMPLES + i] = pcm[i].toFloat()
            }
            System.arraycopy(melInput, CHUNK_SAMPLES, audioTail, 0, MEL_CONTEXT_SAMPLES)

            val newMelFrames = runMel(melInput)
            val frameCount = newMelFrames.size / MEL_BINS
            val keepFrames = EMBEDDING_WINDOW_FRAMES - frameCount
            System.arraycopy(
                melBuffer, frameCount * MEL_BINS,
                melBuffer, 0,
                keepFrames * MEL_BINS,
            )
            System.arraycopy(
                newMelFrames, 0,
                melBuffer, keepFrames * MEL_BINS,
                newMelFrames.size,
            )

            val embedding = runEmbedding(melBuffer)
            val keepEmbeddings = (WAKE_EMBEDDING_FRAMES - 1) * EMBEDDING_DIM
            System.arraycopy(embeddingBuffer, EMBEDDING_DIM, embeddingBuffer, 0, keepEmbeddings)
            System.arraycopy(embedding, 0, embeddingBuffer, keepEmbeddings, EMBEDDING_DIM)
            embeddingCount++
            if (embeddingCount < WAKE_EMBEDDING_FRAMES) return 0f

            return runWake(embeddingBuffer)
        }

        private fun runMel(samples: FloatArray): FloatArray {
            val shape = longArrayOf(1, samples.size.toLong())
            OnnxTensor.createTensor(env, FloatBuffer.wrap(samples), shape).use { tensor ->
                melSession.run(mapOf("input" to tensor)).use { result ->
                    @Suppress("UNCHECKED_CAST")
                    val out = result[0].value as Array<Array<Array<FloatArray>>>
                    val frames = out[0][0]
                    val flat = FloatArray(frames.size * MEL_BINS)
                    for (t in frames.indices) {
                        val row = frames[t]
                        val offset = t * MEL_BINS
                        for (b in 0 until MEL_BINS) {
                            flat[offset + b] = row[b] / 10f + 2f
                        }
                    }
                    return flat
                }
            }
        }

        private fun runEmbedding(melWindow: FloatArray): FloatArray {
            val shape = longArrayOf(1, EMBEDDING_WINDOW_FRAMES.toLong(), MEL_BINS.toLong(), 1)
            OnnxTensor.createTensor(env, FloatBuffer.wrap(melWindow), shape).use { tensor ->
                embeddingSession.run(mapOf("input_1" to tensor)).use { result ->
                    @Suppress("UNCHECKED_CAST")
                    val out = result[0].value as Array<Array<Array<FloatArray>>>
                    return out[0][0][0]
                }
            }
        }

        private fun runWake(embeddings: FloatArray): Float {
            val shape = longArrayOf(1, WAKE_EMBEDDING_FRAMES.toLong(), EMBEDDING_DIM.toLong())
            OnnxTensor.createTensor(env, FloatBuffer.wrap(embeddings), shape).use { tensor ->
                wakeSession.run(mapOf("x.1" to tensor)).use { result ->
                    @Suppress("UNCHECKED_CAST")
                    val out = result[0].value as Array<FloatArray>
                    return out[0][0]
                }
            }
        }

        fun release() {
            melSession.close()
            embeddingSession.close()
            wakeSession.close()
        }
    }

    /** Nonblocking reads let the main thread release the microphone before tap-to-ask starts. */
    private class CaptureRun(val token: Int) {
        @Volatile
        var cancelled = false
            private set
        private var recorder: AudioRecord? = null
        private var echoCanceler: AcousticEchoCanceler? = null
        private var noiseSuppressor: NoiseSuppressor? = null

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
                maxOf(minBytes, SAMPLE_RATE / 2),
            )
            recorder = record
            check(record.state == AudioRecord.STATE_INITIALIZED) { "Wake microphone initialization failed" }
            attachAudioEffects(record.audioSessionId)
            record.startRecording()
            check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "Wake microphone did not start" }
            return true
        }

        private fun attachAudioEffects(audioSessionId: Int) {
            try {
                if (AcousticEchoCanceler.isAvailable()) {
                    echoCanceler = AcousticEchoCanceler.create(audioSessionId)?.apply { enabled = true }
                }
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to attach AcousticEchoCanceler", error)
            }
            try {
                if (NoiseSuppressor.isAvailable()) {
                    noiseSuppressor = NoiseSuppressor.create(audioSessionId)?.apply { enabled = true }
                }
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to attach NoiseSuppressor", error)
            }
        }

        @Synchronized
        fun read(pcm: ShortArray, offset: Int, length: Int): Int =
            recorder?.read(pcm, offset, length, AudioRecord.READ_NON_BLOCKING) ?: 0

        @Synchronized
        fun stopRecording() {
            val record = recorder ?: return
            recorder = null
            try {
                if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) record.stop()
            } finally {
                try {
                    echoCanceler?.release()
                } finally {
                    echoCanceler = null
                    try {
                        noiseSuppressor?.release()
                    } finally {
                        noiseSuppressor = null
                        record.release()
                    }
                }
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
        const val CHUNK_SAMPLES = 1280
        const val MEL_CONTEXT_SAMPLES = 480
        const val MEL_BINS = 32
        const val EMBEDDING_WINDOW_FRAMES = 76
        const val EMBEDDING_DIM = 96
        const val WAKE_EMBEDDING_FRAMES = 16
        const val WAKE_THRESHOLD = 0.35f
        const val MODEL_DIR = "openwakeword"
        const val MEL_MODEL = "melspectrogram.onnx"
        const val EMBEDDING_MODEL = "embedding_model.onnx"
        const val WAKE_MODEL = "hey_jarvis_v0.1.onnx"
        val modelChecksums = mapOf(
            MEL_MODEL to "ba2b0e0f8b7b875369a2c89cb13360ff53bac436f2895cced9f479fa65eb176f",
            EMBEDDING_MODEL to "70d164290c1d095d1d4ee149bc5e00543250a7316b59f31d056cff7bd3075c1f",
            WAKE_MODEL to "94a13cfe60075b132f6a472e7e462e8123ee70861bc3fb58434a73712ee0d2cb",
        )
    }
}
