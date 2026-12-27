package xyz.vmflow.push

import android.content.Context
import androidx.core.content.edit
import com.google.android.gms.tasks.Task
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import io.github.jan.supabase.functions.functions
import io.ktor.client.request.setBody
import io.ktor.http.ContentType
import io.ktor.http.HttpMethod
import io.ktor.http.contentType
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import xyz.vmflow.BuildConfig
import xyz.vmflow.VMflowApp
import xyz.vmflow.data.AuthRepository
import xyz.vmflow.data.ServerStoreHolder
import xyz.vmflow.data.SupabaseService
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * This phone's push token. Firebase is set up in code from the build's values;
 * a build without them has no push and works like before.
 */
// Firebase now prefers register(), which hands out an installation id; our
// server sends to the classic token.
@Suppress("DEPRECATION")
object PushRepository {
    /**
     * Push types beyond the original ones that this app can show and open.
     * Sent with every registration; the server sends a newer type only to
     * phones that list it (functions/_shared/push-capabilities.ts).
     */
    val PUSH_CAPABILITIES = listOf("whatsapp", "ota_failed")

    private val prefs get() = VMflowApp.instance.getSharedPreferences("vmflow_push", Context.MODE_PRIVATE)

    var isConfigured = false
        private set

    /** Whether the user has been asked for the notification permission. */
    var asked: Boolean
        get() = prefs.getBoolean("asked", false)
        set(value) = prefs.edit { putBoolean("asked", value) }

    fun init(context: Context) {
        if (listOf(
                BuildConfig.FIREBASE_PROJECT_ID, BuildConfig.FIREBASE_APPLICATION_ID,
                BuildConfig.FIREBASE_API_KEY, BuildConfig.FIREBASE_SENDER_ID,
            ).any { it.isBlank() }
        ) {
            return
        }
        // Mistyped values must cost push, not the whole app.
        isConfigured = runCatching {
            FirebaseApp.initializeApp(
                context,
                FirebaseOptions.Builder()
                    .setProjectId(BuildConfig.FIREBASE_PROJECT_ID)
                    .setApplicationId(BuildConfig.FIREBASE_APPLICATION_ID)
                    .setApiKey(BuildConfig.FIREBASE_API_KEY)
                    .setGcmSenderId(BuildConfig.FIREBASE_SENDER_ID)
                    .build(),
            )
        }.isSuccess
    }

    /** Tells the server which phone to reach. Repeated on every start, in case it forgot. */
    suspend fun register(newToken: String? = null) = quietly {
        if (!isConfigured || !AuthRepository.isLoggedIn) return@quietly
        val token = newToken ?: FirebaseMessaging.getInstance().token.await()
        prefs.edit { putBoolean("has_token", true) }
        val relay = RelayPush.relayOfServer()
        if (relay != null) {
            // The server has no Firebase key of its own: through the relay.
            val owner = "${ServerStoreHolder.instance.selectedServer.value.sanitizedUrl}|${AuthRepository.currentUserId}"
            val binding = RelayPush.ensureBinding(owner, relay.first, relay.second, token)
            callRelay(HttpMethod.Post, binding)
            RelayPush.sync(binding.relayUrl, token, binding)
        } else {
            RelayPush.binding?.let { old ->
                RelayPush.forget()
                RelayPush.sync(old.relayUrl, token, null)
            }
            call(HttpMethod.Post, token)
        }
    }

    /** Before signing out: afterwards the server no longer accepts it. */
    suspend fun unregister() = quietly {
        if (!isConfigured || !AuthRepository.isLoggedIn) return@quietly
        withTimeout(5_000) {
            val binding = RelayPush.binding
            if (binding != null) {
                callRelay(HttpMethod.Delete, binding)
                RelayPush.forget()
            } else {
                call(HttpMethod.Delete, FirebaseMessaging.getInstance().token.await())
            }
        }
    }

    /**
     * Makes Firebase forget this phone's token. That also holds when the
     * server could not be told, so a signed-out phone never keeps getting
     * customer messages. Tried again on the next start if offline.
     */
    suspend fun dropToken() = quietly {
        if (!isConfigured || !prefs.getBoolean("has_token", false)) return@quietly
        // No relay binding of this token may outlive the sign-out either.
        RelayPush.binding?.let { old ->
            runCatching { RelayPush.sync(old.relayUrl, old.token, null) }
            RelayPush.forget()
        }
        FirebaseMessaging.getInstance().deleteToken().await()
        prefs.edit { putBoolean("has_token", false) }
        // Someone signed in meanwhile and may have registered the deleted token.
        if (AuthRepository.isLoggedIn) register()
    }

    private suspend fun call(method: HttpMethod, token: String) {
        SupabaseService.client.functions.invoke("register-push") {
            this.method = method
            contentType(ContentType.Application.Json)
            setBody(
                buildJsonObject {
                    put("fcm_token", token)
                    put("platform", "android")
                    putJsonArray("capabilities") { PUSH_CAPABILITIES.forEach { add(it) } }
                }.toString(),
            )
        }
    }

    private suspend fun callRelay(method: HttpMethod, binding: RelayPush.Binding) {
        SupabaseService.client.functions.invoke("register-push") {
            this.method = method
            contentType(ContentType.Application.Json)
            setBody(
                buildJsonObject {
                    put("relay_device_id", binding.deviceId)
                    put("platform", "android")
                    put("bundle_id", VMflowApp.instance.packageName)
                    putJsonObject("keys") {
                        put("p256dh", binding.keys.p256dh)
                        put("auth", binding.keys.auth)
                    }
                    putJsonArray("capabilities") { PUSH_CAPABILITIES.forEach { add(it) } }
                }.toString(),
            )
        }
    }

    private suspend fun quietly(block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            if (e !is kotlinx.coroutines.TimeoutCancellationException) throw e
        } catch (_: Exception) {
            // No push is no reason to disturb anyone.
        }
    }

    private suspend fun <T> Task<T>.await(): T = suspendCancellableCoroutine { cont ->
        addOnCompleteListener {
            val e = it.exception
            if (e != null) cont.resumeWithException(e) else cont.resume(it.result)
        }
    }
}
