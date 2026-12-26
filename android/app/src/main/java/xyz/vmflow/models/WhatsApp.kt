package xyz.vmflow.models

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/*
 * Rows of the WhatsApp tables, see docs/integrations/whatsapp.md. `type`,
 * `status` and `media_status` stay strings: a value a newer server adds must
 * not make the whole chat undecodable.
 */

@Serializable
data class WhatsAppChannel(
    val id: String,
    val enabled: Boolean = false,
    @SerialName("display_phone_number") val displayPhoneNumber: String? = null,
)

@Serializable
data class WhatsAppConversation(
    val id: String,
    @SerialName("channel_id") val channelId: String,
    @SerialName("wa_user_id") val waUserId: String? = null,
    @SerialName("wa_id") val waId: String? = null,
    val username: String? = null,
    @SerialName("profile_name") val profileName: String? = null,
    @SerialName("custom_name") val customName: String? = null,
    @SerialName("machine_id") val machineId: String? = null,
    val status: String = "open",
    @SerialName("unread_count") val unreadCount: Int = 0,
    /** Put back on unread by a member; cleared when somebody opens the chat. */
    @SerialName("marked_unread") val markedUnread: Boolean = false,
    @SerialName("last_message_at") val lastMessageAt: String? = null,
    @SerialName("last_message_preview") val lastMessagePreview: String? = null,
    @SerialName("last_message_type") val lastMessageType: String? = null,
    @SerialName("last_message_direction") val lastMessageDirection: String? = null,
    @SerialName("last_inbound_at") val lastInboundAt: String? = null,
) {
    /** Unread messages, or put back on unread by somebody in the team. */
    val isUnread: Boolean get() = unreadCount > 0 || markedUnread
}

@Serializable
data class WhatsAppMessage(
    val id: String,
    @SerialName("conversation_id") val conversationId: String,
    val wamid: String? = null,
    @SerialName("client_id") val clientId: String? = null,
    val direction: String,
    val type: String,
    val body: String? = null,
    @SerialName("reply_to_wamid") val replyToWamid: String? = null,
    @SerialName("reaction_in") val reactionIn: String? = null,
    @SerialName("reaction_out") val reactionOut: String? = null,
    @SerialName("media_path") val mediaPath: String? = null,
    @SerialName("playback_path") val playbackPath: String? = null,
    @SerialName("thumb_path") val thumbPath: String? = null,
    @SerialName("mime_type") val mimeType: String? = null,
    @SerialName("file_name") val fileName: String? = null,
    @SerialName("file_size") val fileSize: Long? = null,
    @SerialName("duration_ms") val durationMs: Long? = null,
    @SerialName("media_status") val mediaStatus: String? = null,
    val status: String? = null,
    @SerialName("error_code") val errorCode: Int? = null,
    @SerialName("error_text") val errorText: String? = null,
    @SerialName("sent_by") val sentBy: String? = null,
    @SerialName("wa_timestamp") val waTimestamp: String,
    @SerialName("created_at") val createdAt: String,
    val payload: JsonObject? = null,
) {
    val isOutgoing: Boolean get() = direction == "out"
}

/** An approved message template, as `whatsapp-send` `templates` lists it. */
@Serializable
data class WhatsAppTemplate(
    val name: String,
    val language: String,
    val category: String,
    val params: List<String> = emptyList(),
    val header: String? = null,
    val body: String = "",
    val footer: String? = null,
    val buttons: List<String> = emptyList(),
    val supported: Boolean = false,
) {
    val key: String get() = "$name/$language"
}
