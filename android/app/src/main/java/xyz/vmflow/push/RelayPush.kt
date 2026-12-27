package xyz.vmflow.push

import android.content.Context
import androidx.core.content.edit
import io.github.jan.supabase.functions.functions
import io.ktor.client.statement.bodyAsText
import io.ktor.http.HttpMethod
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import xyz.vmflow.VMflowApp
import xyz.vmflow.data.SupabaseService
import java.net.HttpURLConnection
import java.net.URL

/**
 * Push through the VMflow Push Relay, for servers without their own Firebase
 * key (docs/push-relay.md). The phone registers its token with the relay,
 * gets a device id back and gives its VMflow server only that id plus the
 * keys the server encrypts each push with. The relay sends data-only pushes
 * (`vmf_*` fields) that [VMflowMessagingService] decrypts and shows.
 */
object RelayPush {
    @Serializable
    data class Binding(
        val owner: String,
        val relayUrl: String,
        val serverId: String,
        val deviceId: String,
        val deviceSecret: String,
        val token: String,
        val keys: RelayCrypto.Keys,
    )

    @Serializable
    private data class NativeAnswer(val native: Native? = null) {
        @Serializable
        data class Native(val android: String = "direct", val relay: Relay? = null)

        @Serializable
        data class Relay(val url: String, val server_id: String)
    }

    @Serializable
    private data class Registered(val device_id: String, val device_secret: String)

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val prefs get() = VMflowApp.instance.getSharedPreferences("vmflow_push_relay", Context.MODE_PRIVATE)

    /** This phone's binding, if it currently gets its pushes through the relay. */
    var binding: Binding?
        get() = prefs.getString("binding", null)?.let { runCatching { json.decodeFromString<Binding>(it) }.getOrNull() }
        private set(value) = prefs.edit {
            if (value == null) remove("binding") else putString("binding", json.encodeToString(value))
        }

    /** How the signed-in server wants Android pushes: null = directly with the token (or unknown). */
    suspend fun relayOfServer(): Pair<String, String>? {
        val answer = runCatching {
            SupabaseService.client.functions.invoke("notification-channels") { method = HttpMethod.Get }.bodyAsText()
        }.getOrNull() ?: return null
        val native = runCatching { json.decodeFromString<NativeAnswer>(answer).native }.getOrNull() ?: return null
        val relay = native.relay ?: return null
        return if (native.android == "relay") relay.url.trimEnd('/') to relay.server_id else null
    }

    /**
     * Makes sure the relay knows this token for [serverId] and returns the
     * binding. Reuses the stored one when it is for the same owner, server
     * and token; otherwise the old one is removed first.
     */
    suspend fun ensureBinding(owner: String, relayUrl: String, serverId: String, token: String): Binding {
        binding?.let { b ->
            if (b.owner == owner && b.relayUrl == relayUrl && b.serverId == serverId) {
                if (b.token == token) return b
                // New Firebase token: same binding, new token.
                val (status, _) = request("PUT", "$relayUrl/v1/devices/${b.deviceId}",
                    """{"device_secret":${Json.encodeToString(b.deviceSecret)},"token":${Json.encodeToString(token)}}""")
                if (status in 200..299) return b.copy(token = token).also { binding = it }
            }
            forget()
        }
        val body = """{"server_id":${Json.encodeToString(serverId)},"platform":"android","token":${Json.encodeToString(token)},"bundle_id":${Json.encodeToString(VMflowApp.instance.packageName)}}"""
        val (status, answer) = request("POST", "$relayUrl/v1/devices", body)
        check(status == 201 || status == 200) { "relay answered $status" }
        val registered = json.decodeFromString<Registered>(answer)
        return Binding(owner, relayUrl, serverId, registered.device_id, registered.device_secret, token, RelayCrypto.generateKeys())
            .also { binding = it }
    }

    /**
     * Tells the relay which binding of this token is still wanted; every other
     * one (an earlier server, an earlier account) is deleted there, so a phone
     * never keeps getting pushes from a server it left (docs/push-relay.md).
     */
    suspend fun sync(relayUrl: String, token: String, keep: Binding?) {
        val keepJson = keep?.let { """[{"device_id":${Json.encodeToString(it.deviceId)},"device_secret":${Json.encodeToString(it.deviceSecret)}}]""" } ?: "[]"
        request("POST", "$relayUrl/v1/devices/sync",
            """{"platform":"android","token":${Json.encodeToString(token)},"keep":$keepJson}""")
    }

    /** Signs this phone off at the relay (best effort) and forgets the binding. */
    suspend fun forget() {
        val b = binding ?: return
        binding = null
        runCatching { request("DELETE", "${b.relayUrl}/v1/devices/${b.deviceId}", null, b.deviceSecret) }
    }

    /** A push this phone could not read: the next start registers afresh. */
    fun invalidate() {
        binding = null
    }

    private suspend fun request(method: String, url: String, body: String?, secret: String? = null): Pair<Int, String> =
        withContext(Dispatchers.IO) {
            val connection = URL(url).openConnection() as HttpURLConnection
            try {
                connection.requestMethod = method
                connection.connectTimeout = 10_000
                connection.readTimeout = 15_000
                connection.setRequestProperty("Content-Type", "application/json")
                secret?.let { connection.setRequestProperty("X-Device-Secret", it) }
                if (body != null) {
                    connection.doOutput = true
                    connection.outputStream.use { it.write(body.toByteArray()) }
                }
                val status = connection.responseCode
                val text = (if (status < 400) connection.inputStream else connection.errorStream)
                    ?.bufferedReader()?.use { it.readText() }.orEmpty()
                status to text
            } finally {
                connection.disconnect()
            }
        }
}
