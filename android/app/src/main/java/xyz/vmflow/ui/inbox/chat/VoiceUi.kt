package xyz.vmflow.ui.inbox.chat

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.FiberManualRecord
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import xyz.vmflow.R
import xyz.vmflow.data.WhatsAppLogic

/** Play button, position and speed of one voice message; sound comes from [VoicePlayer]. */
@Composable
fun VoicePlayerRow(
    id: String,
    durationMs: Long?,
    modifier: Modifier = Modifier,
    source: suspend (fresh: Boolean) -> String,
) {
    val player by VoicePlayer.state.collectAsState()
    val mine = player.takeIf { it.id == id }
    val duration = mine?.durationMs?.takeIf { it > 0 } ?: durationMs ?: 0
    var dragged by remember { mutableStateOf<Float?>(null) }
    val position = mine?.positionMs ?: 0

    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = { VoicePlayer.toggle(id, source) }) {
            when {
                mine?.failed == true -> Icon(
                    Icons.Default.ErrorOutline,
                    contentDescription = stringResource(R.string.chat_play_failed),
                    tint = MaterialTheme.colorScheme.error,
                )
                mine?.loading == true -> CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                mine?.playing == true -> Icon(Icons.Default.Pause, stringResource(R.string.chat_pause), Modifier.size(32.dp))
                else -> Icon(Icons.Default.PlayArrow, stringResource(R.string.chat_play), Modifier.size(32.dp))
            }
        }
        Column(Modifier.weight(1f)) {
            val seekLabel = stringResource(R.string.chat_seek)
            Slider(
                value = dragged ?: if (duration > 0) (position.toFloat() / duration).coerceIn(0f, 1f) else 0f,
                onValueChange = { dragged = it },
                onValueChangeFinished = {
                    dragged?.let { VoicePlayer.seekTo(id, (it * duration).toLong()) }
                    dragged = null
                },
                enabled = mine != null && !mine.failed && duration > 0,
                modifier = Modifier.height(28.dp).semantics { contentDescription = seekLabel },
            )
            Text(
                text = if (mine?.failed == true) {
                    stringResource(R.string.chat_play_failed)
                } else {
                    val at = dragged?.let { (it * duration).toLong() } ?: position
                    WhatsAppLogic.formatDuration(if (mine != null && at > 0) at else duration)
                },
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 8.dp),
            )
        }
        if (mine != null) {
            val speedLabel = stringResource(R.string.chat_speed)
            TextButton(onClick = VoicePlayer::nextSpeed, modifier = Modifier.semantics { contentDescription = speedLabel }) {
                Text(if (player.speed == 1.5f) "1,5×".replace(',', decimalSeparator()) else "${player.speed.toInt()}×")
            }
        }
    }
}

/** Replaces the text field while recording and until the recording is sent or thrown away. */
@Composable
fun RecordingBar(state: RecordingState, recorder: VoiceRecorder, onSend: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        IconButton(onClick = {
            VoicePlayer.stop()
            recorder.discard()
        }) {
            Icon(Icons.Default.Delete, stringResource(R.string.chat_record_cancel), tint = MaterialTheme.colorScheme.error)
        }
        when (state) {
            is RecordingState.Recording -> {
                Icon(
                    Icons.Default.FiberManualRecord,
                    contentDescription = stringResource(R.string.chat_recording),
                    tint = MaterialTheme.colorScheme.error,
                    modifier = Modifier.size(14.dp),
                )
                Text(WhatsAppLogic.formatDuration(state.elapsedMs), style = MaterialTheme.typography.bodyMedium)
                LevelMeter(state.levels, Modifier.weight(1f).height(32.dp).padding(horizontal = 8.dp))
                FilledIconButton(onClick = recorder::finish) {
                    Icon(Icons.Default.Stop, stringResource(R.string.chat_record_stop))
                }
            }
            is RecordingState.Review -> {
                VoicePlayerRow(state.file.name, state.durationMs, Modifier.weight(1f)) { state.file.toURI().toString() }
                FilledIconButton(onClick = onSend) {
                    Icon(Icons.AutoMirrored.Filled.Send, stringResource(R.string.action_send))
                }
            }
            RecordingState.Idle -> Unit
        }
    }
}

@Composable
private fun LevelMeter(levels: List<Float>, modifier: Modifier) {
    val color = MaterialTheme.colorScheme.primary
    Canvas(modifier) {
        val step = 6.dp.toPx()
        val width = 3.dp.toPx()
        val shown = levels.takeLast((size.width / step).toInt())
        shown.forEachIndexed { i, level ->
            val h = (level * size.height).coerceAtLeast(width)
            drawRoundRect(
                color = color,
                topLeft = Offset(size.width - (shown.size - i) * step, (size.height - h) / 2),
                size = Size(width, h),
                cornerRadius = CornerRadius(width / 2),
            )
        }
    }
}
