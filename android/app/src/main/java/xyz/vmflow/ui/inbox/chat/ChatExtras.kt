package xyz.vmflow.ui.inbox.chat

import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import xyz.vmflow.R
import xyz.vmflow.data.AuthRepository
import xyz.vmflow.data.Presence
import xyz.vmflow.data.PresenceState
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppPresence
import xyz.vmflow.models.WhatsAppTemplate
import xyz.vmflow.ui.theme.StockOrange

/** Whether a chat is on screen, so the app can hide its tab bar like iOS and the web. */
object ChatChrome {
    val open = kotlinx.coroutines.flow.MutableStateFlow(false)
}

/** The web app's green: send button, unread badges, the "new messages" line. */
internal val ChatGreen = Color(0xFF1D7F4E)

/** Colleagues in this chat right now. Ages by itself. */
@Composable
internal fun colleaguesIn(conversationId: String): List<Presence> {
    val colleagues by WhatsAppPresence.colleagues.collectAsState()
    val now by produceState(System.currentTimeMillis(), colleagues) {
        value = System.currentTimeMillis()
        while (colleagues.isNotEmpty()) {
            delay(1_000)
            value = System.currentTimeMillis()
        }
    }
    return WhatsAppLogic.activeColleagues(colleagues, conversationId, AuthRepository.currentUserId, now)
}

/** "Ben" instead of "Ben Beispiel" in the short hints. */
internal fun firstNames(list: List<Presence>, state: PresenceState): List<String> =
    list.filter { it.state == state }.map { p -> p.name.substringBefore(' ').ifEmpty { p.name } }

/** A colleague typing right now, as a dashed bubble on the team's side at the end of the history. */
@Composable
internal fun TypingBubble(names: List<String>) {
    if (names.isEmpty()) return
    val stroke = ChatGreen.copy(alpha = 0.6f)
    Column(
        modifier = Modifier.fillMaxWidth().padding(top = 6.dp).semantics { liveRegion = LiveRegionMode.Polite }.testTag("typing-bubble"),
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            pluralStringResource(R.plurals.chat_typing_bubble, names.size, names.joinToString(", ")),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 8.dp),
        )
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(16.dp))
                .background(ownBubbleColor().copy(alpha = 0.5f))
                .drawBehind {
                    drawRoundRect(
                        color = stroke,
                        cornerRadius = CornerRadius(16.dp.toPx()),
                        style = Stroke(width = 1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 8f))),
                    )
                }
                .padding(horizontal = 14.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            val transition = rememberInfiniteTransition(label = "typing")
            repeat(3) { i ->
                val alpha by transition.animateFloat(
                    initialValue = 0.3f,
                    targetValue = 0.9f,
                    animationSpec = infiniteRepeatable(tween(450, delayMillis = i * 150), RepeatMode.Reverse),
                    label = "dot$i",
                )
                Box(Modifier.size(7.dp).alpha(alpha).clip(CircleShape).background(ChatGreen))
            }
        }
    }
}

/** One line above the field: when the window closes on the left, who reads along on the right. */
@Composable
internal fun ComposerHint(leftMs: Long?, readers: List<String>) {
    if (leftMs == null && readers.isEmpty()) return
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (leftMs != null) {
            val minutes = ((leftMs + 59_999) / 60_000).toInt()
            val closes = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT)
                .format(java.util.Date(System.currentTimeMillis() + leftMs))
            Icon(Icons.Default.Schedule, contentDescription = null, tint = StockOrange, modifier = Modifier.size(14.dp))
            Text(
                stringResource(R.string.chat_closes_at, closes, stringResource(R.string.chat_time_left, minutes / 60, minutes % 60)),
                style = MaterialTheme.typography.labelMedium,
                color = StockOrange,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
        }
        Spacer(Modifier.weight(1f))
        if (readers.isNotEmpty()) {
            Icon(
                Icons.Default.Visibility, contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(14.dp),
            )
            Text(
                pluralStringResource(R.plurals.chat_reading_along, readers.size, readers.joinToString(", ")),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                modifier = Modifier.testTag("readers"),
            )
        }
    }
}

/** The 24 hours are over: when the customer last wrote, the cost, and the way to write again. */
@Composable
internal fun ClosedCard(text: String, draft: String?, onChooseTemplate: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(12.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(StockOrange.copy(alpha = 0.12f))
            .border(BorderStroke(0.5.dp, StockOrange.copy(alpha = 0.35f)), RoundedCornerShape(12.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Default.Lock, contentDescription = null, tint = StockOrange, modifier = Modifier.size(18.dp))
            Text(text, style = MaterialTheme.typography.bodyMedium)
        }
        if (!draft.isNullOrBlank()) {
            Text(
                stringResource(R.string.chat_draft) + " " + draft.trim(),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Button(
            onClick = onChooseTemplate,
            colors = ButtonDefaults.buttonColors(containerColor = ChatGreen, contentColor = Color.White),
            modifier = Modifier.fillMaxWidth().testTag("choose-template"),
        ) { Text(stringResource(R.string.chat_choose_template), fontWeight = FontWeight.SemiBold) }
    }
}

/** "2 new messages", once, above the oldest message unread when the chat opened. */
@Composable
internal fun NewMessagesDivider(count: Int) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        HorizontalDivider(Modifier.weight(1f), color = ChatGreen.copy(alpha = 0.35f))
        Text(
            pluralStringResource(R.plurals.chat_new_messages_count, count, count),
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            color = ChatGreen,
        )
        HorizontalDivider(Modifier.weight(1f), color = ChatGreen.copy(alpha = 0.35f))
    }
}

/**
 * Writing again after the 24 hours: pick an approved template, fill in its
 * values, see what the customer gets, send (charged by Meta). Web `TemplateDialog.vue`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TemplateSheet(viewModel: ChatViewModel, customerName: String, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<WhatsAppTemplate>?>(null) }
    var failed by remember { mutableStateOf<String?>(null) }
    var chosen by remember { mutableStateOf<WhatsAppTemplate?>(null) }
    val values = remember { mutableStateListOf<String>() }
    var sending by remember { mutableStateOf(false) }
    val firstName = customerName.substringBefore(' ').takeIf { customerName.any(Char::isLetter) && !customerName.startsWith("@") }.orEmpty()

    fun pick(t: WhatsAppTemplate) {
        chosen = t
        values.clear()
        values.addAll(t.params.indices.map { if (it == 0) firstName else "" })
    }
    LaunchedEffect(Unit) {
        try {
            val all = viewModel.templates()
            list = all
            all.filter { it.supported }.singleOrNull()?.let(::pick)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            failed = (e as? xyz.vmflow.data.WhatsAppException)?.code ?: "network"
        }
    }
    val ready = chosen != null && values.all { it.isNotBlank() } && !sending
    val marketing = chosen?.let { WhatsAppLogic.templateCostTier(it.category) } == WhatsAppLogic.CostTier.MARKETING

    ModalBottomSheet(
        onDismissRequest = { if (!sending) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
            Column(
                modifier = Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(
                    if (firstName.isNotEmpty()) stringResource(R.string.template_title, firstName) else stringResource(R.string.template_title_generic),
                    style = MaterialTheme.typography.titleLarge,
                )
                Row(
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(StockOrange.copy(alpha = 0.12f)).padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Default.Warning, contentDescription = null, tint = StockOrange, modifier = Modifier.size(18.dp))
                    Text(
                        stringResource(if (marketing) R.string.template_cost_marketing else R.string.template_cost_utility),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
                val all = list
                when {
                    all == null && failed == null -> Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator()
                    }
                    all != null && all.isEmpty() -> Text(
                        stringResource(R.string.template_none),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    all != null -> {
                        Text(stringResource(R.string.chat_choose_template), style = MaterialTheme.typography.labelLarge)
                        Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                            Column {
                                all.forEachIndexed { i, t ->
                                    if (i > 0) HorizontalDivider()
                                    TemplateRow(t, selected = chosen == t) { pick(t) }
                                }
                            }
                        }
                    }
                }
                chosen?.let { t ->
                    t.params.forEachIndexed { i, param ->
                        if (i < values.size) {
                            OutlinedTextField(
                                value = values[i],
                                onValueChange = { values[i] = it.take(1024) },
                                label = { Text(stringResource(R.string.template_value_for, "{{$param}}")) },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions.Default,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                    Text(stringResource(R.string.template_preview), style = MaterialTheme.typography.labelLarge)
                    Text(
                        WhatsAppLogic.templatePreview(t, values.toList()),
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(ownBubbleColor()).padding(12.dp),
                    )
                    if (t.buttons.isNotEmpty()) {
                        Text(
                            t.buttons.joinToString(" · "),
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                failed?.let {
                    Text(stringResource(chatErrorText(it)), color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium)
                }
                Spacer(Modifier.height(4.dp))
            }
            Button(
                onClick = {
                    val t = chosen ?: return@Button
                    sending = true
                    failed = null
                    scope.launch {
                        val error = viewModel.sendTemplate(t, values.map { it.trim() })
                        sending = false
                        if (error == null) onDismiss() else failed = error
                    }
                },
                enabled = ready,
                colors = ButtonDefaults.buttonColors(containerColor = ChatGreen, contentColor = Color.White),
                modifier = Modifier.fillMaxWidth().padding(16.dp).testTag("send-template"),
            ) {
                if (sending) {
                    CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                    Spacer(Modifier.size(8.dp))
                }
                Text(stringResource(R.string.template_send), fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun TemplateRow(t: WhatsAppTemplate, selected: Boolean, onClick: () -> Unit) {
    val tier = WhatsAppLogic.templateCostTier(t.category)
    Row(
        modifier = Modifier.fillMaxWidth().clickable(enabled = t.supported, onClick = onClick)
            .alpha(if (t.supported) 1f else 0.5f).padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(
            selected = selected, onClick = onClick, enabled = t.supported,
            colors = RadioButtonDefaults.colors(selectedColor = ChatGreen),
        )
        Column(Modifier.weight(1f)) {
            Text(t.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            Text(
                if (t.supported) {
                    listOf(
                        t.language,
                        stringResource(
                            when (tier) {
                                WhatsAppLogic.CostTier.MARKETING -> R.string.template_category_marketing
                                WhatsAppLogic.CostTier.AUTHENTICATION -> R.string.template_category_authentication
                                WhatsAppLogic.CostTier.UTILITY -> R.string.template_category_utility
                            },
                        ),
                        stringResource(if (tier == WhatsAppLogic.CostTier.MARKETING) R.string.template_price_marketing else R.string.template_price_utility),
                    ).joinToString(" · ")
                } else {
                    stringResource(R.string.template_unsupported)
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
