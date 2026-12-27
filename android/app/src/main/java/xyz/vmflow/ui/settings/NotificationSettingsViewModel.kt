package xyz.vmflow.ui.settings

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
import xyz.vmflow.data.NotificationChannelInfo
import xyz.vmflow.data.NotificationSetting
import xyz.vmflow.data.NotificationSettings
import xyz.vmflow.data.NotificationSettingsDataSource
import xyz.vmflow.data.NotificationSettingsRepository

data class NotificationSettingsUiState(
    val loading: Boolean = true,
    /** Without the stored rows a switch would show, and save, something wrong. */
    val loaded: Boolean = false,
    val rows: List<NotificationSetting> = emptyList(),
    /** Null = the server did not answer. */
    val channels: List<NotificationChannelInfo>? = null,
    val testing: Boolean = false,
    @StringRes val message: Int? = null,
) {
    fun channel(key: String): NotificationChannelInfo? = channels?.find { it.key == key }
}

/** Without Android, so it can be unit-tested. */
internal class NotificationSettingsEngine(private val source: NotificationSettingsDataSource) {
    private val _uiState = MutableStateFlow(NotificationSettingsUiState())
    val uiState: StateFlow<NotificationSettingsUiState> = _uiState.asStateFlow()

    suspend fun load() {
        _uiState.update { it.copy(loading = true) }
        attempt({ _uiState.update { it.copy(message = R.string.notif_error_load) } }) {
            val rows = source.load()
            _uiState.update { it.copy(rows = rows, loaded = true) }
        }
        attempt({}) {
            val channels = source.channels()
            _uiState.update { it.copy(channels = channels) }
        }
        _uiState.update { it.copy(loading = false) }
    }

    suspend fun toggle(type: String, channel: String, enabled: Boolean) {
        val before = NotificationSettings.isEnabled(_uiState.value.rows, type, channel)
        fun show(value: Boolean) =
            _uiState.update { it.copy(rows = NotificationSettings.with(it.rows, type, channel, value)) }
        show(enabled)
        attempt({
            show(before)
            _uiState.update { it.copy(message = R.string.notif_error_save) }
        }) { source.save(type, channel, enabled) }
    }

    suspend fun test(channel: String) {
        _uiState.update { it.copy(testing = true) }
        attempt({ _uiState.update { it.copy(message = R.string.notif_test_failed) } }) {
            if (channel == "email") source.sendTestEmail() else source.sendTestPush()
            _uiState.update { it.copy(message = R.string.notif_test_sent) }
        }
        _uiState.update { it.copy(testing = false) }
    }

    fun clearMessage() = _uiState.update { it.copy(message = null) }

    private suspend fun attempt(onError: () -> Unit, block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            onError()
        }
    }
}

class NotificationSettingsViewModel : ViewModel() {
    private val engine = NotificationSettingsEngine(NotificationSettingsRepository)
    val uiState: StateFlow<NotificationSettingsUiState> = engine.uiState

    init {
        load()
    }

    fun load() {
        viewModelScope.launch { engine.load() }
    }

    fun toggle(type: String, channel: String, enabled: Boolean) {
        viewModelScope.launch { engine.toggle(type, channel, enabled) }
    }

    fun test(channel: String) {
        viewModelScope.launch { engine.test(channel) }
    }

    fun clearMessage() = engine.clearMessage()
}
