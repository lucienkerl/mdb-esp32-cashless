package xyz.vmflow.data

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.vmflow.models.WhatsAppConversation
import xyz.vmflow.models.WhatsAppMessage
import java.time.Instant

/** Same cases as the web's `app/lib/__tests__/whatsapp.test.ts`, then what only Android has. */
class WhatsAppLogicTest {
    private val hour = 3_600_000L
    private val now = Instant.parse("2026-12-26T12:00:00Z").toEpochMilli()
    private fun ago(ms: Long) = Instant.ofEpochMilli(now - ms).toString()
    private fun json(text: String) = Json.parseToJsonElement(text).jsonObject

    private fun conv(
        id: String = "a", customName: String? = null, profileName: String? = null, username: String? = null,
        waId: String? = null, status: String = "open", unread: Int = 0, at: String? = null, preview: String? = null,
    ) = WhatsAppConversation(
        id = id, channelId = "ch", customName = customName, profileName = profileName, username = username,
        waId = waId, status = status, unreadCount = unread, lastMessageAt = at, lastMessagePreview = preview,
    )

    private fun msg(
        id: String = "m", clientId: String? = null, direction: String = "in", status: String? = null,
        at: String = ago(0), createdAt: String = ago(0), mediaPath: String? = null, playbackPath: String? = null,
        sentBy: String? = null,
    ) = WhatsAppMessage(
        id = id, conversationId = "a", clientId = clientId, direction = direction, type = "text", status = status,
        waTimestamp = at, createdAt = createdAt, mediaPath = mediaPath, playbackPath = playbackPath, sentBy = sentBy,
    )

    @Test
    fun `the window counts from the last customer message`() {
        assertEquals(23 * hour, WhatsAppLogic.windowLeftMs(ago(hour), now))
        assertEquals(0, WhatsAppLogic.windowLeftMs(ago(24 * hour), now))
        assertEquals(0, WhatsAppLogic.windowLeftMs(null, now))
        assertEquals(0, WhatsAppLogic.windowLeftMs("nonsense", now))
        assertEquals(24 * hour, WhatsAppLogic.windowLeftMs(ago(-5 * hour), now))
    }

    @Test
    fun `the window is mentioned only when it matters`() {
        assertEquals(
            listOf(WindowNotice.NONE, WindowNotice.NONE, WindowNotice.CLOSING, WindowNotice.CLOSED),
            listOf(23 * hour, 4 * hour, 4 * hour - 1, 0).map(WhatsAppLogic::windowNotice),
        )
    }

    @Test
    fun `names a customer by the best known name`() {
        assertEquals("Chef", WhatsAppLogic.conversationName(conv(customName = "Chef", profileName = "P", waId = "49")))
        assertEquals("P", WhatsAppLogic.conversationName(conv(profileName = "P", username = "u")))
        assertEquals("@u", WhatsAppLogic.conversationName(conv(username = "u", waId = "49")))
        assertEquals("+49170", WhatsAppLogic.conversationName(conv(waId = "49170")))
        assertEquals("WhatsApp", WhatsAppLogic.conversationName(conv()))
    }

    private val list = listOf(
        conv(id = "old", profileName = "Erika", at = ago(5 * hour)),
        conv(id = "new", waId = "491701234567", at = ago(hour), unread = 2),
        conv(id = "done", status = "done", at = ago(2 * hour), preview = "Danke"),
        conv(id = "done-unread", status = "done", unread = 1, at = ago(3 * hour)),
    )

    private fun ids(filter: ConversationFilter, query: String = "") =
        WhatsAppLogic.filterConversations(list, filter, query).map { it.id }

    @Test
    fun `filters and sorts conversations`() {
        assertEquals(listOf("new", "done-unread", "old"), ids(ConversationFilter.OPEN))
        assertEquals(listOf("new", "done-unread"), ids(ConversationFilter.UNREAD))
        assertEquals(listOf("done", "done-unread"), ids(ConversationFilter.DONE))
        assertEquals(4, ids(ConversationFilter.ALL).size)
        assertEquals(2, WhatsAppLogic.unreadChats(list))
    }

    @Test
    fun `a chat put back on unread counts as unread, also when done`() {
        val marked = conv(id = "marked", status = "done", at = ago(4 * hour)).copy(markedUnread = true)
        val withMarked = list + marked
        assertEquals(listOf("new", "done-unread", "marked"), WhatsAppLogic.filterConversations(withMarked, ConversationFilter.UNREAD, "").map { it.id })
        assertEquals(listOf("new", "done-unread", "marked", "old"), WhatsAppLogic.filterConversations(withMarked, ConversationFilter.OPEN, "").map { it.id })
        assertEquals(3, WhatsAppLogic.unreadChats(withMarked))
    }

    @Test
    fun `searches name, preview and number as typed`() {
        assertEquals(listOf("old"), ids(ConversationFilter.ALL, " erika "))
        assertEquals(listOf("done"), ids(ConversationFilter.ALL, "dank"))
        assertEquals(listOf("new"), ids(ConversationFilter.ALL, "0170 123"))
        assertEquals(listOf("new"), ids(ConversationFilter.ALL, "+49 170"))
        assertEquals(listOf("new"), ids(ConversationFilter.ALL, "000")) // only zeros: any number matches
        assertEquals(emptyList<String>(), ids(ConversationFilter.ALL, "xyz"))
    }

    @Test
    fun `merges by id and client id, ordered by time`() {
        val local = msg(id = "tmp", clientId = "c1", direction = "out", status = "sending", at = ago(10))
        val server = msg(id = "s1", clientId = "c1", direction = "out", status = "sent", at = ago(5))
        val merged = WhatsAppLogic.mergeMessages(listOf(local), listOf(server, msg(id = "o", at = ago(1000))))
        assertEquals(listOf("o", "s1"), merged.map { it.id })
        assertEquals(
            listOf(null, "read"),
            WhatsAppLogic.mergeMessages(merged, listOf(server.copy(status = "read"))).map { it.status },
        )
        assertEquals(merged, WhatsAppLogic.mergeMessages(merged, emptyList()))
        // Two messages without a client id are not "the same".
        assertEquals(listOf("a", "b"), WhatsAppLogic.mergeMessages(emptyList(), listOf(msg("b"), msg("a"))).map { it.id })
    }

    @Test
    fun `maps the delivery status`() {
        assertEquals(
            listOf(
                DeliveryState.NONE, DeliveryState.WAITING, DeliveryState.SENT, DeliveryState.DELIVERED,
                DeliveryState.READ, DeliveryState.READ, DeliveryState.FAILED, DeliveryState.UNKNOWN,
            ),
            listOf(null, "sending", "sent", "delivered", "read", "played", "failed", "unknown")
                .map(WhatsAppLogic::deliveryState),
        )
    }

    @Test
    fun `offers a retry only while it can work`() {
        assertTrue(WhatsAppLogic.canRetry(msg(direction = "out", status = "failed"), true))
        assertTrue(WhatsAppLogic.canRetry(msg(direction = "out", status = "unknown"), true))
        assertFalse(WhatsAppLogic.canRetry(msg(direction = "out", status = "failed"), false))
        assertFalse(WhatsAppLogic.canRetry(msg(direction = "out", status = "sent"), true))
    }

    @Test
    fun `finds the newest received message by arrival`() {
        assertNull(WhatsAppLogic.lastInboundId(emptyList()))
        assertEquals(
            "x",
            WhatsAppLogic.lastInboundId(
                listOf(
                    msg("x", createdAt = ago(1), at = ago(500)),
                    msg("y", createdAt = ago(9)),
                    msg("z", direction = "out", status = "sent"),
                ),
            ),
        )
    }

    @Test
    fun `prefers the converted file`() {
        assertEquals("b", WhatsAppLogic.playablePath(msg(mediaPath = "a", playbackPath = "b")))
        assertEquals("a", WhatsAppLogic.playablePath(msg(mediaPath = "a")))
    }

    // ── Who else is here ────────────────────────────────────────────────────

    private val at = 1_000_000L
    private fun p(user: String, state: PresenceState, since: Long = at, conversation: String = "c") =
        Presence(conversation, user, user, state, since)

    @Test
    fun `lists active colleagues of this chat, typing first`() {
        val all = listOf(
            p("anna", PresenceState.VIEWING), p("ben", PresenceState.TYPING), p("me", PresenceState.TYPING),
            p("cem", PresenceState.LEFT), p("dora", PresenceState.VIEWING, conversation = "other"),
        )
        assertEquals(listOf("ben", "anna"), WhatsAppLogic.activeColleagues(all, "c", "me", at).map { it.userId })
    }

    @Test
    fun `typing fades to viewing after 12 s, viewing ends after 45 s`() {
        assertEquals(
            listOf(PresenceState.TYPING, PresenceState.TYPING, PresenceState.VIEWING, PresenceState.VIEWING, null),
            listOf(0L, 11_999L, 12_000L, 44_999L, 45_000L).map {
                WhatsAppLogic.activeColleagues(listOf(p("ben", PresenceState.TYPING, at - it)), "c", "me", at)
                    .firstOrNull()?.state
            },
        )
    }

    @Test
    fun `names those who type, else those who look`() {
        assertEquals(
            PresenceLabel(PresenceState.TYPING, listOf("ben", "cem")),
            WhatsAppLogic.presenceLabel(
                listOf(p("ben", PresenceState.TYPING), p("cem", PresenceState.TYPING), p("anna", PresenceState.VIEWING)),
            ),
        )
        assertEquals(
            PresenceLabel(PresenceState.VIEWING, listOf("anna")),
            WhatsAppLogic.presenceLabel(listOf(p("anna", PresenceState.VIEWING))),
        )
        assertNull(WhatsAppLogic.presenceLabel(emptyList()))
    }

    @Test
    fun `tells a change at once and repeats in its beat`() {
        val beat = PresenceBeat()
        val sent = listOf(
            0L to false, 300L to false, 600L to true, 900L to true, 5_600L to true, 6_000L to false,
            25_999L to false, 26_000L to false,
        ).map { (now, typing) -> beat.next(now, typing) }
        assertEquals(
            listOf(
                PresenceState.VIEWING, null, PresenceState.TYPING, null, PresenceState.TYPING, PresenceState.VIEWING,
                null, PresenceState.VIEWING,
            ),
            sent,
        )
    }

    // ── Two answers ─────────────────────────────────────────────────────────

    @Test
    fun `what was seen is the newest message of the server by arrival`() {
        val messages = listOf(
            msg("late", createdAt = ago(1), at = ago(900)),
            msg("shown-last", createdAt = ago(50), at = ago(10)),
            msg("local:1", createdAt = ago(0)),
        )
        assertEquals("late", WhatsAppLogic.newestId(messages))
        assertNull(WhatsAppLogic.newestId(emptyList()))
    }

    @Test
    fun `newer_reply brings the colleague's message along`() {
        val answer = """{"error":"newer_reply","message":{"id":"r","conversation_id":"a","direction":"out","type":"text",
            "body":"Schon erledigt","wa_timestamp":"${ago(1)}","created_at":"${ago(1)}"}}"""
        val error = WhatsAppRepository.definiteError(409, answer)
        assertEquals("newer_reply", error?.code)
        assertEquals("Schon erledigt", error?.reply?.body)
        val without = WhatsAppRepository.definiteError(409, """{"error":"newer_reply","message":null}""")
        assertEquals("newer_reply", without?.code)
        assertNull(without?.reply)
    }

    // ── Attachments and display ─────────────────────────────────────────────

    @Test
    fun `chooses the WhatsApp type of a file`() {
        assertEquals(
            listOf("image", "image", "document", "document", "video", "document", "document", "document"),
            listOf(
                "image/jpeg", "image/heic", "image/gif", "image/svg+xml", "video/mp4", "audio/mpeg", "application/pdf", "",
            ).map(WhatsAppLogic::mediaKind),
        )
    }

    @Test
    fun `builds a safe upload path`() {
        assertEquals("co/outgoing/cl/file.pdf", WhatsAppLogic.uploadPath("co", "cl", "Rechnung März.PDF"))
        assertEquals("co/outgoing/cl/file", WhatsAppLogic.uploadPath("co", "cl", "../../x"))
    }

    @Test
    fun `formats durations and sizes`() {
        assertEquals(listOf("1:15", "0:00", "60:00"), listOf(75_000L, null, 3_600_000L).map(WhatsAppLogic::formatDuration))
        assertEquals("500 B", WhatsAppLogic.formatBytes(500))
        assertEquals("1.5 KB", WhatsAppLogic.formatBytes(1536))
        assertEquals("1,5 KB", WhatsAppLogic.formatBytes(1536, ','))
        assertEquals("2 MB", WhatsAppLogic.formatBytes(2_097_152))
        assertEquals("20 MB", WhatsAppLogic.formatBytes(20_971_520))
        assertEquals("", WhatsAppLogic.formatBytes(null))
    }

    @Test
    fun `reads locations and contacts from untrusted payloads`() {
        assertEquals(
            MessageLocation(48.1, 11.5, "X", null),
            WhatsAppLogic.messageLocation(json("""{"latitude":48.1,"longitude":11.5,"name":"X"}""")),
        )
        assertNull(WhatsAppLogic.messageLocation(json("""{"latitude":"48","longitude":11}""")))
        assertNull(WhatsAppLogic.messageLocation(json("""{"latitude":99,"longitude":11}""")))
        assertNull(WhatsAppLogic.messageLocation(null))
        assertEquals(
            listOf(MessageContact("Max", listOf("+49"))),
            WhatsAppLogic.messageContacts(
                json("""{"contacts":[{"name":{"formatted_name":"Max"},"phones":[{"phone":"+49"},{}]},null,{}]}"""),
            ),
        )
        assertEquals(emptyList<MessageContact>(), WhatsAppLogic.messageContacts(json("""{"contacts":"x"}""")))
    }

    @Test
    fun `finds links without swallowing punctuation`() {
        assertEquals(
            listOf(TextPart("Siehe ", null), TextPart("https://a.de/x?y=1", "https://a.de/x?y=1"), TextPart(". Ok", null)),
            WhatsAppLogic.linkParts("Siehe https://a.de/x?y=1. Ok"),
        )
        listOf("javascript:alert(1)", "intent://x#Intent;end", "file:///etc/hosts").forEach {
            assertEquals(listOf(TextPart(it, null)), WhatsAppLogic.linkParts(it))
        }
        assertEquals(emptyList<TextPart>(), WhatsAppLogic.linkParts(""))
    }

    // ── Android only ────────────────────────────────────────────────────────

    @Test
    fun `a realtime update without the long columns keeps their values`() {
        assertEquals(
            json("""{"id":"1","body":"long","status":"read","error":null}"""),
            WhatsAppLogic.mergeRow(
                json("""{"id":"1","body":"long","status":"sent","error":"x"}"""),
                json("""{"id":"1","status":"read","error":null}"""),
            ),
        )
    }

    @Test
    fun `file names for other apps are harmless`() {
        assertEquals("Rechnung März.pdf", WhatsAppLogic.safeFileName("Rechnung März.pdf"))
        val path = WhatsAppLogic.safeFileName("../../databases/x.db")
        assertFalse(path.contains('/') || path.startsWith("."))
        assertFalse(WhatsAppLogic.safeFileName("a\u202Egpj.exe").contains('\u202E'))
        assertEquals("image.jpg", WhatsAppLogic.safeFileName("  ", "image.jpg"))
        assertEquals("image.jpg", WhatsAppLogic.safeFileName(null, "image.jpg"))
        assertEquals("file", WhatsAppLogic.safeFileName(".."))
        val long = WhatsAppLogic.safeFileName("x".repeat(300) + ".pdf")
        assertEquals(100, long.length)
        assertTrue(long.endsWith(".pdf"))
    }

    @Test
    fun `active content is never opened`() {
        assertTrue(WhatsAppLogic.mayOpen("application/pdf", "a.pdf"))
        assertTrue(
            WhatsAppLogic.mayOpen("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "a.docx"),
        )
        assertFalse(WhatsAppLogic.mayOpen("text/html", "a"))
        assertFalse(WhatsAppLogic.mayOpen("image/svg+xml", "a.png"))
        assertFalse(WhatsAppLogic.mayOpen("application/pdf", "a.HTML"))
        assertFalse(WhatsAppLogic.mayOpen("application/vnd.android.package-archive", "a"))
        assertFalse(WhatsAppLogic.mayOpen("application/octet-stream", "update.apk"))
    }

    @Test
    fun `only final answers stop the automatic retry`() {
        fun code(status: Int, body: String) = WhatsAppRepository.definiteError(status, body)?.code
        assertEquals("window_closed", code(409, """{"error":"window_closed"}"""))
        assertNull(code(500, """{"error":"window_closed"}"""))
        assertNull(code(401, """{"error":"unauthorized"}"""))
        assertNull(code(502, "<html>Bad gateway</html>"))
    }

    @Test
    fun `an upload that already went through is no error`() {
        assertTrue(WhatsAppRepository.isDuplicate(409, ""))
        assertTrue(WhatsAppRepository.isDuplicate(400, "Duplicate The resource already exists"))
        assertFalse(WhatsAppRepository.isDuplicate(400, "InvalidRequest"))
        assertFalse(WhatsAppRepository.isDuplicate(500, "exists"))
    }

    @Test
    fun numbersAreGrouped() {
        assertEquals("+49 170 0000004", WhatsAppLogic.conversationName(conv(waId = "491700000004")))
        assertEquals("+1 415 5550100", WhatsAppLogic.formatPhone("14155550100"))
    }

    @Test
    fun templateNeedsNoWindow() {
        assertTrue(WhatsAppLogic.canRetry(msg(direction = "out", status = "failed").copy(type = "template"), false))
    }

    @Test
    fun runsOfOneSide() {
        val noon = "2026-06-15T12:00:00Z"
        val ben1 = msg("b1", direction = "out", at = "2026-06-15T11:50:00Z", sentBy = "ben")
        val ben2 = msg("b2", direction = "out", at = "2026-06-15T11:52:00Z", sentBy = "ben")
        val eva = msg("e1", direction = "out", at = "2026-06-15T11:53:00Z", sentBy = "eva")
        assertFalse(WhatsAppLogic.continuesRun(null, ben1))
        assertTrue(WhatsAppLogic.continuesRun(ben1, ben2))
        assertFalse(WhatsAppLogic.continuesRun(ben2, eva))
        assertFalse(WhatsAppLogic.continuesRun(msg("c1", at = "2026-06-15T10:00:00Z"), msg("c2", at = noon)))
        assertTrue(WhatsAppLogic.continuesRun(msg("c1", at = "2026-06-15T11:59:00Z"), msg("c2", at = noon)))
        assertFalse(WhatsAppLogic.continuesRun(msg("c1", at = "2026-06-15T11:59:00Z"), ben2.copy(waTimestamp = noon)))
    }

    @Test
    fun templatePreviewAndCost() {
        val t = xyz.vmflow.models.WhatsAppTemplate(
            name = "hallo", language = "de", category = "utility", params = listOf("1", "2"),
            header = "Kopf", body = "Hallo {{1}}, {{ 2 }}!", supported = true,
        )
        assertEquals("Kopf\n\nHallo Erika, {{ 2 }}!", WhatsAppLogic.templatePreview(t, listOf("Erika", " ")))
        assertEquals(WhatsAppLogic.CostTier.MARKETING, WhatsAppLogic.templateCostTier("marketing"))
        assertEquals(WhatsAppLogic.CostTier.UTILITY, WhatsAppLogic.templateCostTier("UTILITY"))
    }
}
