package xyz.vmflow.ui.inbox.chat

import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import xyz.vmflow.VMflowApp

data class VoiceState(
    /** Message (or recording) that is loaded; null = nothing. */
    val id: String? = null,
    val playing: Boolean = false,
    val loading: Boolean = false,
    val failed: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val speed: Float = 1f,
)

/**
 * The app's one player for voice messages, so two can never talk at once.
 * With audio focus, which also pauses it when a call comes in. Main thread only.
 */
object VoicePlayer {
    val SPEEDS = listOf(1f, 1.5f, 2f)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _state = MutableStateFlow(VoiceState())
    val state: StateFlow<VoiceState> = _state.asStateFlow()

    private var player: ExoPlayer? = null
    private var ticker: Job? = null
    private var loader: Job? = null
    private var source: (suspend (fresh: Boolean) -> String)? = null
    private var retried = false

    /** [source] gives the address of the file; asked again with `fresh` when the signed URL no longer works. */
    fun toggle(id: String, source: suspend (fresh: Boolean) -> String) {
        val p = player
        if (p == null || _state.value.id != id || _state.value.failed) return start(id, source)
        if (p.playWhenReady && p.playbackState != Player.STATE_ENDED) {
            p.pause()
        } else {
            if (p.playbackState == Player.STATE_ENDED) p.seekTo(0)
            p.play()
        }
    }

    private fun start(id: String, source: suspend (fresh: Boolean) -> String) {
        val speed = _state.value.speed
        stop()
        _state.value = VoiceState(id = id, loading = true, speed = speed)
        this.source = source
        retried = false
        load(fresh = false, from = 0)
    }

    private fun load(fresh: Boolean, from: Long) {
        val source = source ?: return
        loader = scope.launch {
            try {
                val url = source(fresh)
                val p = player ?: create().also { player = it }
                p.setMediaItem(MediaItem.fromUri(url), from)
                p.prepare()
                p.setPlaybackSpeed(_state.value.speed)
                p.play()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                fail()
            }
        }
    }

    private fun create(): ExoPlayer = ExoPlayer.Builder(VMflowApp.instance)
        .setAudioAttributes(
            AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_SPEECH).build(),
            /* handleAudioFocus = */ true,
        )
        .setHandleAudioBecomingNoisy(true)
        .build()
        .apply {
            addListener(object : Player.Listener {
                override fun onEvents(player: Player, events: Player.Events) = publish()

                override fun onPlayerError(error: PlaybackException) {
                    if (retried) return fail()
                    retried = true
                    load(fresh = true, from = currentPosition)
                }
            })
        }

    private fun fail() = _state.update { it.copy(failed = true, playing = false, loading = false) }

    private fun publish() {
        val p = player ?: return
        val ended = p.playbackState == Player.STATE_ENDED
        _state.update {
            it.copy(
                playing = p.playWhenReady && !ended && p.playbackState != Player.STATE_IDLE,
                loading = p.playbackState == Player.STATE_BUFFERING,
                positionMs = if (ended) 0 else p.currentPosition,
                durationMs = p.duration.takeIf { d -> d != C.TIME_UNSET } ?: it.durationMs,
            )
        }
        if (p.isPlaying && ticker?.isActive != true) {
            ticker = scope.launch {
                while (isActive && player?.isPlaying == true) {
                    _state.update { it.copy(positionMs = player?.currentPosition ?: 0) }
                    delay(100)
                }
            }
        }
    }

    fun seekTo(id: String, ms: Long) {
        if (_state.value.id != id) return
        player?.seekTo(ms)
        _state.update { it.copy(positionMs = ms) }
    }

    fun nextSpeed() {
        val speed = SPEEDS[(SPEEDS.indexOf(_state.value.speed) + 1) % SPEEDS.size]
        player?.setPlaybackSpeed(speed)
        _state.update { it.copy(speed = speed) }
    }

    fun pause() {
        player?.pause()
    }

    fun stop() {
        loader?.cancel()
        ticker?.cancel()
        source = null
        player?.release()
        player = null
        _state.update { VoiceState(speed = it.speed) }
    }
}
