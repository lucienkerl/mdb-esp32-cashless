package xyz.vmflow.ui.inbox.chat

import androidx.compose.material.icons.filled.Add
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.ui.unit.sp
import android.content.ClipData
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.material.icons.automirrored.outlined.Chat
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Replay
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material.icons.filled.Storefront
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Badge
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.datetime.Instant
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toLocalDateTime
import xyz.vmflow.R
import xyz.vmflow.data.AuthRepository
import xyz.vmflow.data.OutgoingMessage
import xyz.vmflow.data.PresenceLabel
import xyz.vmflow.data.PresenceState
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppMessageInfo
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.data.WhatsAppPresence
import xyz.vmflow.data.WhatsAppSender
import xyz.vmflow.data.WindowNotice
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.models.WhatsAppMessage
import xyz.vmflow.push.NotificationCenter
import xyz.vmflow.ui.common.dayLabel
import xyz.vmflow.ui.inbox.EmptyHint
import xyz.vmflow.ui.theme.StockOrange


private class ChatRow(val message: WhatsAppMessage, val info: BubbleInfo, val day: kotlinx.datetime.LocalDate?)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(
    viewModel: ChatViewModel,
    machines: List<MachineName>,
    /** Null until known; until then the text field stays usable. */
    enabledChannels: Set<String>?,
    /** Null on wide screens, where the list stays beside the chat. */
    onNavigateBack: (() -> Unit)?,
    onNavigateToMachine: (String) -> Unit,
) {
    val state by viewModel.uiState.collectAsState()
    val unsent by viewModel.unsent.collectAsState()
    val recording by viewModel.recorder.state.collectAsState()
    val conversation = state.conversation
    val context = LocalContext.current
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val lifecycleState by lifecycle.currentStateAsState()

    LaunchedEffect(viewModel, lifecycle) { lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { viewModel.live() } }
    LaunchedEffect(lifecycleState, state.messages.lastOrNull()?.id, conversation?.unreadCount) {
        if (lifecycleState == Lifecycle.State.RESUMED) viewModel.markRead()
    }
    LifecycleResumeEffect(conversation?.id) {
        NotificationCenter.visibleConversation = conversation?.id
        onPauseOrDispose { NotificationCenter.visibleConversation = null }
    }
    // Sound and microphone never go on behind the user's back.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        VoicePlayer.pause()
        viewModel.recorder.finish()
    }
    DisposableEffect(viewModel) {
        onDispose {
            VoicePlayer.stop()
            viewModel.recorder.finish()
        }
    }

    // The answer window closes while the chat is open.
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(conversation?.lastInboundAt, lifecycleState) {
        while (true) {
            now = System.currentTimeMillis()
            delay(30_000)
        }
    }
    val left = WhatsAppLogic.windowLeftMs(conversation?.lastInboundAt, now)
    val notice = WhatsAppLogic.windowNotice(left)
    val channelOn = conversation == null || enabledChannels == null || conversation.channelId in enabledChannels
    val canWrite = channelOn && notice != WindowNotice.CLOSED

    var menu by remember { mutableStateOf<WhatsAppMessage?>(null) }
    var infoFor by remember { mutableStateOf<String?>(null) }
    var unsentMenu by remember { mutableStateOf<Unsent?>(null) }
    var viewing by remember { mutableStateOf<WhatsAppMessage?>(null) }
    /** The picture someone draws on to answer with it. */
    var drawing by remember { mutableStateOf<WhatsAppMessage?>(null) }
    var confirmResend by remember { mutableStateOf<WhatsAppMessage?>(null) }
    var renaming by rememberSaveable { mutableStateOf(false) }
    var pickingMachine by rememberSaveable { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var choosingTemplate by rememberSaveable { mutableStateOf(false) }
    androidx.compose.runtime.DisposableEffect(Unit) {
        ChatChrome.open.value = true
        onDispose { ChatChrome.open.value = false }
    }
    // "2 new messages": how many were unread when the chat opened, and above which message.
    var unreadAtOpen by remember { mutableStateOf<Int?>(null) }
    var firstUnreadKey by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(conversation != null) { if (unreadAtOpen == null && conversation != null) unreadAtOpen = conversation.unreadCount }
    // Message whose file is being fetched, so a second tap does nothing.
    var busy by remember { mutableStateOf<String?>(null) }

    val snackbar = remember { SnackbarHostState() }
    val noticeText = state.notice?.let { stringResource(it) }
    LaunchedEffect(state.notice) {
        if (noticeText != null) {
            snackbar.showSnackbar(noticeText)
            viewModel.notice(null)
        }
    }
    BackHandler(enabled = recording != RecordingState.Idle) { leaving = true }

    fun withFile(message: WhatsAppMessage, use: suspend (java.io.File) -> Unit) {
        if (busy != null) return
        busy = message.id
        scope.launch {
            try {
                use(downloadForSharing(message))
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                viewModel.notice(R.string.chat_media_failed)
            } finally {
                busy = null
            }
        }
    }
    fun share(message: WhatsAppMessage) = withFile(message) { shareFile(context, it, message) }

    val name = conversation?.let(WhatsAppLogic::conversationName).orEmpty()
    LaunchedEffect(unreadAtOpen, state.loading) {
        val count = unreadAtOpen ?: return@LaunchedEffect
        if (count <= 0 || firstUnreadKey != null || state.loading) return@LaunchedEffect
        val inbound = state.messages.filter { !it.isOutgoing }
        if (inbound.size >= count) firstUnreadKey = inbound[inbound.size - count].id
    }
    val rows = chatRows(state, unsent, name, firstUnreadKey)
    val colleagues = conversation?.let { colleaguesIn(it.id) }.orEmpty()
    val typingNames = firstNames(colleagues, PresenceState.TYPING)
    val readerNames = firstNames(colleagues, PresenceState.VIEWING)
    val list = rememberLazyListState()
    val atBottom by remember { derivedStateOf { list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset < 200 } }
    var missed by remember { mutableStateOf(0) }
    var newest by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(rows.firstOrNull()?.info?.key) {
        val first = rows.firstOrNull() ?: return@LaunchedEffect
        // The new row pushed the old bottom up by one, so "was at the bottom" is index 0 or 1.
        val follow = newest == null || first.info.unsent != null || list.firstVisibleItemIndex <= 1
        newest = first.info.key
        if (follow) list.scrollToItem(0) else if (!first.message.isOutgoing) missed += 1
    }
    LaunchedEffect(atBottom) { if (atBottom) missed = 0 }
    // The typing bubble must not appear below the visible end.
    LaunchedEffect(typingNames.isNotEmpty()) { if (typingNames.isNotEmpty() && atBottom) list.animateScrollToItem(0) }
    LaunchedEffect(atBottom, lifecycleState, state.messages) {
        if (atBottom && lifecycleState == Lifecycle.State.RESUMED) viewModel.newestShown()
    }
    val nearTop by remember {
        derivedStateOf {
            val last = list.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            last >= list.layoutInfo.totalItemsCount - 8
        }
    }
    LaunchedEffect(nearTop, state.messages.size, state.hasOlder) {
        if (nearTop && state.hasOlder) viewModel.loadOlder()
    }

    // A colleague was faster. Asked at once; whoever taps next to it is asked again with "send again".
    var postponed by remember { mutableStateOf<OutgoingMessage?>(null) }
    val held = unsent.values.firstOrNull { !it.sending && it.message.error == WhatsAppSender.NEWER_REPLY }?.message

    val haptics = androidx.compose.ui.platform.LocalHapticFeedback.current
    var reactionsOf by remember { mutableStateOf<String?>(null) }
    val actions = remember(viewModel, rows, unsent, state.messages) {
        BubbleActions(
            onMenu = { menu = it },
            onView = { viewing = it },
            onOpenDocument = { message ->
                if (!WhatsAppLogic.mayOpen(message.mimeType, message.fileName)) {
                    share(message)
                } else {
                    withFile(message) { file -> if (!openFile(context, file, message)) shareFile(context, file, message) }
                }
            },
            onRetryMedia = viewModel::retryMedia,
            onSendAgain = { message ->
                val clientId = message.clientId
                when {
                    message.id.startsWith("local:") && clientId != null ->
                        if (unsent[clientId]?.message?.error == WhatsAppSender.NEWER_REPLY) postponed = null
                        else viewModel.resend(clientId)
                    message.status == "unknown" -> confirmResend = message
                    else -> viewModel.retry(message)
                }
            },
            onUnsentOptions = { unsentMenu = it },
            onJump = { key ->
                val index = rows.indexOfFirst { it.info.key == key }
                if (index >= 0) scope.launch { list.animateScrollToItem(index) }
            },
            onReact = { message, emoji ->
                haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                viewModel.react(message, emoji)
            },
            onReactions = { reactionsOf = it.id },
            onReply = { viewModel.reply(it) },
        )
    }

    Scaffold(
        // See ConversationList: no keyboard until the user taps the text field.
        modifier = Modifier.focusTarget(),
        topBar = {
            ChatTopBar(
                conversation = conversation,
                name = name,
                machine = machines.find { it.id == conversation?.machineId },
                onNavigateBack = onNavigateBack?.let { back ->
                    { if (recording != RecordingState.Idle) leaving = true else back() }
                },
                onRename = { renaming = true },
                onPickMachine = { pickingMachine = true },
                onOpenMachine = onNavigateToMachine,
                onDone = viewModel::setDone,
                // Staying would mark it read again; on wide screens the list sits next to it.
                onMarkUnread = { viewModel.markUnread(); onNavigateBack?.invoke() },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            if (conversation != null && !state.gone) {
                Column(Modifier.imePadding()) {
                    when {
                        !channelOn -> LockNote(stringResource(R.string.chat_error_channel_disabled))
                        notice == WindowNotice.CLOSED -> {
                            val since = WhatsAppLogic.epochMs(conversation.lastInboundAt)
                            ComposerHint(null, readerNames)
                            ClosedCard(
                                text = if (since != null) stringResource(R.string.chat_closed_card, name, exactTime(since))
                                else stringResource(R.string.chat_closed_card_never, name),
                                draft = viewModel.draft,
                                onChooseTemplate = { choosingTemplate = true },
                            )
                        }
                        else -> {
                            ComposerHint(left.takeIf { notice == WindowNotice.CLOSING }, readerNames)
                            Composer(
                                viewModel, state,
                                replyName = state.replyTo?.let {
                                    if (it.isOutgoing) state.names[it.sentBy] ?: stringResource(R.string.chat_us) else name
                                },
                            )
                        }
                    }
                }
            }
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            when {
                state.gone -> EmptyHint(Icons.AutoMirrored.Outlined.Chat, stringResource(R.string.chat_error_conversation_gone))
                state.loading && rows.isEmpty() -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                state.failed && rows.isEmpty() -> Column(
                    Modifier.align(Alignment.Center),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(stringResource(R.string.chat_error_load))
                    TextButton(onClick = { scope.launch { viewModel.load() } }) { Text(stringResource(R.string.chat_load_again)) }
                }
                else -> LazyColumn(
                    state = list,
                    reverseLayout = true,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.Bottom,
                ) {
                    itemsIndexed(rows, key = { _, row -> row.info.key }) { index, row ->
                        Column(Modifier.padding(top = if (row.info.firstInRun) 6.dp else 0.dp)) {
                            row.day?.let { DaySeparator(it) }
                            if (row.message.id == firstUnreadKey) unreadAtOpen?.takeIf { it > 0 }?.let { NewMessagesDivider(it) }
                            MessageBubble(row.message, row.info, canWrite, busy == row.message.id, actions)
                            // Newest row: who is typing goes below it.
                            if (index == 0) TypingBubble(typingNames)
                        }
                    }
                    if (state.loadingOlder) {
                        item(key = "older") {
                            Box(Modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                            }
                        }
                    }
                }
            }
            if (!atBottom && rows.isNotEmpty()) {
                val down: () -> Unit = { scope.launch { list.animateScrollToItem(0) } }
                val position = Modifier.align(Alignment.BottomEnd).padding(12.dp)
                BadgedBox(
                    badge = {
                        if (missed > 0) Badge(containerColor = ChatGreen, contentColor = Color.White) { Text("$missed") }
                    },
                    modifier = position,
                ) {
                    SmallFloatingActionButton(onClick = down) {
                        Icon(
                            Icons.Default.KeyboardArrowDown,
                            if (missed > 0) pluralStringResource(R.plurals.chat_new_messages_count, missed, missed)
                            else stringResource(R.string.chat_to_newest),
                        )
                    }
                }
            }
        }
    }

    // ── Dialogs and sheets ──────────────────────────────────────────────────

    viewing?.let { message ->
        MediaViewer(
            message = message,
            local = message.clientId?.let(unsent::get)?.file,
            sharing = busy == message.id,
            onShare = { share(message) },
            onClose = { viewing = null },
            onDraw = if (canWrite && message.type == "image" && message.wamid != null) {
                { drawing = message; viewing = null }
            } else null,
        )
    }
    drawing?.let { message ->
        MarkupEditor(
            message = message,
            local = message.clientId?.let(unsent::get)?.file,
            onSend = { file, caption -> viewModel.sendDrawing(message, file, caption); drawing = null },
            onClose = { drawing = null },
        )
    }
    menu?.let { message ->
        val close = { menu = null }
        MessageMenu(
            message = message,
            canAnswer = canWrite && message.wamid != null,
            onDismiss = close,
            onReact = {
                haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                viewModel.react(message, it); close()
            },
            onReply = { viewModel.reply(message); close() },
            onDraw = if (message.type == "image" && (message.mediaPath != null || message.clientId?.let(unsent::get) != null)) {
                { drawing = message; close() }
            } else null,
            onCopy = {
                scope.launch { clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("", message.body.orEmpty()))) }
                close()
            },
            onShare = { share(message); close() },
            onInfo = { infoFor = message.id; close() },
        )
    }
    infoFor?.let { id -> MessageInfoSheet(messageId = id, onDismiss = { infoFor = null }) }
    reactionsOf?.let { id -> state.messages.firstOrNull { it.id == id } }?.let { message ->
        ReactionsSheet(
            message = message,
            canRemove = canWrite && message.wamid != null,
            onRemove = { viewModel.react(message, ""); reactionsOf = null },
            onDismiss = { reactionsOf = null },
        )
    }
    unsentMenu?.let { entry ->
        ModalBottomSheet(onDismissRequest = { unsentMenu = null }) {
            if (entry.message.type == "text") {
                SheetItem(Icons.Default.Edit, stringResource(R.string.chat_edit_again)) {
                    viewModel.editAgain(entry.message)
                    unsentMenu = null
                }
            }
            SheetItem(Icons.Default.Delete, stringResource(R.string.action_delete), MaterialTheme.colorScheme.error) {
                viewModel.discard(entry.message.clientId)
                unsentMenu = null
            }
        }
    }
    if (held != null && held != postponed) {
        NewerReplyDialog(
            held = held,
            name = held.newerReply?.sentBy?.let(state.names::get) ?: stringResource(R.string.chat_colleague),
            onSend = { viewModel.sendAnyway(held.newerReply?.id) },
            onHold = {
                postponed = held
                viewModel.holdBack(held.newerReply?.id)
            },
            onDismiss = { postponed = held },
        )
    }
    confirmResend?.let { message ->
        Confirm(
            text = stringResource(R.string.chat_confirm_resend),
            action = stringResource(R.string.chat_send_again),
            onConfirm = { viewModel.retry(message) },
            onDismiss = { confirmResend = null },
        )
    }
    state.heldRetry?.let { retry ->
        val name = retry.reply?.sentBy?.let(state.names::get) ?: stringResource(R.string.chat_colleague)
        Confirm(
            text = retry.reply?.let { stringResource(R.string.chat_newer_reply, name, describe(it).take(300)) }
                ?: stringResource(R.string.chat_newer_reply_title, name),
            action = stringResource(R.string.chat_send_anyway),
            onConfirm = { viewModel.retryAnyway(retry) },
            onDismiss = viewModel::dropRetry,
        )
    }
    if (leaving) {
        Confirm(
            text = stringResource(R.string.chat_record_cancel_confirm),
            action = stringResource(R.string.chat_record_cancel),
            onConfirm = {
                viewModel.recorder.discard()
                onNavigateBack?.invoke()
            },
            onDismiss = { leaving = false },
        )
    }
    if (renaming && conversation != null) {
        RenameDialog(conversation, onSave = viewModel::rename, onDismiss = { renaming = false })
    }
    if (choosingTemplate && conversation != null) {
        TemplateSheet(viewModel, name, onDismiss = { choosingTemplate = false })
    }
    if (pickingMachine && conversation != null) {
        MachinePicker(
            machines = machines,
            selected = conversation.machineId,
            onPick = {
                viewModel.assignMachine(it)
                pickingMachine = false
            },
            onDismiss = { pickingMachine = false },
        )
    }
}

/** Newest first, as the list grows from the bottom. */
@Composable
private fun chatRows(state: ChatUiState, unsent: Map<String, Unsent>, name: String, firstUnreadKey: String?): List<ChatRow> {
    val us = stringResource(R.string.chat_us)
    val you = stringResource(R.string.chat_info_you)
    return remember(state.messages, state.names, unsent, name, us, you, firstUnreadKey) {
        val zone = TimeZone.currentSystemDefault()
        val me = AuthRepository.currentUserId
        val all = WhatsAppLogic.mergeMessages(unsent.values.map { it.message.asMessage() }, state.messages)
        val byWamid = all.filter { it.wamid != null }.associateBy { it.wamid }
        fun day(m: WhatsAppMessage) = WhatsAppLogic.epochMs(m.waTimestamp)
            ?.let { Instant.fromEpochMilliseconds(it).toLocalDateTime(zone).date }
        fun author(m: WhatsAppMessage) =
            if (!m.isOutgoing) name else m.sentBy?.let(state.names::get) ?: us
        // The "new messages" line breaks a run.
        fun continues(i: Int) = i > 0 && all[i].id != firstUnreadKey && WhatsAppLogic.continuesRun(all[i - 1], all[i])
        all.mapIndexed { i, m ->
            val before = all.getOrNull(i - 1)
            val target = m.replyToWamid?.let(byWamid::get)
            val firstInRun = !continues(i)
            ChatRow(
                message = m,
                info = BubbleInfo(
                    // Survives the switch from the local copy to the server's row.
                    key = m.clientId ?: m.id,
                    quote = m.replyToWamid?.let { Quote(target?.let(::author), target, target?.let { t -> t.clientId ?: t.id }) },
                    // Who in the team wrote it, once per run of their replies (web: "Du" for oneself).
                    sender = m.sentBy?.takeIf {
                        m.isOutgoing && !(before?.isOutgoing == true && before.sentBy == it)
                    }?.let { state.names[it] ?: you.takeIf { _ -> it == me } },
                    unsent = m.clientId?.takeIf { m.id.startsWith("local:") }?.let(unsent::get),
                    firstInRun = firstInRun,
                    lastInRun = !(i + 1 < all.size && continues(i + 1)),
                ),
                day = day(m).takeIf { before == null || day(before) != it },
            )
        }.asReversed()
    }
}

@Composable
private fun DaySeparator(day: kotlinx.datetime.LocalDate) {
    Box(Modifier.fillMaxWidth().padding(vertical = 10.dp), contentAlignment = Alignment.Center) {
        Text(
            dayLabel(day, TimeZone.currentSystemDefault()),
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainer)
                .padding(horizontal = 12.dp, vertical = 4.dp),
        )
    }
}

/** Whom to name for a chat, null while nobody else is there. Ages by itself. */
@Composable
internal fun presenceOf(conversationId: String): PresenceLabel? {
    val colleagues by WhatsAppPresence.colleagues.collectAsState()
    val now by produceState(System.currentTimeMillis(), colleagues) {
        value = System.currentTimeMillis()
        while (colleagues.isNotEmpty()) {
            delay(1_000)
            value = System.currentTimeMillis()
        }
    }
    return WhatsAppLogic.presenceLabel(
        WhatsAppLogic.activeColleagues(colleagues, conversationId, AuthRepository.currentUserId, now),
    )
}

@Composable
internal fun presenceText(label: PresenceLabel): String = pluralStringResource(
    if (label.state == PresenceState.TYPING) R.plurals.chat_presence_typing else R.plurals.chat_presence_viewing,
    label.names.size,
    label.names.joinToString(", "),
)

@Composable
private fun PresenceHint(conversationId: String) {
    val label = presenceOf(conversationId) ?: return
    val typing = label.state == PresenceState.TYPING
    Row(
        modifier = Modifier.fillMaxWidth()
            .background(if (typing) StockOrange.copy(alpha = 0.15f) else MaterialTheme.colorScheme.surfaceContainer)
            .padding(horizontal = 16.dp, vertical = 6.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(if (typing) Icons.Default.Edit else Icons.Default.Visibility, contentDescription = null, Modifier.size(16.dp))
        Text(presenceText(label), style = MaterialTheme.typography.labelLarge)
    }
}

/** Asks before the customer gets a second answer. */
@Composable
private fun NewerReplyDialog(held: OutgoingMessage, name: String, onSend: () -> Unit, onHold: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.chat_newer_reply_title, name)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                held.newerReply?.let { QuoteBox(name, describe(it), Modifier.fillMaxWidth(), maxLines = 12) }
                Text(stringResource(R.string.chat_newer_reply_question))
                QuoteBox(stringResource(R.string.chat_newer_reply_yours), describe(held.asMessage()), Modifier.fillMaxWidth(), maxLines = 6)
            }
        },
        confirmButton = {
            TextButton(onClick = onHold) {
                Text(stringResource(if (held.type == "text") R.string.chat_edit_again else R.string.chat_newer_reply_keep))
            }
        },
        dismissButton = { TextButton(onClick = onSend) { Text(stringResource(R.string.chat_send_anyway)) } },
    )
}

/** "23:41" today, otherwise with the day ("Sun 27.12., 09:12"). */
private fun exactTime(epochMs: Long): String {
    val zone = java.time.ZoneId.systemDefault()
    val at = java.time.Instant.ofEpochMilli(epochMs).atZone(zone)
    val time = java.time.format.DateTimeFormatter.ofLocalizedTime(java.time.format.FormatStyle.SHORT).format(at)
    if (at.toLocalDate() == java.time.LocalDate.now(zone)) return time
    val day = java.time.format.DateTimeFormatter.ofPattern("EEE d.M.").format(at)
    return "$day, $time"
}

@Composable
private fun LockNote(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer).padding(16.dp),
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ChatTopBar(
    conversation: WhatsAppConversation?,
    name: String,
    machine: MachineName?,
    onNavigateBack: (() -> Unit)?,
    onRename: () -> Unit,
    onPickMachine: () -> Unit,
    onOpenMachine: (String) -> Unit,
    onDone: (Boolean) -> Unit,
    onMarkUnread: () -> Unit,
) {
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    TopAppBar(
        navigationIcon = {
            if (onNavigateBack != null) {
                IconButton(onClick = onNavigateBack) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.action_back))
                }
            }
        },
        title = {
            if (conversation != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Avatar(name, 36, conversation.id)
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        // Which machine the chat is about; tapping it changes it.
                        Row(
                            modifier = Modifier.clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainerHighest)
                                .clickable(onClickLabel = stringResource(R.string.chat_assign_machine), onClick = onPickMachine)
                                .padding(horizontal = 8.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(Icons.Default.Storefront, contentDescription = null, modifier = Modifier.size(14.dp))
                            Text(
                                machine?.name ?: stringResource(R.string.chat_assign_machine),
                                style = MaterialTheme.typography.labelMedium,
                                color = if (machine == null) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Icon(Icons.Default.KeyboardArrowDown, contentDescription = null, modifier = Modifier.size(14.dp))
                        }
                    }
                }
            }
        },
        actions = {
            if (conversation == null) return@TopAppBar
            val done = conversation.status == "done"
            IconButton(onClick = { onDone(!done) }) {
                Icon(
                    if (done) Icons.Default.Replay else Icons.Default.Check,
                    stringResource(if (done) R.string.inbox_reopen else R.string.chat_mark_done),
                )
            }
            Box {
                IconButton(onClick = { menu = true }) {
                    Icon(Icons.Default.MoreVert, stringResource(R.string.chat_options))
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    @Composable
                    fun item(text: String, onClick: () -> Unit) = DropdownMenuItem(
                        text = { Text(text) },
                        onClick = {
                            menu = false
                            onClick()
                        },
                    )
                    item(stringResource(R.string.chat_mark_unread), onMarkUnread)
                    item(stringResource(R.string.chat_rename), onRename)
                    item(stringResource(R.string.chat_assign_machine), onPickMachine)
                    if (machine != null) item(stringResource(R.string.chat_open_machine)) { onOpenMachine(machine.id) }
                    conversation.waId?.let { phone ->
                        item(stringResource(R.string.chat_call, "+$phone")) { dial(context, "+$phone") }
                    }
                }
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MessageMenu(
    message: WhatsAppMessage,
    canAnswer: Boolean,
    onDismiss: () -> Unit,
    onReact: (String) -> Unit,
    onReply: () -> Unit,
    onDraw: (() -> Unit)?,
    onCopy: () -> Unit,
    onShare: () -> Unit,
    onInfo: () -> Unit,
) {
    val hasText = !message.body.isNullOrEmpty()
    ModalBottomSheet(onDismissRequest = onDismiss) {
        if (canAnswer) {
            var more by remember { mutableStateOf(false) }
            // The reaction bar on its own pill, "+" for more, as in WhatsApp.
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp).clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surfaceContainerHighest).padding(4.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                WhatsAppLogic.QUICK_REACTIONS.forEach { emoji -> EmojiButton(emoji, message.reactionOut == emoji, 46, onReact) }
                val moreLabel = stringResource(R.string.chat_more_reactions)
                Box(
                    modifier = Modifier.size(46.dp).clip(CircleShape)
                        .background(if (more) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surface)
                        .clickable { more = !more }
                        .semantics { contentDescription = moreLabel },
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Default.Add, null) }
            }
            if (more) {
                androidx.compose.foundation.layout.FlowRow(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.SpaceEvenly,
                    maxItemsInEachRow = 6,
                ) {
                    WhatsAppLogic.MORE_REACTIONS.forEach { emoji -> EmojiButton(emoji, message.reactionOut == emoji, 52, onReact) }
                }
            }
            Spacer(Modifier.height(8.dp))
            SheetItem(Icons.AutoMirrored.Filled.Reply, stringResource(R.string.chat_reply), onClick = onReply)
            if (onDraw != null) SheetItem(Icons.Default.Draw, stringResource(R.string.chat_draw), onClick = onDraw)
        }
        if (hasText) SheetItem(Icons.Default.ContentCopy, stringResource(R.string.chat_copy), onClick = onCopy)
        if (message.mediaPath != null) SheetItem(Icons.Default.Share, stringResource(R.string.chat_share), onClick = onShare)
        SheetItem(Icons.Default.Info, stringResource(R.string.chat_info), onClick = onInfo)
    }
}

@Composable
private fun EmojiButton(emoji: String, chosen: Boolean, size: Int, onReact: (String) -> Unit) {
    val label = stringResource(R.string.chat_react, emoji)
    Box(
        modifier = Modifier
            .size(size.dp)
            .clip(CircleShape)
            .background(if (chosen) ChatGreen.copy(alpha = 0.2f) else Color.Transparent)
            .clickable { onReact(if (chosen) "" else emoji) }
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { Text(emoji, fontSize = (size * 0.55f).sp) }
}

/** Who reacted; the own reaction can be taken back here (WhatsApp's "tap to remove"). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ReactionsSheet(message: WhatsAppMessage, canRemove: Boolean, onRemove: () -> Unit, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 24.dp)) {
            Text(
                stringResource(R.string.chat_reactions), style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            )
            message.reactionIn?.takeIf { it.isNotEmpty() }?.let { emoji ->
                Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(emoji, fontSize = 26.sp)
                    Spacer(Modifier.width(16.dp))
                    Text(stringResource(R.string.chat_reaction_customer), style = MaterialTheme.typography.bodyLarge)
                }
            }
            message.reactionOut?.takeIf { it.isNotEmpty() }?.let { emoji ->
                Row(
                    Modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium)
                        .then(if (canRemove) Modifier.clickable(onClick = onRemove) else Modifier).padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(emoji, fontSize = 26.sp)
                    Spacer(Modifier.width(16.dp))
                    Column {
                        Text(stringResource(R.string.chat_reaction_team), style = MaterialTheme.typography.bodyLarge)
                        if (canRemove) {
                            Text(
                                stringResource(R.string.chat_tap_to_remove), style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }
}

/** The message menu's "Info": exact times, delivery status and who in the team read it when (web `MessageInfoDialog.vue`). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MessageInfoSheet(messageId: String, onDismiss: () -> Unit) {
    var info by remember(messageId) { mutableStateOf<WhatsAppMessageInfo?>(null) }
    var failed by remember(messageId) { mutableStateOf(false) }
    LaunchedEffect(messageId) {
        runCatching { WhatsAppRepository.messageInfo(messageId) }
            .onSuccess { info = it }.onFailure { failed = true }
    }
    val me = AuthRepository.currentUserId
    val zone = java.time.ZoneId.systemDefault()
    val long = java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.MEDIUM).withZone(zone)
    val short = java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.SHORT).withZone(zone)
    val you = stringResource(R.string.chat_info_you)
    val name = { m: WhatsAppMessageInfo.Member -> if (m.userId == me) you else m.name }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
            Text(stringResource(R.string.chat_info_title), style = MaterialTheme.typography.titleMedium)
            val loaded = info
            when {
                failed -> Text(stringResource(R.string.chat_info_failed), color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 12.dp))
                loaded == null -> Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                else -> {
                    val (read, notYet) = loaded.readers(me)
                    loaded.timeline.forEach { e ->
                        InfoRow(stringResource(infoEventLabel(e.kind)), long.format(e.at))
                    }
                    loaded.members.firstOrNull { it.userId == loaded.sentBy }?.let {
                        InfoRow(stringResource(R.string.chat_info_written_by), name(it))
                    }
                    if (loaded.status == "failed" && loaded.errorText != null) {
                        Text(loaded.errorText, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                    }
                    Text(
                        stringResource(R.string.chat_info_read_by), style = MaterialTheme.typography.labelLarge,
                        modifier = Modifier.padding(top = 16.dp, bottom = 4.dp),
                    )
                    if (read.isEmpty()) Text(stringResource(R.string.chat_info_nobody), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    read.forEach { m ->
                        InfoRow("✓ " + name(m), m.readAt?.let(WhatsAppMessageInfo::parse)?.let(short::format).orEmpty())
                    }
                    if (notYet.isNotEmpty()) {
                        Text(
                            stringResource(R.string.chat_info_not_yet), style = MaterialTheme.typography.labelLarge,
                            modifier = Modifier.padding(top = 16.dp, bottom = 4.dp),
                        )
                        notYet.forEach { m -> Text(name(m), color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 2.dp)) }
                    }
                }
            }
        }
    }
}

@Composable
private fun InfoRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
        Text(value, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

private fun infoEventLabel(kind: String): Int = when (kind) {
    "customerSent" -> R.string.chat_info_customer_sent
    "received" -> R.string.chat_info_received
    "written" -> R.string.chat_info_written
    "sent" -> R.string.chat_info_sent
    "delivered" -> R.string.chat_info_delivered
    "read" -> R.string.chat_info_read
    "played" -> R.string.chat_info_played
    "failed" -> R.string.chat_info_failed_send
    else -> R.string.chat_info_unknown
}

@Composable
private fun SheetItem(icon: ImageVector, text: String, color: Color = MaterialTheme.colorScheme.onSurface, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(text) },
        leadingContent = { Icon(icon, contentDescription = null) },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent, headlineColor = color, leadingIconColor = color),
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
private fun Confirm(text: String, action: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        text = { Text(text) },
        confirmButton = {
            TextButton(onClick = {
                onConfirm()
                onDismiss()
            }) { Text(action) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

@Composable
private fun RenameDialog(conversation: WhatsAppConversation, onSave: (String) -> Unit, onDismiss: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(conversation.customName.orEmpty()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.chat_rename)) },
        text = {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it.take(200) },
                singleLine = true,
                placeholder = { Text(WhatsAppLogic.conversationName(conversation.copy(customName = null))) },
            )
        },
        confirmButton = {
            TextButton(onClick = {
                onSave(name)
                onDismiss()
            }) { Text(stringResource(R.string.action_save)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

@Composable
private fun MachinePicker(machines: List<MachineName>, selected: String?, onPick: (String?) -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.chat_assign_machine)) },
        text = {
            val none = stringResource(R.string.chat_no_machine)
            LazyColumn(Modifier.heightIn(max = 400.dp)) {
                items(listOf(null to none) + machines.map { it.id to it.name }) { (id, label) ->
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { onPick(id) }.padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = id == selected, onClick = { onPick(id) })
                        Text(label, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}
