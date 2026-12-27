package xyz.vmflow.data

import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Count
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.InboxRow
import xyz.vmflow.models.InboxSource
import xyz.vmflow.models.InboxStatus

/** Data access for the inbox reports; an interface so the engine can be tested with a fake. */
interface InboxDataSource {
    suspend fun load(): List<InboxItem>
    suspend fun isAdmin(): Boolean
    suspend fun setStatus(item: InboxItem, status: InboxStatus)
    suspend fun delete(item: InboxItem)
}

/** Customer reports and wishes from the public machine page. RLS scopes both tables to the company. */
object InboxRepository : InboxDataSource {
    private val postgrest get() = SupabaseService.client.postgrest

    override suspend fun load(): List<InboxItem> = coroutineScope {
        val feedback = async { rows(InboxSource.FEEDBACK, "type, message") }
        val wishes = async { rows(InboxSource.WISHES, "wish_text") }
        InboxLogic.newestFirst(feedback.await() + wishes.await())
    }

    private suspend fun rows(source: InboxSource, columns: String): List<InboxItem> =
        postgrest.from(source.table)
            .select(Columns.raw("id, $columns, email, status, created_at, machine_id, vendingMachine(name)")) {
                order("created_at", Order.DESCENDING)
                limit(200)
            }
            .decodeList<InboxRow>()
            .mapNotNull { it.toItem(source) }

    override suspend fun isAdmin(): Boolean = AuthRepository.fetchOrganization().getOrThrow().role == "admin"

    override suspend fun setStatus(item: InboxItem, status: InboxStatus) {
        postgrest.from(item.source.table).update({ set("status", status.value) }) { filter { eq("id", item.id) } }
    }

    override suspend fun delete(item: InboxItem) {
        postgrest.from(item.source.table).delete { filter { eq("id", item.id) } }
    }

    suspend fun openCount(source: InboxSource): Int =
        postgrest.from(source.table)
            .select(Columns.raw("id")) {
                filter { eq("status", InboxStatus.NEW.value) }
                count(Count.EXACT)
                limit(1)
            }
            .countOrNull()?.toInt() ?: 0
}

object InboxLogic {
    fun newestFirst(items: List<InboxItem>): List<InboxItem> =
        items.sortedByDescending { WhatsAppLogic.epochMs(it.createdAt) ?: 0 }

    fun filter(items: List<InboxItem>, kind: InboxKind?, onlyOpen: Boolean): List<InboxItem> =
        items.filter { (kind == null || it.kind == kind) && (!onlyOpen || it.isOpen) }

    fun openCount(items: List<InboxItem>, kind: InboxKind): Int = items.count { it.kind == kind && it.isOpen }
}

/** Open reports plus unread chats: the number on the dashboard's inbox icon. */
object InboxCounter {
    private val _count = MutableStateFlow(0)
    val count: StateFlow<Int> = _count.asStateFlow()
    private val _whatsAppUnread = MutableStateFlow(0)
    /** Unread WhatsApp chats alone: the dashboard's banner. */
    val whatsAppUnread: StateFlow<Int> = _whatsAppUnread.asStateFlow()

    suspend fun refresh() {
        val account = AccountGuard.account.value ?: return
        val parts = coroutineScope {
            listOf(
                async { orNull { InboxRepository.openCount(InboxSource.FEEDBACK) } },
                async { orNull { InboxRepository.openCount(InboxSource.WISHES) } },
                // Null on a server that does not know WhatsApp yet.
                async { orNull { WhatsAppRepository.unreadChats() } },
            ).map { it.await() }
        }
        // Offline keeps the old number instead of claiming there is nothing.
        if (parts.any { it != null } && AccountGuard.account.value == account) _count.value = parts.sumOf { it ?: 0 }
        if (parts[2] != null && AccountGuard.account.value == account) _whatsAppUnread.value = parts[2]!!
    }

    fun reset() {
        _count.value = 0
        _whatsAppUnread.value = 0
    }

    private suspend fun orNull(block: suspend () -> Int): Int? =
        try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
}
