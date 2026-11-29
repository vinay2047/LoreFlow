package io.loreflow.loreflow

import android.Manifest
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.os.Bundle
import android.os.IBinder
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private companion object {
        const val MIC_PERMISSION = 100
        const val CHANNEL = "io.loreflow/device"
    }

    private var host: NarrationService? = null
    private var binding = false
    private var sink: EventChannel.EventSink? = null
    private var speech: OfflineSpeech? = null
    private var requestingPermission = false
    private var pendingCapture: Pair<String, MethodChannel.Result>? = null
    private var helpActive = false
    private var foreground = false
    private var activeSession: String? = null
    private val pendingConnection = mutableListOf<Pair<MethodCall, MethodChannel.Result>>()

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            val service = (binder as NarrationService.LocalBinder).host
            host = service
            service.events = { sink?.success(it) }
            service.remoteHelpInterrupt = {
                if (helpActive) {
                    interruptHelp()
                    true
                } else false
            }
            val waiting = pendingConnection.toList()
            pendingConnection.clear()
            waiting.forEach { (call, result) -> narration(call, result, service) }
        }

        override fun onServiceDisconnected(name: ComponentName) {
            host = null
            interruptHelp()
        }
    }

    private val becomingNoisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && helpActive) {
                interruptHelp()
            }
        }
    }

    private val audioDevices = object : AudioDeviceCallback() {
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
            if (helpActive && removedDevices.any { it.isSink && it.type in headphoneTypes }) {
                interruptHelp()
            }
        }
    }

    private val headphoneTypes = setOf(
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_HEARING_AID,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val intent = Intent(this, NarrationService::class.java).setAction(NarrationService.LOCAL_BIND)
        binding = bindService(intent, connection, Context.BIND_AUTO_CREATE)
        registerReceiver(becomingNoisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            Context.RECEIVER_NOT_EXPORTED)
        getSystemService(AudioManager::class.java).registerAudioDeviceCallback(audioDevices, null)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        speech = OfflineSpeech(this, ::interruptHelp)
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(::deviceCall)
        EventChannel(messenger, "$CHANNEL/playback").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) { sink = events }
            override fun onCancel(arguments: Any?) { sink = null }
        })
    }

    private fun deviceCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "databasePath" -> {
                val path = File(noBackupFilesDir, "loreflow.sqlite")
                result.success(path.absolutePath)
            }
            "capture" -> {
                val id = call.argument<String>("sessionId")
                if (id == null || !foreground || host?.pausedForHelp(id) != true) {
                    result.success(null)
                } else {
                    helpActive = true
                    capture(id, result)
                }
            }
            "stopCapture" -> {
                speech?.stopCapture()
                result.success(null)
            }
            "speak" -> {
                val engine = speech
                val id = call.argument<String>("sessionId")
                val utterance = call.argument<String>("utteranceId")
                val text = call.argument<String>("text")
                val waveform = call.argument<ByteArray>("waveform")
                if (id == null || utterance == null || text == null ||
                    host?.pausedForHelp(id) != true || engine == null || !foreground || !helpActive
                ) {
                    result.success(false)
                } else {
                    engine.speak(utterance, text, waveform) { result.success(it) }
                }
            }
            "cancelSpeech" -> {
                val keepFocus = call.argument<Boolean>("keepFocus") == true
                stopSpeech(keepFocus)
                result.success(null)
            }
            "open", "play", "pause", "seek", "close" -> {
                val service = host
                if (service != null) {
                    narration(call, result, service)
                } else if (binding && pendingConnection.size < 10) {
                    val waiting = call to result
                    pendingConnection.add(waiting)
                    window.decorView.postDelayed({
                        if (pendingConnection.remove(waiting)) {
                            result.error("playback", "The audio player is unavailable.", null)
                        }
                    }, 5000)
                } else {
                    result.error("playback", "The audio player is unavailable.", null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun narration(call: MethodCall, result: MethodChannel.Result, service: NarrationService) {
        val id = call.argument<String>("sessionId")
        if (id == null) {
            result.error("playback", "An audiobook session is required.", null)
            return
        }
        fun complete(report: Map<String, Any>?) {
            if (report == null) {
                result.error("playback", "The audiobook could not be positioned.", null)
            } else {
                result.success(report)
            }
        }
        val position = call.argument<Number>("positionMs")?.toLong() ?: 0L
        val automatic = call.argument<Boolean>("automatic") == true
        when (call.method) {
            "open" -> {
                val path = call.argument<String>("audioAsset") ?: run { complete(null); return }
                val asset = flutterLoaderPath(path)
                val title = call.argument<String>("title").orEmpty()
                val author = call.argument<String>("author").orEmpty()
                service.open(id, asset, title, author, position) { report ->
                    if (report != null) activeSession = id
                    complete(report)
                }
            }
            "play" -> {
                if (!service.matches(id) || (automatic && speech?.canResume() != true)) {
                    complete(null)
                    return
                }
                stopSpeech()
                complete(service.play(id))
            }
            "pause" -> {
                if (!service.matches(id)) { complete(null); return }
                val report = service.pause(id)
                if (report != null && call.argument<Boolean>("forHelp") == true) {
                    helpActive = true
                    speech?.beginHelp()
                }
                complete(report)
            }
            "seek" -> {
                if (automatic && speech?.canResume() != true) { complete(null); return }
                service.seek(id, position, automatic, ::complete)
            }
            "close" -> {
                if (activeSession == id) stopSpeech()
                val report = service.close(id)
                if (activeSession == id) activeSession = null
                complete(report)
            }
        }
    }

    private fun flutterLoaderPath(asset: String) =
        io.flutter.FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)

    private fun capture(id: String, result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            val engine = speech
            if (engine == null) result.success(null) else engine.capture { result.success(it) }
            return
        }
        pendingCapture?.second?.success(null)
        pendingCapture = id to result
        if (requestingPermission) return
        requestingPermission = true
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MIC_PERMISSION)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode != MIC_PERMISSION) return
        requestingPermission = false
        val (id, result) = pendingCapture ?: return
        pendingCapture = null
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED &&
            host?.matches(id) == true && helpActive
        ) {
            capture(id, result)
        } else {
            result.success(null)
        }
    }

    private fun stopSpeech(keepFocus: Boolean = false) {
        pendingCapture?.second?.success(null)
        pendingCapture = null
        speech?.cancel(keepFocus)
        if (!keepFocus) helpActive = false
    }

    private fun interruptHelp() {
        stopSpeech()
        host?.interrupt()
    }

    override fun onStart() {
        super.onStart()
        foreground = true
    }

    override fun onStop() {
        foreground = false
        if (helpActive && !requestingPermission) interruptHelp()
        super.onStop()
    }

    override fun onDestroy() {
        getSystemService(AudioManager::class.java).unregisterAudioDeviceCallback(audioDevices)
        unregisterReceiver(becomingNoisy)
        activeSession?.let { host?.close(it) }
        host?.events = null
        host?.remoteHelpInterrupt = null
        if (binding) unbindService(connection)
        pendingConnection.toList().forEach { (_, result) -> result.error("playback", "Player closed.", null) }
        pendingConnection.clear()
        stopSpeech()
        speech?.destroy()
        speech = null
        super.onDestroy()
    }
}
