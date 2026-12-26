package xyz.vmflow.ui.inbox.chat

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.github.jan.supabase.exceptions.RestException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.ChatStoreHolder
import xyz.vmflow.data.ConversationFilter
import xyz.vmflow.data.InboxCounter
import xyz.vmflow.data.MachineRepository
import xyz.vmflow.data.WhatsAppEvent
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppPresence
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.data.WhatsAppSender
import xyz.vmflow.models.WhatsAppConversation

data class MachineName(val id: String, val name: String)

data class ConversationsUiState(
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val failed: Boolean = false,
    val conversations: List<WhatsAppConversation> = emptyList(),
    /** Ids of the numbers that can send. */
    val enabledChannels: Set<String>? = null,
    val machines: List<MachineName> = emptyList(),
    val filter: ConversationFilter = ConversationFilter.OPEN,
    val query: String = "",
) {
    val visible: List<WhatsAppConversation>
        get() = WhatsAppLogic.filterConversations(conversations, filter, query)
    val machineNames: Map<String, String> get() = machines.associate { it.id to it.name }
}

/** Keeps [WhatsAppPresence] current between two questions to the server. */
internal suspend fun followPresence() {
    WhatsAppRepository.presenceEvents.collect { if (it is WhatsAppEvent.Row) WhatsAppPresence.apply(it.record) }
}

class ConversationsViewModel : ViewModel() {
    private val store = ChatStoreHolder.instance
    private val _uiState = MutableStateFlow(ConversationsUiState())
    val uiState: StateFlow<ConversationsUiState> = _uiState.asStateFlow()

    /** Whether the company uses WhatsApp at all; without it the inbox looks as if the feature did not exist. */
    val available: StateFlow<Boolean> = store.state.map { it.whatsApp }
        .stateIn(viewModelScope, SharingStarted.Eagerly, store.state.value.whatsApp)

    val drafts: StateFlow<Map<String, String>> = store.state.map { it.drafts }
        .stateIn(viewModelScope, SharingStarted.Eagerly, store.state.value.drafts)

    init {
        viewModelScope.launch {
            val own = AccountGuard.account.first { it != null }
            AccountGuard.account.first { it != own }
            _uiState.value = ConversationsUiState()
        }
    }

    /** While the inbox is visible. Realtime misses everything before, so it starts with a reload. */
    suspend fun live(): Unit = coroutineScope {
        launch { load() }
        launch {
            while (true) {
                WhatsAppPresence.update()
                delay(WhatsAppLogic.PRESENCE_BEAT_MS)
            }
        }
        launch { followPresence() }
        WhatsAppRepository.events.collect { event ->
            when (event) {
                WhatsAppEvent.Connected -> {
                    // The server may have been away while the phone was online.
                    WhatsAppSender.sendWaiting()
                    launch { load() }
                }
                is WhatsAppEvent.Row -> if (event.table == WhatsAppRepository.CONVERSATIONS) apply(event)
                is WhatsAppEvent.Gone -> if (event.table == WhatsAppRepository.CONVERSATIONS) {
                    _uiState.update { s -> s.copy(conversations = s.conversations.filter { it.id != event.id }) }
                }
            }
        }
    }

    /** Chats with a message that never left this phone and waits for the user. */
    val unsent: StateFlow<Set<String>> = combine(store.state, WhatsAppSender.active) { state, active ->
        state.outgoing.filter { it.clientId !in active }.mapTo(HashSet()) { it.conversationId }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptySet())

    private suspend fun apply(event: WhatsAppEvent.Row) {
        val row = runCatching {
            WhatsAppRepository.json.decodeFromJsonElement(WhatsAppConversation.serializer(), event.record)
        }.getOrNull() ?: return
        _uiState.update { s -> s.copy(conversations = s.conversations.filter { it.id != row.id } + row) }
        store.setWhatsApp(true)
        InboxCounter.refresh()
    }

    fun refresh() {
        viewModelScope.launch {
            _uiState.update { it.copy(refreshing = true) }
            load()
            _uiState.update { it.copy(refreshing = false) }
        }
    }

    /** Also answers whether there is WhatsApp at all ([available]). */
    suspend fun load() {
        val account = AccountGuard.account.value
        try {
            val channels = WhatsAppRepository.channels()
            val conversations = WhatsAppRepository.conversations()
            if (AccountGuard.account.value != account) return
            store.setWhatsApp(channels.any { it.enabled } || conversations.isNotEmpty())
            _uiState.update {
                it.copy(
                    loading = false,
                    failed = false,
                    conversations = conversations,
                    enabledChannels = channels.filter { c -> c.enabled }.mapTo(HashSet()) { c -> c.id },
                )
            }
            if (conversations.isNotEmpty() || channels.isNotEmpty()) {
                MachineRepository.fetchMachines().onSuccess { list ->
                    val machines = list.map { MachineName(it.id, it.name ?: "") }.sortedBy { it.name.lowercase() }
                    _uiState.update { it.copy(machines = machines) }
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // 404 = a server without WhatsApp. Anything else says nothing about it.
            if (e is RestException && e.statusCode == 404) store.setWhatsApp(false)
            _uiState.update { it.copy(loading = false, failed = true) }
        }
    }

    /** A tapped WhatsApp notification proves it. */
    fun openedFromPush() = store.setWhatsApp(true)

    /** Shown at once; realtime (or the next load) has the final word. */
    fun setMarkedUnread(id: String, marked: Boolean) = change(id, { it.copy(markedUnread = marked) }) {
        WhatsAppRepository.setMarkedUnread(id, marked)
    }

    fun toggleDone(c: WhatsAppConversation) {
        val status = if (c.status == "done") "open" else "done"
        change(c.id, { it.copy(status = status) }) { WhatsAppRepository.updateConversation(c.id, status) }
    }

    private fun change(id: String, local: (WhatsAppConversation) -> WhatsAppConversation, remote: suspend () -> Unit) {
        val before = _uiState.value.conversations.firstOrNull { it.id == id } ?: return
        _uiState.update { s -> s.copy(conversations = s.conversations.map { if (it.id == id) local(it) else it }) }
        viewModelScope.launch {
            try {
                remote()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _uiState.update { s -> s.copy(conversations = s.conversations.map { if (it.id == id) before else it }) }
            }
        }
    }

    fun setFilter(filter: ConversationFilter) = _uiState.update { it.copy(filter = filter) }
    fun setQuery(query: String) = _uiState.update { it.copy(query = query) }
}
