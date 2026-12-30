package local.aurafall.phone

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch

/** Never block the microphone on a network write. Keep the full recording for older Macs
 * and slow connections. Only a final /say can ask the Mac to act. */
class LiveAudio(private val scope: CoroutineScope, private val mac: Mac, val lang: String) : AutoCloseable {
    val id = UUID.randomUUID().toString()
    private data class Part(val data: ByteArray, val preview: Boolean)
    private val queue = Channel<Part>(4)
    private val pending = ByteArrayOutputStream()
    private var previewAt = 0
    private var queued = 0
    @Volatile private var received = 0
    /** What the Mac thinks of the words up to a pause: where that was, and whether they are a whole sentence. */
    @Volatile private var judged: Pair<Int, Boolean>? = null
    private var asking: Job? = null
    private val upload = scope.launch {
        try {
            for (part in queue) {
                mac.audio(id, lang, received, part.data, part.preview)
                received += part.data.size
                if (part.preview && mac.judges) ask(received)
            }
        } catch (_: IOException) {
            // Fall back to /say with the same request ID.
        } catch (e: Refused) {
            if (e.status == 404) mac.judges = false   // the paired Mac may predate live audio
        } finally {
            queue.cancel()
        }
    }

    /** Not in line with the sound: that goes on while the Mac thinks. */
    private fun ask(at: Int) {
        asking?.cancel()
        asking = scope.launch {
            try { judged = at to mac.isWhole(id, at) } catch (_: IOException) { } catch (e: Refused) { if (e.status == 404) mac.judges = false }
        }
    }

    /** How long to wait in this pause. This phone only hears that it is quiet; the Mac knows the words. An older Mac doesn't say. */
    val patience: Int get() {
        if (!mac.judges) return EndOfSpeech.PAUSE_MS
        val (at, isWhole) = judged ?: return EndOfSpeech.UNSURE_MS
        return if (at != previewAt) EndOfSpeech.UNSURE_MS else if (isWhole) EndOfSpeech.PAUSE_MS else EndOfSpeech.THINKS_MS
    }

    /** Called on the microphone thread after any local greeting check. */
    fun write(bytes: ByteArray, end: EndOfSpeech) {
        pending.write(bytes)
        if (!end.heardSpeech) return
        if (end.quietMs == 0) previewAt = 0
        if (previewAt != 0) return
        val preview = end.quietMs >= 180
        if (!preview && pending.size() < 8 * FRAME_SAMPLES * 2) return
        if (!upload.isActive) return
        val data = pending.toByteArray()
        if (!queue.trySend(Part(data, preview)).isSuccess) {
            close()
            return
        }
        queued += data.size
        pending.reset()
        if (preview) previewAt = queued
    }

    /** A pause can become the end or be followed by more words. Only trim the final silence. */
    fun finish(pcm: ByteArray, confirm: Confirm?, byItself: ByItself? = null, at: Long = System.currentTimeMillis(), isLocked: Boolean = false, isPhoneLocked: Boolean = isLocked): Request {
        close()
        val size = if (previewAt in 1..pcm.size) previewAt else pcm.size
        val offset = received.takeIf { it in 1..size && it == queued } ?: 0
        val audio = if (size == pcm.size) pcm else pcm.copyOf(size)
        val ended = at - (pcm.size - size) / 32
        return Request("audio/wav", wav(audio), confirm, lang, byItself, ended, id, offset, isLocked, isPhoneLocked)
    }

    override fun close() {
        queue.cancel()
        upload.cancel()
        asking?.cancel()
    }
}
