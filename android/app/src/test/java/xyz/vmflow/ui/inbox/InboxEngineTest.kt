package xyz.vmflow.ui.inbox

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.vmflow.data.InboxDataSource
import xyz.vmflow.data.InboxLogic
import xyz.vmflow.models.InboxItem
import xyz.vmflow.models.InboxKind
import xyz.vmflow.models.InboxRow
import xyz.vmflow.models.InboxSource
import xyz.vmflow.models.InboxStatus

class InboxEngineTest {
    private fun row(id: String, type: String? = null, status: String = "new", at: String = "2026-12-26T10:00:00+00:00") =
        InboxRow(id = id, type = type, message = "m", wishText = "w", email = " ", status = status, createdAt = at)

    private val problem = row("1", "problem").toItem(InboxSource.FEEDBACK)!!
    private val feedback = row("2", "feedback", "reviewed").toItem(InboxSource.FEEDBACK)!!
    private val wish = row("1", at = "2026-12-26T11:00:00+00:00").toItem(InboxSource.WISHES)!!

    private class Fake(val items: List<InboxItem>, val admin: Boolean, val broken: Boolean = false) : InboxDataSource {
        val calls = mutableListOf<String>()
        override suspend fun load() = items
        override suspend fun isAdmin() = admin
        override suspend fun setStatus(item: InboxItem, status: InboxStatus) = call("${item.key}=${status.value}")
        override suspend fun delete(item: InboxItem) = call("delete ${item.key}")
        private fun call(name: String) {
            if (broken) error("offline")
            calls += name
        }
    }

    @Test
    fun `rows of both tables become one list`() {
        assertEquals(InboxKind.WISH, wish.kind)
        assertEquals("w", wish.message)
        assertNull("a blank address is none", wish.email)
        assertTrue("same id in two tables", wish.key != problem.key)
        assertNull(row("3", "praise").toItem(InboxSource.FEEDBACK))
        assertNull(row("3", "problem", "archived").toItem(InboxSource.FEEDBACK))
        assertEquals(listOf(wish, problem), InboxLogic.newestFirst(listOf(problem, wish)))
    }

    @Test
    fun `filters by kind and status`() {
        val all = listOf(problem, feedback, wish)
        assertEquals(listOf(problem, wish), InboxLogic.filter(all, null, onlyOpen = true))
        assertEquals(listOf(feedback), InboxLogic.filter(all, InboxKind.FEEDBACK, onlyOpen = false))
        assertEquals(0, InboxLogic.openCount(all, InboxKind.FEEDBACK))
        assertEquals(1, InboxLogic.openCount(all, InboxKind.WISH))
    }

    @Test
    fun `an admin changes and deletes entries`() = runBlocking {
        val source = Fake(listOf(problem, wish), admin = true)
        val engine = InboxEngine(source)
        engine.load()
        engine.setStatus(problem, InboxStatus.REVIEWED)
        engine.delete(wish)
        assertEquals(listOf("machine_feedback:1=reviewed", "delete product_wishes:1"), source.calls)
        assertEquals(listOf(InboxStatus.REVIEWED), engine.uiState.value.items.map { it.status })
        assertTrue(engine.uiState.value.visible.isEmpty())
    }

    @Test
    fun `a viewer cannot change anything`() = runBlocking {
        val source = Fake(listOf(problem), admin = false)
        val engine = InboxEngine(source)
        engine.load()
        engine.setStatus(problem, InboxStatus.DISMISSED)
        engine.delete(problem)
        assertTrue(source.calls.isEmpty())
        assertEquals(listOf(problem), engine.uiState.value.items)
    }

    @Test
    fun `a failed change leaves the entry as it was`() = runBlocking {
        val engine = InboxEngine(Fake(listOf(problem), admin = true, broken = true))
        engine.load()
        engine.setStatus(problem, InboxStatus.REVIEWED)
        assertEquals(listOf(problem), engine.uiState.value.items)
        assertNotNull(engine.uiState.value.error)
        assertNull(engine.uiState.value.updating)
    }
}
