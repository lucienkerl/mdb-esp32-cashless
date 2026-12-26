package xyz.vmflow.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.InboxCounter

class VMflowMessagingService : FirebaseMessagingService() {
    // Not tied to the service: Android stops it right after the callback.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Deprecated("Deprecated in Java")
    override fun onNewToken(token: String) {
        scope.launch { PushRepository.register(token) }
    }

    /** Only called while the app is in the foreground; the server always sends a `notification` block. */
    override fun onMessageReceived(message: RemoteMessage) {
        if (AccountGuard.account.value == null) return
        NotificationCenter.show(message)
        if (message.data["type"] in setOf("whatsapp", "inbox")) scope.launch { InboxCounter.refresh() }
    }
}
