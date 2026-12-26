package local.aurafall.phone

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** The sound or the microphone belongs to something else, such as a phone call. */
class SoundBusy : Exception("Something else is using the sound right now.")

/** Records and plays. Other apps pause only while it does. */
class Sound(private val context: Context) {
    enum class Tone(val samples: ShortArray) {
        START(tone(660.0, 880.0)), END(tone(880.0, 660.0)), PROBLEM(tone(392.0, 330.0)), SILENCE(ShortArray(SAMPLE_RATE / 10))
    }

    private val audio = context.getSystemService(AudioManager::class.java)
    @Volatile private var isFinished = false
    /** While the button is held, only letting go ends the recording, not a pause to think. */
    @Volatile var isHeld = false

    /** When headphones or a car last connected, in time since the phone started. */
    var connectedAt = -60_000L; private set

    init {
        audio.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            private var knowsOthers = false   // the first call only lists what is already there
            override fun onAudioDevicesAdded(added: Array<AudioDeviceInfo>) {
                if (knowsOthers && added.any { it.type in HEADPHONES }) connectedAt = SystemClock.elapsedRealtime()
                knowsOthers = true
            }
        }, null)
    }

    /** News nobody is waiting for, as from a background agent, is only read out into headphones or if this phone may ring. */
    val mayInterrupt get() = audio.ringerMode == AudioManager.RINGER_MODE_NORMAL ||
        audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in HEADPHONES }

    /** The headset button goes to the app that made the last sound, so this makes one nobody hears. Music keeps the button. */
    suspend fun claimHeadsetButton() { if (!audio.isMusicActive) play(Tone.SILENCE, inCall = false) }

    fun finishRecording() { isFinished = true }

    /** Records until the person stops talking or [finishRecording]. Null if there was nothing to hear. */
    suspend fun record(onLevel: (Double) -> Unit): ByteArray? = withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE) {
        isFinished = false
        try {
            val headset = connectHeadset()
            play(Tone.START, headset != null)
            val pcm = listen(headset, onLevel)
            play(Tone.END, headset != null)
            pcm
        } finally { disconnectHeadset() }
    }

    /** Plays the Mac's recording, or says [text] with the phone's own voice for [lang]. False if the phone has none. */
    suspend fun say(recording: ByteArray?, text: String, lang: Lang): Boolean = withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) {
        if (recording != null && play(recording)) return@withFocus true
        val spoken = if (text.isEmpty()) null else synthesize(text, lang)
        if (spoken != null && play(spoken)) return@withFocus true
        play(Tone.PROBLEM, inCall = false)   // nothing on this phone can say it: at least say that something happened
        text.isEmpty()
    }

    fun close() {
        voice?.shutdown()
        voice = null
    }

    /** Cancels [use] when something else takes over, such as a phone call. */
    private suspend fun <T> withFocus(gain: Int, use: suspend () -> T): T = coroutineScope {
        val job = coroutineContext.job
        val request = AudioFocusRequest.Builder(gain).setAudioAttributes(attributes(inCall = false))
            .setOnAudioFocusChangeListener {
                if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    Log.i("Aurafall", "Something else took over the sound")
                    job.cancel()
                }
            }
            .build()
        if (audio.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) throw SoundBusy()
        try { use() } finally { audio.abandonAudioFocusRequest(request) }
    }

    private fun attributes(inCall: Boolean): AudioAttributes = AudioAttributes.Builder()
        .setUsage(if (inCall) AudioAttributes.USAGE_VOICE_COMMUNICATION else AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()

    // MARK: Recording

    @SuppressLint("MissingPermission")   // Phone checks before it gets here
    private suspend fun listen(headset: AudioDeviceInfo?, onLevel: (Double) -> Unit): ByteArray? = withContext(Dispatchers.IO) {
        testRecording(context)?.let { samples ->
            var at = 0
            return@withContext collect(onLevel) { frame ->
                delay(FRAME_MS.toLong())
                for (i in frame.indices) frame[i] = samples.getOrElse(at++) { 0 }
                frame.size
            }
        }
        val format = AudioFormat.Builder().setSampleRate(SAMPLE_RATE).setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()
        val microphone = try {
            AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.VOICE_RECOGNITION).setAudioFormat(format)
                .setBufferSizeInBytes(SAMPLE_RATE * 2).build()
        } catch (e: UnsupportedOperationException) {
            Log.w("Aurafall", "No microphone", e)
            throw SoundBusy()
        }
        try {
            headset?.let { h -> microphone.preferredDevice = audio.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull { it.type == h.type } }
            microphone.startRecording()
            if (microphone.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw SoundBusy()
            collect(onLevel) { frame -> microphone.read(frame, 0, frame.size) }
        } finally { microphone.release() }
    }

    private suspend fun collect(onLevel: (Double) -> Unit, read: suspend (ShortArray) -> Int): ByteArray? = withContext(Dispatchers.IO) {
        val frame = ShortArray(FRAME_SAMPLES)
        val pcm = ByteArrayOutputStream()
        val end = EndOfSpeech()
        while (!isFinished) {
            ensureActive()
            val count = read(frame)
            if (count <= 0) throw SoundBusy()
            for (i in 0 until count) { pcm.write(frame[i].toInt()); pcm.write(frame[i].toInt() shr 8) }
            val level = loudness(frame, count)
            onLevel(level)
            val verdict = end.hear(level)
            if (isHeld && !end.isFull) continue
            when (verdict) {
                EndOfSpeech.Verdict.LISTENING -> {}
                EndOfSpeech.Verdict.FINISHED -> break
                EndOfSpeech.Verdict.NOTHING -> return@withContext null
            }
        }
        pcm.toByteArray().takeIf { it.size > SAMPLE_RATE }   // less than half a second is a double press, not a request
    }

    // MARK: The headset's own microphone

    private var onHeadsetChange: AudioManager.OnCommunicationDeviceChangedListener? = null

    /** Opens the Bluetooth headset's microphone. Null without one: then it's the wired headset's or the phone's, as Android decides. */
    private suspend fun connectHeadset(): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT < 31) return null   // shortcut: Android 10 and 11 use the phone's microphone; startBluetoothSco if someone still needs it
        val headset = audio.availableCommunicationDevices.firstOrNull {
            it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO || it.type == AudioDeviceInfo.TYPE_BLE_HEADSET
        } ?: return null
        val isReady = CompletableDeferred<Unit>()
        val listener = AudioManager.OnCommunicationDeviceChangedListener { now ->
            // While its microphone is on, a headset reports its button as "hang up", which closes the connection: the second press.
            if (now?.id == headset.id) isReady.complete(Unit) else if (isReady.isCompleted) finishRecording()
        }
        audio.addOnCommunicationDeviceChangedListener(context.mainExecutor, listener)
        onHeadsetChange = listener
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        val isOpen = audio.setCommunicationDevice(headset) &&
            (audio.communicationDevice?.id == headset.id || withTimeoutOrNull(HEADSET_MS) { isReady.await() } != null)
        isReady.complete(Unit)
        if (!isOpen) disconnectHeadset()
        return headset.takeIf { isOpen }
    }

    private fun disconnectHeadset() {
        if (Build.VERSION.SDK_INT < 31) return
        onHeadsetChange?.let {
            audio.removeOnCommunicationDeviceChangedListener(it)
            audio.clearCommunicationDevice()
            audio.mode = AudioManager.MODE_NORMAL
        }
        onHeadsetChange = null
    }

    // MARK: Playing

    private suspend fun play(tone: Tone, inCall: Boolean) {
        val samples = tone.samples
        val track = try {
            AudioTrack.Builder().setAudioAttributes(attributes(inCall)).setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(samples.size * 2)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(SAMPLE_RATE).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()).build()
        } catch (e: UnsupportedOperationException) {   // everything else still works without it
            Log.w("Aurafall", "No tone", e)
            return
        }
        try {
            track.write(samples, 0, samples.size)
            track.play()
            delay(samples.size * 1000L / SAMPLE_RATE + 60)
        } finally { track.release() }
    }

    /** False if Android can't play it. */
    private suspend fun play(recording: ByteArray): Boolean {
        val player = MediaPlayer()
        val isPlayed = CompletableDeferred<Boolean>()
        val unplugged = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {   // not out loud for everyone; it can still be read in the app
                Log.i("Aurafall", "Headphones gone, so the reply stops")
                isPlayed.complete(true)
            }
        }
        context.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        try {
            player.setAudioAttributes(attributes(inCall = false))
            player.setOnPreparedListener { it.start() }
            player.setOnCompletionListener { isPlayed.complete(true) }
            player.setOnErrorListener { _, what, extra ->
                Log.w("Aurafall", "Can't play the reply ($what, $extra)")
                isPlayed.complete(false)
                true
            }
            player.setDataSource(object : MediaDataSource() {
                override fun getSize() = recording.size.toLong()
                override fun close() {}
                override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
                    if (position >= recording.size) return -1
                    val count = minOf(size, recording.size - position.toInt())
                    recording.copyInto(buffer, offset, position.toInt(), position.toInt() + count)
                    return count
                }
            })
            player.prepareAsync()
            return isPlayed.await()
        } finally {
            player.release()
            context.unregisterReceiver(unplugged)
        }
    }

    private var voice: TextToSpeech? = null

    private suspend fun voice(): TextToSpeech? {
        voice?.let { return it }
        val status = CompletableDeferred<Int>()
        val engine = TextToSpeech(context) { status.complete(it) }
        try {
            if (withTimeoutOrNull(VOICE_MS) { status.await() } == TextToSpeech.SUCCESS) voice = engine
        } finally { if (voice != engine) engine.shutdown() }
        return voice
    }

    /** The text as a recording, so that the phone's voice is played, paused and stopped like the Mac's. */
    private suspend fun synthesize(text: String, lang: Lang): ByteArray? {
        val engine = voice() ?: return null
        val locale = when {
            lang == Lang.ZH -> Locale.SIMPLIFIED_CHINESE
            text.any { it.code > 0x2FF && it.isLetter() } -> Locale.getDefault()
            else -> Locale.US
        }
        if (engine.setLanguage(locale) < TextToSpeech.LANG_AVAILABLE) return null   // or it would read it with the voice of another language
        val file = File(context.cacheDir, "voice.wav")
        val isDone = CompletableDeferred<Boolean>()
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) { isDone.complete(true) }
            @Deprecated("Android still requires it") override fun onError(id: String?) { isDone.complete(false) }
        })
        try {
            val started = engine.synthesizeToFile(text.take(TextToSpeech.getMaxSpeechInputLength() - 1), null, file, UUID.randomUUID().toString())
            if (started != TextToSpeech.SUCCESS || withTimeoutOrNull(VOICE_MS * 2) { isDone.await() } != true) return null
            return withContext(Dispatchers.IO) { file.readBytes() }
        } catch (e: IOException) {
            Log.w("Aurafall", "No recording from the phone's voice", e)
            return null
        } finally { file.delete() }
    }

    private companion object {
        @SuppressLint("InlinedApi")   // older Androids just never report the newest
        val HEADPHONES = setOf(AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_HEARING_AID)
        const val HEADSET_MS = 3_000L
        const val VOICE_MS = 5_000L
    }
}
