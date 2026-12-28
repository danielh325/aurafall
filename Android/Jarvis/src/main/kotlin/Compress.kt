package local.aurafall.phone

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.util.Log
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A recording as AAC, in about an eighth of the space. Null if this phone can't do that. */
fun aac(pcm: ByteArray, rate: Int = SAMPLE_RATE): ByteArray? {
    val codec = try { MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC) } catch (e: Exception) {
        Log.w("Aurafall", "No AAC", e)
        return null
    }
    try {
        codec.configure(MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, 1).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 32_000)
            setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
        }, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val out = ByteArrayOutputStream()
        val info = MediaCodec.BufferInfo()
        var at = 0
        var isFed = false
        val end = System.nanoTime() + 5_000_000_000
        while (System.nanoTime() < end) {
            if (!isFed) codec.dequeueInputBuffer(5_000).takeIf { it >= 0 }?.let { i ->
                val buffer = codec.getInputBuffer(i)!!
                val count = minOf(buffer.remaining(), pcm.size - at)
                buffer.put(pcm, at, count)
                isFed = at + count == pcm.size
                codec.queueInputBuffer(i, 0, count, at * 500_000L / rate, if (isFed) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                at += count
            }
            val i = codec.dequeueOutputBuffer(info, 5_000)
            if (i < 0) continue
            if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                val frame = ByteArray(info.size)
                codec.getOutputBuffer(i)!!.apply { position(info.offset) }.get(frame)
                out.write(adts(frame.size, rate))
                out.write(frame)
            }
            codec.releaseOutputBuffer(i, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return out.toByteArray()
        }
    } catch (e: IllegalStateException) { Log.w("Aurafall", "AAC failed", e) } finally { codec.release() }   // the plain recording goes instead
    return null
}

/** What stands in front of each AAC frame of [size] bytes, so that the file explains itself. */
fun adts(size: Int, rate: Int): ByteArray {
    val index = listOf(96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000).indexOf(rate)
    val all = size + 7
    return byteArrayOf(0xFF.toByte(), 0xF1.toByte(), (1 shl 6 or (index shl 2)).toByte(), (1 shl 6 or (all shr 11)).toByte(), (all shr 3).toByte(), (all and 7 shl 5 or 0x1F).toByte(), 0xFC.toByte())
}

/** 16-bit sound from a quarter of the space, as the Mac packs it (`Wave.pack`): the first sample, a step, 1 if the last half byte is unused, then 4 bits for each of the others. */
fun unpack(data: ByteArray): ByteArray {
    if (data.size < 4 || data[2] !in STEPS.indices) return ByteArray(0)
    var last = (data[0].toInt() and 0xFF) or (data[1].toInt() shl 8)
    var step = data[2].toInt()
    val count = 1 + (data.size - 4) * 2 - (if (data[3].toInt() == 1) 1 else 0)
    val out = ByteBuffer.allocate(count * 2).order(ByteOrder.LITTLE_ENDIAN).putShort(last.toShort())
    for (i in 0 until count - 1) {
        val both = data[4 + i / 2].toInt()
        val code = if (i % 2 == 0) both and 15 else both shr 4 and 15
        val size = STEPS[step]
        val change = size / 8 + (if (code and 4 != 0) size else 0) + (if (code and 2 != 0) size / 2 else 0) + (if (code and 1 != 0) size / 4 else 0)
        last = (if (code and 8 != 0) last - change else last + change).coerceIn(-32768, 32767)
        step = (step + CHANGES[code and 7]).coerceIn(STEPS.indices)
        out.putShort(last.toShort())
    }
    return out.array()
}
private val CHANGES = intArrayOf(-1, -1, -1, -1, 2, 4, 6, 8)
private val STEPS = intArrayOf(7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
    337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
    6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767)
private operator fun IntRange.contains(byte: Byte) = byte.toInt() in this
