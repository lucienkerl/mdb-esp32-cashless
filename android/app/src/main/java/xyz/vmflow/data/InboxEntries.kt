package xyz.vmflow.data

import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.WhatsAppConversation

/** The kind chips of the one inbox: chats and the three kinds of reports. */
enum class InboxKindFilter(val ticketKind: InboxKind?) {
    ALL(null), WHATSAPP(null), PROBLEM(InboxKind.PROBLEM), FEEDBACK(InboxKind.FEEDBACK), WISH(InboxKind.WISH)
}

/** One row of the inbox: a chat or a report from the machine page. */
sealed interface InboxEntry {
    val key: String
    val epochMs: Long

    data class Chat(val conversation: WhatsAppConversation) : InboxEntry {
        override val key get() = "c-${conversation.id}"
        override val epochMs get() = WhatsAppLogic.epochMs(conversation.lastMessageAt) ?: 0
    }

    data class Ticket(val item: InboxItem) : InboxEntry {
        override val key get() = "t-${item.key}"
        override val epochMs get() = WhatsAppLogic.epochMs(item.createdAt) ?: 0
    }
}

/** Same rules as the web's `inboxEntries` (`app/lib/inbox.ts`) and iOS `InboxEntry.list`. */
object InboxEntries {
    fun list(
        chats: List<WhatsAppConversation>,
        tickets: List<InboxItem>,
        status: ConversationFilter,
        kind: InboxKindFilter,
        query: String,
    ): List<InboxEntry> {
        val q = query.trim().lowercase()
        val out = mutableListOf<InboxEntry>()
        if (kind == InboxKindFilter.ALL || kind == InboxKindFilter.WHATSAPP) {
            out += WhatsAppLogic.filterConversations(chats, if (q.isEmpty()) status else ConversationFilter.ALL, query)
                .map { InboxEntry.Chat(it) }
        }
        // Reports have no "unread"; a search still finds them.
        if (kind != InboxKindFilter.WHATSAPP && (status != ConversationFilter.UNREAD || q.isNotEmpty())) {
            out += tickets.filter { t ->
                (kind.ticketKind == null || t.kind == kind.ticketKind) &&
                    if (q.isNotEmpty()) {
                        listOf(t.message, t.machineName, t.email).any { it?.lowercase()?.contains(q) == true }
                    } else {
                        when (status) {
                            ConversationFilter.OPEN -> t.isOpen
                            ConversationFilter.DONE -> !t.isOpen
                            ConversationFilter.UNREAD -> false
                            ConversationFilter.ALL -> true
                        }
                    }
            }.map { InboxEntry.Ticket(it) }
        }
        return out.sortedByDescending { it.epochMs }
    }

    /** The number on a kind chip: unread chats and open reports. */
    fun count(chats: List<WhatsAppConversation>, tickets: List<InboxItem>, kind: InboxKindFilter): Int {
        val unread = WhatsAppLogic.unreadChats(chats)
        val open = tickets.filter { it.isOpen }
        return when (kind) {
            InboxKindFilter.ALL -> unread + open.size
            InboxKindFilter.WHATSAPP -> unread
            else -> open.count { it.kind == kind.ticketKind }
        }
    }
}
