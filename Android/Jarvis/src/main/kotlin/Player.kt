package local.aurafall.phone

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** Shows the Mac's video on [surface], each picture as soon as it is ready. [onSize] hears how large the Mac's screen is. */
class Player(private val surface: Surface, private val onSize: (Int, Int) -> Unit) {
    private val thread = HandlerThread("player").apply { start() }
    private var decoder: Decoder? = null
    private var size: Pair<Int, Int>? = null

    /** Holds the thread while the decoder is busy. Anything that goes wrong is an [IOException]; a new view then begins with a whole picture. */
    fun show(frame: Frame, shown: () -> Unit) {
        if (size != frame.width to frame.height) {   // the first one, or the mouse has moved to another display
            restart()
            size = frame.width to frame.height
            onSize(frame.width, frame.height)
        }
        try { (decoder ?: Decoder(frame).also { decoder = it }).show(frame, shown) } catch (e: IllegalStateException) { throw IOException("The video can't be decoded", e) }
    }

    /** What comes next begins with a whole picture. */
    fun restart() {
        decoder?.close()
        decoder = null
        size = null
    }

    fun close() {
        restart()
        thread.quitSafely()
    }

    private inner class Decoder(first: Frame) {
        private val free = LinkedBlockingQueue<Int>()   // its empty buffers
        private val waiting = ConcurrentHashMap<Long, () -> Unit>()
        @Volatile private var problem: MediaCodec.CodecException? = null
        private val codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_HEVC)

        init {
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, first.width, first.height)
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 shl 20)
            if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            codec.setCallback(object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(codec: MediaCodec, index: Int) { free.add(index) }
                override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                    try { codec.releaseOutputBuffer(index, true) } catch (_: IllegalStateException) { return }   // just closed
                    waiting.remove(info.presentationTimeUs)?.invoke()
                }
                override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
                    Log.w("Aurafall", "The video can't be decoded", e)
                    problem = e
                }
                override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) { }
            }, Handler(thread.looper))
            codec.configure(format, surface, null, 0)
            codec.start()
        }

        fun show(frame: Frame, shown: () -> Unit) {
            var index: Int? = null
            repeat(PATIENCE) { if (index == null && problem == null) index = free.poll(100, TimeUnit.MILLISECONDS) }
            val at = index ?: throw IOException("The decoder is stuck", problem)
            val buffer = codec.getInputBuffer(at) ?: throw IOException("The decoder is gone")
            if (buffer.remaining() < frame.data.size) throw IOException("The picture is too large")
            buffer.put(frame.data)
            waiting[frame.number.toLong()] = shown
            codec.queueInputBuffer(at, 0, frame.data.size, frame.number.toLong(), 0)
        }

        fun close() {
            try { codec.stop() } catch (_: IllegalStateException) { }
            codec.release()
        }
    }

    private companion object { const val PATIENCE = 30 }   // tenths of a second
}
