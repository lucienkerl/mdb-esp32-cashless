package xyz.vmflow.ui.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import xyz.vmflow.R
import xyz.vmflow.data.AuthRepository
import xyz.vmflow.data.DeleteAccountOutcome

/**
 * In-app account deletion, required by Google Play (and by Apple, where iOS's
 * DeleteAccountSheet does the same). Two stages, both driven by the server:
 * a plain confirmation, and — only when the server answers that the caller is
 * the company's last admin — typing the company name, because then the whole
 * company and its data go too.
 */
@Composable
fun DeleteAccountDialog(
    companyName: String?,
    onDeleted: () -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var needsCompanyName by remember { mutableStateOf(false) }
    var typedName by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val failedText = stringResource(R.string.delete_account_failed)
    val mismatchText = stringResource(R.string.delete_account_name_mismatch)

    fun submit() {
        busy = true
        error = null
        scope.launch {
            when (val outcome = AuthRepository.deleteAccount(if (needsCompanyName) typedName.trim() else null)) {
                is DeleteAccountOutcome.Deleted -> onDeleted()
                DeleteAccountOutcome.CompanyNameRequired -> {
                    if (needsCompanyName) error = mismatchText
                    needsCompanyName = true
                }
                is DeleteAccountOutcome.Failed -> error = listOfNotNull(failedText, outcome.message).joinToString(" ")
            }
            busy = false
        }
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = {
            Text(stringResource(if (needsCompanyName) R.string.delete_account_last_admin_title else R.string.delete_account_title))
        },
        text = {
            Column {
                if (needsCompanyName) {
                    Text(stringResource(R.string.delete_account_last_admin_body, companyName ?: ""))
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.delete_account_type_name), style = MaterialTheme.typography.labelLarge)
                    OutlinedTextField(
                        value = typedName,
                        onValueChange = { typedName = it },
                        singleLine = true,
                        placeholder = companyName?.let { { Text(it) } },
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    Text(stringResource(R.string.delete_account_body))
                }
                error?.let {
                    Spacer(Modifier.height(8.dp))
                    Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = ::submit,
                enabled = !busy && (!needsCompanyName || typedName.isNotBlank()),
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) {
                if (busy) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                } else {
                    Text(stringResource(if (needsCompanyName) R.string.delete_account_confirm_company else R.string.delete_account_confirm))
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) { Text(stringResource(R.string.action_cancel)) }
        },
    )
}
