package local.aurafall.phone

import android.content.Context
import android.os.SystemClock
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Debug builds only: hears `files/say.pcm` (16 kHz mono 16-bit) instead of the microphone, because the emulator's can't be fed. */
fun testRecording(context: Context): ShortArray? {
    File(context.filesDir, "stream.pcm").takeIf { it.exists() }?.let { stream ->   // goes on in real time, whoever listens: write it anew to begin again
        if (stream.lastModified() != streamed) { streamed = stream.lastModified(); began = SystemClock.elapsedRealtime() }
        val all = ByteBuffer.wrap(stream.readBytes()).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val past = ((SystemClock.elapsedRealtime() - began) * SAMPLE_RATE / 1000).coerceAtMost(all.remaining().toLong()).toInt()
        return ShortArray(all.remaining() - past).also { all.position(past); all.get(it) }
    }
    val file = File(context.filesDir, "say.pcm").takeIf { it.exists() } ?: return null
    val samples = ByteBuffer.wrap(file.readBytes()).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
    return ShortArray(samples.remaining()).also { samples.get(it) }
}

private var streamed = 0L
private var began = 0L

/** With a number such as 0.35 in `files/echo`, the pretend microphone also hears what the phone plays: [played], quieter and a little dull. */
fun testEcho(context: Context, frame: ShortArray, played: FloatArray) {
    val gain = File(context.filesDir, "echo").takeIf { it.exists() }?.readText()?.trim()?.toFloatOrNull() ?: return
    for (i in frame.indices) {
        dull += (played[i] - dull) * 0.6f
        frame[i] = (frame[i] + kotlin.math.tanh(dull * 1.5f) / 1.5f * gain * 32_768).toInt().coerceIn(-32_768, 32_767).toShort()
    }
}
private var dull = 0f
