package xyz.vmflow.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import xyz.vmflow.R
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.InboxCounter

class VMflowMessagingService : FirebaseMessagingService() {
    // Not tied to the service: Android stops it right after the callback.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Deprecated("Deprecated in Java")
    override fun onNewToken(token: String) {
        scope.launch { PushRepository.register(token) }
    }

    /**
     * A direct push (with a `notification` block) only lands here while the
     * app is in the foreground. A relay push is data-only and always lands
     * here, also in the background: it is decrypted and shown by us.
     */
    override fun onMessageReceived(message: RemoteMessage) {
        if (message.data.containsKey("vmf_c")) {
            showRelayPush(message.data)
            return
        }
        if (AccountGuard.account.value == null) return
        NotificationCenter.show(message)
        if (message.data["type"] in setOf("whatsapp", "inbox")) scope.launch { InboxCounter.refresh() }
    }

    private fun showRelayPush(data: Map<String, String>) {
        // The binding is removed on sign-out: no binding, no push.
        val binding = RelayPush.binding?.takeIf { it.serverId == data["vmf_s"] } ?: return
        val channel = data["vmf_channel"] ?: "sales"
        val payload = runCatching { RelayPayload.parse(RelayCrypto.decrypt(data["vmf_c"].orEmpty(), binding.keys)) }.getOrNull()
        if (payload == null) {
            // Keys out of step (e.g. app data restored): say that something
            // came, and register afresh on the next start.
            RelayPush.invalidate()
            NotificationCenter.showPlain(
                channel,
                getString(R.string.push_relay_fallback_title),
                getString(R.string.push_relay_fallback_body),
                tag = data["vmf_group"] ?: "vmflow-relay",
                data = emptyMap(),
            )
            return
        }
        NotificationCenter.showPlain(channel, payload.title, payload.body, payload.tag ?: payload.data["message_id"], payload.data)
        if (payload.data["type"] in setOf("whatsapp", "inbox")) scope.launch { InboxCounter.refresh() }
    }
}
