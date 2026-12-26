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
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                val filters = ConversationFilter.entries
                filters.forEachIndexed { i, filter ->
                    val label = stringResource(filterLabel(filter))
                    val count = if (filter == ConversationFilter.OPEN || filter == ConversationFilter.UNREAD) {
                        InboxEntries.list(chats, reports.items, filter, kind, "").size
                    } else 0
                    SegmentedButton(
                        selected = state.filter == filter,
                        onClick = { viewModel.setFilter(filter) },
                        shape = SegmentedButtonDefaults.itemShape(i, filters.size),
                        icon = {},
                        label = { Text(if (count > 0) "$label $count" else label, maxLines = 1) },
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
        Avatar(WhatsAppLogic.conversationName(conversation), 48)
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
internal fun Avatar(name: String, size: Int) {
    // Same customer, same colour, so people are told apart at a glance.
    val palette = listOf(0xFF1E40AF, 0xFF5B21B6, 0xFF9D174D, 0xFF92400E, 0xFF115E59, 0xFF9A3412, 0xFF075985, 0xFF3F6212)
    val base = Color(palette[(name.fold(0) { h, c -> h * 31 + c.code }.mod(palette.size))])
    val tint = if (isSystemInDarkTheme()) lerp(base, Color.White, 0.6f) else base
    val words = name.split(' ').filter { w -> w.any { it.isLetter() } }
    val initials = listOfNotNull(words.firstOrNull(), words.drop(1).lastOrNull())
        .mapNotNull { w -> w.firstOrNull { it.isLetter() }?.uppercase() }
        .joinToString("")
        .ifEmpty { name.firstOrNull { it.isLetterOrDigit() }?.uppercase() ?: "#" }
    Box(
        modifier = Modifier.size(size.dp).clip(CircleShape).background(tint.copy(alpha = 0.16f)),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = initials,
            style = if (size > 40) MaterialTheme.typography.titleMedium else MaterialTheme.typography.titleSmall,
            color = tint,
        )
    }
}

@Composable
private fun previewText(c: WhatsAppConversation): String {
    val label = c.lastMessageType?.takeIf { it != "text" }?.let { typeLabel(it) }
    return listOfNotNull(label, c.lastMessagePreview?.replace('\n', ' ')?.ifBlank { null }).joinToString(": ")
}

/** "📷 Photo", in the wording of the push notification. */
@Composable
internal fun typeLabel(type: String): String = when (type) {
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
private fun listTime(iso: String?): String {
    val at = WhatsAppLogic.epochMs(iso) ?: return ""
    val midnight = Calendar.getInstance().apply {
        set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
    }.timeInMillis
    val format = if (at >= midnight) DateFormat.getTimeInstance(DateFormat.SHORT) else DateFormat.getDateInstance(DateFormat.SHORT)
    return format.format(Date(at))
}
