package xyz.vmflow.ui.settings

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.viewmodel.compose.viewModel
import xyz.vmflow.R
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.NotificationSettings
import xyz.vmflow.push.PushRepository

/** Which event reaches this account over which channel; applies to every device and the web. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NotificationSettingsScreen(onNavigateBack: () -> Unit) {
    val account by AccountGuard.account.collectAsState()
    val viewModel: NotificationSettingsViewModel = viewModel(key = "notifications:$account")
    val state by viewModel.uiState.collectAsState()
    val context = LocalContext.current
    var allowed by remember { mutableStateOf(notificationsAllowed(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { allowed = notificationsAllowed(context) }

    val snackbar = remember { SnackbarHostState() }
    val message = state.message?.let { stringResource(it) }
    LaunchedEffect(state.message) {
        if (message != null) {
            snackbar.showSnackbar(message)
            viewModel.clearMessage()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.notif_title)) },
                navigationIcon = {
                    IconButton(onClick = onNavigateBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.action_back))
                    }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Column(
            modifier = Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                stringResource(R.string.notif_description),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (!state.loaded) {
                Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) {
                    if (state.loading) CircularProgressIndicator()
                    else TextButton(onClick = viewModel::load) { Text(stringResource(R.string.chat_load_again)) }
                }
            } else {
                Matrix(state, viewModel::toggle)
            }

            val push = state.channel("push")
            val email = state.channel("email")
            when {
                !PushRepository.isConfigured -> Note(stringResource(R.string.notif_push_not_in_build))
                push?.available == false -> Note(stringResource(R.string.notif_push_unavailable))
                !allowed -> {
                    Note(stringResource(R.string.notif_push_blocked))
                    OutlinedButton(onClick = { openNotificationSettings(context) }) {
                        Text(stringResource(R.string.notif_open_settings))
                    }
                }
            }
            when {
                email == null -> Unit
                email.configured == false -> Note(stringResource(R.string.notif_email_not_configured))
                email.address == null -> Note(stringResource(R.string.notif_email_no_address))
                else -> Note(stringResource(R.string.notif_email_goes_to, email.address))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (PushRepository.isConfigured && push?.available == true && allowed) {
                    OutlinedButton(onClick = { viewModel.test("push") }, enabled = !state.testing) {
                        Text(stringResource(R.string.notif_test_push))
                    }
                }
                if (email?.available == true) {
                    OutlinedButton(onClick = { viewModel.test("email") }, enabled = !state.testing) {
                        Text(stringResource(R.string.notif_test_email))
                    }
                }
            }
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Matrix(state: NotificationSettingsUiState, onToggle: (String, String, Boolean) -> Unit) {
    val cell = Modifier.width(64.dp)
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.widthIn(max = 640.dp),
    ) {
        Row(Modifier.padding(start = 16.dp, end = 8.dp, top = 12.dp, bottom = 4.dp)) {
            Text(stringResource(R.string.notif_event), Modifier.weight(1f), style = MaterialTheme.typography.labelLarge)
            NotificationSettings.CHANNELS.forEach {
                Text(stringResource(channelLabel(it)), cell, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
            }
        }
        NotificationSettings.EVENT_TYPES.forEach { type ->
            val (label, description) = eventText(type)
            HorizontalDivider()
            Row(
                Modifier.padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f).padding(end = 8.dp)) {
                    Text(stringResource(label), style = MaterialTheme.typography.bodyLarge)
                    Text(
                        stringResource(description),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                NotificationSettings.CHANNELS.forEach { channel ->
                    val available = state.channel(channel)?.available ?: (channel == "push")
                    val name = "${stringResource(label)}, ${stringResource(channelLabel(channel))}"
                    Box(cell, contentAlignment = Alignment.Center) {
                        Switch(
                            checked = available && NotificationSettings.isEnabled(state.rows, type, channel),
                            onCheckedChange = { onToggle(type, channel, it) },
                            enabled = available,
                            modifier = Modifier.semantics { contentDescription = name },
                        )
                    }
                }
            }
        }
    }
}

@StringRes
private fun channelLabel(channel: String): Int =
    if (channel == "email") R.string.notif_channel_email else R.string.notif_channel_push

private fun eventText(type: String): Pair<Int, Int> = when (type) {
    "sale" -> R.string.notif_sale to R.string.notif_sale_desc
    "low_stock" -> R.string.notif_low_stock to R.string.notif_low_stock_desc
    "machine_offline" -> R.string.notif_machine_offline to R.string.notif_machine_offline_desc
    "machine_online" -> R.string.notif_machine_online to R.string.notif_machine_online_desc
    "ota_failed" -> R.string.notif_ota_failed to R.string.notif_ota_failed_desc
    "whatsapp" -> R.string.notif_whatsapp to R.string.notif_whatsapp_desc
    "inbox" -> R.string.notif_inbox to R.string.notif_inbox_desc
    else -> R.string.notif_new_deals to R.string.notif_new_deals_desc
}
