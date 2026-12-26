package local.aurafall.phone

import java.io.ByteArrayInputStream
import javax.sound.sampled.AudioSystem
import kotlin.random.Random
import local.aurafall.phone.EndOfSpeech.Verdict
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioTest {
    @Test fun `writes a WAV other programs can read`() {
        val pcm = ByteArray(3200) { it.toByte() }
        val read = AudioSystem.getAudioInputStream(ByteArrayInputStream(wav(pcm)))
        assertEquals(16_000f, read.format.sampleRate)
        assertEquals(1, read.format.channels)
        assertEquals(16, read.format.sampleSizeInBits)
        assertArrayEquals(pcm, read.readAllBytes())
    }

    /** Runs through (loudness, ms) and returns the verdict and when it came. */
    private fun listen(vararg parts: Pair<Double, Int>): Pair<Verdict, Int> {
        val end = EndOfSpeech()
        val random = Random(1)
        var time = 0
        for ((level, ms) in parts) repeat(ms / FRAME_MS) {
            time += FRAME_MS
            val verdict = end.hear(level * random.nextDouble(0.7, 1.3))
            if (verdict != Verdict.LISTENING) return verdict to time
        }
        return Verdict.LISTENING to time
    }

    private val sentence = arrayOf(900.0 to 900, 60.0 to 90, 1200.0 to 1200, 60.0 to 120, 700.0 to 600)

    @Test fun `ends after a pause`() {
        val (verdict, time) = listen(20.0 to 600, *sentence, 20.0 to 5000)
        assertEquals(Verdict.FINISHED, verdict)
        assertTrue("$time", time in 4700..5000)
    }

    @Test fun `a short pause to think isn't the end`() {
        assertEquals(Verdict.LISTENING, listen(20.0 to 600, 900.0 to 900, 20.0 to 1000, 900.0 to 900).first)
    }

    @Test fun `works on a noisy street and when talking at once`() {
        assertEquals(Verdict.FINISHED, listen(250.0 to 900, 2500.0 to 900, 250.0 to 90, 2500.0 to 1500, 250.0 to 3000).first)
        assertEquals(Verdict.FINISHED, listen(*sentence, 20.0 to 3000).first)
    }

    @Test fun `hears quiet voices`() { assertEquals(Verdict.FINISHED, listen(12.0 to 600, 140.0 to 1200, 12.0 to 3000).first) }

    @Test fun `gives up when nobody speaks`() {
        assertEquals(Verdict.NOTHING to EndOfSpeech.NOTHING_MS.let { it + FRAME_MS - it % FRAME_MS }, listen(0.0 to 300, 20.0 to 20_000))
        assertEquals(Verdict.NOTHING, listen(20.0 to 900, 4000.0 to 60, 20.0 to 20_000).first)   // a knock
    }

    @Test fun `never records longer than a minute`() {
        val (verdict, time) = listen(20.0 to 600, *Array(200) { if (it % 2 == 0) 1500.0 to 900 else 30.0 to 300 })
        assertEquals(Verdict.FINISHED, verdict)
        assertEquals(EndOfSpeech.MAX_MS, time)
    }
}
