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
        assertTrue("$time", time in 4000..4200)
    }

    @Test fun `a short pause to think isn't the end`() {
        assertEquals(Verdict.LISTENING, listen(20.0 to 600, 900.0 to 900, 20.0 to 570, 900.0 to 900).first)
        assertEquals(Verdict.FINISHED, listen(20.0 to 600, 900.0 to 900, 20.0 to 630, 900.0 to 900).first)
    }

    @Test fun `waits longer while a sentence isn't whole, and no longer than that`() {
        fun ends(patience: Int): Int {
            val end = EndOfSpeech(20.0, warmUp = 0).apply { this.patience = patience }
            repeat(30) { assertEquals(Verdict.LISTENING, end.hear(900.0)) }
            var quiet = 0
            while (end.hear(20.0) == Verdict.LISTENING) quiet += FRAME_MS
            return quiet + FRAME_MS
        }
        assertEquals(600, ends(EndOfSpeech.PAUSE_MS))
        assertEquals(1_020, ends(EndOfSpeech.UNSURE_MS))
        assertEquals(2_010, ends(EndOfSpeech.THINKS_MS))
    }

    @Test fun `works on a noisy street and when talking at once`() {
        assertEquals(Verdict.FINISHED, listen(250.0 to 900, 2500.0 to 900, 250.0 to 90, 2500.0 to 1500, 250.0 to 3000).first)
        assertEquals(Verdict.FINISHED, listen(*sentence, 20.0 to 3000).first)
    }

    @Test fun `hears quiet voices`() { assertEquals(Verdict.FINISHED, listen(12.0 to 600, 140.0 to 1200, 12.0 to 3000).first) }

    @Test fun `after an answer only a voice about as loud as the one that called counts`() {
        val called = voiceLevel(ShortArray(SAMPLE_RATE) { if (it in 4_000..10_000) (if (it % 2 == 0) 2_000 else -2_000).toShort() else 5 })
        assertEquals(1_250.0, called, 800.0)
        fun heard(level: Double) = EndOfSpeech(20.0, nothingAfter = 6_000, atLeast = called * 0.3).run {
            var verdict = Verdict.LISTENING
            var time = 0
            while (verdict == Verdict.LISTENING) { verdict = hear(if (time in 1_000..2_500) level else 20.0); time += FRAME_MS }
            verdict
        }
        assertEquals(Verdict.FINISHED, heard(1_500.0))
        assertEquals(Verdict.NOTHING, heard(200.0))   // the television
        assertEquals(0.0, voiceLevel(ShortArray(0)), 0.0)
    }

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
