package local.aurafall.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CaptionsTest {
    private fun state(reply: String?, speech: String? = null, question: String? = null, confirm: Confirm? = null, phase: String = "idle") =
        MacState(1, phase, reply = reply, speech = speech, question = question, confirm = confirm)
    private fun Caption.said() = now?.let(text::substring)

    @Test fun `shows the reply of the conversation, also without sound and while the next request is worked on`() {
        assertNull(caption(Ui()))
        assertNull(caption(Ui(state = state(null))))
        assertEquals(Caption("It is late."), caption(Ui(state = state("It is late.", "a"))))
        assertEquals("Which one?", caption(Ui(state = state("Old.", question = "Which one?")))?.text)
        assertEquals("It is late.", caption(Ui(state = state(null, phase = "thinking"), latest = "It is late."))?.text)
    }

    @Test fun `marks what is being said, in a reply that is still growing and says things twice`() {
        val saying = Saying("Why?", "a", listOf("Why?"))
        assertEquals("Why?", caption(Ui(state = state("Why? Because.", "a"), saying = saying))!!.said())
        val long = Ui(state = state("Why? Because.\nWhy? No idea.", "a"), saying = saying.copy(begun = listOf("Why?", "Because.", "Why?")))
        assertEquals(14..17, caption(long)!!.now)
        // Words that aren't in the text: nothing is marked, and it goes on with the next.
        assertNull(caption(long.copy(saying = saying.copy(begun = listOf("Why?", "Hm."))))!!.now)
        assertEquals("No idea.", caption(long.copy(saying = saying.copy(begun = listOf("Why?", "Hm.", "No idea."))))!!.said())
        assertNull(caption(long.copy(saying = saying.copy(begun = emptyList())))!!.now)
    }

    @Test fun `an alert or a word in between shows only while it is said, and a question for a yes comes first`() {
        val ui = Ui(state = state("It is late.", "a"), saying = Saying("Your chat is done.", "alert", listOf("Your chat is done.")))
        assertEquals("Your chat is done.", caption(ui)!!.said())
        assertEquals("It is late.", caption(ui.copy(saying = null))!!.text)
        assertEquals("One moment.", caption(Ui(state = state(null, phase = "thinking"), saying = Saying("One moment.", "b"), latest = "It is late."))!!.text)
        assertNull(caption(ui.copy(state = state("It is late.", "a", confirm = Confirm("c", "Send it", null)))))
    }
}

class LingersTest {
    @Test fun `long captions stay longer, and longest without sound`() {
        val long = "word ".repeat(40)
        assertEquals(3_160L, lingers("Good morning.", heard = true))
        assertEquals(true, lingers("Good morning.", false) in 3_500L..5_000L && lingers(long, true) in 6_000L..7_000L && lingers(long, false) in 15_000L..18_000L)
        assertEquals(10_000L, lingers("word ".repeat(500), heard = true))
        assertEquals(60_000L, lingers("word ".repeat(500), heard = false))
        assertEquals(true, lingers("今天早上地铁又晚点了，所以我们沿着河边走。", false) > lingers("好的。", false))
    }

    @Test fun `sizes grow, and medium is what everybody begins with`() {
        assertEquals(LiveSize.MEDIUM, LiveSize.of(null))
        assertEquals(LiveSize.LARGE, LiveSize.of("LARGE"))
        assertEquals(250, LiveSize.MEDIUM.scroll)
        assertEquals(LiveSize.entries, LiveSize.entries.sortedBy { it.scroll }.sortedBy { it.text })
    }
}
