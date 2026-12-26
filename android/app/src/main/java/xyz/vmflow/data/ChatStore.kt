package xyz.vmflow.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import xyz.vmflow.VMflowApp
import xyz.vmflow.models.WhatsAppMessage
import java.io.File

/**
 * A message this phone still has to hand over. Kept until the server has
 * booked it, under the one [clientId] every attempt uses.
 */
@Serializable
data class OutgoingMessage(
    val clientId: String,
    val conversationId: String,
    /** text | image | video | voice | document */
    val type: String,
    val text: String? = null,
    val replyToMessageId: String? = null,
    val replyToWamid: String? = null,
    /** Name inside [ChatFiles.outgoing]. */
    val file: String? = null,
    val mimeType: String? = null,
    val fileName: String? = null,
    val fileSize: Long? = null,
    val durationMs: Long? = null,
    val createdAt: String,
    /**
     * Newest message on screen when the user began this one. If a colleague
     * replied since, the server asks back instead of sending ([newerReply]).
     */
    val seenMessageId: String? = null,
    val newerReply: WhatsAppMessage? = null,
    /** Why the server refused it (`window_closed`, …); null = not reached yet. */
    val error: String? = null,
) {
    /**
     * Sent by itself once there is a connection again. Not when the server
     * refused it, and not much later, when nobody expects it any more.
     */
    fun mayGoOutAlone(now: Long): Boolean =
        error == null && now - (WhatsAppLogic.epochMs(createdAt) ?: 0) < 60 * 60 * 1000

    /** The placeholder shown in the chat until the server's row replaces it. */
    fun asMessage() = WhatsAppMessage(
        id = "local:$clientId",
        conversationId = conversationId,
        clientId = clientId,
        direction = "out",
        type = type,
        body = text,
        replyToWamid = replyToWamid,
        mimeType = mimeType,
        fileName = fileName,
        fileSize = fileSize,
        durationMs = durationMs,
        status = "sending",
        waTimestamp = createdAt,
        createdAt = createdAt,
    )
}

@Serializable
data class ChatLocalState(
    /** Server and user this belongs to; anyone else signing in gets an empty state. */
    val account: String? = null,
    val drafts: Map<String, String> = emptyMap(),
    /** Per chat with something begun: see [OutgoingMessage.seenMessageId]. */
    val seen: Map<String, String> = emptyMap(),
    val outgoing: List<OutgoingMessage> = emptyList(),
    /** Whether the company used WhatsApp last time, so the inbox opens on the right side. */
    val whatsApp: Boolean = false,
)

/**
 * Drafts and unsent messages, on disk so neither a crash nor a killed process
 * loses typed text. The file lives outside Android's backup ([ChatFiles]).
 */
class ChatStore(private val file: File, scope: CoroutineScope) {
    private val json = Json { ignoreUnknownKeys = true }
    private val _state = MutableStateFlow(load())
    val state: StateFlow<ChatLocalState> = _state.asStateFlow()

    init {
        @OptIn(FlowPreview::class)
        scope.launch { _state.debounce(300).collect { persist() } }
    }

    /** True when the stored state belonged to someone else and was dropped. */
    fun switchAccount(account: String?): Boolean {
        if (_state.value.account == account) return false
        _state.value = ChatLocalState(account = account)
        persist()
        return true
    }

    fun setWhatsApp(available: Boolean) = _state.update { it.copy(whatsApp = available) }

    fun setDraft(conversationId: String, text: String) = _state.update {
        it.copy(drafts = if (text.isEmpty()) it.drafts - conversationId else it.drafts + (conversationId to text))
    }

    /** Only the first call counts until [clearSeen]: later messages must not move the mark. */
    fun markSeen(conversationId: String, messageId: String) = _state.update {
        if (conversationId in it.seen) it else it.copy(seen = it.seen + (conversationId to messageId))
    }

    fun clearSeen(conversationId: String) = _state.update { it.copy(seen = it.seen - conversationId) }

    fun find(clientId: String): OutgoingMessage? = _state.value.outgoing.find { it.clientId == clientId }

    /** On disk before the first attempt: afterwards the message can only be delivered or shown as unsent. */
    fun add(message: OutgoingMessage) {
        _state.update { s -> s.copy(outgoing = s.outgoing.filter { it.clientId != message.clientId } + message) }
        persist()
    }

    fun setError(clientId: String, error: String?, newerReply: WhatsAppMessage? = null) =
        change(clientId) { it.copy(error = error, newerReply = newerReply) }

    /** The user has read [OutgoingMessage.newerReply] and wants to send all the same. */
    fun acceptNewerReply(clientId: String) = change(clientId) {
        it.copy(seenMessageId = it.newerReply?.id, newerReply = null, error = null)
    }

    private fun change(clientId: String, block: (OutgoingMessage) -> OutgoingMessage) = _state.update { s ->
        s.copy(outgoing = s.outgoing.map { if (it.clientId == clientId) block(it) else it })
    }

    /** Returns what was removed, so its files can go too. */
    fun remove(clientIds: Set<String>): List<OutgoingMessage> {
        val gone = _state.value.outgoing.filter { it.clientId in clientIds }
        if (gone.isNotEmpty()) {
            _state.update { s -> s.copy(outgoing = s.outgoing.filter { it.clientId !in clientIds }) }
            persist()
        }
        return gone
    }

    @Synchronized
    fun persist() {
        runCatching {
            file.parentFile?.mkdirs()
            val temp = File(file.path + ".tmp")
            temp.writeText(json.encodeToString(_state.value))
            temp.renameTo(file)
        }
    }

    private fun load(): ChatLocalState =
        runCatching { json.decodeFromString<ChatLocalState>(file.readText()) }.getOrDefault(ChatLocalState())
}

/** Where chat files live. Neither place is ever part of an Android backup. */
object ChatFiles {
    private val app get() = VMflowApp.instance
    private val keep get() = File(app.noBackupFilesDir, "whatsapp")
    private val cache get() = File(app.cacheDir, "whatsapp")

    val state: File get() = File(keep, "state.json")

    /** Files waiting to be sent. Not in the cache, which Android may empty any time. */
    val outgoing: File get() = File(keep, "outgoing").apply { mkdirs() }
    val camera: File get() = File(cache, "camera").apply { mkdirs() }
    val shared: File get() = File(cache, "shared").apply { mkdirs() }
    val images: File get() = File(cache, "images")

    /** Except [images], which belong to the image loader. */
    fun wipe() = listOf(outgoing, camera, shared).forEach { it.deleteRecursively() }

    /** What an interrupted attachment or an earlier day left behind. */
    fun cleanUp(referenced: Set<String>) {
        outgoing.listFiles()?.filter { it.name !in referenced }?.forEach { it.delete() }
        // Not a fresh photo: Android may have ended the app while the camera was open.
        val yesterday = System.currentTimeMillis() - 24 * 60 * 60 * 1000
        listOf(camera, shared).flatMap { it.listFiles()?.toList().orEmpty() }.filter { it.lastModified() < yesterday }.forEach { it.deleteRecursively() }
    }
}

object ChatStoreHolder {
    val instance: ChatStore by lazy {
        ChatStore(ChatFiles.state, CoroutineScope(SupervisorJob() + Dispatchers.IO)).also { store ->
            ChatFiles.cleanUp(store.state.value.outgoing.mapNotNullTo(HashSet()) { it.file })
        }
    }
}
