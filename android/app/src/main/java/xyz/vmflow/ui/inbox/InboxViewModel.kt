package xyz.vmflow.ui.inbox

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import xyz.vmflow.R
import xyz.vmflow.data.InboxCounter
import xyz.vmflow.data.InboxDataSource
import xyz.vmflow.data.InboxLogic
import xyz.vmflow.data.InboxRepository
import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.InboxStatus

data class InboxUiState(
    val isLoading: Boolean = false,
    val items: List<InboxItem> = emptyList(),
    val kind: InboxKind? = null,
    val onlyOpen: Boolean = true,
    /** Only admins may change entries, as on the web and in the database's rules. */
    val isAdmin: Boolean = false,
    /** [InboxItem.key] of the entry being changed. */
    val updating: String? = null,
    @StringRes val error: Int? = null,
) {
    val visible: List<InboxItem> get() = InboxLogic.filter(items, kind, onlyOpen)
}

/** State machine of the reports list, without Android so it can be unit-tested. */
internal class InboxEngine(private val source: InboxDataSource) {
    private val _uiState = MutableStateFlow(InboxUiState())
    val uiState: StateFlow<InboxUiState> = _uiState.asStateFlow()

    suspend fun load() {
        _uiState.update { it.copy(isLoading = true) }
        attempt(R.string.inbox_error_load) {
            val items = source.load()
            _uiState.update { it.copy(items = items) }
            val admin = source.isAdmin()
            _uiState.update { it.copy(isAdmin = admin) }
        }
        _uiState.update { it.copy(isLoading = false) }
    }

    suspend fun setStatus(item: InboxItem, status: InboxStatus) = change(item) {
        source.setStatus(item, status)
        _uiState.update { s -> s.copy(items = s.items.map { if (it.key == item.key) it.copy(status = status) else it }) }
    }

    suspend fun delete(item: InboxItem) = change(item) {
        source.delete(item)
        _uiState.update { s -> s.copy(items = s.items.filter { it.key != item.key }) }
    }

    private suspend fun change(item: InboxItem, block: suspend () -> Unit) {
        val state = _uiState.value
        if (!state.isAdmin || state.updating != null) return
        _uiState.update { it.copy(updating = item.key) }
        attempt(R.string.inbox_error_change, block)
        _uiState.update { it.copy(updating = null) }
    }

    private suspend fun attempt(@StringRes error: Int, block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            _uiState.update { it.copy(error = error) }
        }
    }

    fun setKind(kind: InboxKind?) = _uiState.update { it.copy(kind = kind) }
    fun setOnlyOpen(onlyOpen: Boolean) = _uiState.update { it.copy(onlyOpen = onlyOpen) }
    fun clearError() = _uiState.update { it.copy(error = null) }
}

class InboxViewModel @JvmOverloads constructor(source: InboxDataSource = InboxRepository) : ViewModel() {
    private val engine = InboxEngine(source)
    val uiState: StateFlow<InboxUiState> = engine.uiState

    fun load() = run { engine.load() }
    fun setStatus(item: InboxItem, status: InboxStatus) = run { engine.setStatus(item, status) }
    fun delete(item: InboxItem) = run { engine.delete(item) }
    fun setKind(kind: InboxKind?) = engine.setKind(kind)
    fun setOnlyOpen(onlyOpen: Boolean) = engine.setOnlyOpen(onlyOpen)
    fun clearError() = engine.clearError()

    private fun run(block: suspend () -> Unit) {
        viewModelScope.launch {
            block()
            InboxCounter.refresh()
        }
    }
}
