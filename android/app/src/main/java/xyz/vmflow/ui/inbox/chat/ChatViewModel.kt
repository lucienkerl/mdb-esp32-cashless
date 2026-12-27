package xyz.vmflow.ui.inbox.chat

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.datetime.Instant
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import xyz.vmflow.R
import xyz.vmflow.VMflowApp
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.ChatFiles
import xyz.vmflow.data.ChatStoreHolder
import xyz.vmflow.data.DashboardRepository
import xyz.vmflow.data.InboxCounter
import xyz.vmflow.data.OutgoingMessage
import xyz.vmflow.data.PresenceBeat
import xyz.vmflow.data.WhatsAppEvent
import xyz.vmflow.data.WhatsAppException
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppPresence
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.data.WhatsAppSender
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.models.WhatsAppMessage
import xyz.vmflow.models.WhatsAppTemplate
import xyz.vmflow.push.NotificationCenter
import java.io.File
import java.util.UUID

data class ChatUiState(
    val loading: Boolean = true,
    val failed: Boolean = false,
    /** The chat was deleted or merged into another one. */
    val gone: Boolean = false,
    val conversation: WhatsAppConversation? = null,
    val messages: List<WhatsAppMessage> = emptyList(),
    val hasOlder: Boolean = false,
    val loadingOlder: Boolean = false,
    val attachments: List<Attachment> = emptyList(),
    /** Picked files still being copied or converted. */
    val preparing: Int = 0,
    val replyTo: WhatsAppMessage? = null,
    val heldRetry: HeldRetry? = null,
    /** Colleagues who wrote in this chat, by user id. */
    val names: Map<String, String> = emptyMap(),
    @StringRes val notice: Int? = null,
)

/** Sending [message] again was refused because a colleague has sent [reply] since. */
data class HeldRetry(val message: WhatsAppMessage, val reply: WhatsAppMessage?)

/** A message this phone has not handed over yet, as shown under its bubble. */
data class Unsent(val message: OutgoingMessage, val sending: Boolean) {
    val file: File? get() = message.file?.let { File(ChatFiles.outgoing, it) }
}

class ChatViewModel(private val conversationId: String) : ViewModel() {
    private val store = ChatStoreHolder.instance
    private val _uiState = MutableStateFlow(ChatUiState())
    val uiState: StateFlow<ChatUiState> = _uiState.asStateFlow()

    /** By client_id. Everything the server has not booked yet. */
    val unsent: StateFlow<Map<String, Unsent>> = combine(store.state, WhatsAppSender.active) { state, active ->
        state.outgoing.filter { it.conversationId == conversationId }
            .associate { it.clientId to Unsent(it, it.clientId in active) }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyMap())

    /** Compose state rather than a flow: a text field fed through a flow loses characters. */
    var draft by mutableStateOf(store.state.value.drafts[conversationId].orEmpty())
        private set

    val recorder = VoiceRecorder(VMflowApp.instance, viewModelScope)
    private var lastInput = 0L
    private var older: Job? = null

    init {
        // Attachments and recordings do not outlive the screen, only text does.
        if (draft.isBlank()) store.clearSeen(conversationId)
        viewModelScope.launch { followRecorder() }
        viewModelScope.launch {
            WhatsAppSender.booked.collect { if (it.conversationId == conversationId) merge(listOf(it)) }
        }
        viewModelScope.launch {
            val own = AccountGuard.account.first { it != null }
            AccountGuard.account.first { it != own }
            recorder.discard()
            draft = ""
            _uiState.value = ChatUiState(gone = true)
        }
    }

    // ── Loading ─────────────────────────────────────────────────────────────

    /** While the chat is visible; see [ConversationsViewModel.live]. */
    suspend fun live(): Unit = coroutineScope {
        launch { load() }
        launch { followPresence() }
        launch { tellPresence() }
        WhatsAppRepository.events.collect { event ->
            when (event) {
                WhatsAppEvent.Connected -> launch { load() }
                is WhatsAppEvent.Row -> apply(event)
                is WhatsAppEvent.Gone -> _uiState.update { s ->
                    if (event.table == WhatsAppRepository.CONVERSATIONS) {
                        if (event.id == conversationId) s.copy(gone = true) else s
                    } else {
                        s.copy(messages = s.messages.filter { it.id != event.id })
                    }
                }
            }
        }
    }

    private suspend fun tellPresence() {
        val beat = PresenceBeat()
        try {
            while (true) {
                val now = System.currentTimeMillis()
                val typing = recorder.state.value is RecordingState.Recording ||
                    (draft.isNotBlank() && now - lastInput < WhatsAppLogic.TYPING_IDLE_MS)
                beat.next(now, typing)?.let { WhatsAppPresence.update(conversationId, it) }
                delay(300)
            }
        } finally {
            WhatsAppPresence.leave(conversationId)
        }
    }

    suspend fun load() {
        try {
            val conversation = WhatsAppRepository.conversation(conversationId)
            val page = WhatsAppRepository.messages(conversationId)
            confirm(page)
            _uiState.update { s ->
                val known = s.messages.mapTo(HashSet()) { it.id }
                val full = page.size == WhatsAppLogic.PAGE_SIZE
                // More than a page arrived meanwhile: start over instead of leaving a hole.
                val gap = known.isNotEmpty() && full && page.none { it.id in known }
                s.copy(
                    loading = false,
                    failed = false,
                    gone = conversation == null,
                    conversation = conversation,
                    messages = WhatsAppLogic.mergeMessages(if (gap) emptyList() else s.messages, page),
                    hasOlder = if (known.isEmpty() || gap) full else s.hasOlder,
                )
            }
            loadNames()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            _uiState.update { it.copy(loading = false, failed = true) }
        }
    }

    private suspend fun loadNames() {
        val state = _uiState.value
        val missing = state.messages.mapNotNullTo(HashSet()) { it.sentBy } - state.names.keys
        if (missing.isEmpty()) return
        val found = DashboardRepository.resolveUserNames(missing.toList())
        _uiState.update { it.copy(names = it.names + found) }
    }

    fun loadOlder() {
        val state = _uiState.value
        val oldest = state.messages.firstOrNull() ?: return
        if (!state.hasOlder || older?.isActive == true) return
        older = viewModelScope.launch {
            _uiState.update { it.copy(loadingOlder = true) }
            try {
                val page = WhatsAppRepository.messages(conversationId, upTo = oldest.waTimestamp)
                _uiState.update { s ->
                    val known = s.messages.mapTo(HashSet()) { it.id }
                    s.copy(
                        messages = WhatsAppLogic.mergeMessages(s.messages, page),
                        hasOlder = page.size == WhatsAppLogic.PAGE_SIZE && page.any { it.id !in known },
                    )
                }
                loadNames()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                notice(R.string.chat_error_load)
            } finally {
                _uiState.update { it.copy(loadingOlder = false) }
            }
        }
    }

    private fun apply(event: WhatsAppEvent.Row) {
        if (event.table == WhatsAppRepository.CONVERSATIONS) {
            val old = _uiState.value.conversation
            val row = decode(WhatsAppConversation.serializer(), old?.takeIf { event.isFor(it.id) }, event.record) ?: return
            if (row.id == conversationId) _uiState.update { it.copy(conversation = row) }
            return
        }
        val old = _uiState.value.messages.find { event.isFor(it.id) }
        val row = decode(WhatsAppMessage.serializer(), old, event.record) ?: return
        if (row.conversationId != conversationId) return
        merge(listOf(row))
        viewModelScope.launch { loadNames() }
    }

    private fun WhatsAppEvent.Row.isFor(id: String) = (record["id"] as? JsonPrimitive)?.content == id

    private fun <T : Any> decode(serializer: KSerializer<T>, old: T?, record: JsonObject): T? = runCatching {
        val json = WhatsAppRepository.json
        val before = old?.let { json.encodeToJsonElement(serializer, it).jsonObject } ?: JsonObject(emptyMap())
        json.decodeFromJsonElement(serializer, WhatsAppLogic.mergeRow(before, record))
    }.getOrNull()

    private fun merge(rows: List<WhatsAppMessage>) {
        confirm(rows)
        _uiState.update { it.copy(messages = WhatsAppLogic.mergeMessages(it.messages, rows)) }
    }

    /** The server has a message whose answer never reached us. */
    private fun confirm(rows: List<WhatsAppMessage>) =
        WhatsAppSender.confirm(rows.mapNotNullTo(HashSet()) { it.clientId })

    /** Call while the chat is really on screen. */
    fun markRead() {
        val state = _uiState.value
        val last = WhatsAppLogic.lastInboundId(state.messages) ?: return
        NotificationCenter.cancel(state.messages.mapTo(HashSet()) { it.id })
        if ((state.conversation?.unreadCount ?: 0) == 0) return
        viewModelScope.launch {
            try {
                WhatsAppRepository.markRead(conversationId, last)
                _uiState.update { s ->
                    if (WhatsAppLogic.lastInboundId(s.messages) != last) s
                    else s.copy(conversation = s.conversation?.copy(unreadCount = 0))
                }
                InboxCounter.refresh()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Next time the chat comes to the front.
            }
        }
    }

    // ── Writing ─────────────────────────────────────────────────────────────

    fun editDraft(text: String) {
        draft = text
        lastInput = System.currentTimeMillis()
        store.setDraft(conversationId, text)
        begun()
    }

    /**
     * Notes what is on screen when a message is begun, and forgets it once
     * nothing is begun any more. Call after every change of text, attachments
     * or recording.
     */
    private fun begun() {
        val state = _uiState.value
        val empty = draft.isBlank() && state.attachments.isEmpty() && state.preparing == 0 &&
            recorder.state.value == RecordingState.Idle
        if (empty) store.clearSeen(conversationId)
        else onScreen()?.let { store.markSeen(conversationId, it) }
    }

    private var shown: String? = null

    /** The newest message is really visible, not hidden below while the user reads further up. */
    fun newestShown() {
        shown = WhatsAppLogic.newestId(_uiState.value.messages)
        reportSeen(shown)
    }

    private var reportedSeen: String? = null

    /** Read position for the colleagues' message info; only a trace, so failures stay silent. */
    private fun reportSeen(id: String?) {
        if (id == null || id == reportedSeen) return
        reportedSeen = id
        viewModelScope.launch {
            try {
                WhatsAppRepository.memberSeen(conversationId, id)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (reportedSeen == id) reportedSeen = null
            }
        }
    }

    private fun onScreen(): String? = shown ?: WhatsAppLogic.newestId(_uiState.value.messages)

    fun reply(message: WhatsAppMessage?) = _uiState.update { it.copy(replyTo = message) }

    fun attach(context: Context, uris: List<Uri>) {
        if (uris.isEmpty()) return
        _uiState.update { it.copy(preparing = it.preparing + uris.size) }
        begun()
        viewModelScope.launch {
            for (uri in uris) {
                try {
                    val attachment = loadAttachment(context.applicationContext, uri)
                    _uiState.update { it.copy(attachments = it.attachments + attachment) }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: FileTooLargeException) {
                    notice(R.string.chat_error_too_large)
                } catch (_: Exception) {
                    notice(R.string.chat_error_file)
                } finally {
                    _uiState.update { it.copy(preparing = it.preparing - 1) }
                }
            }
            begun()
        }
    }

    fun removeAttachment(attachment: Attachment) {
        _uiState.update { it.copy(attachments = it.attachments - attachment) }
        attachment.file.delete()
        begun()
    }

    fun send() {
        val text = draft.trim()
        val files = _uiState.value.attachments
        if (text.length > WhatsAppLogic.MAX_TEXT || (text.isEmpty() && files.isEmpty())) return
        // A caption may be shorter than a message; a longer text follows on its own.
        val caption = text.takeIf { it.isNotEmpty() && it.length <= WhatsAppLogic.MAX_CAPTION }
        val messages = files.mapIndexed { i, a ->
            OutgoingMessage(
                clientId = UUID.randomUUID().toString(),
                conversationId = conversationId,
                type = a.kind,
                text = caption.takeIf { i == 0 },
                file = a.file.name,
                mimeType = a.mimeType,
                fileName = a.name.take(255),
                fileSize = a.file.length(),
                createdAt = "",
            )
        } + listOfNotNull(
            text.takeIf { it.isNotEmpty() && (files.isEmpty() || caption == null) }?.let {
                OutgoingMessage(
                    clientId = UUID.randomUUID().toString(),
                    conversationId = conversationId,
                    type = "text",
                    text = it,
                    createdAt = "",
                )
            },
        )
        dispatch(messages)
        _uiState.update { it.copy(attachments = emptyList()) }
        editDraft("")
    }

    /** A drawing on [picture] goes out as a photo that quotes it. */
    fun sendDrawing(picture: WhatsAppMessage, file: java.io.File, caption: String) {
        reply(picture)
        dispatch(
            listOf(
                OutgoingMessage(
                    clientId = UUID.randomUUID().toString(),
                    conversationId = conversationId,
                    type = "image",
                    text = caption.take(WhatsAppLogic.MAX_CAPTION).takeIf { it.isNotEmpty() },
                    file = file.name,
                    mimeType = "image/jpeg",
                    fileName = "drawing.jpg",
                    fileSize = file.length(),
                    createdAt = "",
                ),
            ),
        )
    }

    fun sendVoice() {
        // Before handing over: with the recording gone, the mark goes too.
        val seen = seen()
        val review = recorder.handOver() ?: return
        VoicePlayer.stop()
        dispatch(
            listOf(
                OutgoingMessage(
                    clientId = UUID.randomUUID().toString(),
                    conversationId = conversationId,
                    type = "voice",
                    file = review.file.name,
                    mimeType = "audio/mp4",
                    fileName = "voice.m4a",
                    fileSize = review.file.length(),
                    durationMs = review.durationMs,
                    createdAt = "",
                ),
            ),
            seen,
        )
    }

    private fun seen(): String? = store.state.value.seen[conversationId] ?: onScreen()

    private fun dispatch(messages: List<OutgoingMessage>, seen: String? = seen()) {
        val reply = _uiState.value.replyTo
        // A phone whose clock runs behind must not sort its message above the chat's last one.
        val last = _uiState.value.messages.lastOrNull()?.let { WhatsAppLogic.epochMs(it.waTimestamp) } ?: 0
        val now = maxOf(System.currentTimeMillis(), last + 1)
        messages.forEachIndexed { i, m ->
            WhatsAppSender.send(
                m.copy(
                    createdAt = Instant.fromEpochMilliseconds(now + i).toString(),
                    seenMessageId = seen,
                    replyToMessageId = reply?.id.takeIf { i == 0 },
                    replyToWamid = reply?.wamid.takeIf { i == 0 },
                ),
            )
        }
        reply(null)
    }

    fun resend(clientId: String) = WhatsAppSender.resend(clientId)

    /** The user has read the colleague's reply and wants to send as well; for everything held back by it. */
    fun sendAnyway(replyId: String?) = heldBack(replyId).forEach { WhatsAppSender.sendAnyway(it.clientId) }

    /** Rather not: text goes back into the field, files stay as unsent messages. */
    fun holdBack(replyId: String?) =
        heldBack(replyId).filter { it.type == "text" }.asReversed().forEach(::editAgain)

    private fun heldBack(replyId: String?) = unsent.value.values.map { it.message }
        .filter { it.error == WhatsAppSender.NEWER_REPLY && it.newerReply?.id == replyId }

    fun discard(clientId: String) = WhatsAppSender.discard(clientId)

    /** Takes an unsent text back into the input field. */
    fun editAgain(message: OutgoingMessage) {
        // Text already in the field keeps its own mark: better asked once too often.
        (message.newerReply?.id ?: message.seenMessageId)?.let { store.markSeen(conversationId, it) }
        editDraft(listOf(message.text.orEmpty(), draft).filter { it.isNotBlank() }.joinToString("\n"))
        WhatsAppSender.discard(message.clientId)
    }

    // ── Actions on messages and on the chat ─────────────────────────────────

    /** Sends a failed message again. [seen]: the last message the user knows of when saying so. */
    fun retry(message: WhatsAppMessage, seen: String = message.id) = act {
        try {
            merge(listOf(WhatsAppRepository.retry(message.id, seen)))
        } catch (e: WhatsAppException) {
            if (e.code != WhatsAppSender.NEWER_REPLY) throw e
            merge(listOfNotNull(e.reply))
            loadNames()
            _uiState.update { it.copy(heldRetry = HeldRetry(message, e.reply)) }
        }
    }

    fun retryAnyway(held: HeldRetry) {
        val seen = held.reply?.id ?: WhatsAppLogic.newestId(_uiState.value.messages) ?: return
        retry(held.message, seen)
    }

    fun dropRetry() = _uiState.update { it.copy(heldRetry = null) }

    /** Meta's approved templates; throws with the server's code. */
    suspend fun templates(): List<WhatsAppTemplate> = WhatsAppRepository.templates(conversationId)

    /**
     * Writes again after the 24 hours. Returns null when sent, else the error
     * code; on `newer_reply` the colleague's message is loaded first.
     */
    suspend fun sendTemplate(template: WhatsAppTemplate, params: List<String>): String? = try {
        merge(listOf(WhatsAppRepository.sendTemplate(conversationId, template, params, seen())))
        null
    } catch (e: CancellationException) {
        throw e
    } catch (e: WhatsAppException) {
        if (e.code == WhatsAppSender.NEWER_REPLY) {
            merge(listOfNotNull(e.reply))
            loadNames()
        }
        e.code
    } catch (e: Exception) {
        "network"
    }

    fun retryMedia(message: WhatsAppMessage) = act {
        WhatsAppRepository.retryMedia(message.id)
        change(message.id) { if (it.mediaStatus == "failed") it.copy(mediaStatus = "pending") else it }
    }

    fun react(message: WhatsAppMessage, emoji: String) {
        change(message.id) { it.copy(reactionOut = emoji.ifEmpty { null }) }
        act(undo = { change(message.id) { it.copy(reactionOut = message.reactionOut) } }) {
            WhatsAppRepository.react(message.id, emoji)
        }
    }

    private fun change(id: String, block: (WhatsAppMessage) -> WhatsAppMessage) =
        _uiState.update { s -> s.copy(messages = s.messages.map { if (it.id == id) block(it) else it }) }

    fun setDone(done: Boolean) = patch({ it.copy(status = if (done) "done" else "open") }) {
        WhatsAppRepository.updateConversation(conversationId, if (done) "done" else "open")
    }

    fun markUnread() = patch({ it.copy(markedUnread = true) }) {
        WhatsAppRepository.setMarkedUnread(conversationId, true)
    }

    fun rename(name: String) = patch({ it.copy(customName = name.trim().ifEmpty { null }) }) {
        WhatsAppRepository.rename(conversationId, name)
    }

    fun assignMachine(machineId: String?) = patch({ it.copy(machineId = machineId) }) {
        WhatsAppRepository.assignMachine(conversationId, machineId)
    }

    private fun patch(change: (WhatsAppConversation) -> WhatsAppConversation, save: suspend () -> Unit) {
        val before = _uiState.value.conversation ?: return
        _uiState.update { it.copy(conversation = change(before)) }
        act(undo = { _uiState.update { it.copy(conversation = before) } }, save)
    }

    private fun act(undo: () -> Unit = {}, block: suspend () -> Unit) {
        viewModelScope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                undo()
                notice(chatErrorText((e as? WhatsAppException)?.code))
            }
        }
    }

    fun notice(@StringRes text: Int?) = _uiState.update { it.copy(notice = text) }

    /** The recorder also ends on its own (call, maximum length). */
    private suspend fun followRecorder(): Unit = recorder.state.collect { begun() }

    override fun onCleared() {
        recorder.discard()
        _uiState.value.attachments.forEach { it.file.delete() }
    }
}

/** What a server error code means to the user. */
@StringRes
fun chatErrorText(code: String?): Int = when (code) {
    "window_closed" -> R.string.chat_error_window_closed
    "channel_disabled" -> R.string.chat_error_channel_disabled
    "reply_target_not_found" -> R.string.chat_error_reply_target
    "file_not_found" -> R.string.chat_error_file_gone
    "conversation_not_found" -> R.string.chat_error_conversation_gone
    "message_not_found" -> R.string.chat_error_message_gone
    "file_too_large" -> R.string.chat_error_too_large
    "video_too_long" -> R.string.chat_error_video_too_long
    "unsupported_file" -> R.string.chat_error_unsupported_file
    "upload_failed" -> R.string.chat_error_upload
    "storage_full" -> R.string.chat_error_storage_full
    "newer_reply" -> R.string.chat_error_newer_reply
    "send_failed" -> R.string.chat_error_send_failed
    "templates_unavailable" -> R.string.chat_error_templates_unavailable
    "template_not_found" -> R.string.chat_error_template_not_found
    "invalid_params" -> R.string.chat_error_invalid_params
    else -> R.string.chat_error_action
}
