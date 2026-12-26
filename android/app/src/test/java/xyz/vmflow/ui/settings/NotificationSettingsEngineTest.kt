package xyz.vmflow.ui.settings

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.vmflow.R
import xyz.vmflow.data.NotificationChannelInfo
import xyz.vmflow.data.NotificationSetting
import xyz.vmflow.data.NotificationSettings
import xyz.vmflow.data.NotificationSettingsDataSource

class NotificationSettingsEngineTest {
    private class Fake(var broken: Boolean = false, val channelsBroken: Boolean = false) : NotificationSettingsDataSource {
        val calls = mutableListOf<String>()
        override suspend fun load() = if (broken) error("offline") else listOf(NotificationSetting("sale", "push", false))
        override suspend fun channels() =
            if (channelsBroken) error("old server") else listOf(NotificationChannelInfo("push", available = true))
        override suspend fun save(type: String, channel: String, enabled: Boolean) = call("$type/$channel=$enabled")
        override suspend fun sendTestPush() = call("push")
        override suspend fun sendTestEmail() = call("email")
        private fun call(name: String) {
            if (broken) error("offline")
            calls += name
        }
    }

    private fun NotificationSettingsEngine.enabled(type: String, channel: String) =
        NotificationSettings.isEnabled(uiState.value.rows, type, channel)

    @Test
    fun `a switch is saved, a failed one flips back`() = runBlocking {
        val source = Fake()
        val engine = NotificationSettingsEngine(source)
        engine.load()
        assertFalse(engine.enabled("sale", "push"))
        engine.toggle("whatsapp", "email", true)
        assertEquals(listOf("whatsapp/email=true"), source.calls)
        assertTrue(engine.enabled("whatsapp", "email"))

        source.broken = true
        engine.toggle("sale", "push", true)
        assertFalse(engine.enabled("sale", "push"))
        assertEquals(R.string.notif_error_save, engine.uiState.value.message)
    }

    @Test
    fun `without the stored rows nothing is shown`() = runBlocking {
        val engine = NotificationSettingsEngine(Fake(broken = true))
        engine.load()
        assertFalse(engine.uiState.value.loaded)
        assertFalse(engine.uiState.value.loading)
    }

    @Test
    fun `an unanswered channel question does not hide the switches`() = runBlocking {
        val engine = NotificationSettingsEngine(Fake(channelsBroken = true))
        engine.load()
        assertTrue(engine.uiState.value.loaded)
        assertNull(engine.uiState.value.channel("push"))
    }

    @Test
    fun `each test goes to its channel`() = runBlocking {
        val source = Fake()
        val engine = NotificationSettingsEngine(source)
        engine.test("push")
        engine.test("email")
        assertEquals(listOf("push", "email"), source.calls)
        assertEquals(R.string.notif_test_sent, engine.uiState.value.message)
    }
}
