package xyz.vmflow.data

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.models.WhatsAppMessage
import xyz.vmflow.models.WhatsAppTemplate
import java.time.OffsetDateTime
import kotlin.math.abs
import kotlin.math.roundToInt

enum class WindowNotice { NONE, CLOSING, CLOSED }
enum class ConversationFilter { OPEN, UNREAD, DONE, ALL }
enum class DeliveryState { NONE, WAITING, SENT, DELIVERED, READ, FAILED, UNKNOWN }
data class MessageLocation(val latitude: Double, val longitude: Double, val name: String?, val address: String?)
data class MessageContact(val name: String, val phones: List<String>)
data class TextPart(val text: String, val href: String?)

/**
 * WhatsApp chat rules shared by all clients. Pure, no I/O.
 *
 * Port of `management-frontend/app/lib/whatsapp.ts`, same test cases
 * (`WhatsAppLogicTest`) — change web, iOS and Android together. The server
 * side of the contract: docs/integrations/whatsapp.md.
 */
object WhatsAppLogic {
    /** The reaction bar, as in WhatsApp itself (web `QUICK_REACTIONS`, iOS `WhatsApp.quickReactions`). */
    val QUICK_REACTIONS = listOf("👍", "❤️", "😂", "😮", "😢", "🙏")
    /** Behind the "+" of the reaction bar. */
    val MORE_REACTIONS = listOf(
        "✅", "👌", "👏", "🙌", "🎉", "🔥", "💯", "💪", "😊", "😁", "😍", "🥳",
        "😅", "🤔", "👀", "🤝", "👋", "🤷", "😴", "😡", "❌", "⚠️", "⭐", "💚",
    )
    /** A double tap gives this one, or takes it back. */
    const val QUICK_REACTION = "👍"

    const val WINDOW_MS = 24 * 60 * 60 * 1000L
    const val MAX_TEXT = 4096
    const val MAX_CAPTION = 1024

    /** What the upload accepts. The worker shrinks images and videos to Meta's own limits. */
    const val MAX_UPLOAD_BYTES = 100 * 1024 * 1024L
    const val MAX_VOICE_MS = 15 * 60 * 1000L
    const val PAGE_SIZE = 50

    fun epochMs(iso: String?): Long? =
        iso?.let { runCatching { OffsetDateTime.parse(it).toInstant().toEpochMilli() }.getOrNull() }

    // ── 24-hour window ──────────────────────────────────────────────────────

    /** Milliseconds left to answer freely; 0 = closed, only the customer can reopen it. */
    fun windowLeftMs(lastInboundAt: String?, now: Long = System.currentTimeMillis()): Long {
        val last = epochMs(lastInboundAt) ?: return 0
        return (last + WINDOW_MS - now).coerceIn(0, WINDOW_MS)
    }

    /** Only mention the window when it matters: closed, or less than 4 h left. */
    fun windowNotice(leftMs: Long): WindowNotice = when {
        leftMs <= 0 -> WindowNotice.CLOSED
        leftMs < 4 * 60 * 60 * 1000L -> WindowNotice.CLOSING
        else -> WindowNotice.NONE
    }

    // ── Conversations ───────────────────────────────────────────────────────

    fun conversationName(c: WhatsAppConversation): String =
        c.customName?.ifEmpty { null }
            ?: c.profileName?.ifEmpty { null }
            ?: c.username?.ifEmpty { null }?.let { "@$it" }
            ?: c.waId?.ifEmpty { null }?.let(::formatPhone)
            ?: "WhatsApp"

    /** "+49 170 0000004": WhatsApp sends the number as digits only. */
    fun formatPhone(waId: String): String {
        val digits = waId.filter(Char::isDigit)
        if (digits.length <= 6) return "+$digits"
        val cc = if (digits.startsWith("1") || digits.startsWith("7")) 1 else 2
        val rest = digits.drop(cc)
        return "+${digits.take(cc)} ${rest.take(3)} ${rest.drop(3)}"
    }

    /**
     * Messages of one side close together form a run: tight spacing, one
     * corner, the colleague's name only above the first.
     */
    fun continuesRun(previous: WhatsAppMessage?, message: WhatsAppMessage): Boolean {
        if (previous == null || previous.direction != message.direction) return false
        val a = epochMs(previous.waTimestamp) ?: return false
        val b = epochMs(message.waTimestamp) ?: return false
        val zone = java.time.ZoneId.systemDefault()
        val sameDay = java.time.Instant.ofEpochMilli(a).atZone(zone).toLocalDate() ==
            java.time.Instant.ofEpochMilli(b).atZone(zone).toLocalDate()
        if (!sameDay || b - a >= 5 * 60_000) return false
        return !message.isOutgoing || previous.sentBy == message.sentBy
    }

    // ── Templates ───────────────────────────────────────────────────────────

    enum class CostTier { UTILITY, MARKETING, AUTHENTICATION }

    /** Meta's category decides the price: marketing costs about twice as much. */
    fun templateCostTier(category: String): CostTier = when (category) {
        "marketing" -> CostTier.MARKETING
        "authentication" -> CostTier.AUTHENTICATION
        else -> CostTier.UTILITY
    }

    private val placeholder = Regex("""\{\{\s*([A-Za-z0-9_]+)\s*\}\}""")

    /** The text the customer will see, with the values filled in (empty ones left as {{…}}). */
    fun templatePreview(t: WhatsAppTemplate, values: List<String>): String {
        val body = placeholder.replace(t.body) { match ->
            val v = values.getOrNull(t.params.indexOf(match.groupValues[1]))?.trim()
            if (v.isNullOrEmpty()) match.value else v
        }
        return listOfNotNull(t.header, body, t.footer).filter { it.isNotEmpty() }.joinToString("\n\n")
    }

    /** "Open" also shows a done chat that has unread messages. Newest first. */
    fun filterConversations(
        list: List<WhatsAppConversation>,
        filter: ConversationFilter,
        query: String = "",
    ): List<WhatsAppConversation> {
        val q = query.trim().lowercase()
        val digits = q.filter { it in '0'..'9' }
        return list
            .filter { c ->
                when (filter) {
                    ConversationFilter.OPEN -> c.status == "open" || c.isUnread
                    ConversationFilter.UNREAD -> c.isUnread
                    ConversationFilter.DONE -> c.status == "done"
                    ConversationFilter.ALL -> true
                }
            }
            .filter { c ->
                q.isEmpty() ||
                    listOf(c.customName, c.profileName, c.username, c.lastMessagePreview)
                        .any { it?.lowercase()?.contains(q) == true } ||
                    // "0170 …" is how people type a number stored as 49170…
                    (digits.length >= 3 && c.waId?.contains(digits.trimStart('0')) == true)
            }
            .sortedWith(
                compareByDescending<WhatsAppConversation> { epochMs(it.lastMessageAt) ?: 0 }.thenBy { it.id },
            )
    }

    fun unreadChats(list: List<WhatsAppConversation>): Int = list.count { it.isUnread }

    // ── Messages ────────────────────────────────────────────────────────────

    /**
     * Merges loaded pages, realtime rows and locally shown sends into one
     * ordered list. Same id or same client_id = same message; [incoming]
     * wins, so the server's row replaces the local placeholder.
     */
    fun mergeMessages(current: List<WhatsAppMessage>, incoming: List<WhatsAppMessage>): List<WhatsAppMessage> {
        val ids = incoming.mapTo(HashSet()) { it.id }
        val clientIds = incoming.mapNotNullTo(HashSet()) { it.clientId }
        return (current.filter { it.id !in ids && it.clientId !in clientIds } + incoming)
            .map { Triple(epochMs(it.waTimestamp) ?: 0, epochMs(it.createdAt) ?: 0, it) }
            .sortedWith(compareBy({ it.first }, { it.second }, { it.third.id }))
            .map { it.third }
    }

    /** What the user sees under an own message. */
    fun deliveryState(status: String?): DeliveryState = when (status) {
        "sending" -> DeliveryState.WAITING
        "sent" -> DeliveryState.SENT
        "delivered" -> DeliveryState.DELIVERED
        "read", "played" -> DeliveryState.READ
        "failed" -> DeliveryState.FAILED
        "unknown" -> DeliveryState.UNKNOWN
        else -> DeliveryState.NONE
    }

    /** Outside the window trying again cannot help; a template needs no window. */
    fun canRetry(m: WhatsAppMessage, windowOpen: Boolean): Boolean =
        m.isOutgoing && (windowOpen || m.type == "template") && (m.status == "failed" || m.status == "unknown")

    /** Newest message of the customer: what "read up to here" refers to. */
    fun lastInboundId(messages: List<WhatsAppMessage>): String? {
        var last: WhatsAppMessage? = null
        var lastAt = Long.MIN_VALUE
        for (m in messages) {
            if (m.isOutgoing) continue
            val at = epochMs(m.createdAt) ?: continue
            if (at >= lastAt) {
                last = m
                lastAt = at
            }
        }
        return last?.id
    }

    /**
     * What the user had seen when beginning a message, sent along as
     * `seen_message_id`. By arrival, which is also how the server compares.
     */
    fun newestId(messages: List<WhatsAppMessage>): String? =
        messages.filter { !it.id.startsWith("local:") }.maxByOrNull { epochMs(it.createdAt) ?: 0 }?.id

    // ── Who else is here ────────────────────────────────────────────────────

    const val PRESENCE_BEAT_MS = 20_000L
    const val TYPING_BEAT_MS = 5_000L
    const val TYPING_IDLE_MS = 8_000L
    private const val VIEWING_FOR_MS = 45_000L
    private const val TYPING_FOR_MS = 12_000L

    /** Colleagues in this chat right now, those typing first. */
    fun activeColleagues(list: List<Presence>, conversationId: String, me: String?, now: Long): List<Presence> =
        list.filter {
            it.conversationId == conversationId && it.userId != me && it.state != PresenceState.LEFT &&
                now - it.at < VIEWING_FOR_MS
        }.map {
            if (it.state == PresenceState.TYPING && now - it.at >= TYPING_FOR_MS) it.copy(state = PresenceState.VIEWING) else it
        }.sortedWith(compareByDescending<Presence> { it.state == PresenceState.TYPING }.thenBy { it.name })

    /** Whom to name: those typing if there are any, otherwise those who have the chat open. */
    fun presenceLabel(active: List<Presence>): PresenceLabel? {
        val state = active.firstOrNull()?.state?.takeIf { it != PresenceState.LEFT } ?: return null
        return PresenceLabel(state, active.filter { it.state == state }.map { it.name })
    }

    /** The file to play or show: the converted one when there is one. */
    fun playablePath(m: WhatsAppMessage): String? = m.playbackPath ?: m.mediaPath

    // ── Attachments ─────────────────────────────────────────────────────────

    /** GIF and SVG are no photos for WhatsApp; audio files go out as documents. */
    fun mediaKind(mimeType: String): String {
        val type = mimeType.lowercase().substringBefore(';').trim()
        return when {
            type.startsWith("image/") && type != "image/gif" && type != "image/svg+xml" -> "image"
            type.startsWith("video/") -> "video"
            else -> "document"
        }
    }

    private val EXTENSION = Regex("""\.([a-z0-9]{1,8})$""", RegexOption.IGNORE_CASE)

    /** Storage object name: ASCII only, the real name travels in file_name. */
    fun uploadName(fileName: String): String =
        EXTENSION.find(fileName)?.let { "file.${it.groupValues[1].lowercase()}" } ?: "file"

    fun uploadPath(companyId: String, clientId: String, fileName: String): String =
        "$companyId/outgoing/$clientId/${uploadName(fileName)}"

    // ── Display ─────────────────────────────────────────────────────────────

    /** 75_000 → "1:15" */
    fun formatDuration(ms: Long?): String {
        val s = (((ms ?: 0).coerceAtLeast(0)) + 500) / 1000
        return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
    }

    /** 1_536 → "1.5 KB"; [decimal] is the locale's separator. */
    fun formatBytes(bytes: Long?, decimal: Char = '.'): String {
        if (bytes == null || bytes <= 0) return ""
        if (bytes < 1024) return "$bytes B"
        val mb = bytes / 1024.0 / 1024.0
        val (n, unit) = if (mb >= 1) mb to "MB" else bytes / 1024.0 to "KB"
        val tenths = (n * 10).roundToInt()
        val number = when {
            n >= 10 -> n.roundToInt().toString()
            tenths % 10 == 0 -> (tenths / 10).toString()
            else -> "${tenths / 10}$decimal${tenths % 10}"
        }
        return "$number $unit"
    }

    /** Customer-supplied: null unless the coordinates are real numbers on Earth. */
    fun messageLocation(payload: JsonObject?): MessageLocation? {
        val latitude = payload?.get("latitude").number() ?: return null
        val longitude = payload?.get("longitude").number() ?: return null
        if (!(abs(latitude) <= 90 && abs(longitude) <= 180)) return null
        return MessageLocation(latitude, longitude, payload?.get("name").text(), payload?.get("address").text())
    }

    fun messageContacts(payload: JsonObject?): List<MessageContact> =
        (payload?.get("contacts") as? JsonArray).orEmpty()
            .map { element ->
                val c = element as? JsonObject
                MessageContact(
                    name = (c?.get("name") as? JsonObject)?.get("formatted_name").text().orEmpty(),
                    phones = (c?.get("phones") as? JsonArray).orEmpty()
                        .mapNotNull { (it as? JsonObject)?.get("phone").text() },
                )
            }
            .filter { it.name.isNotEmpty() || it.phones.isNotEmpty() }

    private fun JsonElement?.number(): Double? = (this as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull

    private fun JsonElement?.text(): String? =
        (this as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull?.ifEmpty { null }

    private val URL = Regex("""https?://[^\s<>"]+""", RegexOption.IGNORE_CASE)
    private val URL_TAIL = Regex("""[.,;:!?)\]}'*_~]+$""")

    /** Splits text into plain parts and http(s) links; everything else stays plain text. */
    fun linkParts(text: String): List<TextPart> {
        val out = mutableListOf<TextPart>()
        var at = 0
        for (m in URL.findAll(text)) {
            val url = m.value.replace(URL_TAIL, "")
            if (m.range.first > at) out += TextPart(text.substring(at, m.range.first), null)
            out += TextPart(url, url)
            at = m.range.first + url.length
        }
        if (at < text.length) out += TextPart(text.substring(at), null)
        return out
    }

    // ── Android only ────────────────────────────────────────────────────────

    /**
     * Applies a realtime UPDATE. Postgres leaves large unchanged columns (a
     * long text) out of the change, so what is missing keeps its old value
     * instead of turning into null.
     */
    fun mergeRow(old: JsonObject, record: JsonObject): JsonObject = JsonObject(old + record)

    private val UNSAFE_NAME_CHARS = Regex("""[\p{Cntrl}\p{Cf}/\\:*?"<>|]""")

    /**
     * File name for a customer's file handed to other apps: no path parts, no
     * control or text-direction characters ("gpj.exe" shown as "exe.jpg").
     */
    fun safeFileName(name: String?, fallback: String = "file"): String {
        val clean = name.orEmpty().replace(UNSAFE_NAME_CHARS, "_").trim().trimStart('.').trim()
        if (clean.isEmpty()) return fallback
        if (clean.length <= 100) return clean
        val ext = EXTENSION.find(clean)?.value.orEmpty()
        return clean.take(100 - ext.length) + ext
    }

    /** Files that can run script or install something are only shared or saved, never opened. */
    fun mayOpen(mimeType: String?, fileName: String?): Boolean {
        val type = mimeType.orEmpty().lowercase().substringBefore(';').trim()
        val ext = fileName.orEmpty().substringAfterLast('.', "").lowercase()
        return listOf("html", "xml", "svg", "javascript", "android.package").none { it in type && "officedocument" !in type } &&
            ext !in setOf("html", "htm", "xhtml", "xht", "mht", "mhtml", "svg", "xml", "js", "apk", "apks", "xapk")
    }
}
