package local.aurafall.phone

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh
import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TalkOverTest {
    /** Something like speech: syllables of a changing pitch. */
    private fun speech(seconds: Double, seed: Int, pitch: Double): FloatArray {
        val random = Random(seed)
        val out = FloatArray((seconds * SAMPLE_RATE).toInt())
        var at = 0
        while (at < out.size) {
            val length = (SAMPLE_RATE * random.nextDouble(0.12, 0.3)).toInt()
            val f = pitch * random.nextDouble(0.8, 1.3)
            val colors = DoubleArray(18) { random.nextDouble(0.1, 1.0) / (1 + it / 4) }
            if (random.nextDouble() > 0.2) for (i in 0 until minOf(length, out.size - at)) {
                val loud = sin(PI * i / length)
                out[at + i] = ((colors.indices.sumOf { colors[it] * sin(2 * PI * f * (it + 1) * i / SAMPLE_RATE) } * 0.05 + random.nextDouble(-0.2, 0.2)) * loud).toFloat()
            }
            at += length
        }
        return out
    }
    /** 45 ms late, distorted by a small speaker and with the room's echo. */
    private fun throughTheRoom(x: FloatArray): FloatArray {
        val random = Random(7)
        val room = FloatArray(1_600) { if (it == 0) 0.8f else (random.nextDouble(-0.08, 0.08) * exp(-6.9 * it / 1_600)).toFloat() }
        val bent = FloatArray(x.size) { tanh(x[it] / 2) * 2 }
        return FloatArray(x.size) { i -> var sum = 0f; for (k in room.indices) { val j = i - 720 - k; if (j < 0) break; sum += bent[j] * room[k] }; sum + random.nextDouble(-0.0005, 0.0005).toFloat() }
    }
    private fun db(x: FloatArray, from: Double, to: Double) = 10 * log10((from * SAMPLE_RATE).toInt().until((to * SAMPLE_RATE).toInt()).sumOf { (x[it] * x[it]).toDouble() } / ((to - from) * SAMPLE_RATE) + 1e-12)

    @Test fun `takes the reply out and leaves the person in`() {
        val reply = speech(8.0, 1, 110.0)
        val person = speech(2.0, 2, 210.0).map { it * 0.6f }.toFloatArray()
        val mic = throughTheRoom(reply).also { for (i in person.indices) it[5 * SAMPLE_RATE + i] += person[i] }
        var voices = 0
        val ear = TalkOver { block -> (sqrt(block.sumOf { (it * it).toDouble() } / block.size) > 0.01).also { if (it) voices++ } }
        assertEquals(false, ear.knowsTheRoom)
        for (round in 0..1) {
            ear.begin()
            var clean = FloatArray(0)
            val noticed = ArrayList<Double>()
            for (at in 0 until reply.size - 480 step 480) {
                val time = 100.0 + 60 * round + at.toDouble() / SAMPLE_RATE
                // What was played is known a little later than what was heard.
                if (at >= 480) ear.playing(reply.copyOfRange(at - 480, at), time - 0.03)
                val heard = ear.hear(mic.copyOfRange(at, at + 480), time)
                clean += heard.sound
                if (heard.isTalking) noticed += at.toDouble() / SAMPLE_RATE
            }
            assertTrue(ear.knowsTheRoom)
            assertTrue("${db(mic, 3.0, 5.0)} to ${db(clean, 3.0, 4.7)}", db(mic, 3.0, 5.0) - db(clean, 3.0, 4.7) > if (round == 0) 10 else 20)
            if (round == 1) {
                assertTrue("$noticed", noticed.none { it in 1.0..5.0 } && noticed.any { it in 5.0..6.2 })
                val kept = db(clean, 5.0, 7.0) - db(person, 0.0, 2.0)
                assertTrue("$kept", abs(kept) < 2)
            }
        }
    }

    @Test fun `keeps sound in time`() {
        val track = Track()
        track.add(floatArrayOf(1f, 2f, 3f), 10.0)
        assertArrayEquals(floatArrayOf(2f, 3f, 0f, 0f), track.part(10 + 1.0 / SAMPLE_RATE, 4), 0f)
        track.add(floatArrayOf(4f), track.end + 0.001)   // two clocks are never quite the same
        assertEquals(4, track.size)
        track.add(floatArrayOf(5f), track.end + 0.5)
        assertEquals(8_005, track.size)
        track.add(floatArrayOf(7f), track.end - 0.015)   // the one before came late: nothing said so far is lost
        assertEquals(8_006, track.size)
        track.forget(track.end - 1.0 / SAMPLE_RATE)
        assertArrayEquals(floatArrayOf(7f), track.part(track.start, track.size), 0f)
        track.add(floatArrayOf(6f), 99.0)
        assertEquals(99.0, track.start, 0.0)
        assertEquals(1, track.size)
    }

    @Test fun `the Mac's 24 kHz become 16, whatever the pieces`() {
        fun wave(rate: Int) = FloatArray(rate / 2) { (0.5 * sin(2 * PI * 440 * it / rate)).toFloat() }
        val thirds = TwoThirds()
        val random = Random(1)
        var out = FloatArray(0)
        val all = wave(24_000)
        var at = 0
        while (at < all.size) { val n = minOf(random.nextInt(1, 700), all.size - at); out += thirds.take(all.copyOfRange(at, at + n)); at += n }
        assertEquals(8_000.0, out.size.toDouble(), 12.0)
        val want = wave(16_000)
        // Only a little later, by less than a millisecond.
        val off = (-16..16).minOf { shift -> (1_000 until 7_000).maxOf { abs(out[it] - want[it + shift]) } }
        assertTrue("$off", off < 0.05)
    }

    @Test fun `reads plain recordings only`() {
        val pcm = ByteArray(400) { it.toByte() }
        val file = wav(pcm, 24_000)
        assertArrayEquals(pcm, Wav.read(file)!!.pcm)
        assertEquals(24_000, Wav.read(file)!!.rate)
        assertNull(Wav.read(ByteArray(100)))
        assertNull(Wav.read(file.copyOf().also { it[22] = 2 }))   // stereo
        assertEquals(100, Wav.read(file.copyOf(144))!!.pcm.size)   // cut off
    }
}
