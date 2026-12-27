package xyz.vmflow.data

import io.github.jan.supabase.functions.functions
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.ktor.client.call.body
import io.ktor.client.request.setBody
import io.ktor.http.ContentType
import io.ktor.http.HttpMethod
import io.ktor.http.contentType
import kotlinx.datetime.Clock
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** One cell of the matrix, table `notification_settings`. */
@Serializable
data class NotificationSetting(
    @SerialName("notification_type") val type: String,
    val channel: String,
    val enabled: Boolean,
)

/** A channel and what the server can do with it. */
@Serializable
data class NotificationChannelInfo(
    val key: String,
    val available: Boolean = false,
    /** Email only: SMTP is set up on the server. */
    val configured: Boolean? = null,
    /** Email only: where the mails go. */
    val address: String? = null,
)

/**
 * Notification matrix: event type × channel. A missing row means the channel's
 * default: push on, every other channel off. Same rule as web
 * (`app/lib/notificationSettings.ts`), iOS and backend; keep them together.
 */
object NotificationSettings {
    val CHANNELS = listOf("push", "email")
    val EVENT_TYPES = listOf(
        "sale", "low_stock", "machine_offline", "machine_online", "ota_failed", "whatsapp", "inbox", "new_deals",
    )

    fun channelDefault(channel: String): Boolean = channel == "push"

    fun isEnabled(rows: List<NotificationSetting>, type: String, channel: String): Boolean =
        rows.find { it.type == type && it.channel == channel }?.enabled ?: channelDefault(channel)

    fun with(rows: List<NotificationSetting>, type: String, channel: String, enabled: Boolean): List<NotificationSetting> =
        rows.filterNot { it.type == type && it.channel == channel } + NotificationSetting(type, channel, enabled)
}

interface NotificationSettingsDataSource {
    suspend fun load(): List<NotificationSetting>
    suspend fun channels(): List<NotificationChannelInfo>
    suspend fun save(type: String, channel: String, enabled: Boolean)
    suspend fun sendTestPush()
    suspend fun sendTestEmail()
}

object NotificationSettingsRepository : NotificationSettingsDataSource {
    private val client get() = SupabaseService.client
    private val json = Json { ignoreUnknownKeys = true }

    @Serializable
    private data class ChannelsAnswer(val channels: List<NotificationChannelInfo>)

    /** No default values: with them `enabled = …` could be left out of the request. */
    @Serializable
    private data class Row(
        @SerialName("user_id") val userId: String,
        @SerialName("notification_type") val type: String,
        val channel: String,
        val enabled: Boolean,
        @SerialName("updated_at") val updatedAt: String,
    )

    override suspend fun load(): List<NotificationSetting> =
        client.postgrest.from("notification_settings")
            .select(Columns.raw("notification_type, channel, enabled"))
            .decodeList()

    override suspend fun channels(): List<NotificationChannelInfo> {
        val answer = client.functions.invoke("notification-channels") { method = HttpMethod.Get }
        val known = json.decodeFromString<ChannelsAnswer>(answer.body<String>()).channels
        return NotificationSettings.CHANNELS.map { key -> known.find { it.key == key } ?: NotificationChannelInfo(key) }
    }

    override suspend fun save(type: String, channel: String, enabled: Boolean) {
        val userId = AuthRepository.currentUserId ?: error("Not signed in")
        client.postgrest.from("notification_settings")
            .upsert(Row(userId, type, channel, enabled, Clock.System.now().toString())) {
                onConflict = "user_id,notification_type,channel"
            }
    }

    override suspend fun sendTestPush() {
        client.functions.invoke("test-push")
    }

    override suspend fun sendTestEmail() {
        client.functions.invoke("notification-channels") {
            contentType(ContentType.Application.Json)
            setBody("""{"channel":"email"}""")
        }
    }
}
