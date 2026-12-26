package xyz.vmflow.data

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import xyz.vmflow.models.WhatsAppMessage
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * Hands messages over to the server. Lives longer than the chat screen, so an
 * upload goes on when the user leaves the chat.
 *
 * Every attempt uses the message's one client_id: whatever got lost on the
 * way, the customer never receives it twice.
 */
object WhatsAppSender {
    const val NEWER_REPLY = "newer_reply"

    private val job = SupervisorJob()
    private val scope = CoroutineScope(job + Dispatchers.IO)
    private val store get() = ChatStoreHolder.instance

    /**
     * Texts of a chat go out one after the other, in the order written. Files
     * have their own queue: a long upload must not hold up a text, and the
     * server sends files on its own time anyway.
     */
    private val queues = ConcurrentHashMap<String, Mutex>()

    private val _active = MutableStateFlow<Set<String>>(emptySet())

    /** Client ids being sent right now; every other unsent message waits for a tap. */
    val active: StateFlow<Set<String>> = _active.asStateFlow()

    private val _booked = MutableSharedFlow<WhatsAppMessage>(extraBufferCapacity = 64)

    /** The server's row for a message that just went through. */
    val booked: SharedFlow<WhatsAppMessage> = _booked.asSharedFlow()

    fun send(message: OutgoingMessage) {
        store.add(message)
        deliver(message.clientId)
    }

    fun resend(clientId: String) {
        // Never past a colleague's reply without the user's word ([sendAnyway]).
        if (store.find(clientId)?.error == NEWER_REPLY) return
        store.setError(clientId, null)
        deliver(clientId)
    }

    fun sendAnyway(clientId: String) {
        store.acceptNewerReply(clientId)
        deliver(clientId)
    }

    /** Sends what waited, when the phone gets a connection. */
    fun start(context: Context) {
        context.getSystemService(ConnectivityManager::class.java)
            .registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = sendWaiting()
            })
    }

    fun sendWaiting() {
        if (AccountGuard.account.value == null) return
        val now = System.currentTimeMillis()
        store.state.value.outgoing.filter { it.mayGoOutAlone(now) }.forEach { deliver(it.clientId) }
    }

    /** The server has these, no matter how we found out. */
    fun confirm(clientIds: Set<String>) {
        store.remove(clientIds).forEach { it.file?.let { name -> File(ChatFiles.outgoing, name).delete() } }
    }

    fun discard(clientId: String) = confirm(setOf(clientId))

    fun cancelAll() {
        job.cancelChildren()
        _active.value = emptySet()
    }

    private fun deliver(clientId: String) {
        if (clientId in _active.value) return
        _active.update { it + clientId }
        scope.launch {
            try {
                val message = store.find(clientId) ?: return@launch
                queues.getOrPut("${message.conversationId}:${message.file != null}") { Mutex() }.withLock {
                    attempt(clientId)
                }
            } finally {
                _active.update { it - clientId }
            }
        }
    }

    private suspend fun attempt(clientId: String) {
        for (pause in listOf(2_000L, 5_000L, null)) {
            val message = store.find(clientId) ?: return
            try {
                val path = message.file?.let { name ->
                    val file = File(ChatFiles.outgoing, name)
                    if (!file.exists()) throw WhatsAppException("file_not_found")
                    val company = AuthRepository.fetchOrganization().getOrThrow().organization?.id
                        ?: throw WhatsAppException("forbidden")
                    WhatsAppLogic.uploadPath(company, clientId, message.fileName ?: name).also {
                        WhatsAppRepository.upload(it, file, message.mimeType)
                    }
                }
                val row = WhatsAppRepository.send(message, path)
                _booked.emit(row)
                confirm(setOf(clientId))
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: WhatsAppException) {
                store.setError(clientId, e.code, e.reply)
                return
            } catch (_: Exception) {
                if (pause != null) delay(pause)
            }
        }
    }
}
