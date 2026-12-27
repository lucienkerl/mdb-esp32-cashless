package xyz.vmflow.data

import org.junit.Assert.assertEquals
import org.junit.Test
import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.InboxSource
import xyz.vmflow.models.InboxStatus
import xyz.vmflow.models.WhatsAppConversation

/** Same rules as the web's `app/lib/__tests__/inbox.test.ts`. */
class InboxEntriesTest {
    private fun chat(id: String, at: String, status: String = "open", unread: Int = 0) =
        WhatsAppConversation(id = id, channelId = "ch", status = status, unreadCount = unread, lastMessageAt = at)

    private fun ticket(id: String, at: String, kind: InboxKind = InboxKind.PROBLEM, status: InboxStatus = InboxStatus.NEW) =
        InboxItem(
            id = id, source = InboxSource.FEEDBACK, kind = kind, message = "Automat $id defekt", email = null,
            status = status, createdAt = at, machineId = null, machineName = "Halle",
        )

    private val chats = listOf(
        chat("c1", "2026-12-26T10:00:00Z", unread = 2),
        chat("c2", "2026-12-26T08:00:00Z", status = "done"),
    )
    private val tickets = listOf(
        ticket("t1", "2026-12-26T09:00:00Z"),
        ticket("t2", "2026-12-26T11:00:00Z", InboxKind.WISH, InboxStatus.REVIEWED),
    )

    private fun keys(status: ConversationFilter, kind: InboxKindFilter = InboxKindFilter.ALL, q: String = "") =
        InboxEntries.list(chats, tickets, status, kind, q).map { it.key }

    @Test fun openMixesChatsAndReportsNewestFirst() =
        assertEquals(listOf("c-c1", "t-machine_feedback:t1"), keys(ConversationFilter.OPEN))

    @Test fun unreadShowsChatsOnly() = assertEquals(listOf("c-c1"), keys(ConversationFilter.UNREAD))

    @Test fun doneAndAll() {
        assertEquals(listOf("t-machine_feedback:t2", "c-c2"), keys(ConversationFilter.DONE))
        assertEquals(4, keys(ConversationFilter.ALL).size)
    }

    @Test fun kindFilters() {
        assertEquals(listOf("c-c1"), keys(ConversationFilter.OPEN, InboxKindFilter.WHATSAPP))
        assertEquals(listOf("t-machine_feedback:t1"), keys(ConversationFilter.OPEN, InboxKindFilter.PROBLEM))
        assertEquals(listOf("t-machine_feedback:t2"), keys(ConversationFilter.ALL, InboxKindFilter.WISH))
    }

    @Test fun searchFindsReportsWhateverTheStatus() =
        assertEquals(listOf("t-machine_feedback:t2"), keys(ConversationFilter.UNREAD, q = "t2"))

    @Test fun chipCounts() {
        assertEquals(2, InboxEntries.count(chats, tickets, InboxKindFilter.ALL))
        assertEquals(1, InboxEntries.count(chats, tickets, InboxKindFilter.WHATSAPP))
        assertEquals(0, InboxEntries.count(chats, tickets, InboxKindFilter.WISH))
    }
}
