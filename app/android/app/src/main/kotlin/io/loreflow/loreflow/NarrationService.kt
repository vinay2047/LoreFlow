package io.loreflow.loreflow

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Binder
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionResult

@OptIn(UnstableApi::class)
class NarrationService : MediaSessionService() {
    companion object {
        const val LOCAL_BIND = "io.loreflow.loreflow.LOCAL_BIND"
    }

    inner class LocalBinder : Binder() {
        val host: NarrationService get() = this@NarrationService
    }

    private val binder = LocalBinder()
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var player: ExoPlayer
    private var mediaSession: MediaSession? = null
    private var activeId: String? = null
    private var pending: PendingPosition? = null
    private var segmentStart: Long? = null
    private var anchor = 0L
    private var sequence = 0L
    private var adjustmentIsAutomatic = false
    private var opened = false
    private val closedRanges = mutableListOf<LongRange>()
    var events: ((Map<String, Any>) -> Unit)? = null
    var remoteHelpInterrupt: (() -> Boolean)? = null

    private data class PendingPosition(
        val cause: String,
        val complete: (Map<String, Any>?) -> Unit,
        val timeout: Runnable,
    )

    override fun onCreate() {
        super.onCreate()
        player = ExoPlayer.Builder(this).build().apply {
            setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH).build(),
                true,
            )
            setHandleAudioBecomingNoisy(true)
            setWakeMode(C.WAKE_MODE_LOCAL)
            addListener(listener)
        }
        handler.post(ticker)
    }

    override fun onBind(intent: Intent) =
        if (intent.action == LOCAL_BIND) binder else super.onBind(intent)

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    private fun installMediaSession() {
        val resumeIntent = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val session = MediaSession.Builder(this, player)
            .setSessionActivity(resumeIntent)
            .setCallback(object : MediaSession.Callback {
                override fun onPlayerCommandRequest(
                    session: MediaSession,
                    controller: MediaSession.ControllerInfo,
                    playerCommand: Int,
                ): Int {
                    if (activeId == null) return SessionResult.RESULT_ERROR_INVALID_STATE
                    if (playerCommand == Player.COMMAND_PLAY_PAUSE &&
                        remoteHelpInterrupt?.invoke() == true
                    ) return SessionResult.RESULT_ERROR_INVALID_STATE
                    if (playerCommand in setOf(
                            Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM, Player.COMMAND_SEEK_BACK,
                            Player.COMMAND_SEEK_FORWARD, Player.COMMAND_SEEK_TO_DEFAULT_POSITION,
                            Player.COMMAND_SEEK_TO_MEDIA_ITEM, Player.COMMAND_SEEK_TO_NEXT,
                            Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, Player.COMMAND_SEEK_TO_PREVIOUS,
                            Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
                        )
                    ) return SessionResult.RESULT_ERROR_NOT_SUPPORTED
                    return SessionResult.RESULT_SUCCESS
                }
            })
            .build()
        mediaSession = session
        addSession(session)
    }

    private fun releaseMediaSession() {
        mediaSession?.let { session ->
            removeSession(session)
            session.release()
        }
        mediaSession = null
    }

    fun open(
        id: String, asset: String, title: String, author: String, position: Long,
        complete: (Map<String, Any>?) -> Unit,
    ) {
        if (activeId != null) {
            complete(null)
            return
        }
        sequence = 0
        anchor = position
        activeId = id
        opened = false
        adjustmentIsAutomatic = false
        closedRanges.clear()
        segmentStart = null
        val item = MediaItem.Builder()
            .setMediaId(id)
            .setUri(Uri.parse("asset:///$asset"))
            .setMediaMetadata(MediaMetadata.Builder().setTitle(title).setArtist(author).build())
            .build()
        awaitPosition("opened", complete)
        player.setMediaItem(item, position)
        player.prepare()
        completeWhenReady()
    }

    fun play(id: String): Map<String, Any>? {
        if (!matches(id)) return null
        if (player.playbackState == Player.STATE_ENDED) return report("ended")
        player.play()
        return report("started")
    }

    fun pause(id: String): Map<String, Any>? {
        if (!matches(id)) return null
        val wasPlaying = player.isPlaying
        player.pause()
        finishSegment(player.currentPosition)
        return report("paused", wasPlaying)
    }

    fun seek(id: String, position: Long, automatic: Boolean, complete: (Map<String, Any>?) -> Unit) {
        if (!matches(id) || pending != null) {
            complete(null)
            return
        }
        adjustmentIsAutomatic = automatic
        finishSegment(player.currentPosition)
        awaitPosition(if (automatic) "autoSeek" else "seek", complete)
        player.seekTo(position)
        // A same-position seek on an already ready player need not emit a state change.
        handler.post { completeWhenReady() }
    }

    fun close(id: String): Map<String, Any>? {
        if (activeId != id) return null
        val result = pause(id)
        finishSegment(player.currentPosition)
        val finalReport = report("closed")
        activeId = null
        opened = false
        resolvePending(null)
        releaseMediaSession()
        player.stop()
        player.clearMediaItems()
        closedRanges.clear()
        segmentStart = null
        return finalReport ?: result
    }

    fun interrupt() {
        if (activeId == null) return
        player.pause()
        finishSegment(player.currentPosition)
        emit("interrupted")
    }

    fun matches(id: String) = activeId == id && opened

    fun pausedForHelp(id: String) = matches(id) && !player.playWhenReady

    // Media3 handles focus for this player and suppresses playback when focus is lost.
    fun canListenForWake(id: String) = matches(id) && pending == null && player.isPlaying &&
        player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE

    private fun awaitPosition(cause: String, complete: (Map<String, Any>?) -> Unit) {
        val timeout = Runnable {
            resolvePending(null)
            if (cause == "opened") activeId?.let { close(it) }
        }
        pending = PendingPosition(cause, complete, timeout)
        handler.postDelayed(timeout, 5000)
    }

    private fun resolvePending(value: Map<String, Any>?) {
        val operation = pending ?: return
        pending = null
        handler.removeCallbacks(operation.timeout)
        operation.complete(value)
    }

    private fun completeWhenReady() {
        val operation = pending ?: return
        if (player.playbackState != Player.STATE_READY && player.playbackState != Player.STATE_ENDED) return
        if (operation.cause == "opened") {
            opened = true
            anchor = player.currentPosition
            installMediaSession()
        }
        resolvePending(report(operation.cause))
    }

    private fun record(start: Long, end: Long) {
        if (end <= start) return
        val ordered = (closedRanges + listOf(start..end)).sortedBy { it.first }
        closedRanges.clear()
        for (range in ordered) {
            val last = closedRanges.lastOrNull()
            if (last != null && last.last >= range.first) {
                closedRanges[closedRanges.lastIndex] = last.first..maxOf(last.last, range.last)
            } else {
                closedRanges.add(range)
            }
        }
    }

    private fun finishSegment(position: Long) {
        segmentStart?.let { start ->
            // Pause callbacks and later clock reads can differ by a few milliseconds.
            // Keep the persisted playhead and the next segment at the same boundary.
            anchor = maxOf(start, position)
            record(start, anchor)
        }
        segmentStart = null
    }

    private fun report(cause: String, wasPlaying: Boolean = false): Map<String, Any>? {
        val id = activeId ?: return null
        // A manual seek can briefly buffer while playback is still requested.
        val seekingDuringPlayback =
            cause == "buffered" && pending?.cause == "seek" && player.playWhenReady
        val position = (if (player.isPlaying) player.currentPosition else anchor).coerceAtLeast(0)
        val intervals = closedRanges.map { listOf(it.first, it.last) }.toMutableList()
        segmentStart?.let { if (position > it) intervals.add(listOf(it, position)) }
        return mapOf(
            "sessionId" to id, "sequence" to ++sequence, "positionMs" to position,
            "playing" to (player.isPlaying || seekingDuringPlayback),
            "wasPlaying" to wasPlaying, "cause" to cause,
            "ranges" to intervals,
        )
    }

    private fun emit(cause: String) {
        if (opened) report(cause)?.let { events?.invoke(it) }
    }

    private val ticker = object : Runnable {
        override fun run() {
            if (player.isPlaying) emit("tick")
            handler.postDelayed(this, 250)
        }
    }

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (!opened) return
            val position = player.currentPosition
            if (isPlaying) {
                segmentStart = minOf(anchor, position)
                emit("started")
            } else {
                finishSegment(position)
                val cause = when {
                    player.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE -> "interrupted"
                    player.playbackState == Player.STATE_BUFFERING -> "buffered"
                    player.playbackState == Player.STATE_ENDED -> "ended"
                    else -> "paused"
                }
                emit(cause)
            }
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            completeWhenReady()
        }

        override fun onPositionDiscontinuity(old: Player.PositionInfo, new: Player.PositionInfo, reason: Int) {
            if (!opened || (reason != Player.DISCONTINUITY_REASON_SEEK &&
                    reason != Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT)) return
            finishSegment(old.positionMs)
            anchor = new.positionMs
            if (player.isPlaying) segmentStart = anchor
            if (pending == null) {
                val automatic = reason == Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT && adjustmentIsAutomatic
                emit(if (automatic) "autoSeek" else "seek")
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            if (!playWhenReady && (reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS ||
                    reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY)) {
                emit("interrupted")
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            val wasOpening = pending?.cause == "opened"
            resolvePending(null)
            emit("failed")
            if (wasOpening) activeId?.let(::close)
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        activeId?.let { close(it) }
        stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        resolvePending(null)
        releaseMediaSession()
        player.release()
        super.onDestroy()
    }
}
