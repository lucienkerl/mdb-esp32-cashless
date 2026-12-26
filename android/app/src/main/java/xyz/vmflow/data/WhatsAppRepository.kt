package xyz.vmflow.data

import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.functions.functions
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.RealtimeChannel
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import io.github.jan.supabase.storage.downloadAuthenticatedTo
import io.github.jan.supabase.storage.storage
import io.github.jan.supabase.storage.upload
import io.ktor.client.call.body
import io.ktor.client.plugins.timeout
import io.ktor.client.request.setBody
import io.ktor.http.ContentType
import io.ktor.http.contentType
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.shareIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import xyz.vmflow.models.WhatsAppChannel
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.models.WhatsAppMessage
import xyz.vmflow.models.WhatsAppTemplate
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.time.Duration.Companion.hours

/** The server gave a definite "no" ([code]); repeating the request changes nothing. */
class WhatsAppException(
    val code: String,
    /** With `newer_reply`: what a colleague sent the customer meanwhile. */
    val reply: WhatsAppMessage? = null,
) : Exception(code)

/** A changed row, or [Connected]: everything before it may have been missed. */
sealed interface WhatsAppEvent {
    data object Connected : WhatsAppEvent
    data class Row(val table: String, val record: JsonObject) : WhatsAppEvent
    data class Gone(val table: String, val id: String) : WhatsAppEvent
}

/**
 * WhatsApp chats of the caller's company. Reads go through RLS, sending
 * through the `whatsapp-send` edge function; see docs/integrations/whatsapp.md.
 */
object WhatsAppRepository {
    const val CONVERSATIONS = "whatsapp_conversations"
    const val MESSAGES = "whatsapp_messages"
    private const val PRESENCE = "whatsapp_presence"
    private const val BUCKET = "whatsapp-media"
    private const val MESSAGE_COLUMNS =
        "id, conversation_id, wamid, client_id, direction, type, body, reply_to_wamid, reaction_in, reaction_out, " +
            "media_path, playback_path, thumb_path, mime_type, file_name, file_size, duration_ms, media_status, " +
            "payload, status, error_code, error_text, sent_by, wa_timestamp, created_at"
    private const val CONVERSATION_COLUMNS =
        "id, channel_id, wa_user_id, wa_id, username, profile_name, custom_name, machine_id, status, unread_count, marked_unread, " +
            "last_message_at, last_message_preview, last_message_type, last_message_direction, last_inbound_at"

    private val postgrest get() = SupabaseService.client.postgrest
    private val bucket get() = SupabaseService.client.storage.from(BUCKET)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val json = Json { ignoreUnknownKeys = true }

    // ── Reading ─────────────────────────────────────────────────────────────

    suspend fun channels(): List<WhatsAppChannel> = postgrest.from("whatsapp_channels")
        .select(Columns.raw("id, enabled, display_phone_number")).decodeList()

    suspend fun conversations(): List<WhatsAppConversation> = postgrest.from(CONVERSATIONS)
        .select(Columns.raw(CONVERSATION_COLUMNS)) {
            order("last_message_at", Order.DESCENDING, nullsFirst = false)
            limit(1000)
        }
        .decodeList()

    suspend fun conversation(id: String): WhatsAppConversation? = postgrest.from(CONVERSATIONS)
        .select(Columns.raw(CONVERSATION_COLUMNS)) { filter { eq("id", id) } }
        .decodeSingleOrNull()

    suspend fun unreadChats(): Int = postgrest.from(CONVERSATIONS)
        .select(Columns.raw("id")) {
            filter {
                or {
                    gt("unread_count", 0)
                    eq("marked_unread", true)
                }
            }
            limit(100)
        }
        .decodeList<IdRow>().size

    /**
     * Newest page, or the one ending at [upTo]. That moment is included: Meta's
     * times are whole seconds, so a page can end in the middle of one.
     */
    suspend fun messages(conversationId: String, upTo: String? = null): List<WhatsAppMessage> =
        postgrest.from(MESSAGES)
            .select(Columns.raw(MESSAGE_COLUMNS)) {
                filter {
                    eq("conversation_id", conversationId)
                    if (upTo != null) lte("wa_timestamp", upTo)
                }
                order("wa_timestamp", Order.DESCENDING)
                order("id", Order.ASCENDING)
                limit(WhatsAppLogic.PAGE_SIZE.toLong())
            }
            .decodeList()

    // ── Realtime ────────────────────────────────────────────────────────────

    /**
     * Changes of both tables while someone listens; RLS decides which rows
     * arrive. A new channel per subscription, because a used one cannot be
     * given listeners again.
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    val events: SharedFlow<WhatsAppEvent> by lazy {
        SupabaseService.clientFlow
            .flatMapLatest { client -> liveChanges(CONVERSATIONS, MESSAGES) { client.channel("whatsapp-${UUID.randomUUID()}") } }
            .shareIn(scope, SharingStarted.WhileSubscribed(stopTimeoutMillis = 2_000))
    }

    /** Its own channel: a problem with the hints must not cost the messages. */
    @OptIn(ExperimentalCoroutinesApi::class)
    val presenceEvents: SharedFlow<WhatsAppEvent> by lazy {
        SupabaseService.clientFlow
            .flatMapLatest { client -> liveChanges(PRESENCE) { client.channel("presence-${UUID.randomUUID()}") } }
            .shareIn(scope, SharingStarted.WhileSubscribed(stopTimeoutMillis = 2_000))
    }

    private fun liveChanges(vararg tables: String, open: () -> RealtimeChannel): Flow<WhatsAppEvent> = channelFlow {
        val channel = open()
        try {
            for (name in tables) {
                val changes = channel.postgresChangeFlow<PostgresAction>(schema = "public") { table = name }
                launch {
                    changes.collect { action ->
                        when (action) {
                            is PostgresAction.Insert -> send(WhatsAppEvent.Row(name, action.record))
                            is PostgresAction.Update -> send(WhatsAppEvent.Row(name, action.record))
                            is PostgresAction.Delete ->
                                action.oldRecord.string("id")?.let { send(WhatsAppEvent.Gone(name, it)) }
                            else -> Unit
                        }
                    }
                }
            }
            launch { channel.subscribe() }
            channel.status.collect { if (it == RealtimeChannel.Status.SUBSCRIBED) send(WhatsAppEvent.Connected) }
        } finally {
            withContext(NonCancellable) { runCatching { channel.supabaseClient.realtime.removeChannel(channel) } }
        }
    }

    // ── Changing ────────────────────────────────────────────────────────────

    suspend fun updateConversation(id: String, status: String) =
        updateConversation(id) { put("status", status) }

    suspend fun setMarkedUnread(id: String, marked: Boolean) =
        updateConversation(id) { put("marked_unread", marked) }

    suspend fun rename(id: String, name: String) =
        updateConversation(id) { put("custom_name", name.trim().ifEmpty { null }) }

    suspend fun assignMachine(id: String, machineId: String?) =
        updateConversation(id) { put("machine_id", machineId?.let(::JsonPrimitive) ?: JsonNull) }

    private suspend fun updateConversation(id: String, patch: JsonObjectBuilder.() -> Unit) {
        postgrest.rpc("whatsapp_update_conversation", buildJsonObject {
            put("p_conversation_id", id)
            putJsonObject("p_patch", patch)
        })
    }

    suspend fun retryMedia(messageId: String) {
        postgrest.rpc("whatsapp_retry_media", buildJsonObject { put("p_message_id", messageId) })
    }

    /** How far this member has read, in either direction, for the colleagues' message info. */
    suspend fun memberSeen(conversationId: String, upToMessageId: String) {
        postgrest.rpc("whatsapp_member_seen", buildJsonObject {
            put("p_conversation_id", conversationId)
            put("p_up_to_message_id", upToMessageId)
        })
    }

    /** Exact times and who in the team read a message (the message menu's "Info"). */
    suspend fun messageInfo(messageId: String): WhatsAppMessageInfo =
        postgrest.rpc("whatsapp_message_info", buildJsonObject { put("p_message_id", messageId) })
            .decodeAs<WhatsAppMessageInfo>()

    // ── whatsapp-send ───────────────────────────────────────────────────────

    suspend fun send(m: OutgoingMessage, path: String?): WhatsAppMessage = message(
        call {
            put("action", if (path == null) "text" else "media")
            put("conversation_id", m.conversationId)
            put("client_id", m.clientId)
            if (path != null) {
                put("type", m.type)
                put("path", path)
                put("mime_type", m.mimeType)
                put("file_name", m.fileName)
            }
            if (!m.text.isNullOrEmpty()) put("text", m.text)
            if (m.replyToMessageId != null) put("reply_to_message_id", m.replyToMessageId)
            if (m.seenMessageId != null) put("seen_message_id", m.seenMessageId)
        },
    )

    suspend fun retry(messageId: String, seenMessageId: String): WhatsAppMessage = message(
        call {
            put("action", "retry")
            put("message_id", messageId)
            put("seen_message_id", seenMessageId)
        },
    )

    /** Meta's approved templates for this chat's number (web `TemplateDialog.vue`). */
    suspend fun templates(conversationId: String): List<WhatsAppTemplate> {
        val answer = call {
            put("action", "templates")
            put("conversation_id", conversationId)
        }
        return json.decodeFromJsonElement(ListSerializer(WhatsAppTemplate.serializer()), answer.getValue("templates"))
    }

    /** Writes again after the 24 hours; Meta charges it. */
    suspend fun sendTemplate(conversationId: String, template: WhatsAppTemplate, params: List<String>, seenMessageId: String?): WhatsAppMessage =
        message(
            call {
                put("action", "template")
                put("conversation_id", conversationId)
                put("client_id", java.util.UUID.randomUUID().toString())
                put("name", template.name)
                put("language", template.language)
                put("params", kotlinx.serialization.json.JsonArray(params.map { kotlinx.serialization.json.JsonPrimitive(it) }))
                if (seenMessageId != null) put("seen_message_id", seenMessageId)
            },
        )

    suspend fun react(messageId: String, emoji: String) {
        call {
            put("action", "reaction")
            put("message_id", messageId)
            put("emoji", emoji)
        }
    }

    suspend fun markRead(conversationId: String, upToMessageId: String) {
        call {
            put("action", "read")
            put("conversation_id", conversationId)
            put("up_to_message_id", upToMessageId)
        }
    }

    private fun message(answer: JsonObject): WhatsAppMessage =
        json.decodeFromJsonElement(WhatsAppMessage.serializer(), answer.getValue("message"))

    private suspend fun call(build: JsonObjectBuilder.() -> Unit): JsonObject {
        try {
            val response = SupabaseService.client.functions.invoke("whatsapp-send") {
                contentType(ContentType.Application.Json)
                // The function waits for Meta before it answers.
                timeout { requestTimeoutMillis = 45_000 }
                setBody(buildJsonObject(build).toString())
            }
            return json.parseToJsonElement(response.body<String>()).jsonObject
        } catch (e: RestException) {
            throw definiteError(e.statusCode, e.error) ?: e
        }
    }

    /**
     * The error of an answer that will not change by asking again; null
     * for everything after which the same request may still go through.
     */
    fun definiteError(status: Int, body: String): WhatsAppException? {
        if (status !in setOf(400, 403, 404, 409, 502)) return null
        val answer = runCatching { json.parseToJsonElement(body).jsonObject }.getOrNull() ?: return null
        return WhatsAppException(answer.string("error") ?: return null, runCatching { message(answer) }.getOrNull())
    }

    // ── Files ───────────────────────────────────────────────────────────────

    /** Streams [file] into the bucket. "Already there" is what a repeated attempt gets. */
    suspend fun upload(path: String, file: File, mimeType: String?) {
        try {
            bucket.upload(path, file) {
                upsert = false
                contentType = runCatching { ContentType.parse(mimeType.orEmpty()) }
                    .getOrDefault(ContentType.Application.OctetStream)
            }
        } catch (e: RestException) {
            if (isDuplicate(e.statusCode, "${e.error} ${e.description}")) return
            // Refused for good, e.g. too large; anything else is worth another try.
            throw if (e.statusCode in setOf(400, 403, 404, 413, 415)) WhatsAppException("upload_failed") else e
        }
    }

    fun isDuplicate(status: Int, text: String): Boolean =
        status == 409 || (status == 400 && Regex("already exists|duplicate", RegexOption.IGNORE_CASE) in text)

    private class SignedUrl(val url: String, val until: Long)

    private val urls = ConcurrentHashMap<String, SignedUrl>()

    /** Signed URL of a private file, reused until shortly before it expires. */
    suspend fun signedUrl(path: String, fresh: Boolean = false): String {
        val now = System.currentTimeMillis()
        urls[path]?.takeIf { !fresh && it.until > now }?.let { return it.url }
        val url = bucket.createSignedUrl(path, 1.hours)
        urls[path] = SignedUrl(url, now + 50 * 60 * 1000)
        return url
    }

    suspend fun download(path: String, target: File) {
        val part = File(target.path + ".part")
        try {
            bucket.downloadAuthenticatedTo(path, part)
            if (!part.renameTo(target)) error("could not store file")
        } finally {
            part.delete()
        }
    }

    fun forgetUrls() = urls.clear()

    private fun JsonObject.string(key: String): String? = (get(key) as? JsonPrimitive)?.contentOrNull

    @Serializable
    private data class IdRow(val id: String)
}

/** `whatsapp_message_info`; the same rules as web `infoTimeline` / `infoReaders`. */
@Serializable
data class WhatsAppMessageInfo(
    val id: String,
    val direction: String,
    @kotlinx.serialization.SerialName("wa_timestamp") val waTimestamp: String,
    @kotlinx.serialization.SerialName("created_at") val createdAt: String,
    val status: String? = null,
    @kotlinx.serialization.SerialName("status_times") val statusTimes: Map<String, String>? = null,
    @kotlinx.serialization.SerialName("error_text") val errorText: String? = null,
    @kotlinx.serialization.SerialName("sent_by") val sentBy: String? = null,
    val members: List<Member> = emptyList(),
) {
    @Serializable
    data class Member(
        @kotlinx.serialization.SerialName("user_id") val userId: String,
        val name: String,
        @kotlinx.serialization.SerialName("read_at") val readAt: String? = null,
    )

    /** kind: customerSent, received, written, sent, delivered, read, played, failed, unknown */
    data class Event(val kind: String, val at: java.time.Instant)

    val timeline: List<Event>
        get() = if (direction == "in") {
            listOfNotNull(event("customerSent", waTimestamp), event("received", createdAt))
        } else {
            listOfNotNull(event("written", createdAt)) +
                STATUS_ORDER.mapNotNull { kind -> statusTimes?.get(kind)?.let { event(kind, it) } }
        }

    /** Read earliest first; not yet read with oneself first, then by name. */
    fun readers(me: String?): Pair<List<Member>, List<Member>> {
        val read = members.filter { it.readAt != null }.sortedBy { parse(it.readAt!!) ?: java.time.Instant.MIN }
        val notYet = members.filter { it.readAt == null }
            .sortedWith(compareBy<Member> { it.userId != me }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name })
        return read to notYet
    }

    companion object {
        private val STATUS_ORDER = listOf("sent", "delivered", "read", "played", "failed", "unknown")
        private fun event(kind: String, text: String) = parse(text)?.let { Event(kind, it) }
        fun parse(text: String): java.time.Instant? =
            runCatching { java.time.OffsetDateTime.parse(text.replace(' ', 'T')).toInstant() }.getOrNull()
    }
}
