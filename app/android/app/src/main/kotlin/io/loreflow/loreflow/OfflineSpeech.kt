package io.loreflow.loreflow

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import java.io.IOException
import java.util.Locale

class OfflineSpeech(context: Context, private val onInterruption: () -> Unit) {
    private val application = context.applicationContext
    private val handler = Handler(Looper.getMainLooper())
    private val audio = application.getSystemService(AudioManager::class.java)
    private val audioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (focused && change < 0) {
            automaticResumeAllowed = false
            cancel()
            onInterruption()
        }
    }
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
        .setAudioAttributes(audioAttributes)
        .setOnAudioFocusChangeListener(focusListener, handler)
        .setWillPauseWhenDucked(true)
        .build()
    private var focused = false
    var automaticResumeAllowed = false
        private set
    private var recognizer: SpeechRecognizer? = null
    private var captureResult: ((String?) -> Unit)? = null
    private var deadline: Runnable? = null
    private var utterance: Pair<String, (Boolean) -> Unit>? = null
    private var speechDeadline: Runnable? = null
    private var preparationDeadline: Runnable? = null
    private var engine: TextToSpeech? = null
    private var companionPlayer: MediaPlayer? = null
    private var ready = false

    init {
        try {
            engine = TextToSpeech(application) { status ->
                handler.post { configureVoice(status) }
            }
        } catch (_: RuntimeException) {
            ready = false
        }
    }

    val holdingFocus: Boolean get() = focused

    fun beginHelp() {
        automaticResumeAllowed = ensureFocus()
    }

    private fun ensureFocus(): Boolean {
        if (focused) return true
        if (audio.mode == AudioManager.MODE_IN_CALL ||
            audio.mode == AudioManager.MODE_IN_COMMUNICATION
        ) return false
        focused = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return focused
    }

    fun canResume(): Boolean = automaticResumeAllowed &&
        audio.mode != AudioManager.MODE_IN_CALL && audio.mode != AudioManager.MODE_IN_COMMUNICATION

    private fun configureVoice(status: Int) {
        val tts = engine ?: return
        if (status != TextToSpeech.SUCCESS) return
        tts.setAudioAttributes(audioAttributes)
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String) {
                Log.d("LoreFlowSpeech", "Android offline playback started")
            }
            override fun onDone(utteranceId: String) {
                Log.d("LoreFlowSpeech", "Android offline playback completed")
                handler.post { finishSpeech(utteranceId, true) }
            }
            @Deprecated("Android compatibility callback")
            override fun onError(utteranceId: String) {
                handler.post { finishSpeech(utteranceId, false) }
            }
            override fun onError(utteranceId: String, errorCode: Int) {
                handler.post { finishSpeech(utteranceId, false) }
            }
            override fun onStop(utteranceId: String, interrupted: Boolean) {
                handler.post { finishSpeech(utteranceId, false) }
            }
        })
        ready = true
    }

    private fun selectVoice(tts: TextToSpeech, language: String): Boolean {
        val target = language.lowercase(Locale.ROOT)
        val preferredCountry = if (target == "en") "US" else if (target == "hi") "IN" else ""
        val voice = tts.voices.orEmpty().filter {
            it.locale.language.equals(target, ignoreCase = true) &&
                "notInstalled" !in it.features.orEmpty()
        }.sortedWith(
            compareBy(
                { it.isNetworkConnectionRequired },
                { preferredCountry.isNotEmpty() && !it.locale.country.equals(preferredCountry, ignoreCase = true) },
                { -it.quality },
                { it.name },
            ),
        ).firstOrNull()
        if (voice != null && tts.setVoice(voice) == TextToSpeech.SUCCESS) return true
        val status = tts.setLanguage(Locale.forLanguageTag(target))
        return status != TextToSpeech.LANG_MISSING_DATA && status != TextToSpeech.LANG_NOT_SUPPORTED
    }

    fun capture(onReady: () -> Unit, complete: (String?) -> Unit) {
        if (!SpeechRecognizer.isOnDeviceRecognitionAvailable(application) || !ensureFocus()) {
            complete(null)
            return
        }
        finishCapture(null)
        captureResult = complete
        try {
            val instance = SpeechRecognizer.createOnDeviceSpeechRecognizer(application)
            recognizer = instance
            instance.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    if (recognizer !== instance) return
                    Log.d("LoreFlowSpeech", "On-device question capture ready")
                    onReady()
                }
                override fun onBeginningOfSpeech() = Unit
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEndOfSpeech() = Unit
                override fun onPartialResults(partialResults: Bundle?) = Unit
                override fun onEvent(eventType: Int, params: Bundle?) = Unit
                override fun onError(error: Int) {
                    if (recognizer === instance) finishCapture(null)
                }
                override fun onResults(results: Bundle?) {
                    if (recognizer !== instance) return
                    val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                    finishCapture(text)
                }
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.US.toLanguageTag())
                .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            deadline = Runnable { if (recognizer === instance) finishCapture(null) }
                .also { handler.postDelayed(it, 12_000) }
            instance.startListening(intent)
        } catch (_: RuntimeException) {
            finishCapture(null)
        }
    }

    fun stopCapture() {
        try {
            recognizer?.stopListening()
        } catch (_: RuntimeException) {
            finishCapture(null)
        }
    }

    private fun finishCapture(text: String?) {
        deadline?.let(handler::removeCallbacks)
        deadline = null
        val instance = recognizer
        val complete = captureResult
        recognizer = null
        captureResult = null
        instance?.run {
            cancel()
            destroy()
        }
        complete?.invoke(text)
    }

    fun speak(
        id: String,
        text: String,
        waveform: ByteArray?,
        language: String = "en",
        complete: (Boolean) -> Unit,
    ) {
        if ((waveform == null && !ready) || !ensureFocus()) {
            complete(false)
            return
        }
        utterance?.first?.let { finishSpeech(it, false) }
        engine?.stop()
        utterance = id to complete
        speechDeadline = Runnable {
            finishSpeech(id, false)
            engine?.stop()
        }.also { handler.postDelayed(it, 30_000) }
        if (waveform == null) speakOnDevice(id, text, language) else playCompanion(id, text, waveform)
    }

    private fun speakOnDevice(id: String, text: String, language: String = "en") {
        val tts = engine
        if (!ready || tts == null || !selectVoice(tts, language) ||
            tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS
        ) {
            finishSpeech(id, false)
        }
    }

    private fun playCompanion(id: String, text: String, waveform: ByteArray) {
        val player = try {
            MediaPlayer()
        } catch (_: RuntimeException) {
            speakOnDevice(id, text)
            return
        }
        companionPlayer = player
        var started = false
        fun fallback() {
            if (companionPlayer !== player) return
            clearPreparationDeadline()
            companionPlayer = null
            player.release()
            if (started) finishSpeech(id, false) else speakOnDevice(id, text)
        }
        try {
            player.setAudioAttributes(audioAttributes)
            player.setDataSource(WaveDataSource(waveform))
            player.setOnPreparedListener {
                if (companionPlayer === player) {
                    clearPreparationDeadline()
                    try {
                        player.start()
                        started = true
                        Log.d("LoreFlowSpeech", "Kokoro playback started")
                    } catch (_: IllegalStateException) {
                        fallback()
                    }
                }
            }
            player.setOnCompletionListener {
                if (companionPlayer === player) {
                    Log.d("LoreFlowSpeech", "Kokoro playback completed")
                    finishSpeech(id, true)
                }
            }
            player.setOnErrorListener { _, _, _ ->
                fallback()
                true
            }
            preparationDeadline = Runnable { fallback() }.also { handler.postDelayed(it, 750) }
            player.prepareAsync()
        } catch (_: RuntimeException) {
            fallback()
        } catch (_: IOException) {
            fallback()
        }
    }

    private fun clearPreparationDeadline() {
        preparationDeadline?.let(handler::removeCallbacks)
        preparationDeadline = null
    }

    private fun finishSpeech(id: String, success: Boolean) {
        val pending = utterance ?: return
        if (pending.first != id) return
        clearPreparationDeadline()
        speechDeadline?.let(handler::removeCallbacks)
        speechDeadline = null
        utterance = null
        val player = companionPlayer
        companionPlayer = null
        player?.release()
        pending.second(success)
    }

    fun cancel(keepFocus: Boolean = false) {
        finishCapture(null)
        utterance?.first?.let { finishSpeech(it, false) }
        engine?.stop()
        if (!keepFocus) {
            automaticResumeAllowed = false
            releaseFocus()
        }
    }

    fun releaseFocus() {
        if (focused) {
            focused = false
            audio.abandonAudioFocusRequest(focus)
        }
    }

    fun destroy() {
        cancel()
        ready = false
        engine?.shutdown()
        engine = null
    }
}

private class WaveDataSource(private val waveform: ByteArray) : MediaDataSource() {
    override fun getSize(): Long = waveform.size.toLong()

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position < 0 || position >= waveform.size) return -1
        val start = position.toInt()
        val length = minOf(size, waveform.size - start)
        waveform.copyInto(buffer, offset, start, start + length)
        return length
    }

    override fun close() = Unit
}
