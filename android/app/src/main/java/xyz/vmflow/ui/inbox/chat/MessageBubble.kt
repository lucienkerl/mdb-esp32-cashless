package xyz.vmflow.ui.inbox.chat

import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.ui.input.pointer.pointerInput
import kotlinx.coroutines.launch
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.graphics.graphicsLayer
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.filled.Done
import androidx.compose.material.icons.filled.DoneAll
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.compose.AsyncImagePainter
import xyz.vmflow.R
import xyz.vmflow.data.DeliveryState
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.models.WhatsAppMessage
import xyz.vmflow.ui.theme.StockOrange
import java.io.File
import java.text.DateFormat
import java.text.DecimalFormatSymbols
import java.util.Date

/** What a bubble needs besides its message. */
class BubbleInfo(
    val key: String,
    /** Null = no quote. */
    val quote: Quote?,
    val sender: String?,
    val unsent: Unsent?,
    /** Place in a run of messages of one side ([WhatsAppLogic.continuesRun]). */
    val firstInRun: Boolean = true,
    val lastInRun: Boolean = true,
)

/** [name] is null when the quoted message is not loaded. */
class Quote(val name: String?, val target: WhatsAppMessage?, val targetKey: String?)

class BubbleActions(
    val onMenu: (WhatsAppMessage) -> Unit,
    val onView: (WhatsAppMessage) -> Unit,
    val onOpenDocument: (WhatsAppMessage) -> Unit,
    val onRetryMedia: (WhatsAppMessage) -> Unit,
    /** Also for messages that never left this phone. */
    val onSendAgain: (WhatsAppMessage) -> Unit,
    val onUnsentOptions: (Unsent) -> Unit,
    val onJump: (key: String) -> Unit,
    /** "" takes the own reaction back. */
    val onReact: (WhatsAppMessage, String) -> Unit = { _, _ -> },
    /** Who reacted, from the chip on the bubble. */
    val onReactions: (WhatsAppMessage) -> Unit = {},
    /** Swiped to the right: reply to it, as in WhatsApp. */
    val onReply: (WhatsAppMessage) -> Unit = {},
)

@Composable
internal fun ownBubbleColor(): Color = if (isSystemInDarkTheme()) Color(0xFF0B4F3A) else Color(0xFFD7F5E3)

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun MessageBubble(
    message: WhatsAppMessage,
    info: BubbleInfo,
    windowOpen: Boolean,
    busy: Boolean,
    actions: BubbleActions,
) {
    val own = message.isOutgoing
    val colors = MaterialTheme.colorScheme
    val stuck = info.unsent != null && !info.unsent.sending
    val state = if (stuck) DeliveryState.FAILED else WhatsAppLogic.deliveryState(message.status)
    // Round, except on the sender's side where it meets the next bubble of the run; the last one gets the corner.
    val top = if (info.firstInRun) 16.dp else 6.dp
    val bottom = if (info.lastInRun) 4.dp else 6.dp
    val shape = RoundedCornerShape(
        topStart = if (own) 16.dp else top, topEnd = if (own) top else 16.dp,
        bottomStart = if (own) 16.dp else bottom, bottomEnd = if (own) bottom else 16.dp,
    )
    // Swipe to the right to reply, as in WhatsApp: an arrow comes in, a tick at the point where letting go replies.
    val canReply = windowOpen && message.wamid != null && info.unsent == null
    val swipe = remember { androidx.compose.animation.core.Animatable(0f) }
    val scope = rememberCoroutineScope()
    val haptics = androidx.compose.ui.platform.LocalHapticFeedback.current
    val density = androidx.compose.ui.platform.LocalDensity.current
    val trigger = with(density) { 64.dp.toPx() }
    val armed = swipe.value >= trigger
    Box(Modifier.fillMaxWidth()) {
    if (swipe.value > 0f) {
        Box(
            modifier = Modifier
                .align(Alignment.CenterStart)
                .padding(start = 8.dp)
                .size(32.dp)
                .graphicsLayer {
                    val p = (swipe.value / trigger).coerceIn(0f, 1f)
                    alpha = p; scaleX = if (armed) 1.1f else p; scaleY = scaleX
                }
                .clip(CircleShape)
                .background(if (armed) ChatGreen else colors.surfaceContainerHighest),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.AutoMirrored.Filled.Reply, null, modifier = Modifier.size(18.dp),
                tint = if (armed) Color.White else colors.onSurfaceVariant,
            )
        }
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .graphicsLayer { translationX = swipe.value }
            .then(
                if (!canReply) Modifier else Modifier.pointerInput(message.id) {
                    var wasArmed = false
                    detectHorizontalDragGestures(
                        onDragEnd = {
                            if (swipe.value >= trigger) actions.onReply(message)
                            wasArmed = false
                            scope.launch { swipe.animateTo(0f, androidx.compose.animation.core.spring(dampingRatio = 0.6f)) }
                        },
                        onDragCancel = { scope.launch { swipe.animateTo(0f) } },
                    ) { change, dx ->
                        val next = swipe.value + if (swipe.value > trigger) dx * 0.3f else dx
                        if (next <= 0f && swipe.value <= 0f) return@detectHorizontalDragGestures
                        change.consume()
                        scope.launch { swipe.snapTo(next.coerceIn(0f, trigger * 1.6f)) }
                        val nowArmed = next >= trigger
                        if (nowArmed && !wasArmed) haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                        wasArmed = nowArmed
                    }
                },
            )
            .padding(vertical = 1.dp),
        horizontalAlignment = if (own) Alignment.End else Alignment.Start,
    ) {
        Box(Modifier.fillMaxWidth(0.85f), contentAlignment = if (own) Alignment.CenterEnd else Alignment.CenterStart) {
            Column(
                modifier = Modifier
                    .widthIn(max = 480.dp)
                    .width(IntrinsicSize.Max)
                    .clip(shape)
                    .background(if (own) ownBubbleColor() else colors.surfaceContainerHigh)
                    .combinedClickable(
                        onClickLabel = null,
                        onLongClickLabel = stringResource(R.string.chat_message_options),
                        onLongClick = { actions.onMenu(message) },
                        // A double tap gives a thumbs up or takes it back, as in Telegram.
                        onDoubleClick = if (windowOpen && message.wamid != null && info.unsent == null) {
                            {
                                val q = WhatsAppLogic.QUICK_REACTION
                                actions.onReact(message, if (message.reactionOut == q) "" else q)
                            }
                        } else null,
                        onClick = {},
                    )
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                // Who in the team wrote it, inside the bubble like on the web.
                info.sender?.let {
                    Text(
                        it,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = if (androidx.compose.foundation.isSystemInDarkTheme()) Color(0xFF6EE7B7) else Color(0xFF047857),
                        maxLines = 1,
                    )
                }
                info.quote?.let { quote ->
                    QuoteBox(
                        name = quote.name,
                        text = quote.target?.let { describe(it) } ?: stringResource(R.string.chat_type_unsupported),
                        modifier = Modifier.fillMaxWidth()
                            .then(quote.targetKey?.let { Modifier.clickable { actions.onJump(it) } } ?: Modifier),
                    )
                }
                Content(message, info.unsent, busy, actions)
                message.body?.takeIf { it.isNotEmpty() }?.let { LinkedText(it) }
                Row(
                    modifier = Modifier.align(Alignment.End),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(clock(message.waTimestamp), style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
                    StateIcon(state)
                }
            }
            val shown = listOfNotNull(message.reactionIn, message.reactionOut).filter { it.isNotEmpty() }
            if (shown.isNotEmpty()) {
                // Pops in when it changes; tap shows who reacted.
                androidx.compose.runtime.key(shown.joinToString("")) {
                    val scale = remember { androidx.compose.animation.core.Animatable(0.4f) }
                    LaunchedEffect(Unit) {
                        scale.animateTo(1f, androidx.compose.animation.core.spring(dampingRatio = 0.45f, stiffness = 500f))
                    }
                    val label = stringResource(R.string.chat_reactions)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .align(if (own) Alignment.BottomEnd else Alignment.BottomStart)
                            .offset(x = if (own) (-8).dp else 8.dp, y = 14.dp)
                            .graphicsLayer { scaleX = scale.value; scaleY = scale.value }
                            .clip(CircleShape)
                            .background(colors.surface)
                            .border(1.dp, colors.outlineVariant, CircleShape)
                            .clickable { actions.onReactions(message) }
                            .semantics { contentDescription = label }
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    ) {
                        Text(shown.joinToString(""), style = MaterialTheme.typography.labelLarge)
                        if (shown.size > 1) {
                            Text(" 2", style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
                        }
                    }
                }
            }
        }
        if (message.reactionIn != null || message.reactionOut != null) Box(Modifier.height(14.dp))
        if (state == DeliveryState.FAILED || state == DeliveryState.UNKNOWN) {
            Problem(message, state, info.unsent, windowOpen, busy, actions)
        }
    }
    }
}

/** One line under the bubble; what can be done comes on tap. */
@Composable
private fun Problem(
    message: WhatsAppMessage,
    state: DeliveryState,
    unsent: Unsent?,
    windowOpen: Boolean,
    busy: Boolean,
    actions: BubbleActions,
) {
    // 131047 is Meta's code for "more than 24 hours".
    val code = if (message.errorCode == 131047) "window_closed" else unsent?.message?.error ?: message.errorText
    val reason = when {
        state == DeliveryState.UNKNOWN -> R.string.chat_unknown
        unsent != null && code == null && unsent.message.mayGoOutAlone(System.currentTimeMillis()) -> R.string.chat_error_network
        else -> chatErrorText(code).takeIf { it != R.string.chat_error_action } ?: R.string.chat_failed
    }
    val canRetry = unsent != null || WhatsAppLogic.canRetry(message, windowOpen)
    var open by remember { mutableStateOf(false) }
    val color = if (state == DeliveryState.UNKNOWN) StockOrange else MaterialTheme.colorScheme.error
    Row(
        modifier = Modifier.clip(RoundedCornerShape(8.dp)).clickable(enabled = !busy) { open = true }
            .padding(horizontal = 6.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(
            if (state == DeliveryState.UNKNOWN) Icons.AutoMirrored.Outlined.HelpOutline else Icons.Default.ErrorOutline,
            contentDescription = null, tint = color, modifier = Modifier.size(14.dp),
        )
        Text(
            stringResource(if (state == DeliveryState.UNKNOWN) R.string.chat_unknown_short else R.string.chat_failed_short),
            style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, color = color,
        )
        Text("· " + stringResource(R.string.chat_tap_options), style = MaterialTheme.typography.labelMedium, color = color)
    }
    if (open) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { open = false },
            title = { Text(stringResource(if (state == DeliveryState.UNKNOWN) R.string.chat_unknown_short else R.string.chat_failed_short)) },
            text = { Text(stringResource(reason)) },
            confirmButton = {
                if (canRetry) {
                    TextButton(onClick = { open = false; actions.onSendAgain(message) }) { Text(stringResource(R.string.chat_send_again)) }
                }
            },
            dismissButton = {
                if (unsent != null) {
                    TextButton(onClick = { open = false; actions.onUnsentOptions(unsent) }) { Text(stringResource(R.string.chat_options)) }
                } else {
                    TextButton(onClick = { open = false }) { Text(stringResource(R.string.action_cancel)) }
                }
            },
        )
    }
}

@Composable
private fun Content(message: WhatsAppMessage, unsent: Unsent?, busy: Boolean, actions: BubbleActions) {
    val local = unsent?.file
    val path = message.mediaPath
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    when (message.type) {
        "image", "sticker", "video", "voice", "audio", "document" -> when {
            local == null && !message.isOutgoing && message.mediaStatus == "failed" -> Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.ErrorOutline, contentDescription = null, tint = muted, modifier = Modifier.size(18.dp))
                Text(
                    stringResource(R.string.chat_media_failed),
                    color = muted,
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.padding(start = 6.dp).weight(1f, fill = false),
                )
                TextButton(onClick = { actions.onRetryMedia(message) }, enabled = !busy) {
                    Text(stringResource(R.string.chat_load_again))
                }
            }
            local == null && (path == null || (message.mediaStatus == "pending" && !message.isOutgoing)) ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    Text(stringResource(R.string.chat_media_loading), color = muted, style = MaterialTheme.typography.bodyMedium)
                }
            message.type == "voice" || message.type == "audio" ->
                VoicePlayerRow(message.id, message.durationMs, Modifier.width(260.dp)) { fresh ->
                    local?.toURI()?.toString() ?: WhatsAppRepository.signedUrl(WhatsAppLogic.playablePath(message)!!, fresh)
                }
            message.type == "document" -> DocumentRow(message, busy && local == null) {
                if (local == null) actions.onOpenDocument(message)
            }
            else -> Picture(message, local) { actions.onView(message) }
        }
        "location" -> WhatsAppLogic.messageLocation(message.payload)?.let { place ->
            val context = LocalContext.current
            Detail(
                Icons.Default.Place,
                place.name ?: stringResource(R.string.chat_type_location),
                place.address ?: "${place.latitude}, ${place.longitude}",
                Modifier.clickable {
                    val at = "${place.latitude},${place.longitude}"
                    val map = Intent(Intent.ACTION_VIEW, Uri.parse("geo:$at?q=${Uri.encode(at)}"))
                    val web = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com/maps/search/?api=1&query=${Uri.encode(at)}"))
                    runCatching { context.startActivity(map) }.recoverCatching { context.startActivity(web) }
                },
            )
        }
        "contacts" -> WhatsAppLogic.messageContacts(message.payload).forEach { contact ->
            Detail(Icons.Default.Person, contact.name, null)
            contact.phones.forEach { PhoneNumber(it) }
        }
        "template" -> Text(
            stringResource(R.string.chat_type_template),
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.Medium,
            color = muted,
        )
        "unsupported" -> Text(
            stringResource(R.string.chat_unsupported),
            style = MaterialTheme.typography.bodyMedium,
            fontStyle = FontStyle.Italic,
            color = muted,
        )
    }
}

@Composable
private fun Picture(message: WhatsAppMessage, local: File?, onClick: () -> Unit) {
    val context = LocalContext.current
    val video = message.type == "video"
    val stored = rememberChatImage((message.thumbPath ?: message.mediaPath.takeIf { !video }).takeIf { local == null })
    val model: Any? = if (video && local != null) null else local ?: stored
    var ratio by remember(message.clientId ?: message.id) { mutableStateOf<Float?>(null) }
    var failed by remember(model) { mutableStateOf(false) }
    val width = if (message.type == "sticker") 128.dp else 260.dp
    val shown = (ratio ?: if (video) 16 / 9f else 4 / 3f).coerceIn(0.65f, 3f)
    Box(
        modifier = Modifier
            .size(width, width / shown)
            .clip(RoundedCornerShape(10.dp))
            .background(if (message.type == "sticker") Color.Transparent else Color.Black.copy(alpha = if (video) 1f else 0.08f))
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        if (model != null) {
            AsyncImage(
                model = model,
                imageLoader = ChatImages.loader(context),
                contentDescription = typeLabel(message.type),
                contentScale = if (message.type == "sticker") ContentScale.Fit else ContentScale.Crop,
                onState = { state ->
                    if (state is AsyncImagePainter.State.Success) {
                        val size = state.painter.intrinsicSize
                        if (size.width > 0 && size.height > 0) ratio = size.width / size.height
                    }
                    failed = state is AsyncImagePainter.State.Error
                },
                modifier = Modifier.fillMaxSize(),
            )
        }
        if (failed) Text(stringResource(R.string.chat_media_failed), style = MaterialTheme.typography.bodySmall)
        if (video) {
            Box(
                Modifier.size(48.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.6f)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Default.PlayArrow, stringResource(R.string.chat_play), tint = Color.White, modifier = Modifier.size(32.dp))
            }
            message.durationMs?.let {
                Text(
                    WhatsAppLogic.formatDuration(it),
                    color = Color.White,
                    style = MaterialTheme.typography.labelSmall,
                    modifier = Modifier.align(Alignment.BottomEnd).padding(6.dp)
                        .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(4.dp))
                        .padding(horizontal = 4.dp),
                )
            }
        }
    }
}

@Composable
private fun DocumentRow(message: WhatsAppMessage, busy: Boolean, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .width(260.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(LocalContentColor.current.copy(alpha = 0.06f))
            .clickable(enabled = !busy, onClick = onClick)
            .padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (busy) {
            CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
        } else {
            Icon(Icons.AutoMirrored.Outlined.InsertDriveFile, contentDescription = null, modifier = Modifier.size(28.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(
                WhatsAppLogic.safeFileName(message.fileName, stringResource(R.string.chat_type_document)),
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            val size = WhatsAppLogic.formatBytes(message.fileSize, decimalSeparator())
            if (size.isNotEmpty()) {
                Text(size, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun Detail(icon: ImageVector, title: String, text: String?, modifier: Modifier = Modifier) {
    Row(modifier.padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Column {
            Text(title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
            if (text != null) {
                Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun PhoneNumber(phone: String) {
    val context = LocalContext.current
    Text(
        phone,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.clickable { dial(context, phone) }.padding(start = 28.dp, top = 4.dp, bottom = 4.dp),
    )
}

/** Opens the dialler; only digits and "+", so a customer cannot smuggle in a service code. */
internal fun dial(context: android.content.Context, phone: String) {
    val number = phone.filter { it in '0'..'9' || it == '+' }
    runCatching { context.startActivity(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))) }
}

/** Quote with a coloured bar, in the bubble and above the text field. */
@Composable
internal fun QuoteBox(name: String?, text: String, modifier: Modifier = Modifier, maxLines: Int = 2) {
    Row(
        modifier.clip(RoundedCornerShape(8.dp)).background(LocalContentColor.current.copy(alpha = 0.06f)).height(IntrinsicSize.Min),
    ) {
        Box(Modifier.width(4.dp).fillMaxHeight().background(ChatGreen))
        Column(Modifier.padding(horizontal = 8.dp, vertical = 4.dp)) {
            if (name != null) {
                Text(name, style = MaterialTheme.typography.labelMedium, color = ChatGreen, maxLines = 1)
            }
            Text(
                text,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = maxLines,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun describe(message: WhatsAppMessage): String =
    message.body?.ifBlank { null } ?: if (message.type == "text") "" else typeLabel(message.type)

@Composable
private fun LinkedText(text: String) {
    val styles = TextLinkStyles(SpanStyle(color = MaterialTheme.colorScheme.primary, textDecoration = TextDecoration.Underline))
    val shown = remember(text, styles) {
        buildAnnotatedString {
            WhatsAppLogic.linkParts(text).forEach { part ->
                if (part.href == null) append(part.text)
                else withLink(LinkAnnotation.Url(part.href, styles)) { append(part.text) }
            }
        }
    }
    Text(shown, style = MaterialTheme.typography.bodyLarge)
}

@Composable
private fun StateIcon(state: DeliveryState) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val (icon, tint, label) = when (state) {
        DeliveryState.NONE -> return
        DeliveryState.WAITING -> Triple(Icons.Default.Schedule, muted, R.string.chat_state_waiting)
        DeliveryState.SENT -> Triple(Icons.Default.Done, muted, R.string.chat_state_sent)
        DeliveryState.DELIVERED -> Triple(Icons.Default.DoneAll, muted, R.string.chat_state_delivered)
        DeliveryState.READ -> Triple(Icons.Default.DoneAll, Color(0xFF2E9BE6), R.string.chat_state_read)
        DeliveryState.FAILED -> Triple(Icons.Default.ErrorOutline, MaterialTheme.colorScheme.error, R.string.chat_state_failed)
        DeliveryState.UNKNOWN -> Triple(Icons.AutoMirrored.Outlined.HelpOutline, StockOrange, R.string.chat_state_unknown)
    }
    Icon(icon, contentDescription = stringResource(label), tint = tint, modifier = Modifier.size(15.dp))
}

private fun clock(iso: String): String =
    WhatsAppLogic.epochMs(iso)?.let { DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(it)) }.orEmpty()

internal fun decimalSeparator(): Char = DecimalFormatSymbols.getInstance().decimalSeparator
