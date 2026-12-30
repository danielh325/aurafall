package local.aurafall.phone

import android.media.AudioTimestamp
import android.media.AudioTrack

/** Tells [ear] what a [track] plays and when it can be heard, so that it can be taken out of what the microphone hears. Made for one reply, and used by the thread that plays it. */
class Echo(private val track: AudioTrack, private val rate: Int, private val ear: (FloatArray, Double) -> Unit) {
    private val stamp = AudioTimestamp()
    private val thirds = TwoThirds()
    private val isUsual = rate == SAMPLE_RATE * 3 / 2
    private var waiting = FloatArray(0)   // at 16 kHz, played but not told yet, or still to be played
    private var told = 0L   // samples at 16 kHz
    private var written = 0L   // frames
    private val began = System.nanoTime()

    /** The next [count] bytes of 16-bit sound were handed to the track, or silence if there is no [part]. */
    fun wrote(part: ByteArray?, at: Int, count: Int) {
        val sound = FloatArray(count / 2) { i -> if (part == null) 0f else ((part[at + 2 * i + 1].toInt() shl 8) or (part[at + 2 * i].toInt() and 0xFF)) / 32_768f }
        written += sound.size
        waiting += if (isUsual) thirds.take(sound) else if (rate == SAMPLE_RATE) sound else stretched(sound)
    }
    private var position = 0.0
    private var last = 0f
    /** For the voices of the phone itself, whatever their rate. */
    private fun stretched(sound: FloatArray): FloatArray {
        val out = ArrayList<Float>()
        val step = rate.toDouble() / SAMPLE_RATE
        while (position < sound.size) {
            val i = position.toInt()
            val before = if (i == 0) last else sound[i - 1]
            out += before + (sound[i] - before) * (position - i).toFloat()
            position += step
        }
        position -= sound.size
        if (sound.isNotEmpty()) last = sound.last()
        return out.toFloatArray()
    }

    /** Call this every few hundredths of a second. */
    fun tick() {
        val now = System.nanoTime()
        val isKnown = track.getTimestamp(stamp) && stamp.framePosition > 0
        if (!isKnown && now - began < 200_000_000) return   // it takes a moment to begin
        val (frame, time) = if (isKnown) stamp.framePosition to stamp.nanoTime else track.playbackHeadPosition.toLong() to now
        // As if it had gone on evenly since then, but never further than there is sound.
        val heard = minOf(frame + (now - time) * rate / 1_000_000_000, written)
        val count = (heard * SAMPLE_RATE / rate - told).toInt().coerceIn(0, waiting.size)
        if (count == 0) return
        val start = time / 1e9 + (told * rate.toDouble() / SAMPLE_RATE - frame) / rate
        val part = waiting.copyOf(count)
        waiting = waiting.copyOfRange(count, waiting.size)
        told += count
        ear(part, start)
    }
}
