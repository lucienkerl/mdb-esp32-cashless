package xyz.vmflow.push

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject

/**
 * The decrypted content of a relay push: the server's `PushPayload` as JSON
 * (`relayPlaintext` in `_shared/web-push.ts`). Pure, unit-tested.
 */
data class RelayPayload(
    val title: String,
    val body: String,
    val tag: String?,
    /** The `data` block as strings, like the extras of a direct FCM push. */
    val data: Map<String, String>,
) {
    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        fun parse(plaintext: String): RelayPayload {
            val root = json.parseToJsonElement(plaintext).jsonObject
            fun text(key: String) = (root[key] as? JsonPrimitive)?.contentOrNull
            val data = (root["data"] as? JsonObject).orEmpty()
                .mapNotNull { (k, v) -> (v as? JsonPrimitive)?.contentOrNull?.let { k to it } }
                .toMap()
                .let { d -> text("type")?.let { d + ("type" to (d["type"] ?: it)) } ?: d }
            val subtitle = text("subtitle")
            val body = text("body").orEmpty()
            return RelayPayload(
                title = text("title").orEmpty(),
                // Like a direct FCM push: no subtitle field on Android, so it leads the body.
                body = if (subtitle.isNullOrEmpty()) body else "$subtitle\n$body",
                tag = text("tag"),
                data = data,
            )
        }
    }
}
