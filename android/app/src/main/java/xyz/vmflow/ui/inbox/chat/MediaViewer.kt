package xyz.vmflow.ui.inbox.chat

import android.net.Uri
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.Lifecycle
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import xyz.vmflow.R
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.models.WhatsAppMessage
import java.io.File

/** Photo or video over the whole screen. [local] is the own copy while it is not uploaded yet. */
@Composable
fun MediaViewer(
    message: WhatsAppMessage,
    local: File?,
    sharing: Boolean,
    onShare: () -> Unit,
    onClose: () -> Unit,
    /** Answer with a drawing on the picture; null where that is not possible. */
    onDraw: (() -> Unit)? = null,
) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            if (message.type == "video") VideoView(message, local) else ImageView(message, local)
            Row(
                modifier = Modifier.fillMaxWidth().safeDrawingPadding().padding(8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val colors = IconButtonDefaults.iconButtonColors(
                    containerColor = Color.Black.copy(alpha = 0.5f), contentColor = Color.White,
                )
                IconButton(onClick = onClose, colors = colors) {
                    Icon(Icons.Default.Close, stringResource(R.string.action_back))
                }
                Spacer(Modifier.weight(1f))
                if (onDraw != null) {
                    IconButton(onClick = onDraw, colors = colors) {
                        Icon(Icons.Default.Draw, stringResource(R.string.chat_draw))
                    }
                }
                if (message.mediaPath != null) {
                    IconButton(onClick = onShare, enabled = !sharing, colors = colors) {
                        if (sharing) CircularProgressIndicator(Modifier.size(20.dp), color = Color.White, strokeWidth = 2.dp)
                        else Icon(Icons.Default.Share, stringResource(R.string.chat_share))
                    }
                }
            }
        }
    }
}

@Composable
private fun ImageView(message: WhatsAppMessage, local: File?) {
    val context = LocalContext.current
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    val transform = rememberTransformableState { _, zoom, pan, _ ->
        scale = (scale * zoom).coerceIn(1f, 6f)
        offset = if (scale == 1f) Offset.Zero else offset + pan * scale
    }
    var failed by remember { mutableStateOf(false) }
    val stored = rememberChatImage(WhatsAppLogic.playablePath(message).takeIf { local == null })
    AsyncImage(
        model = local ?: stored,
        imageLoader = ChatImages.loader(context),
        contentDescription = stringResource(R.string.chat_type_image),
        contentScale = ContentScale.Fit,
        onSuccess = { failed = false },
        onError = { failed = local != null || stored != null },
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(Unit) {
                detectTapGestures(onDoubleTap = {
                    scale = if (scale > 1f) 1f else 2.5f
                    offset = Offset.Zero
                })
            }
            .transformable(transform)
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
                translationX = offset.x.coerceIn(-size.width * (scale - 1) / 2, size.width * (scale - 1) / 2)
                translationY = offset.y.coerceIn(-size.height * (scale - 1) / 2, size.height * (scale - 1) / 2)
            },
    )
    if (failed) CenteredNote(stringResource(R.string.chat_media_failed))
}

@OptIn(UnstableApi::class)
@Composable
private fun VideoView(message: WhatsAppMessage, local: File?) {
    val context = LocalContext.current
    var failed by remember { mutableStateOf(false) }
    // 1 = the first address did not work, so ask for a new one; 2 = give up.
    var attempt by remember { mutableStateOf(0) }
    val player = remember {
        VoicePlayer.stop()
        ExoPlayer.Builder(context)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
                /* handleAudioFocus = */ true,
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
            .apply {
                addListener(object : Player.Listener {
                    override fun onPlayerError(error: PlaybackException) {
                        if (attempt == 0) attempt = 1 else failed = true
                    }
                })
            }
    }
    DisposableEffect(Unit) { onDispose { player.release() } }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { player.pause() }
    LaunchedEffect(attempt) {
        try {
            val uri = local?.let(Uri::fromFile)
                ?: Uri.parse(WhatsAppRepository.signedUrl(WhatsAppLogic.playablePath(message)!!, fresh = attempt > 0))
            player.setMediaItem(MediaItem.fromUri(uri), player.currentPosition)
            player.prepare()
            player.play()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    AndroidView(
        factory = {
            PlayerView(it).apply {
                this.player = player
                keepScreenOn = true
                setShowNextButton(false)
                setShowPreviousButton(false)
            }
        },
        modifier = Modifier.fillMaxSize().safeDrawingPadding(),
    )
    if (failed) CenteredNote(stringResource(R.string.chat_play_failed))
}

@Composable
private fun CenteredNote(text: String) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(text, color = Color.White) }
}
