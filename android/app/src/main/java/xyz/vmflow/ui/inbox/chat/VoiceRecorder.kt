package xyz.vmflow.ui.inbox.chat

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import xyz.vmflow.data.WhatsAppLogic
import java.io.File
import kotlin.math.sqrt

sealed interface RecordingState {
    data object Idle : RecordingState
    data class Recording(val elapsedMs: Long, /** Latest volumes, 0..1. */ val levels: List<Float>) : RecordingState
    data class Review(val file: File, val durationMs: Long) : RecordingState
}

/**
 * Records a voice message as AAC in an M4A file; the server turns it into
 * WhatsApp's own format. Main thread only.
 */
class VoiceRecorder(private val context: Context, private val scope: CoroutineScope) {
    private val _state = MutableStateFlow<RecordingState>(RecordingState.Idle)
    val state: StateFlow<RecordingState> = _state.asStateFlow()

    private val audio = context.getSystemService(AudioManager::class.java)
    private var recorder: MediaRecorder? = null
    private var file: File? = null
    private var startedAt = 0L
    private var ticker: Job? = null

    // A call takes the microphone: stop there and keep what was said.
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build(),
        )
        .setOnAudioFocusChangeListener { if (it < 0) finish() }
        .build()

    /** False when the microphone is not available, e.g. during a call. */
    fun start(target: File): Boolean {
        discard()
        VoicePlayer.stop()
        if (audio.requestAudioFocus(focus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        @Suppress("DEPRECATION")
        val r = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) MediaRecorder(context) else MediaRecorder()
        file = target
        recorder = r
        return try {
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioChannels(1)
            r.setAudioSamplingRate(44_100)
            r.setAudioEncodingBitRate(64_000)
            r.setMaxDuration(WhatsAppLogic.MAX_VOICE_MS.toInt())
            r.setOnInfoListener { _, what, _ ->
                if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED) finish()
            }
            r.setOnErrorListener { _, _, _ -> finish() }
            r.setOutputFile(target.path)
            r.prepare()
            r.start()
            startedAt = SystemClock.elapsedRealtime()
            _state.value = RecordingState.Recording(0, emptyList())
            ticker = scope.launch {
                var levels = emptyList<Float>()
                while (true) {
                    delay(100)
                    // Square root: speech is quiet compared to the maximum and would hardly show.
                    levels = (levels + sqrt(r.maxAmplitude / 32_767f)).takeLast(60)
                    _state.value = RecordingState.Recording(elapsed(), levels)
                }
            }
            true
        } catch (_: Exception) {
            discard()
            false
        }
    }

    private fun elapsed() = SystemClock.elapsedRealtime() - startedAt

    /** Stops; what was recorded can be listened to, sent or thrown away. */
    fun finish() {
        val r = recorder ?: return
        val target = file
        val duration = elapsed().coerceAtMost(WhatsAppLogic.MAX_VOICE_MS)
        ticker?.cancel()
        // Throws when nothing usable was recorded yet.
        val ok = runCatching { r.stop() }.isSuccess
        release()
        if (ok && target != null && duration >= MIN_MS) {
            _state.value = RecordingState.Review(target, duration)
        } else {
            discard()
        }
    }

    /** The file now belongs to the message being sent. */
    fun handOver(): RecordingState.Review? {
        val review = _state.value as? RecordingState.Review ?: return null
        file = null
        _state.value = RecordingState.Idle
        return review
    }

    fun discard() {
        ticker?.cancel()
        release()
        file?.delete()
        file = null
        _state.value = RecordingState.Idle
    }

    private fun release() {
        recorder?.release()
        recorder = null
        audio.abandonAudioFocusRequest(focus)
    }

    private companion object {
        /** An accidental tap, not a message. */
        const val MIN_MS = 500L
    }
}
