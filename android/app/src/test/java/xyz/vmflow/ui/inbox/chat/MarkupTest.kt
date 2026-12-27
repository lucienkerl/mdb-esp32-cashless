package xyz.vmflow.ui.inbox.chat

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** The same cases as the web's markup.test.ts. */
class MarkupTest {
    private val arrow = MarkupStroke(MarkupTool.ARROW, 0, listOf(Offset(0.1f, 0.5f), Offset(0.9f, 0.5f)))
    private val circle = MarkupStroke(MarkupTool.CIRCLE, 1, listOf(Offset(0.4f, 0.4f), Offset(0.6f, 0.6f)))
    private val size = Size(1000f, 1000f)

    @Test fun picksTheTopmostStrokeOnItsLine() {
        assertEquals(0, Markup.hit(listOf(arrow, circle), Offset(500f, 505f), size, 16f))
        assertEquals(1, Markup.hit(listOf(arrow, circle), Offset(600f, 500f), size, 16f))
        assertEquals(-1, Markup.hit(listOf(arrow, circle), Offset(500f, 450f), size, 16f))
        assertEquals(1, Markup.hit(listOf(circle, circle.copy(color = 2)), Offset(400f, 500f), size, 16f))
    }

    @Test fun movesAStrokeAsAWhole() {
        val moved = Markup.moved(arrow, Offset(0.05f, -0.1f)).points
        assertEquals(0.15f, moved[0].x, 1e-4f)
        assertEquals(0.4f, moved[1].y, 1e-4f)
    }

    @Test fun takesChangesBackAndDoesThemAgain() {
        var h = MarkupHistory().commit(listOf(arrow)).commit(listOf(arrow, circle))
        h = h.undone()
        assertEquals(listOf(arrow), h.strokes)
        h = h.undone()
        assertEquals(emptyList<MarkupStroke>(), h.strokes)
        assertSame(h, h.undone())
        h = h.redone()
        assertEquals(listOf(arrow), h.strokes)
        h = h.commit(emptyList())
        assertEquals(emptyList<List<MarkupStroke>>(), h.redo)
        assertSame(h, h.redone())
    }
}
