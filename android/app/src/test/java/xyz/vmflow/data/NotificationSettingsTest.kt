package xyz.vmflow.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same cases as the web's `notificationSettings.test.ts`. */
class NotificationSettingsTest {
    @Test
    fun `push defaults on, email and any later channel off`() {
        assertTrue(NotificationSettings.channelDefault("push"))
        assertFalse(NotificationSettings.channelDefault("email"))
        assertFalse(NotificationSettings.channelDefault("sms"))
        assertTrue(NotificationSettings.isEnabled(emptyList(), "sale", "push"))
        assertFalse(NotificationSettings.isEnabled(emptyList(), "sale", "email"))
    }

    @Test
    fun `a row overrides only its own cell`() {
        val rows = listOf(NotificationSetting("machine_offline", "email", true))
        assertTrue(NotificationSettings.isEnabled(rows, "machine_offline", "email"))
        assertTrue(NotificationSettings.isEnabled(rows, "machine_offline", "push"))
        assertFalse(NotificationSettings.isEnabled(rows, "sale", "email"))
    }

    @Test
    fun `a change replaces the cell instead of duplicating it`() {
        var rows = NotificationSettings.with(emptyList(), "sale", "push", false)
        rows = NotificationSettings.with(rows, "sale", "push", true)
        rows = NotificationSettings.with(rows, "sale", "email", true)
        assertEquals(2, rows.size)
        assertTrue(NotificationSettings.isEnabled(rows, "sale", "push"))
        assertTrue(NotificationSettings.isEnabled(rows, "sale", "email"))
    }

    @Test
    fun `every event the server sends can be switched`() {
        assertEquals(
            setOf("sale", "low_stock", "machine_offline", "machine_online", "ota_failed", "whatsapp", "inbox", "new_deals"),
            NotificationSettings.EVENT_TYPES.toSet(),
        )
    }
}
