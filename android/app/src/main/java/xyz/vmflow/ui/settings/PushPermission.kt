package xyz.vmflow.ui.settings

import android.Manifest
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.core.app.NotificationManagerCompat
import xyz.vmflow.R
import xyz.vmflow.push.PushRepository

fun notificationsAllowed(context: Context): Boolean = NotificationManagerCompat.from(context).areNotificationsEnabled()

/** The app's page in Android's settings: the only way once the permission was refused for good. */
fun openNotificationSettings(context: Context) {
    runCatching {
        context.startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName),
        )
    }
}

/**
 * Explains once, after the first sign-in, what notifications are for, then
 * asks. Android asks only twice at most, so an unexplained question is wasted.
 */
@Composable
fun PushPermissionPrompt() {
    val context = LocalContext.current
    var show by remember {
        mutableStateOf(
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && PushRepository.isConfigured &&
                !PushRepository.asked && !notificationsAllowed(context),
        )
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    if (!show) return

    fun answered() {
        show = false
        PushRepository.asked = true
    }
    AlertDialog(
        onDismissRequest = ::answered,
        title = { Text(stringResource(R.string.push_ask_title)) },
        text = { Text(stringResource(R.string.push_ask_text)) },
        confirmButton = {
            TextButton(onClick = {
                answered()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                }
            }) { Text(stringResource(R.string.push_ask_allow)) }
        },
        dismissButton = { TextButton(onClick = ::answered) { Text(stringResource(R.string.push_ask_later)) } },
    )
}
