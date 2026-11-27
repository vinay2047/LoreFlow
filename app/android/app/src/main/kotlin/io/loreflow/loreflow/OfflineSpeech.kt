package io.loreflow.loreflow

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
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
    private var engine: TextToSpeech? = null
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
        val voice = tts.voices.orEmpty().filter {
            it.locale.language == Locale.ENGLISH.language && !it.isNetworkConnectionRequired &&
                "notInstalled" !in it.features.orEmpty()
        }.sortedWith(compareBy({ it.locale != Locale.US }, { -it.quality }, { it.name })).firstOrNull()
        if (voice == null || tts.setVoice(voice) != TextToSpeech.SUCCESS) return
        tts.setAudioAttributes(audioAttributes)
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String) = Unit
            override fun onDone(utteranceId: String) {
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

    fun capture(complete: (String?) -> Unit) {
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
                override fun onReadyForSpeech(params: Bundle?) = Unit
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

    fun speak(id: String, text: String, complete: (Boolean) -> Unit) {
        if (!ready || !ensureFocus()) {
            complete(false)
            return
        }
        utterance?.first?.let { finishSpeech(it, false) }
        utterance = id to complete
        speechDeadline = Runnable {
            finishSpeech(id, false)
            engine?.stop()
        }.also { handler.postDelayed(it, 30_000) }
        if (engine?.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS) {
            finishSpeech(id, false)
        }
    }

    private fun finishSpeech(id: String, success: Boolean) {
        val pending = utterance ?: return
        if (pending.first != id) return
        speechDeadline?.let(handler::removeCallbacks)
        speechDeadline = null
        utterance = null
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
