package xyz.vmflow.data

import io.github.jan.supabase.annotations.SupabaseInternal
import io.github.jan.supabase.realtime.RealtimeMessage
import io.github.jan.supabase.realtime.websocket.RealtimeWebsocket
import io.github.jan.supabase.realtime.websocket.RealtimeWebsocketFactory
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.io.IOException

/**
 * Supabase realtime over OkHttp. The app's Ktor engine (HttpURLConnection)
 * cannot open WebSockets, and OkHttp is on board anyway through Coil.
 */
@OptIn(SupabaseInternal::class)
class OkHttpRealtimeSocketFactory : RealtimeWebsocketFactory {
    private val http by lazy { OkHttpClient() }

    override suspend fun create(url: String): RealtimeWebsocket = OkHttpRealtimeSocket().also { it.open(http, url) }
}

@OptIn(SupabaseInternal::class)
private class OkHttpRealtimeSocket : RealtimeWebsocket {
    private val json = Json { ignoreUnknownKeys = true }
    private val incoming = Channel<String>(Channel.UNLIMITED)
    private val opened = CompletableDeferred<Unit>()
    private val closed = CompletableDeferred<Unit>()
    private lateinit var socket: WebSocket

    suspend fun open(http: OkHttpClient, url: String) {
        socket = http.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                opened.complete(Unit)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                incoming.trySend(text)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
                end(IOException("realtime closed ($code)"))
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) =
                end(IOException("realtime failed", t))
        })
        opened.await()
    }

    private fun end(cause: IOException) {
        opened.completeExceptionally(cause)
        incoming.close(cause)
        closed.complete(Unit)
    }

    // Stays true after a drop: only a throwing receive() makes the SDK reconnect.
    override val hasIncomingMessages: Boolean get() = true

    override suspend fun receive(): RealtimeMessage {
        while (true) {
            val text = incoming.receive()
            // Never let the parser's exception out: it quotes the message, and the SDK logs it.
            runCatching { json.decodeFromString<RealtimeMessage>(text) }.onSuccess { return it }
        }
    }

    override suspend fun send(message: RealtimeMessage) {
        // Not thrown: the SDK would log the message, and a join carries the access token.
        if (!socket.send(json.encodeToString(message))) end(IOException("realtime not connected"))
    }

    override suspend fun blockUntilDisconnect() = closed.await()

    override fun disconnect() {
        socket.cancel()
        end(IOException("realtime disconnected"))
    }
}
