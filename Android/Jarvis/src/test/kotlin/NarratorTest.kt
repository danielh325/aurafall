package local.aurafall.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NarratorTest {
    private val old = MacState(5, "idle", heard = "scroll down", reply = "Done.", speech = "old")

    /** After the app was opened, with a reply from earlier still in the state. */
    private fun narrator(first: MacState = old) = Narrator().apply { assertNull(next(first)) }

    @Test fun `says the reply once, with the Mac's recording`() {
        val narrator = narrator().apply { sent() }
        assertNull(narrator.next(old))
        assertNull(narrator.next(MacState(6, "thinking", heard = "open chrome")))
        val reply = MacState(8, "idle", heard = "open chrome", reply = "Chrome is open.", speech = "s1")
        assertEquals(Line("Chrome is open.", "s1"), narrator.next(reply))
        assertNull(narrator.next(reply.copy(seq = 9)))
        assertFalse(narrator.waiting)
    }

    @Test fun `without a recording the phone says it, even if it's the same as before`() {
        val silent = old.copy(speech = null)
        val narrator = narrator(silent).apply { sent() }
        narrator.next(MacState(6, "acting", heard = "scroll down"))
        assertEquals(Line("Done."), narrator.next(silent.copy(seq = 7)))
        // So quick that nothing but the number changes. Only the Mac's answer shows that it's a new reply.
        narrator.sent()
        assertNull(narrator.next(silent.copy(seq = 8)))
        assertNull(narrator.accepted("scroll down"))   // the old reply isn't the answer yet
        assertEquals(Line("Done."), narrator.next(silent.copy(seq = 9)))
    }

    @Test fun `ignores an old reply when something else changed or the request failed`() {
        val narrator = narrator().apply { sent() }
        assertNull(narrator.next(old.copy(seq = 6)))
        assertTrue(narrator.waiting)
        narrator.giveUp()
        assertNull(narrator.next(old.copy(seq = 7)))
    }

    @Test fun `recognises the reply to a request sent before the first state arrived`() {
        val narrator = Narrator().apply { sent() }
        assertNull(narrator.next(MacState(3, "idle", heard = "open chrome", reply = "Chrome is open.")))   // could still be from yesterday
        assertEquals(Line("Chrome is open."), narrator.accepted("open chrome"))
    }

    @Test fun `also says what arrives later, such as the result of a background agent`() {
        val narrator = narrator()
        assertEquals(Line("The tests pass now.", "s2"), narrator.next(old.copy(seq = 6, reply = "The tests pass now.", speech = "s2")))
        assertEquals(Line("The other one failed."), narrator.next(old.copy(seq = 7, reply = "The other one failed.", speech = null)))
        assertNull(narrator.next(MacState(8, "error", label = "Something went wrong")))   // of someone else's request
    }

    @Test fun `speaks up when the user has left the Mac and it hands over`() {
        val narrator = narrator(old.copy(speech = null))
        assertNull(narrator.next(MacState(6, "acting", label = "Opening Mail")))   // asked at the Mac, so far nothing for this phone
        assertEquals(Line("Send it? Say yes or no."), narrator.next(MacState(7, "confirming", confirm = Confirm("c1", "Send it"))))
        assertNull(narrator.next(MacState(8, "acting")))
        assertEquals(Line("Done."), narrator.next(MacState(9, "idle", reply = "Done.")))   // the same words as last time
    }

    @Test fun `asks for a yes once, then says the result`() {
        val narrator = narrator().apply { sent() }
        // As the Mac does it: the question is also the reply, until it is answered.
        val confirming = MacState(6, "confirming", confirm = Confirm("c1", "Send this to Sam."), reply = "Should I go ahead? Send this to Sam.", speech = "q1")
        assertEquals(Line("Send this to Sam? Say yes or no.", "q1"), narrator.next(confirming))
        assertNull(narrator.next(confirming.copy(seq = 7)))
        assertNull(narrator.next(confirming.copy(seq = 8, phase = "acting", confirm = null, reply = null, speech = null)))
        assertEquals("Delete it? Say yes or no.", narrator.next(MacState(9, "confirming", confirm = Confirm("c2", "Delete it")))?.text)
        assertEquals(Line("Deleted.", "s1"), narrator.next(MacState(10, "idle", reply = "Deleted.", speech = "s1")))
    }

    @Test fun `doesn't repeat the question when stopped`() {
        for (speech in listOf("q1", null)) {
            val narrator = narrator().apply { sent() }
            val confirming = MacState(6, "confirming", confirm = Confirm("c1", "Send it"), reply = "Should I go ahead? Send it", speech = speech)
            narrator.next(confirming)
            assertNull(narrator.next(confirming.copy(seq = 7, phase = "idle", confirm = null)))
            assertFalse(narrator.waiting)
            val asking = MacState(8, "asking", question = "Which Sam?", reply = "Which Sam?", speech = speech?.plus("b"))
            assertEquals("Which Sam?", narrator.next(asking)?.text)
            narrator.sent()
            assertNull(narrator.next(asking.copy(seq = 9, phase = "thinking", question = null)))
            assertNull(narrator.next(asking.copy(seq = 10, phase = "idle", question = null)))
        }
    }

    @Test fun `an early reply is said at once and not again at the end`() {
        for (speech in listOf("s1", null)) {
            val narrator = narrator().apply { sent() }
            assertEquals(Line("Opening it.", speech), narrator.next(MacState(6, "acting", reply = "Opening it.", speech = speech)))
            assertNull(narrator.next(MacState(7, "idle", reply = "Opening it.", speech = speech)))
            assertFalse(narrator.waiting)
        }
    }

    @Test fun `a reply that is still being written is begun once`() {
        val narrator = narrator().apply { sent() }
        assertNull(narrator.next(MacState(6, "thinking", heard = "explain it")))
        val begun = MacState(7, "thinking", heard = "explain it", reply = "It is hot.", speech = "s1")
        assertEquals(Line("It is hot.", "s1"), narrator.next(begun))
        assertTrue(narrator.waiting)
        val whole = begun.copy(seq = 8, phase = "idle", reply = "It is hot. Very hot.")
        assertNull(narrator.next(whole))
        assertFalse(narrator.waiting)
        narrator.sent()
        assertEquals(Line("It is hot. Very hot.", "s2"), narrator.next(whole.copy(seq = 10, speech = "s2")))
    }

    @Test fun `says what went wrong`() {
        val narrator = narrator().apply { sent() }
        assertEquals(Line("Claude isn't signed in."), narrator.next(MacState(6, "error", label = "Claude isn't signed in.")))
    }

    @Test fun `a countdown is silent and buzzes once`() {
        val narrator = narrator().apply { sent() }
        fun counting(seq: Long, left: Int?) = MacState(seq, "confirming", heard = "tell Sam", confirm = Confirm("c1", "Send it", left))
        assertNull(narrator.next(counting(6, 10)))
        assertTrue(narrator.beginsCountdown(counting(6, 10)))
        assertNull(narrator.next(counting(7, 9)))
        assertFalse(narrator.beginsCountdown(counting(7, 9)))
        assertTrue(narrator.waiting)
        assertFalse(narrator.beginsCountdown(MacState(8, "confirming", confirm = Confirm("c2", "Buy it"))))
        assertEquals(Line("Buy it? Say yes or no."), narrator.next(MacState(8, "confirming", heard = "tell Sam", confirm = Confirm("c2", "Buy it"))))
    }

    @Test fun `what is said meanwhile isn't the reply`() {
        val narrator = narrator().apply { sent() }
        val aside = Aside("a1", "Just one moment.", "s1", Lang.EN)
        val working = MacState(6, "thinking", heard = "make a haiku", aside = aside)
        assertNull(narrator.next(working))
        assertEquals(Line("Just one moment.", "s1"), narrator.meanwhile(working))
        assertNull(narrator.meanwhile(working.copy(seq = 7)))   // once
        assertTrue(narrator.waiting)
        assertEquals(Line("Here it is.", "s2"), narrator.next(MacState(8, "idle", heard = "make a haiku", reply = "Here it is.", speech = "s2")))
        assertFalse(narrator.waiting)
        assertNull(narrator.meanwhile(MacState(9, "thinking", aside = aside.copy(id = "a2"))))   // nobody is waiting here
    }
}
