package xyz.vmflow.data

import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.launch
import xyz.vmflow.push.NotificationCenter
import xyz.vmflow.push.PushNavigator
import xyz.vmflow.push.PushRepository
import xyz.vmflow.ui.inbox.chat.ChatImages
import xyz.vmflow.ui.inbox.chat.VoicePlayer

/**
 * Keeps one account's customer data away from the next one. Several companies
 * share a server, and one phone may be used with several accounts and servers.
 */
object AccountGuard {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _account = MutableStateFlow<String?>(null)

    /** `server|user` of the session, null while signed out. */
    val account: StateFlow<String?> = _account.asStateFlow()

    @OptIn(ExperimentalCoroutinesApi::class)
    fun start() {
        scope.launch {
            SupabaseService.clientFlow.flatMapLatest { it.auth.sessionStatus }.collect { status ->
                when (status) {
                    is SessionStatus.Authenticated -> status.session.user?.id?.let(::signedIn)
                    is SessionStatus.NotAuthenticated -> signedOut()
                    // A failed refresh is a bad connection, not a sign-out: keep drafts.
                    else -> Unit
                }
            }
        }
    }

    private fun signedIn(userId: String) {
        val key = "${ServerStoreHolder.instance.selectedServer.value.sanitizedUrl}|$userId"
        if (_account.value == key) return
        // Also catches a different account after a restart.
        if (ChatStoreHolder.instance.state.value.account != key) wipe(key)
        _account.value = key
        WhatsAppSender.sendWaiting()
        scope.launch { PushRepository.register() }
    }

    private fun signedOut() {
        _account.value = null
        wipe(null)
        scope.launch { PushRepository.dropToken() }
    }

    /** Everything chat related that is on the phone or in memory. */
    fun wipe(nextAccount: String?) {
        WhatsAppSender.cancelAll()
        ChatStoreHolder.instance.switchAccount(nextAccount)
        WhatsAppRepository.forgetUrls()
        WhatsAppPresence.clear()
        InboxCounter.reset()
        PushNavigator.clear()
        NotificationCenter.cancelAll()
        VoicePlayer.stop()
        ChatImages.clear()
        ChatFiles.wipe()
    }
}
