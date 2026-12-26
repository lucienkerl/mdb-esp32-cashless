package xyz.vmflow.ui.inbox.chat

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Chat
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Badge
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Storefront
import androidx.compose.foundation.layout.Spacer
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import xyz.vmflow.R
import xyz.vmflow.data.ConversationFilter
import xyz.vmflow.data.InboxEntries
import xyz.vmflow.data.InboxEntry
import xyz.vmflow.data.InboxKindFilter
import xyz.vmflow.models.InboxItem
import xyz.vmflow.ui.inbox.InboxUiState
import xyz.vmflow.data.PresenceState
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.ui.inbox.EmptyHint
import xyz.vmflow.ui.theme.StockOrange
import java.text.DateFormat
import java.util.Calendar
import java.util.Date

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ConversationList(
    viewModel: ConversationsViewModel,
    reports: InboxUiState,
    showWhatsApp: Boolean,
    kind: InboxKindFilter,
    onKind: (InboxKindFilter) -> Unit,
    selectedId: String?,
    topBar: @Composable () -> Unit,
    onOpen: (String) -> Unit,
    onRefreshReports: () -> Unit,
    reportRow: @Composable (InboxItem) -> Unit,
) {
    val state by viewModel.uiState.collectAsState()
    val drafts by viewModel.drafts.collectAsState()
    val unsent by viewModel.unsent.collectAsState()
    val chats = if (showWhatsApp) state.conversations else emptyList()
    val visible = InboxEntries.list(chats, reports.items, state.filter, kind, state.query)
    val machineNames = state.machineNames
    val kinds = InboxKindFilter.entries.filter { k ->
        when (k) {
            InboxKindFilter.ALL -> true
            InboxKindFilter.WHATSAPP -> showWhatsApp
            else -> reports.items.any { it.kind == k.ticketKind }
        }
    }

    // The pane scaffold focuses the first thing that can take it, and that
    // would be the text field, with the keyboard popping up.
    Scaffold(topBar = topBar, modifier = Modifier.focusTarget()) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            OutlinedTextField(
                value = state.query,
                onValueChange = viewModel::setQuery,
                placeholder = { Text(stringResource(R.string.chat_search)) },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = {
                    if (state.query.isNotEmpty()) {
                        IconButton(onClick = { viewModel.setQuery("") }) {
                            Icon(Icons.Default.Close, stringResource(R.string.warehouse_stock_search_clear))
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(28.dp),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            )
            // Open, unread, done, all: one control, counts where they help.
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                ConversationFilter.entries.forEach { filter ->
                    val label = stringResource(filterLabel(filter))
                    // Same chips and counts as the web.
                    val count = if (filter == ConversationFilter.OPEN || filter == ConversationFilter.UNREAD) {
                        InboxEntries.list(chats, reports.items, filter, kind, "").size
                    } else 0
                    FilterChip(
                        selected = state.filter == filter,
                        onClick = { viewModel.setFilter(filter) },
                        label = { Text(if (count > 0) "$label $count" else label) },
                    )
                }
            }
            if (kinds.size > 2) {
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    kinds.forEach { k ->
                        val label = if (k == InboxKindFilter.WHATSAPP) "WhatsApp" else stringResource(kindFilterLabel(k))
                        val count = InboxEntries.count(chats, reports.items, k)
                        FilterChip(
                            selected = kind == k,
                            onClick = { onKind(k) },
                            label = { Text(if (count > 0) "$label · $count" else label) },
                            colors = FilterChipDefaults.filterChipColors(
                                selectedContainerColor = ChatGreen.copy(alpha = 0.16f),
                                selectedLabelColor = ChatGreen,
                            ),
                        )
                    }
                }
            }
            PullToRefreshBox(
                isRefreshing = state.refreshing || (reports.isLoading && reports.items.isNotEmpty()),
                onRefresh = {
                    if (showWhatsApp) viewModel.refresh()
                    onRefreshReports()
                },
                modifier = Modifier.fillMaxSize(),
            ) {
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp)) {
                    if (visible.isEmpty()) {
                        item {
                            Box(Modifier.fillParentMaxSize(), contentAlignment = Alignment.Center) {
                                when {
                                    (showWhatsApp && state.loading) || (reports.isLoading && reports.items.isEmpty()) ->
                                        CircularProgressIndicator()
                                    showWhatsApp && state.failed && reports.items.isEmpty() -> EmptyHint(
                                        Icons.AutoMirrored.Outlined.Chat, stringResource(R.string.chat_error_load),
                                    )
                                    state.query.isNotBlank() || state.filter != ConversationFilter.OPEN -> EmptyHint(
                                        Icons.AutoMirrored.Outlined.Chat, stringResource(R.string.chat_list_no_match),
                                    )
                                    chats.isEmpty() && reports.items.isEmpty() -> EmptyHint(
                                        Icons.Outlined.Inbox,
                                        stringResource(R.string.inbox_empty),
                                        stringResource(R.string.inbox_all_empty_hint),
                                    )
                                    else -> EmptyHint(
                                        Icons.Outlined.Inbox, stringResource(R.string.inbox_empty_open),
                                    )
                                }
                            }
                        }
                    }
                    items(visible, key = { it.key }) { entry ->
                        when (entry) {
                            is InboxEntry.Ticket -> reportRow(entry.item)
                            is InboxEntry.Chat -> {
                                val c = entry.conversation
                                ConversationRow(
                                    conversation = c,
                                    machine = c.machineId?.let(machineNames::get),
                                    draft = drafts[c.id],
                                    unsent = c.id in unsent,
                                    selected = c.id == selectedId,
                                    onClick = { onOpen(c.id) },
                                    onMarkUnread = { viewModel.setMarkedUnread(c.id, it) },
                                    onToggleDone = { viewModel.toggleDone(c) },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@StringRes
private fun kindFilterLabel(kind: InboxKindFilter): Int = when (kind) {
    InboxKindFilter.PROBLEM -> R.string.inbox_kind_problem
    InboxKindFilter.FEEDBACK -> R.string.inbox_kind_feedback
    InboxKindFilter.WISH -> R.string.inbox_kind_wish
    else -> R.string.chat_filter_all
}

@StringRes
private fun filterLabel(filter: ConversationFilter): Int = when (filter) {
    ConversationFilter.OPEN -> R.string.chat_filter_open
    ConversationFilter.UNREAD -> R.string.chat_filter_unread
    ConversationFilter.DONE -> R.string.chat_filter_done
    ConversationFilter.ALL -> R.string.chat_filter_all
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ConversationRow(
    conversation: WhatsAppConversation,
    machine: String?,
    draft: String?,
    unsent: Boolean,
    selected: Boolean,
    onClick: () -> Unit,
    onMarkUnread: (Boolean) -> Unit,
    onToggleDone: () -> Unit,
) {
    val unread = conversation.isUnread
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    var menuOpen by remember { mutableStateOf(false) }
    val markable = !conversation.isUnread || (conversation.markedUnread && conversation.unreadCount == 0)
    // Swipe right: unread (or take the mark off); swipe left: done / reopen. Both snap back.
    val swipe = rememberSwipeToDismissBoxState(
        confirmValueChange = { value ->
            when (value) {
                SwipeToDismissBoxValue.StartToEnd -> if (markable) onMarkUnread(!conversation.isUnread)
                SwipeToDismissBoxValue.EndToStart -> onToggleDone()
                SwipeToDismissBoxValue.Settled -> {}
            }
            false
        },
    )
    // Long press: the full menu.
    Box {
        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
            if (!conversation.isUnread) {
                DropdownMenuItem(text = { Text(stringResource(R.string.chat_mark_unread)) }, onClick = { menuOpen = false; onMarkUnread(true) })
            } else if (conversation.markedUnread && conversation.unreadCount == 0) {
                DropdownMenuItem(text = { Text(stringResource(R.string.chat_mark_read)) }, onClick = { menuOpen = false; onMarkUnread(false) })
            }
            DropdownMenuItem(
                text = { Text(stringResource(if (conversation.status == "done") R.string.inbox_reopen else R.string.chat_mark_done)) },
                onClick = { menuOpen = false; onToggleDone() },
            )
        }
    SwipeToDismissBox(
        state = swipe,
        enableDismissFromStartToEnd = markable,
        backgroundContent = {
            val toEnd = swipe.dismissDirection == SwipeToDismissBoxValue.StartToEnd
            val done = conversation.status == "done"
            Row(
                modifier = Modifier.fillMaxSize()
                    .background(if (toEnd) Color(0xFF2563EB) else if (done) Color(0xFF2563EB) else ChatGreen)
                    .padding(horizontal = 24.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = if (toEnd) Arrangement.Start else Arrangement.End,
            ) {
                Text(
                    stringResource(
                        when {
                            toEnd -> if (conversation.isUnread) R.string.chat_mark_read else R.string.chat_mark_unread
                            done -> R.string.inbox_reopen
                            else -> R.string.chat_mark_done
                        },
                    ),
                    color = Color.White,
                    style = MaterialTheme.typography.labelLarge,
                )
            }
        },
    ) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(if (selected) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surface)
            .combinedClickable(onClick = onClick, onLongClick = { menuOpen = true })
            .padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Avatar(WhatsAppLogic.conversationName(conversation), 48, conversation.id)
        // Three lines at most: who and when, what was written, what it is about.
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    WhatsAppLogic.conversationName(conversation),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = if (unread) FontWeight.Bold else FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (conversation.status == "done") {
                    Icon(Icons.Default.CheckCircle, stringResource(R.string.chat_done), tint = ChatGreen, modifier = Modifier.size(16.dp))
                }
                Spacer(Modifier.weight(1f))
                Text(
                    listTime(conversation.lastMessageAt),
                    style = MaterialTheme.typography.labelSmall,
                    color = if (unread) ChatGreen else muted,
                )
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val draftLabel = stringResource(R.string.chat_draft)
                val us = stringResource(R.string.chat_us)
                val preview = previewText(conversation)
                val draftColor = MaterialTheme.colorScheme.error
                Text(
                    buildAnnotatedString {
                        if (!draft.isNullOrBlank()) {
                            withStyle(SpanStyle(color = draftColor)) { append("$draftLabel ") }
                            append(draft.trim())
                        } else {
                            if (conversation.lastMessageDirection == "out") append("$us: ")
                            append(preview)
                        }
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (unread) MaterialTheme.colorScheme.onSurface else muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (conversation.unreadCount > 0) {
                    Badge(containerColor = ChatGreen, contentColor = Color.White) { Text("${conversation.unreadCount}") }
                } else if (conversation.markedUnread) {
                    val marked = stringResource(R.string.chat_marked_unread)
                    Box(
                        Modifier.size(10.dp).clip(CircleShape).background(ChatGreen)
                            .semantics { contentDescription = marked },
                    )
                }
            }
            // Third line: the machine, then whatever matters most right now.
            val colleagues = colleaguesIn(conversation.id)
            val typing = firstNames(colleagues, PresenceState.TYPING)
            val readers = firstNames(colleagues, PresenceState.VIEWING)
            val closed = conversation.lastInboundAt != null && WhatsAppLogic.windowLeftMs(conversation.lastInboundAt) <= 0
            if (machine != null || unsent || typing.isNotEmpty() || readers.isNotEmpty() || closed) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (!machine.isNullOrEmpty()) {
                        Row(
                            modifier = Modifier.weight(1f, fill = false).clip(CircleShape)
                                .background(MaterialTheme.colorScheme.surfaceContainerHighest)
                                .padding(horizontal = 6.dp, vertical = 1.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(Icons.Default.Storefront, contentDescription = null, tint = muted, modifier = Modifier.size(12.dp))
                            Text(machine, style = MaterialTheme.typography.labelSmall, color = muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    val (hint, color) = when {
                        unsent -> stringResource(R.string.chat_failed_short) to MaterialTheme.colorScheme.error
                        typing.isNotEmpty() -> pluralStringResource(R.plurals.chat_typing_bubble, typing.size, typing.joinToString(", ")) to StockOrange
                        readers.isNotEmpty() -> pluralStringResource(R.plurals.chat_reading_along, readers.size, readers.joinToString(", ")) to muted
                        closed -> "🔒 " + stringResource(R.string.inbox_window_closed) to muted
                        else -> null to muted
                    }
                    if (hint != null) {
                        Text(hint, style = MaterialTheme.typography.labelMedium, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
    }
    }
}

@Composable
internal fun Avatar(name: String, size: Int, key: String = name) {
    // The web's palette (Tailwind 100/800, dark 900/100), coloured by the conversation id: same customer, same colour everywhere.
    val palette = listOf(
        longArrayOf(0xFFDBEAFE, 0xFF1E40AF, 0xFF1E3A8A, 0xFFDBEAFE), longArrayOf(0xFFEDE9FE, 0xFF5B21B6, 0xFF4C1D95, 0xFFEDE9FE),
        longArrayOf(0xFFFCE7F3, 0xFF9D174D, 0xFF831843, 0xFFFCE7F3), longArrayOf(0xFFFEF3C7, 0xFF78350F, 0xFF78350F, 0xFFFEF3C7),
        longArrayOf(0xFFCCFBF1, 0xFF115E59, 0xFF134E4A, 0xFFCCFBF1), longArrayOf(0xFFFFEDD5, 0xFF7C2D12, 0xFF7C2D12, 0xFFFFEDD5),
        longArrayOf(0xFFE0F2FE, 0xFF0C4A6E, 0xFF0C4A6E, 0xFFE0F2FE), longArrayOf(0xFFECFCCB, 0xFF365314, 0xFF365314, 0xFFECFCCB),
    )
    val hash = key.fold(0L) { h, c -> (h * 31 + c.code) and 0xFFFFFFFFL }
    val c = palette[(hash % palette.size).toInt()]
    val dark = isSystemInDarkTheme()
    val background = if (dark) Color(c[2]).copy(alpha = 0.6f) else Color(c[0])
    val text = if (dark) Color(c[3]) else Color(c[1])
    // "Anna Weber" → "AW", "+49 170…" → "+49", "@erika" → "E", as on the web.
    val initials = if (name.startsWith("+")) name.take(3) else {
        val words = name.removePrefix("@").split(' ').filter { w -> w.any { it.isLetter() } }
        listOfNotNull(words.firstOrNull(), words.drop(1).lastOrNull())
            .mapNotNull { w -> w.firstOrNull()?.uppercase() }
            .joinToString("")
            .ifEmpty { name.take(1).uppercase() }
    }
    Box(
        modifier = Modifier.size(size.dp).clip(CircleShape).background(background),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = initials,
            style = if (size > 40) MaterialTheme.typography.titleMedium else MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.SemiBold,
            color = text,
        )
    }
}

@Composable
private fun previewText(c: WhatsAppConversation): String {
    // As on the web: the text, the kind only when there is none.
    return c.lastMessagePreview?.replace('\n', ' ')?.ifBlank { null }
        ?: c.lastMessageType?.takeIf { it != "text" }?.let { typeLabel(it, emoji = false) }.orEmpty()
}

/** "📷 Photo", in the wording of the push notification. */
@Composable
internal fun typeLabel(type: String, emoji: Boolean = true): String = if (!emoji) typeLabel(type).substringAfter(' ') else when (type) {
    "image" -> "📷 " + stringResource(R.string.chat_type_image)
    "video" -> "🎥 " + stringResource(R.string.chat_type_video)
    "audio" -> "🎵 " + stringResource(R.string.chat_type_audio)
    "voice" -> "🎤 " + stringResource(R.string.chat_type_voice)
    "document" -> "📄 " + stringResource(R.string.chat_type_document)
    "sticker" -> "💟 " + stringResource(R.string.chat_type_sticker)
    "location" -> "📍 " + stringResource(R.string.chat_type_location)
    "contacts" -> "👤 " + stringResource(R.string.chat_type_contact)
    "template" -> "📝 " + stringResource(R.string.chat_type_template)
    else -> "💬 " + stringResource(R.string.chat_type_unsupported)
}

/** Time of day for today, the date before that. */
/** The time today, "Yesterday", else the date: the same on web and iOS. */
@Composable
internal fun listTime(iso: String?): String {
    val at = WhatsAppLogic.epochMs(iso) ?: return ""
    val midnight = Calendar.getInstance().apply {
        set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
    }.timeInMillis
    if (at in (midnight - 86_400_000) until midnight) return stringResource(R.string.dashboard_day_yesterday)
    val format = if (at >= midnight) DateFormat.getTimeInstance(DateFormat.SHORT) else DateFormat.getDateInstance(DateFormat.MEDIUM)
    return format.format(Date(at))
}
