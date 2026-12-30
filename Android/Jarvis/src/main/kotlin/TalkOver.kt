package local.aurafall.phone

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtSession
import android.content.Context
import android.util.Log
import java.io.IOException
import java.nio.FloatBuffer
import java.nio.LongBuffer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/** 16 kHz sound and when it was played or heard, in seconds. */
class Track {
    var start = 0.0; private set
    private var samples = FloatArray(0)
    var size = 0; private set
    val end get() = start + size.toDouble() / SAMPLE_RATE

    /** The clocks of the speaker and the microphone differ a little, and the canceller gets used to that. Moving the sound each time it would not. */
    fun add(new: FloatArray, time: Double) {
        val gap = if (size == 0) GONE else ((time - end) * SAMPLE_RATE).roundToInt()
        if (gap >= GONE || gap < -EARLY) { start = time; size = 0 } else if (gap > INEXACT) put(FloatArray(gap))
        put(new)
    }
    private fun put(new: FloatArray) {
        if (samples.size < size + new.size) samples = samples.copyOf(maxOf(2 * samples.size, size + new.size))
        new.copyInto(samples, size)
        size += new.size
    }
    /** Silence where there is nothing. */
    fun part(time: Double, count: Int): FloatArray {
        val first = ((time - start) * SAMPLE_RATE).roundToInt()
        return FloatArray(count) { i -> (first + i).let { if (it in 0 until size) samples[it] else 0f } }
    }
    fun forget(before: Double) {
        val old = ((before - start) * SAMPLE_RATE).roundToInt().coerceIn(0, size)
        samples.copyInto(samples, 0, old, size)
        size -= old
        start += old.toDouble() / SAMPLE_RATE
    }

    private companion object {
        const val INEXACT = 160
        const val EARLY = 3_200   // still fits the canceller. After a part that came late, the next ones seem to come too early
        const val GONE = SAMPLE_RATE
    }
}

/** Listens while this phone talks: takes the reply out of what the microphone hears and notices when somebody talks over it. As `TalkOver.swift` on the Mac.
 * What is played and what is heard may come from two threads. [hearsVoice] tells of each block whether there is a voice in it. */
class TalkOver(private val hearsVoice: (FloatArray) -> Boolean) {
    private class Block(val sound: FloatArray, val isVoice: Boolean)
    private var canceller = EchoCanceller()
    private var played = Track()
    private var heard = Track()
    private val clean = ArrayDeque<Block>()
    private var sinceLook = AGAIN
    private var began = 0   // where in [clean] somebody began to talk
    private var learned = 0   // blocks of a reply heard in this room

    /** What the speaker plays. */
    @Synchronized fun playing(samples: FloatArray, time: Double) = played.add(samples, time - MARGIN)

    class Heard(val sound: FloatArray, val isTalking: Boolean)
    /** What the microphone hears. Returns it without the reply, up to [PATIENCE] later, and whether somebody seems to talk. */
    @Synchronized fun hear(samples: FloatArray, time: Double): Heard {
        heard.add(samples, time)
        val out = ArrayList<FloatArray>()
        var isTalking = false
        while (heard.size >= BLOCK && (played.end >= heard.start + BLOCK_TIME || heard.end - heard.start > PATIENCE)) {
            val playing = played.part(heard.start, BLOCK)
            val next = FloatArray(BLOCK)
            val damped = FloatArray(BLOCK)
            canceller.clean(heard.part(heard.start, BLOCK), playing, next, damped)
            if (level(playing) > AUDIBLE) learned++
            heard.forget(heard.start + BLOCK_TIME)
            clean.add(Block(next, hearsVoice(damped)))
            out += next
            sinceLook++
            if (sinceLook >= AGAIN && voiced(LATEST) >= VOICED) { sinceLook = 0; isTalking = true; began = beginning() }
        }
        played.forget(heard.start - 1)
        while (clean.size > KEPT) { clean.removeFirst(); began = maxOf(0, began - 1) }
        return Heard(joined(out), isTalking)
    }

    private fun voiced(count: Int): Int = clean.subList(maxOf(0, clean.size - count), clean.size).count { it.isVoice }
    /** Somebody has been talking in the last moment, also after the reply is over. */
    @Synchronized fun isStillTalking(): Boolean = voiced(LATEST) >= VOICED
    /** Or may just be beginning to. */
    @Synchronized fun mayBeTalking(): Boolean = voiced(LATEST) >= 2

    private fun beginning(): Int {
        var first = clean.size
        var silence = 0
        for (i in clean.indices.reversed()) {
            if (silence > BREATH) break
            if (clean[i].isVoice) { first = i; silence = 0 } else silence++
        }
        return maxOf(0, first - ONSET)
    }

    /** Everything since somebody began to talk, without the reply. [anew]: they may have begun since it last seemed so. */
    @Synchronized fun words(anew: Boolean = false): FloatArray {
        if (anew) began = beginning()
        return joined(clean.subList(began, clean.size).map { it.sound })
    }
    /** The last [seconds], without the reply. */
    @Synchronized fun lately(seconds: Double): FloatArray = joined(clean.subList(maxOf(0, clean.size - (seconds / BLOCK_TIME).toInt()), clean.size).map { it.sound })
    /** The end of the recording, which was still waiting for what the speaker plays. */
    @Synchronized fun rest(): FloatArray = heard.part(heard.start, heard.size).also { heard = Track() }

    /** A new reply. How the sound gets from the speaker to the microphone is remembered. */
    @Synchronized fun begin() {
        canceller.begin()
        clean.clear()
        played = Track(); heard = Track()
        sinceLook = AGAIN; began = 0
    }
    /** Another microphone or speaker. */
    @Synchronized fun forget() { canceller = EchoCanceller(); learned = 0 }
    /** Until then much of the reply is left in the sound, and can be taken for somebody's words. */
    val knowsTheRoom: Boolean @Synchronized get() = learned >= LEARNING

    private fun joined(parts: List<FloatArray>): FloatArray {
        val all = FloatArray(parts.sumOf { it.size })
        var at = 0
        for (part in parts) { part.copyInto(all, at); at += part.size }
        return all
    }
    private fun level(x: FloatArray): Float { var sum = 0f; for (v in x) sum += v * v; return kotlin.math.sqrt(sum / x.size) }

    companion object {
        private const val BLOCK = EchoCanceller.BLOCK
        private const val BLOCK_TIME = BLOCK.toDouble() / SAMPLE_RATE
        /** What the speaker plays is known a little after it is heard. If it still isn't after this long, nothing was playing. */
        private const val PATIENCE = 0.25
        /** A sound that seemed to come after its own echo couldn't be taken out, and clocks aren't exact. */
        private const val MARGIN = 0.03
        /** So many of the latest blocks (16 ms each) have to be a voice. Then it is looked at again after that many more. */
        private const val VOICED = 10
        private const val LATEST = 16
        private const val AGAIN = 20
        private const val KEPT = 500   // blocks: 8 s
        private const val BREATH = 25   // 0.4 s
        private const val ONSET = 19   // 0.3 s
        private const val LEARNING = 190   // 3 s
        private const val AUDIBLE = 0.003f
    }
}

/** Hears whether anybody is speaking, however quietly: Silero VAD, the same as on the Mac. It looks at 32 ms at a time. */
class VoiceDetector private constructor(private val env: OrtEnvironment, private val model: OrtSession) : AutoCloseable {
    private val sound = FloatArray(STEP)
    private var filled = 0
    private var hidden = FloatArray(2 * 64)
    private var cell = FloatArray(2 * 64)
    private var isVoice = false

    fun reset() { filled = 0; hidden.fill(0f); cell.fill(0f); isVoice = false }

    fun hear(samples: FloatArray): Boolean {
        for (sample in samples) {
            sound[filled++] = sample
            if (filled == STEP) { filled = 0; look() }
        }
        return isVoice
    }

    private fun look() = OnnxTensor.createTensor(env, FloatBuffer.wrap(sound), longArrayOf(1, STEP.toLong())).use { x ->
        OnnxTensor.createTensor(env, LongBuffer.wrap(longArrayOf(SAMPLE_RATE.toLong())), longArrayOf()).use { rate ->
            OnnxTensor.createTensor(env, FloatBuffer.wrap(hidden), longArrayOf(2, 1, 64)).use { h ->
                OnnxTensor.createTensor(env, FloatBuffer.wrap(cell), longArrayOf(2, 1, 64)).use { c ->
                    model.run(mapOf("input" to x, "sr" to rate, "h" to h, "c" to c)).use { out ->
                        isVoice = (out[0] as OnnxTensor).floatBuffer.get(0) >= ENOUGH
                        hidden = FloatArray(128).also { (out[1] as OnnxTensor).floatBuffer.get(it) }
                        cell = FloatArray(128).also { (out[2] as OnnxTensor).floatBuffer.get(it) }
                    }
                }
            }
        }
    }
    override fun close() = model.close()

    companion object {
        private const val STEP = 512
        private const val ENOUGH = 0.3f
        /** Null if this phone can't run it. */
        fun load(context: Context): VoiceDetector? = try {
            val env = OrtEnvironment.getEnvironment()
            val options = OrtSession.SessionOptions().apply { setIntraOpNumThreads(1); setInterOpNumThreads(1) }
            VoiceDetector(env, env.createSession(context.assets.open("wake/silero_vad.onnx").use { it.readBytes() }, options))
        } catch (e: OrtException) { cannot(e) } catch (e: IOException) { cannot(e) } catch (e: LinkageError) { cannot(e) }
        private fun cannot(e: Throwable): VoiceDetector? { Log.w("Aurafall", "Can't listen while speaking", e); return null }
    }
}

/** Two thirds of the samples: the Mac's voice comes at 24 kHz, the microphone hears at 16. Keeps the end of one part for the next. */
class TwoThirds {
    private var line = FloatArray(TAPS)
    private var phase = 0   // of the doubled sound
    fun take(samples: FloatArray): FloatArray {
        val all = line + samples
        val out = ArrayList<Float>(samples.size * 2 / 3 + 1)
        // Doubled, filtered and every third one kept.
        while (true) {
            val at = phase / 2
            if (at + TAPS > all.size) break
            var sum = 0f
            val odd = phase % 2
            for (i in 0 until TAPS) sum += all[at + i] * FILTER[2 * (TAPS - 1 - i) + odd]
            out += sum
            phase += 3
        }
        val used = minOf(phase / 2, all.size)
        line = all.copyOfRange(used, all.size)
        phase -= 2 * used
        return out.toFloatArray()
    }
    private companion object {
        const val TAPS = 16
        val FILTER = FloatArray(2 * TAPS) { i ->
            val x = i - (2 * TAPS - 1) / 2.0
            val cut = 7_600.0 / 24_000   // of half the doubled rate
            val sinc = if (x == 0.0) cut else sin(PI * cut * x) / (PI * x)
            (2 * sinc * (0.54 - 0.46 * cos(2 * PI * i / (2 * TAPS - 1)))).toFloat()
        }
    }
}
