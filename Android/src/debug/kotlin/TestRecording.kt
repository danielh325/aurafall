package local.aurafall.phone

import android.content.Context
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Debug builds only: hears `files/say.pcm` (16 kHz mono 16-bit) instead of the microphone, because the emulator's can't be fed. */
fun testRecording(context: Context): ShortArray? {
    val file = File(context.filesDir, "say.pcm").takeIf { it.exists() } ?: return null
    val samples = ByteBuffer.wrap(file.readBytes()).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
    return ShortArray(samples.remaining()).also { samples.get(it) }
}
