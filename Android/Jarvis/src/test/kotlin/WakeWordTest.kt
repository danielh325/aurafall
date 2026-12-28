package local.aurafall.phone

import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WakeWordTest {
    @Test fun `keeps the last sound, in order`() {
        val lately = Lately(5)
        assertEquals(0, lately.last().size)
        lately.add(shortArrayOf(1, 2, 3))
        assertArrayEquals(shortArrayOf(1, 2, 3), lately.last())
        lately.add(shortArrayOf(4, 5, 6, 7))
        assertArrayEquals(shortArrayOf(3, 4, 5, 6, 7), lately.last())
        assertArrayEquals(shortArrayOf(6, 7), lately.last(2))
        lately.clear()
        assertEquals(0, lately.count)
    }

    /** The share of the time that the models have to run. */
    private fun busy(vararg parts: Pair<Double, Int>): Double {
        val stir = Stir()
        val random = Random(1)
        val all = parts.flatMap { (level, steps) -> List(steps) { stir.hear(level * random.nextDouble(0.85, 1.15)) } }
        return all.count { it }.toDouble() / all.size
    }

    @Test fun `a quiet or evenly noisy room costs nothing`() {
        assertTrue(busy(5.0 to 1000) < 0.02)
        assertTrue(busy(300.0 to 1000) < 0.02)   // a fan
        assertTrue(busy(20.0 to 500, 300.0 to 1500) < 0.15)   // it is switched on
    }

    @Test fun `wakes up for a voice at once, also a soft one, and stays through a short pause`() {
        for ((room, voice) in listOf(5.0 to 60.0, 20.0 to 60.0, 300.0 to 900.0)) {
            val stir = Stir()
            repeat(100) { assertEquals(false, stir.hear(room)) }
            assertTrue("$room $voice", stir.hear(voice))
            repeat(8) { assertTrue(stir.hear(room)) }
            repeat(10) { stir.hear(room) }
            assertEquals(false, stir.hear(room))
        }
    }

    @Test fun `shows what it listens for, unless there is something more important`() {
        fun shown(ui: Ui) = ui.status(Texts.english)
        val waiting = Ui("Mac", isConnected = true, waitsForName = true, state = MacState(1, "idle", label = "Ready"))
        assertEquals("Say “Hey Jarvis”", shown(waiting))
        assertEquals("Listening. Say “Bye Jarvis” when you're done", shown(waiting.copy(waitsForName = false, isActive = true)))
        assertEquals("Mac 已锁定", shown(waiting.copy(state = MacState(1, "idle", label = "Mac 已锁定"))))
        assertEquals("Looking for your Mac", shown(waiting.copy(isConnected = false)))
        assertEquals("Opening Chrome", shown(waiting.copy(isActive = true, state = MacState(1, "acting", label = "Opening Chrome"))))
        assertEquals("Listening with this phone's microphone", shown(waiting.copy(isActive = true, isListening = true)))
        assertEquals("Ready", shown(waiting.copy(waitsForName = false)))
    }

    @Test fun `a short word in a conversation is enough, a click isn't`() {
        fun heard(ms: Int): EndOfSpeech.Verdict {
            val end = EndOfSpeech(20.0, Sound.SHORT_MS, warmUp = 0)
            repeat(ms / FRAME_MS) { assertEquals(EndOfSpeech.Verdict.LISTENING, end.hear(900.0)) }
            while (true) end.hear(20.0).let { if (it != EndOfSpeech.Verdict.LISTENING) return it }
        }
        assertEquals(EndOfSpeech.Verdict.FINISHED, heard(240))   // "stop"
        assertEquals(EndOfSpeech.Verdict.NOTHING, heard(60))
    }

    @Test fun `a false alarm doesn't lose the reply to an earlier request`() {
        fun narrator() = Narrator().apply { next(MacState(1, "idle", heard = "a", reply = "Old.")); sent(); accepted("b"); next(MacState(2, "thinking", heard = "b")) }
        // The reply comes after the false alarm …
        narrator().run {
            sent()
            assertNull(takeBack())
            assertTrue(waiting)
            assertEquals(Line("New."), next(MacState(3, "idle", heard = "b", reply = "New.")))
        }
        // … or while the Mac was still checking the name.
        narrator().run {
            sent()
            next(MacState(3, "idle", heard = "b", reply = "New."))?.let { assertEquals("New.", it.text) } ?: assertEquals(Line("New."), takeBack())
        }
        // Without an earlier request nothing waits.
        Narrator().run { next(MacState(1, "idle", reply = "Old.")); sent(); assertNull(takeBack()); assertEquals(false, waiting) }
    }
}
