package xyz.vmflow.ui.inbox

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Chat
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.adaptive.ExperimentalMaterial3AdaptiveApi
import androidx.compose.material3.adaptive.layout.AnimatedPane
import androidx.compose.material3.adaptive.layout.ListDetailPaneScaffoldRole
import androidx.compose.material3.adaptive.layout.PaneAdaptedValue
import androidx.compose.material3.adaptive.navigation.NavigableListDetailPaneScaffold
import androidx.compose.material3.adaptive.navigation.rememberListDetailPaneScaffoldNavigator
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.launch
import xyz.vmflow.R
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.InboxLogic
import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.InboxStatus
import xyz.vmflow.push.PushNavigator
import xyz.vmflow.push.PushTarget
import xyz.vmflow.ui.inbox.chat.ChatScreen
import xyz.vmflow.ui.inbox.chat.ChatViewModel
import xyz.vmflow.ui.inbox.chat.ConversationList
import xyz.vmflow.ui.inbox.chat.ConversationsViewModel
import xyz.vmflow.ui.machines.relativeTimeAgo
import xyz.vmflow.ui.theme.StockOrange

/**
 * Everything customers send: WhatsApp chats (only when the company uses
 * WhatsApp) and the reports from the public machine page.
 */
@OptIn(ExperimentalMaterial3AdaptiveApi::class)
@Composable
fun InboxScreen(onNavigateBack: () -> Unit, onNavigateToMachine: (String) -> Unit) {
    // Another account never gets to see the previous one's view models.
    val account by AccountGuard.account.collectAsState()
    val reports: InboxViewModel = viewModel(key = "reports:$account")
    val chats: ConversationsViewModel = viewModel(key = "chats:$account")
    val available by chats.available.collectAsState()
    val chatState by chats.uiState.collectAsState()
    var wantsReports by rememberSaveable { mutableStateOf(false) }
    val showChats = available && !wantsReports

    val navigator = rememberListDetailPaneScaffoldNavigator<String>()
    val scope = rememberCoroutineScope()
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    LaunchedEffect(lifecycle, available, chats) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { if (available) chats.live() else chats.load() }
    }
    LaunchedEffect(lifecycle, reports) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { reports.load() }
    }

    val request by PushNavigator.inbox.collectAsState()
    LaunchedEffect(request, showChats) {
        val target = request ?: return@LaunchedEffect
        wantsReports = target == PushTarget.Inbox
        if (target is PushTarget.Conversation) {
            chats.openedFromPush()
            // The navigator gets stuck on the list when told before its panes are
            // on screen, so this waits for the next round.
            if (!showChats) return@LaunchedEffect
            navigator.navigateTo(ListDetailPaneScaffoldRole.Detail, target.id)
        }
        PushNavigator.inboxShown(target)
    }

    val topBar = @Composable {
        InboxTopBar(
            showSwitch = available,
            reportsSelected = !showChats,
            onSelect = { wantsReports = it },
            onNavigateBack = onNavigateBack,
        )
    }

    if (!showChats) {
        ReportsScreen(reports, topBar, onNavigateToMachine)
        return
    }

    NavigableListDetailPaneScaffold(
        navigator = navigator,
        listPane = {
            AnimatedPane {
                ConversationList(
                    viewModel = chats,
                    selectedId = navigator.currentDestination?.contentKey,
                    topBar = topBar,
                    onOpen = { id -> scope.launch { navigator.navigateTo(ListDetailPaneScaffoldRole.Detail, id) } },
                )
            }
        },
        detailPane = {
            AnimatedPane {
                val id = navigator.currentDestination?.contentKey
                if (id == null) {
                    EmptyHint(Icons.AutoMirrored.Outlined.Chat, stringResource(R.string.chat_select))
                } else {
                    val besideList =
                        navigator.scaffoldValue[ListDetailPaneScaffoldRole.List] == PaneAdaptedValue.Expanded
                    key(id) {
                        ChatScreen(
                            viewModel = viewModel(key = "chat:$account:$id") { ChatViewModel(id) },
                            machines = chatState.machines,
                            enabledChannels = chatState.enabledChannels,
                            onNavigateBack = if (besideList) null else ({ scope.launch { navigator.navigateBack() } }),
                            onNavigateToMachine = onNavigateToMachine,
                        )
                    }
                }
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun InboxTopBar(
    showSwitch: Boolean,
    reportsSelected: Boolean,
    onSelect: (reports: Boolean) -> Unit,
    onNavigateBack: () -> Unit,
) {
    Column {
        TopAppBar(
            title = { Text(stringResource(R.string.inbox_title)) },
            navigationIcon = {
                IconButton(onClick = onNavigateBack) {
                    Icon(
                        Icons.AutoMirrored.Filled.ArrowBack,
                        contentDescription = stringResource(R.string.action_back),
                    )
                }
            },
        )
        if (showSwitch) {
            SingleChoiceSegmentedButtonRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 8.dp),
            ) {
                listOf(false to "WhatsApp", true to stringResource(R.string.inbox_tab_reports))
                    .forEachIndexed { index, (reports, label) ->
                        SegmentedButton(
                            selected = reportsSelected == reports,
                            onClick = { onSelect(reports) },
                            shape = SegmentedButtonDefaults.itemShape(index, 2),
                        ) { Text(label) }
                    }
            }
        }
    }
}

@Composable
internal fun EmptyHint(icon: ImageVector, title: String, text: String? = null) {
    Column(
        modifier = Modifier.fillMaxSize().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
    ) {
        Icon(
            icon,
            contentDescription = null,
            modifier = Modifier.size(48.dp),
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        if (text != null) {
            Text(
                text,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
        }
    }
}

// ── Reports ─────────────────────────────────────────────────────────────────

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ReportsScreen(
    viewModel: InboxViewModel,
    topBar: @Composable () -> Unit,
    onNavigateToMachine: (String) -> Unit,
) {
    val state by viewModel.uiState.collectAsState()
    val snackbar = remember { SnackbarHostState() }
    var deleting by remember { mutableStateOf<InboxItem?>(null) }

    val error = state.error?.let { stringResource(it) }
    LaunchedEffect(error) {
        if (error != null) {
            snackbar.showSnackbar(error)
            viewModel.clearError()
        }
    }

    Scaffold(topBar = topBar, snackbarHost = { SnackbarHost(snackbar) }) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            ReportFilters(state, viewModel)
            PullToRefreshBox(
                isRefreshing = state.isLoading && state.items.isNotEmpty(),
                onRefresh = viewModel::load,
                modifier = Modifier.fillMaxSize(),
            ) {
                if (state.isLoading && state.items.isEmpty()) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                }
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    if (state.visible.isEmpty() && !state.isLoading) {
                        item {
                            Box(Modifier.fillParentMaxSize()) {
                                EmptyHint(
                                    Icons.Outlined.Inbox,
                                    stringResource(if (state.onlyOpen) R.string.inbox_empty_open else R.string.inbox_empty),
                                    stringResource(R.string.inbox_empty_hint),
                                )
                            }
                        }
                    }
                    items(state.visible, key = { it.key }) { item ->
                        ReportCard(
                            item = item,
                            canChange = state.isAdmin,
                            busy = state.updating == item.key,
                            onStatus = { viewModel.setStatus(item, it) },
                            onDelete = { deleting = item },
                            onOpenMachine = onNavigateToMachine,
                        )
                    }
                }
            }
        }
    }

    deleting?.let { item ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.inbox_delete_confirm)) },
            confirmButton = {
                TextButton(onClick = {
                    viewModel.delete(item)
                    deleting = null
                }) { Text(stringResource(R.string.action_delete)) }
            },
            dismissButton = {
                TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.action_cancel)) }
            },
        )
    }
}

@Composable
private fun ReportFilters(state: InboxUiState, viewModel: InboxViewModel) {
    Row(
        modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        FilterChip(
            selected = state.onlyOpen,
            onClick = { viewModel.setOnlyOpen(!state.onlyOpen) },
            label = { Text(stringResource(R.string.inbox_filter_only_open)) },
        )
        InboxKind.entries.forEach { kind ->
            val open = InboxLogic.openCount(state.items, kind)
            val label = stringResource(kindLabel(kind))
            FilterChip(
                selected = state.kind == kind,
                onClick = { viewModel.setKind(if (state.kind == kind) null else kind) },
                label = { Text(if (open > 0) "$label · $open" else label) },
            )
        }
    }
}

private fun kindLabel(kind: InboxKind): Int = when (kind) {
    InboxKind.PROBLEM -> R.string.inbox_kind_problem
    InboxKind.FEEDBACK -> R.string.inbox_kind_feedback
    InboxKind.WISH -> R.string.inbox_kind_wish
}

@Composable
private fun ReportCard(
    item: InboxItem,
    canChange: Boolean,
    busy: Boolean,
    onStatus: (InboxStatus) -> Unit,
    onDelete: () -> Unit,
    onOpenMachine: (String) -> Unit,
) {
    val context = LocalContext.current
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                KindBadge(item.kind)
                Text(
                    text = item.machineName ?: stringResource(R.string.inbox_unknown_machine),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f)
                        .then(item.machineId?.let { id -> Modifier.clickable { onOpenMachine(id) } } ?: Modifier),
                )
                Text(relativeTimeAgo(item.createdAt), style = MaterialTheme.typography.labelSmall, color = muted)
            }
            Text(
                item.message,
                style = MaterialTheme.typography.bodyMedium,
                color = if (item.isOpen) MaterialTheme.colorScheme.onSurface else muted,
            )
            item.email?.let { email ->
                val subject = "Re: " + stringResource(kindLabel(item.kind))
                Text(
                    text = email,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.clickable {
                        val mail = Intent(Intent.ACTION_SENDTO, Uri.fromParts("mailto", email, null))
                            .putExtra(Intent.EXTRA_SUBJECT, subject)
                        runCatching { context.startActivity(mail) }
                    },
                )
            }
            if (!item.isOpen || canChange) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (!item.isOpen) {
                        Text(
                            stringResource(
                                if (item.status == InboxStatus.REVIEWED) R.string.inbox_status_reviewed
                                else R.string.inbox_status_dismissed,
                            ),
                            style = MaterialTheme.typography.labelMedium,
                            color = muted,
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    if (canChange && !busy) {
                        if (item.isOpen) {
                            TextButton(onClick = { onStatus(InboxStatus.DISMISSED) }) {
                                Text(stringResource(R.string.inbox_dismiss))
                            }
                            TextButton(onClick = { onStatus(InboxStatus.REVIEWED) }) {
                                Text(stringResource(R.string.inbox_review))
                            }
                        } else {
                            TextButton(onClick = onDelete) {
                                Text(stringResource(R.string.action_delete), color = MaterialTheme.colorScheme.error)
                            }
                            TextButton(onClick = { onStatus(InboxStatus.NEW) }) {
                                Text(stringResource(R.string.inbox_reopen))
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun KindBadge(kind: InboxKind) {
    val color: Color = when (kind) {
        InboxKind.PROBLEM -> MaterialTheme.colorScheme.error
        InboxKind.FEEDBACK -> MaterialTheme.colorScheme.primary
        InboxKind.WISH -> StockOrange
    }
    Text(
        text = stringResource(kindLabel(kind)),
        style = MaterialTheme.typography.labelSmall,
        fontWeight = FontWeight.Bold,
        color = color,
        modifier = Modifier
            .clip(RoundedCornerShape(50))
            .background(color.copy(alpha = 0.15f))
            .padding(horizontal = 8.dp, vertical = 2.dp),
    )
}
