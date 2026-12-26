package local.aurafall.phone

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.sqrt

const val SAMPLE_RATE = 16_000
const val FRAME_MS = 30
const val FRAME_SAMPLES = SAMPLE_RATE * FRAME_MS / 1000

/** Puts a WAV header in front of 16-bit mono samples. */
fun wav(pcm: ByteArray, rate: Int = SAMPLE_RATE): ByteArray =
    ByteBuffer.allocate(44 + pcm.size).order(ByteOrder.LITTLE_ENDIAN)
        .put("RIFF".toByteArray()).putInt(36 + pcm.size).put("WAVEfmt ".toByteArray()).putInt(16)
        .putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
        .put("data".toByteArray()).putInt(pcm.size).put(pcm).array()

fun loudness(samples: ShortArray, count: Int): Double {
    if (count <= 0) return 0.0
    var sum = 0.0
    for (i in 0 until count) sum += samples[i].toDouble() * samples[i]
    return sqrt(sum / count)
}

/** Tells from loudness alone when someone has finished talking: well above the background, then quiet again. */
class EndOfSpeech {
    enum class Verdict { LISTENING, FINISHED, NOTHING }

    private var background = 0.0
    private var total = 0
    private var speech = 0
    private var quiet = 0
    val heardSpeech get() = speech >= MIN_SPEECH_MS
    /** The Mac takes no longer recordings. */
    val isFull get() = total >= MAX_MS

    /** Takes the loudness of the next [FRAME_MS]. */
    fun hear(loudness: Double): Verdict {
        total += FRAME_MS
        if (total <= WARM_UP_MS) return Verdict.LISTENING   // microphones start with silence or a click
        // Follows the background down quickly and up slowly, so talking doesn't count as background but a passing bus soon does.
        background = when {
            background == 0.0 -> loudness
            loudness < background -> background * 0.7 + loudness * 0.3
            else -> background * 1.008
        }.coerceAtLeast(QUIETEST_SPEECH / ABOVE_BACKGROUND)
        if (loudness > background * ABOVE_BACKGROUND) { speech += FRAME_MS; quiet = 0 } else quiet += FRAME_MS
        return when {
            total >= MAX_MS -> if (heardSpeech) Verdict.FINISHED else Verdict.NOTHING
            heardSpeech && quiet >= PAUSE_MS -> Verdict.FINISHED
            !heardSpeech && total >= NOTHING_MS -> Verdict.NOTHING
            else -> Verdict.LISTENING
        }
    }

    companion object {
        const val MAX_MS = 60_000
        const val PAUSE_MS = 1_300
        const val NOTHING_MS = 7_000
        const val MIN_SPEECH_MS = 150
        const val WARM_UP_MS = 150
        private const val ABOVE_BACKGROUND = 2.5
        private const val QUIETEST_SPEECH = 50.0
    }
}

/** Two short notes with soft edges, as 16-bit mono samples. */
fun tone(first: Double, second: Double): ShortArray {
    val note = SAMPLE_RATE * 90 / 1000
    return ShortArray(note * 2) { i ->
        val t = (i % note).toDouble() / note
        val pitch = if (i < note) first else second
        (Math.sin(2 * Math.PI * pitch * (i % note) / SAMPLE_RATE) * Math.sin(Math.PI * t) * max(0.0, 1 - t * 0.4) * 6_000).toInt().toShort()
    }
}
