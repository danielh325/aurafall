package local.aurafall.phone

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Takes what this phone itself is saying out of what its microphone hears, so people can talk over it. The same as `EchoCanceller.swift` on the Mac, where it was measured
 * with recordings of 36 laptops and phones: it keeps learning how sound gets from the speaker to the microphone, for each frequency and for each 16 ms that it may be late
 * (a partitioned-block frequency-domain Kalman filter). Not made for more than one thread.
 */
class EchoCanceller {
    /** The strengths of 256 frequencies, without the lowest and the highest one, which hold no speech. */
    private class Spectrum { val re = FloatArray(BLOCK); val im = FloatArray(BLOCK) }

    private val recent = FloatArray(2 * BLOCK)
    private var played = Array(LATEST) { Spectrum() }   // the newest first
    private val path = Array(LATEST) { Spectrum() }
    private val doubt = Array(LATEST) { FloatArray(BLOCK) { 1f } }
    private val rest = FloatArray(BLOCK)   // how loud each frequency is without the echo
    // What the filter can't take out (small speakers distort) is estimated from how much was left when only the phone spoke.
    private val left = FloatArray(BLOCK) { 1f }
    private val heardPower = FloatArray(BLOCK)
    private val echoPower = FloatArray(BLOCK)
    private var levelHeard = 0f
    private var levelLeft = 0f
    private val before = FloatArray(BLOCK)
    private val tail = FloatArray(BLOCK)

    private val fft = Fft(2 * BLOCK)
    private val a = FloatArray(2 * BLOCK)
    private val b = FloatArray(2 * BLOCK)
    private val sound = FloatArray(2 * BLOCK)
    private val total = FloatArray(BLOCK)
    private val step = FloatArray(BLOCK)
    private val error = Spectrum()
    private val change = Spectrum()
    private val echo = Spectrum()

    /** A new recording: the last one is over, but the room is still the same. */
    fun begin() {
        recent.fill(0f)
        played.forEach { it.re.fill(0f); it.im.fill(0f) }
    }

    /** One [BLOCK] of the microphone, and what was playing at that time. [clean] gets it without the echo, and [damped] with what still sounds like the echo made quieter:
     * good for telling whether someone is talking, but it eats some of their words. */
    fun clean(microphone: FloatArray, playing: FloatArray, clean: FloatArray, damped: FloatArray) {
        recent.copyInto(recent, 0, BLOCK, 2 * BLOCK)
        playing.copyInto(recent, BLOCK, 0, BLOCK)
        val oldest = played.last()
        System.arraycopy(played, 0, played, 1, LATEST - 1)
        played[0] = oldest
        spectrum(recent, oldest)
        echo.re.fill(0f); echo.im.fill(0f)
        for (p in 0 until LATEST) {
            val x = played[p]; val w = path[p]
            for (i in 1 until BLOCK) {
                echo.re[i] += x.re[i] * w.re[i] - x.im[i] * w.im[i]
                echo.im[i] += x.re[i] * w.im[i] + x.im[i] * w.re[i]
            }
        }
        samples(echo, sound)
        for (i in 0 until BLOCK) clean[i] = microphone[i] - sound[BLOCK + i]
        learn(clean)
        levelHeard = 0.9f * levelHeard + 0.1f * power(microphone)
        levelLeft = 0.9f * levelLeft + 0.1f * power(clean)
        if (levelLeft > levelHeard) left.fill(1f)   // the phone was moved, or its volume changed: what it learned is wrong now
        damp(clean, damped)
    }

    private fun power(x: FloatArray): Float { var sum = 0f; for (v in x) sum += v * v; return sum / x.size }

    private fun learn(cleaned: FloatArray) {
        sound.fill(0f, 0, BLOCK)
        cleaned.copyInto(sound, BLOCK)
        spectrum(sound, error)
        for (i in 0 until BLOCK) {
            rest[i] = rest[i] * 0.8f + (error.re[i] * error.re[i] + error.im[i] * error.im[i]) * 0.2f
            total[i] = QUIET + 2 * rest[i]
        }
        for (p in 0 until LATEST) { val x = played[p]; val d = doubt[p]; for (i in 0 until BLOCK) total[i] += (x.re[i] * x.re[i] + x.im[i] * x.im[i]) * d[i] }
        val kept = MEMORY * MEMORY
        for (p in 0 until LATEST) {
            val x = played[p]; val w = path[p]; val d = doubt[p]
            for (i in 0 until BLOCK) {
                step[i] = d[i] / total[i]
                change.re[i] = (x.re[i] * error.re[i] + x.im[i] * error.im[i]) * step[i]
                change.im[i] = (x.re[i] * error.im[i] - x.im[i] * error.re[i]) * step[i]
            }
            samples(change, sound)
            sound.fill(0f, BLOCK, 2 * BLOCK)   // a block can't be later than its own length
            spectrum(sound, change)
            for (i in 0 until BLOCK) {
                w.re[i] = (w.re[i] + change.re[i]) * MEMORY
                w.im[i] = (w.im[i] + change.im[i]) * MEMORY
                val loud = x.re[i] * x.re[i] + x.im[i] * x.im[i]
                d[i] = d[i] * (1 - 0.5f * step[i] * loud) * kept + (QUIET + w.re[i] * w.re[i] + w.im[i] * w.im[i]) * (1 - kept)
            }
        }
    }

    private fun damp(cleaned: FloatArray, out: FloatArray) {
        for (i in 0 until BLOCK) { sound[i] = before[i] * WINDOW[i]; sound[BLOCK + i] = cleaned[i] * WINDOW[BLOCK + i] }
        cleaned.copyInto(before)
        spectrum(sound, change)
        for (i in 0 until BLOCK) {
            heardPower[i] = heardPower[i] * 0.6f + (change.re[i] * change.re[i] + change.im[i] * change.im[i]) * 0.4f
            echoPower[i] = echoPower[i] * 0.6f + (echo.re[i] * echo.re[i] + echo.im[i] * echo.im[i]) * 0.4f
            val share = heardPower[i] / (echoPower[i] + QUIET)
            left[i] = if (share < left[i]) 0.9f * left[i] + 0.1f * share else minOf(1f, left[i] * LEFT_RISE)
            val gain = maxOf(LEAST, 1 - DAMPING * left[i] * echoPower[i] / (heardPower[i] + QUIET))
            change.re[i] *= gain
            change.im[i] *= gain
        }
        samples(change, sound)
        for (i in 0 until BLOCK) {
            out[i] = sound[i] * WINDOW[i] + tail[i]
            tail[i] = sound[BLOCK + i] * WINDOW[BLOCK + i]
        }
    }

    private fun spectrum(samples: FloatArray, into: Spectrum) {
        samples.copyInto(a)
        b.fill(0f)
        fft.run(a, b)
        a.copyInto(into.re, 0, 0, BLOCK)
        b.copyInto(into.im, 0, 0, BLOCK)
        into.re[0] = 0f
        into.im[0] = 0f
    }

    private fun samples(spectrum: Spectrum, into: FloatArray) {
        // The way back is the way there with the signs of one half turned round.
        a[0] = 0f; b[0] = 0f; a[BLOCK] = 0f; b[BLOCK] = 0f
        for (i in 1 until BLOCK) {
            a[i] = spectrum.re[i]; b[i] = -spectrum.im[i]
            a[2 * BLOCK - i] = spectrum.re[i]; b[2 * BLOCK - i] = spectrum.im[i]
        }
        fft.run(a, b)
        for (i in into.indices) into[i] = a[i] / (2 * BLOCK)
    }

    companion object {
        const val BLOCK = 256   // samples at 16 kHz
        private const val LATEST = 24   // blocks: sound that arrives up to 0.38 s late still counts as the echo
        private const val MEMORY = 0.9995f   // how much of what it learned it trusts a block later
        private const val QUIET = 1e-6f
        private const val DAMPING = 16f
        private const val LEFT_RISE = 1.005f
        private const val LEAST = 0.03f
        private val WINDOW = FloatArray(2 * BLOCK) { sqrt(0.5 * (1 - cos(2 * PI * it / (2 * BLOCK)))).toFloat() }
    }
}

/** A plain fast Fourier transform of [size] values, a power of two. */
class Fft(private val size: Int) {
    private val order = IntArray(size).also { for (i in 1 until size) it[i] = it[i shr 1] shr 1 or if (i and 1 == 1) size shr 1 else 0 }
    private val re = FloatArray(size / 2) { cos(2 * PI * it / size).toFloat() }
    private val im = FloatArray(size / 2) { -sin(2 * PI * it / size).toFloat() }

    fun run(x: FloatArray, y: FloatArray) {
        for (i in 0 until size) { val j = order[i]; if (i < j) { val a = x[i]; x[i] = x[j]; x[j] = a; val b = y[i]; y[i] = y[j]; y[j] = b } }
        var half = 1
        while (half < size) {
            val stride = size / (2 * half)
            var from = 0
            while (from < size) {
                var k = 0
                for (i in from until from + half) {
                    val j = i + half
                    val a = x[j] * re[k] - y[j] * im[k]
                    val b = x[j] * im[k] + y[j] * re[k]
                    x[j] = x[i] - a; y[j] = y[i] - b
                    x[i] += a; y[i] += b
                    k += stride
                }
                from += 2 * half
            }
            half *= 2
        }
    }
}
