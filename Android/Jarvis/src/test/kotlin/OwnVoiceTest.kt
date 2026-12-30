package local.aurafall.phone

import java.io.File
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OwnVoiceTest {
    private val bank = OwnVoice.read(File("src/main/assets/bank.bin").readBytes())
    private val model = GreetingModel(File("src/main/assets/greetings.bin").readBytes(), File("src/main/assets/greetings-2.bin").readBytes())

    @Test fun `the examples that come with the app fit its model`() {
        assertEquals(147, model.last.size)
        val scores = FloatArray(3)
        for ((kind, least) in listOf(0 to 0.8, 1 to 0.9, 2 to 0.9)) {
            val some = bank.filter { it.kind == kind }
            assertTrue(some.size >= 200)
            val right = some.count { OwnVoice.score(model.last, it.hidden, scores); scores.indices.maxBy(scores::get) == kind }
            assertTrue("$kind: $right of ${some.size}", right >= some.size * least)
        }
    }

    /** Two of macOS's voices that the app finds hard: 20 lessons each, and 72 other times they said it. Only the numbers that the app makes of the sound. */
    private fun voice(name: String): Pair<List<List<Example>>, List<List<Example>>> {
        val bytes = javaClass.getResource("/$name.bin")!!.readBytes()
        val examples = OwnVoice.read(bytes)
        var at = 0
        val lessons = bytes.drop(4 + 48 * 4 + examples.size * 49).map { size -> examples.subList(at, at + (size.toInt() and 0xFF)).also { at += it.size } }
        return lessons.take(20) to lessons.drop(20)
    }

    @Test fun `learns a voice it finds hard, without waking up at others`() {
        // How many of 72 it understands before and after, as worked out apart from the app.
        for ((name, before, after) in listOf(Triple("karen", 57, 60), Triple("daniel", 56, 63))) {
            val (lessons, later) = voice(name)
            assertEquals(92, lessons.size + later.size)
            assertEquals(before, OwnVoice.understood(model.last, later))
            val weights = OwnVoice.teach(model.last, lessons, bank)
            assertNotNull(name, weights)
            assertEquals(name, after.toDouble(), OwnVoice.understood(weights!!, later).toDouble(), 1.0)
            assertTrue(OwnVoice.mistakes(weights, bank) <= OwnVoice.mistakes(model.last, bank) + 0.01)
        }
    }

    @Test fun `learns nothing from too little, and nonsense can't make it wake up at everything`() {
        assertNull(OwnVoice.teach(model.last, voice("karen").first.take(6), bank))
        // The television, taken for the voice.
        val speech = bank.filter { it.kind == 0 }
        val random = Random(3)
        val weights = OwnVoice.teach(model.last, List(20) { i -> List(12) { Example(speech.random(random).hidden, 1 + i % 2) } }, bank)
        assertTrue(weights == null || OwnVoice.mistakes(weights, bank) <= OwnVoice.mistakes(model.last, bank) + 0.01)
    }
}
