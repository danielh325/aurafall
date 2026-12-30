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

/** The sound in a plain recording: 16-bit, mono. */
class Wav(val pcm: ByteArray, val rate: Int) {
    companion object {
        fun read(file: ByteArray): Wav? {
            if (file.size < 44 || String(file, 0, 4) != "RIFF" || String(file, 8, 4) != "WAVE") return null
            val data = ByteBuffer.wrap(file).order(ByteOrder.LITTLE_ENDIAN)
            var at = 12
            var rate = 0
            while (at + 8 <= file.size) {
                val name = String(file, at, 4)
                val size = data.getInt(at + 4).let { if (it < 0 || at + 8 + it > file.size) file.size - at - 8 else it }   // some leave the size open
                if (name == "fmt ") {
                    if (size < 16 || data.getShort(at + 8).toInt() != 1 || data.getShort(at + 10).toInt() != 1 || data.getShort(at + 22).toInt() != 16) return null
                    rate = data.getInt(at + 12)
                }
                if (name == "data") return if (rate in 8_000..48_000) Wav(file.copyOfRange(at + 8, at + 8 + size / 2 * 2), rate) else null
                at += 8 + size + size % 2
            }
            return null
        }
    }
}

fun loudness(samples: ShortArray, count: Int): Double {
    if (count <= 0) return 0.0
    var sum = 0.0
    for (i in 0 until count) sum += samples[i].toDouble() * samples[i]
    return sqrt(sum / count)
}

/** How loud somebody speaks: the loudest third of a second. */
fun voiceLevel(samples: ShortArray): Double {
    val levels = (0..samples.size - FRAME_SAMPLES step FRAME_SAMPLES).map { loudness(samples.copyOfRange(it, it + FRAME_SAMPLES), FRAME_SAMPLES) }.sortedDescending().take(10)
    return if (levels.isEmpty()) 0.0 else levels.average()
}

/** Tells from loudness alone when someone has finished talking: well above the background and [atLeast], then quiet again. */
class EndOfSpeech(private var background: Double = 0.0, private val nothingAfter: Int = NOTHING_MS, private val atLeast: Double = 0.0, private val warmUp: Int = WARM_UP_MS, /** How long a pause ends the request. See [LiveAudio.patience]. */ var patience: Int = PAUSE_MS) {
    enum class Verdict { LISTENING, FINISHED, NOTHING }

    private var total = 0
    private var speech = 0
    private var quiet = 0
    val quietMs get() = quiet
    val heardSpeech get() = speech >= MIN_SPEECH_MS
    /** The Mac takes no longer recordings. */
    val isFull get() = total >= MAX_MS

    /** Takes the loudness of the next [FRAME_MS]. */
    fun hear(loudness: Double): Verdict {
        total += FRAME_MS
        if (total <= warmUp) return Verdict.LISTENING   // microphones start with silence or a click
        // Follows the background down quickly and up slowly, so talking doesn't count as background but a passing bus soon does.
        background = follow(background, loudness)
        if (loudness > maxOf(background * ABOVE_BACKGROUND, atLeast)) { speech += FRAME_MS; quiet = 0 } else quiet += FRAME_MS
        return when {
            total >= MAX_MS -> if (heardSpeech) Verdict.FINISHED else Verdict.NOTHING
            heardSpeech && quiet >= patience -> Verdict.FINISHED
            !heardSpeech && total >= nothingAfter -> Verdict.NOTHING
            else -> Verdict.LISTENING
        }
    }

    companion object {
        const val MAX_MS = 60_000
        /** Enough after a whole sentence … */
        const val PAUSE_MS = 600
        /** … as long as nobody knows whether it was one … */
        const val UNSURE_MS = 1_000
        /** … and after "open Instagram and then". */
        const val THINKS_MS = 2_000
        const val NOTHING_MS = 7_000
        const val MIN_SPEECH_MS = 150
        const val WARM_UP_MS = 150
        const val ABOVE_BACKGROUND = 2.5
        const val QUIETEST_SPEECH = 50.0

        fun follow(background: Double, loudness: Double) = when {
            background == 0.0 -> loudness
            loudness < background -> background * 0.7 + loudness * 0.3
            else -> background * 1.008
        }.coerceAtLeast(QUIETEST_SPEECH / ABOVE_BACKGROUND)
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
