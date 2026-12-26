package xyz.vmflow.push

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.google.firebase.messaging.RemoteMessage
import xyz.vmflow.MainActivity
import xyz.vmflow.R
import xyz.vmflow.VMflowApp

/** Notification channels and everything shown while the app itself is open. */
object NotificationCenter {
    private val context: Context get() = VMflowApp.instance
    private val manager get() = context.getSystemService(NotificationManager::class.java)

    /** The chat on screen: its messages need no notification. */
    @Volatile
    var visibleConversation: String? = null

    /** Ids are sent by the server (`androidChannelId` in `_shared/web-push.ts`). */
    fun createChannels() {
        fun channel(id: String, name: Int, importance: Int) =
            NotificationChannel(id, context.getString(name), importance)
        manager.createNotificationChannels(
            listOf(
                channel("messages", R.string.push_channel_messages, NotificationManager.IMPORTANCE_HIGH),
                channel("sales", R.string.push_channel_sales, NotificationManager.IMPORTANCE_DEFAULT),
                channel("stock", R.string.push_channel_stock, NotificationManager.IMPORTANCE_DEFAULT),
                channel("machines", R.string.push_channel_machines, NotificationManager.IMPORTANCE_DEFAULT),
                channel("deals", R.string.push_channel_deals, NotificationManager.IMPORTANCE_LOW),
            ),
        )
    }

    /** Android shows a push by itself only while the app is in the background. */
    fun show(message: RemoteMessage) {
        val content = message.notification ?: return
        val tag = content.tag ?: message.messageId ?: return
        showPlain(content.channelId ?: "sales", content.title, content.body, tag, message.data)
    }

    /** A notification from its parts; also used for decrypted relay pushes. */
    fun showPlain(channelId: String, title: String?, body: String?, tag: String?, data: Map<String, String>) {
        val conversation = PushTarget.uuid(data["conversation_id"])
        if (conversation != null && conversation == visibleConversation) return
        val notificationTag = tag ?: "vmflow-${System.currentTimeMillis()}"
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        data.forEach { (key, value) -> intent.putExtra(key, value) }
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setGroup(conversation?.let { "whatsapp:$it" })
            .setContentIntent(
                PendingIntent.getActivity(
                    context, notificationTag.hashCode(), intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                ),
            )
            .build()
        // Without the permission Android drops it silently.
        manager.notify(notificationTag, 0, notification)
    }

    /** The tag of a WhatsApp push is its message id: what was read needs no reminder. */
    fun cancel(messageIds: Set<String>) {
        runCatching { manager.activeNotifications }.getOrNull()
            ?.filter { it.tag in messageIds }
            ?.forEach { manager.cancel(it.tag, it.id) }
    }

    fun cancelAll() = manager.cancelAll()
}
