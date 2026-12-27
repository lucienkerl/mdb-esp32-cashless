package xyz.vmflow.push

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PushTargetTest {
    private val id = "0b0f5a52-9a3c-4c0e-8f1d-2f6c9a1b7e10"

    private fun target(vararg data: Pair<String, String>) = PushTarget.from { mapOf(*data)[it] }

    @After
    fun clear() = PushNavigator.clear()

    @Test
    fun `every push the server sends leads somewhere`() {
        assertEquals(PushTarget.Conversation(id), target("type" to "whatsapp", "conversation_id" to id, "message_id" to id))
        assertEquals(PushTarget.Inbox, target("type" to "inbox", "inbox_type" to "problem", "machine_id" to id))
        assertEquals(PushTarget.Machine(id), target("type" to "low_stock", "machine_id" to id))
        assertEquals(PushTarget.Warehouse, target("type" to "low_stock", "products" to "[]"))
        assertEquals(PushTarget.Machine(id), target("type" to "machine_offline", "machine_id" to id))
        assertEquals(PushTarget.Machine(id), target("type" to "ota_failed", "machine_id" to id))
        assertEquals(PushTarget.Machine(id), target("type" to "machine_online", "machine_id" to id))
        assertEquals(PushTarget.Dashboard, target("type" to "machine_offline", "machine_id" to "null"))
        assertEquals(PushTarget.Dashboard, target("type" to "sale", "embedded_id" to id))
        assertEquals(PushTarget.Deals, target("type" to "new_deals"))
    }

    @Test
    fun `a normal start and unknown types lead nowhere`() {
        assertNull(target())
        assertNull(target("type" to "test"))
        assertNull(target("type" to "../machines"))
    }

    @Test
    fun `ids from outside must be UUIDs`() {
        assertEquals(PushTarget.Inbox, target("type" to "whatsapp", "conversation_id" to "x?or=(1)"))
        assertEquals(PushTarget.Dashboard, target("type" to "machine_offline", "machine_id" to "$id/../login"))
        assertEquals(PushTarget.Machine(id), target("type" to "machine_offline", "machine_id" to id.uppercase()))
    }

    @Test
    fun `a tapped chat is handed to the inbox once`() {
        val chat = PushTarget.Conversation(id)
        PushNavigator.open(chat)
        PushNavigator.routed(chat)
        assertNull(PushNavigator.pending.value)
        assertEquals(chat, PushNavigator.inbox.value)
        PushNavigator.inboxShown(chat)
        assertNull(PushNavigator.inbox.value)
    }

    @Test
    fun `signing out forgets the target`() {
        PushNavigator.open(PushTarget.Conversation(id))
        PushNavigator.clear()
        assertNull(PushNavigator.pending.value)
    }
}
