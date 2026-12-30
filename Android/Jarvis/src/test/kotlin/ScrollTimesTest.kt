package local.aurafall.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScrollTimesTest {
    private var now = 0L
    private val times = ScrollTimes { now }

    @Test fun `measures from the tap to the picture`() {
        assertNull(times.summary())
        val first = times.tap(); now = 140
        assertEquals(140L, times.seen(first))
        assertNull(times.seen(first))
        // Quick taps: the newest stands for those before it. One that was refused doesn't count.
        val a = times.tap(); now = 200
        val b = times.tap(); now = 220
        val c = times.tap(); times.failed(c); now = 400
        assertEquals(200L, times.seen(b))
        assertNull(times.seen(a))
        times.tap()   // at the end of the page nothing moves
        assertEquals("2/4, 0.20 s, 95 % 0.20 s", times.summary())
        assertNull(times.summary())
        assertEquals(6, times.tap())   // numbers never come twice
    }

    @Test fun `medium is what everybody begins with`() {
        assertEquals(LiveSize.MEDIUM, LiveSize.of(null))
        assertEquals(LiveSize.LARGE, LiveSize.of("LARGE"))
        assertEquals(LiveSize.entries, LiveSize.entries.sortedBy { it.scroll })
    }
}
