package local.aurafall.phone

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.GZIPInputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What the phone makes of greetings and of what only sounds like them. `greetings-heard.bin.gz` has no sound: it is what openWakeWord's models said of 49 recordings, which is all
 * that [GreetingModel] sees. The voices are four of macOS that none of the classifiers was trained on.
 */
class GreetingTest {
    /** [pause]: between the two words, in ms. */
    private class Recording(val kind: Int, val pause: Int, val text: String, val looks: List<List<Pair<FloatArray, Float>>>)

    private val recordings: List<Recording> by lazy {
        val all = ByteBuffer.wrap(GZIPInputStream(javaClass.getResourceAsStream("/greetings-heard.bin.gz")).readBytes()).order(ByteOrder.LITTLE_ENDIAN)
        val count = all.short.toInt()
        val scale = all.float
        List(count) {
            val kind = all.get().toInt()
            val pause = all.get() * 100
            val text = String(ByteArray(all.get().toInt()).also(all::get))
            Recording(kind, pause, text, List(all.get().toInt()) {
                val looks = all.short.toInt()
                val rows = FloatArray((looks + 15) * 96) { all.get() * scale }
                val names = FloatArray(looks) { all.short / 10_000f }
                List(looks) { rows.copyOfRange(it * 96, (it + 16) * 96) to names[it] }
            })
        }
    }
    private val model = File("src/main/assets").let { GreetingModel(it.resolve("greetings.bin").readBytes(), it.resolve("greetings-2.bin").readBytes()) }
    private fun heard(recording: Recording): Greeting? {
        for (part in recording.looks) { model.reset(); for ((features, name) in part) model.classify(features, name)?.let { return it } }
        return null
    }

    @Test fun `a greeting is heard with and without a pause in it`() {
        val said = recordings.filter { it.kind > 0 }
        assertEquals(21, said.size)
        assertEquals(setOf(0, 400, 700), said.map { it.pause }.toSet())
        for (one in said) assertEquals("${one.text}, ${one.pause} ms", if (one.kind == 1) Greeting.HELLO else Greeting.BYE, heard(one))
    }

    @Test fun `what only sounds like it hardly ever counts`() {
        val others = recordings.filter { it.kind == 0 }
        assertEquals(28, others.size)
        // Known to fool it: "Hey, just wait" from one of the voices, and "goodbye and drives", which sounds just like "Goodbye Jarvis" and only matters in a conversation.
        assertTrue(others.filter { heard(it) == Greeting.HELLO }.map { it.text }.let { it.size <= 1 && it.all { text -> text == "Hey, just wait" } })
        assertTrue(others.filter { heard(it) == Greeting.BYE }.all { "goodbye and drives" in it.text })
    }
}
