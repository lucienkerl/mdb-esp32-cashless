package xyz.vmflow.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import xyz.vmflow.models.WhatsAppMessage
import java.io.File

class ChatStoreTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val scope = CoroutineScope(Job())
    private val file by lazy { File(folder.root, "chat/state.json") }

    private fun store() = ChatStore(file, scope)
    private fun message(id: String) = OutgoingMessage(
        clientId = id, conversationId = "c", type = "text", text = "Hallo", createdAt = "2026-12-26T12:00:00Z",
        seenMessageId = "seen",
    )

    @After
    fun stop() = scope.cancel()

    @Test
    fun `an unsent message survives the end of the app with its client id and what was seen`() {
        store().apply {
            switchAccount("server|a")
            add(message("1"))
        }
        val again = store()
        assertEquals("server|a", again.state.value.account)
        assertEquals(message("1"), again.find("1"))
        assertEquals("1", again.find("1")!!.asMessage().clientId)
        assertEquals("seen", again.find("1")!!.seenMessageId)
    }

    @Test
    fun `what was seen stays fixed from the first letter on`() {
        val store = store()
        store.markSeen("c", "first")
        store.markSeen("c", "colleague's reply")
        assertEquals("first", store.state.value.seen["c"])
        store.clearSeen("c")
        store.markSeen("c", "later")
        assertEquals("later", store.state.value.seen["c"])
    }

    @Test
    fun `sending anyway keeps the client id and counts the reply as seen`() {
        val reply = WhatsAppMessage(
            id = "reply", conversationId = "c", direction = "out", type = "text",
            waTimestamp = "2026-12-26T12:00:00Z", createdAt = "2026-12-26T12:00:00Z",
        )
        val store = store()
        store.add(message("1"))
        store.setError("1", "newer_reply", reply)
        assertEquals("seen", store.find("1")!!.seenMessageId)
        assertEquals(reply, store.find("1")!!.newerReply)

        store.acceptNewerReply("1")
        assertEquals(message("1").copy(seenMessageId = "reply"), store.find("1"))
    }

    @Test
    fun `another account finds nothing, neither in memory nor on disk`() {
        val store = store()
        store.switchAccount("server|a")
        store.setDraft("c", "geheim")
        store.add(message("1"))
        assertFalse(store.switchAccount("server|a"))
        assertEquals("geheim", store.state.value.drafts["c"])

        assertTrue(store.switchAccount("server|b"))
        assertEquals(ChatLocalState(account = "server|b"), store.state.value)
        assertFalse(file.readText().contains("geheim"))
        // The same user on another server is another account, too.
        assertTrue(store.switchAccount("other|b"))
    }

    @Test
    fun `only a recent message that was never refused goes out by itself`() {
        val sent = WhatsAppLogic.epochMs(message("1").createdAt)!!
        val minute = 60_000L
        assertTrue(message("1").mayGoOutAlone(sent + 59 * minute))
        assertFalse(message("1").mayGoOutAlone(sent + 60 * minute))
        assertFalse(message("1").copy(error = "newer_reply").mayGoOutAlone(sent))
    }

    @Test
    fun `an emptied draft is gone`() {
        val store = store()
        store.setDraft("c", "x")
        store.setDraft("c", "")
        assertTrue(store.state.value.drafts.isEmpty())
    }

    @Test
    fun `removing returns the messages so their files can go`() {
        val store = store()
        store.add(message("1"))
        store.add(message("2"))
        store.setError("2", "window_closed")
        assertEquals(listOf("1"), store.remove(setOf("1", "x")).map { it.clientId })
        assertNull(store.find("1"))
        assertEquals("window_closed", store.find("2")?.error)
    }

    @Test
    fun `a damaged file does not stop the app`() {
        file.parentFile!!.mkdirs()
        file.writeText("{broken")
        assertEquals(ChatLocalState(), store().state.value)
    }
}
