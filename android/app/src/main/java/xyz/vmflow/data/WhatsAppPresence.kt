package xyz.vmflow.data

import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** What a colleague is doing in a chat, and since when by this phone's clock. */
data class Presence(
    val conversationId: String,
    val userId: String,
    val name: String,
    val state: PresenceState,
    /** Never the server's time, clocks differ. */
    val at: Long,
)

enum class PresenceState { VIEWING, TYPING, LEFT }

data class PresenceLabel(val state: PresenceState, val names: List<String>)

/** Decides when to tell the server what we are doing: at once on a change, then in a fixed beat. */
class PresenceBeat {
    private var sent: PresenceState? = null
    private var sentAt = 0L

    /** The state to send now, null = nothing to do. */
    fun next(now: Long, typing: Boolean): PresenceState? {
        val state = if (typing) PresenceState.TYPING else PresenceState.VIEWING
        val beat = if (typing) WhatsAppLogic.TYPING_BEAT_MS else WhatsAppLogic.PRESENCE_BEAT_MS
        if (state == sent && now - sentAt < beat) return null
        sent = state
        sentAt = now
        return state
    }
}

/**
 * Who else in the team has a chat open or is typing. Only a hint, so every
 * failure is ignored, also a server that does not know it yet.
 */
object WhatsAppPresence {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // "left" must not overtake the "viewing" sent before it.
    private val order = Mutex()
    private val _colleagues = MutableStateFlow<List<Presence>>(emptyList())
    val colleagues: StateFlow<List<Presence>> = _colleagues.asStateFlow()

    @Serializable
    private data class Row(
        @SerialName("conversation_id") val conversationId: String,
        @SerialName("user_id") val userId: String,
        val name: String,
        val state: String,
        @SerialName("age_ms") val ageMs: Long = 0,
    ) {
        fun toPresence(now: Long): Presence? {
            val state = PresenceState.entries.find { it.name.lowercase() == state } ?: return null
            return Presence(conversationId, userId, name, state, now - ageMs)
        }
    }

    /** Tells what we do in [conversationId], or only asks. The answer is what everyone else is doing. */
    suspend fun update(conversationId: String? = null, state: PresenceState? = null) {
        val account = AccountGuard.account.value ?: return
        try {
            val rows = order.withLock {
                withTimeout(5_000) {
                    SupabaseService.client.postgrest.rpc("whatsapp_presence_update", buildJsonObject {
                        put("p_conversation_id", conversationId)
                        put("p_state", state?.name?.lowercase())
                    }).decodeList<Row>()
                }
            }
            val now = System.currentTimeMillis()
            if (AccountGuard.account.value == account) _colleagues.value = rows.mapNotNull { it.toPresence(now) }
        } catch (_: kotlinx.coroutines.TimeoutCancellationException) {
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    /** Outlives the screen that is just closing. */
    fun leave(conversationId: String) {
        scope.launch { update(conversationId, PresenceState.LEFT) }
    }

    /** A row from realtime. */
    fun apply(record: JsonObject) {
        val row = runCatching { WhatsAppRepository.json.decodeFromJsonElement(Row.serializer(), record) }.getOrNull()
        val presence = row?.toPresence(System.currentTimeMillis()) ?: return
        _colleagues.update { list ->
            list.filter { it.userId != presence.userId || it.conversationId != presence.conversationId } + presence
        }
    }

    fun clear() {
        _colleagues.value = emptyList()
    }
}
