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
import android.media.AudioRecordingConfiguration
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield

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
    @Volatile private var unpluggedAt = -60_000L

    /** Headphones have gone [since] then, so it would be out loud for everyone. It can still be read in the app. */
    fun hasLostHeadphones(since: Long) = unpluggedAt >= since && connectedAt <= unpluggedAt

    init {
        audio.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            private var knowsOthers = false   // the first call only lists what is already there
            override fun onAudioDevicesAdded(added: Array<AudioDeviceInfo>) {
                ear?.forget()
                if (knowsOthers && added.any { it.type in HEADPHONES }) connectedAt = SystemClock.elapsedRealtime()
                knowsOthers = true
            }
            override fun onAudioDevicesRemoved(removed: Array<AudioDeviceInfo>) {
                ear?.forget()   // from now on it sounds different
                if (removed.any { it.type in HEADPHONES } && !hasHeadphones) unpluggedAt = SystemClock.elapsedRealtime()
            }
        }, null)
    }

    /** News nobody is waiting for, as from a background agent, is only read out into headphones or if this phone may ring. */
    val mayInterrupt get() = !isQuiet && (audio.ringerMode == AudioManager.RINGER_MODE_NORMAL || hasHeadphones)
    private val hasHeadphones get() = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in HEADPHONES }

    /** Nothing makes a sound by itself then, whatever the phone is set to; it vibrates where a sound would say something. Whoever asks gets a quiet answer. */
    @Volatile var quiet: Quiet? = null
    val isQuiet get() = quiet?.isNow == true
    /** How loud a voice is. The Mac has the same. */
    private val volume get() = if (isQuiet) 0.3f else 1f

    /** The headset button goes to the app that made the last sound, so this makes one nobody hears. Music keeps the button. */
    suspend fun claimHeadsetButton() { if (!audio.isMusicActive) play(Tone.SILENCE, inCall = false) }

    fun finishRecording() { isFinished = true }
    /** Android gives the microphone to one app at a time. The others hear nothing, and aren't told unless they ask. */
    var onSilenced: (Boolean) -> Unit = { }

    /** Somebody is saying something without the button right now. */
    @Volatile var isMidSentence = false; private set

    /** Which microphone is recording. Bluetooth headphones may refuse theirs, and then it is the phone's, perhaps in a pocket. */
    enum class Microphone { PHONE, HEADSET }
    @Volatile var microphone = Microphone.PHONE; private set

    /** Says something short, or gives the notes where there is no such recording. A phone that is on silent vibrates instead. */
    suspend fun greet(recording: ByteArray?) {
        if (!mayInterrupt) return buzz()
        withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) { if (recording == null || !play(recording)) play(Tone.END, inCall = false) }
    }

    /** The bar or the button turned the conversation on or off. */
    suspend fun mark(isOn: Boolean) = if (mayInterrupt) withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) { play(if (isOn) Tone.START else Tone.END, inCall = false) } else buzz()

    fun buzz() { context.getSystemService(Vibrator::class.java)?.vibrate(VibrationEffect.createOneShot(BUZZ_MS, VibrationEffect.DEFAULT_AMPLITUDE)) }

    // MARK: "Hey Jarvis"

    /** What was said without a button: the sound, where the name ends in it, in ms, if it is in there, and when it was over. */
    class Said(val pcm: ByteArray, val nameEnds: Int?, val goesOn: Boolean = true, val goodbye: Boolean = false, val at: Long = System.currentTimeMillis())

    /** A call rings or is going on. Nobody is listened to then. */
    val isInCall get() = audio.mode != AudioManager.MODE_NORMAL

    @Volatile private var conversation: AudioFocusRequest? = null

    /** Music and videos pause from now until [release], not only while somebody speaks. False if something more important has the sound. */
    fun hold(onLost: () -> Unit): Boolean {
        if (conversation != null) return true
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE).setAudioAttributes(attributes(inCall = false))
            .setOnAudioFocusChangeListener { if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) onLost() }.build()
        if (audio.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        conversation = request
        return true
    }

    fun release() {
        conversation?.let(audio::abandonAudioFocusRequest)
        conversation = null
    }

    /** How loud the name was. Whoever goes on talking to the phone is about as loud; the room, the television and the end of the phone's own answer aren't. */
    @Volatile private var calledAt = 0.0
    /** Somebody pressed, so there is no name to compare a voice with. */
    fun forgetCaller() { calledAt = 0.0 }

    /** Listening has to keep up with the sound, and a phone in a pocket gives other threads little time. */
    private val listener = Executors.newSingleThreadExecutor { work -> Thread({ Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO); work.run() }, "listener") }.asCoroutineDispatcher()

    /**
     * Listens on this phone until [word] is said, for hours if need be, on the phone's own microphone. Other apps keep the sound meanwhile.
     * [isForUs] then decides, while the recording goes on so that nothing is lost: false goes back to waiting.
     * Returns what was said in the same breath, or if they wait for an answer ([Said.goesOn] is false) only the name.
     * Where [word] isn't sure, [isName] listens to the last seconds again, while this goes on listening.
     */
    suspend fun waitForName(word: WakeWord, live: LiveAudio, onLevel: (Double) -> Unit, isName: suspend (ByteArray) -> Boolean, isForUs: suspend () -> Boolean): Said = withContext(listener) {
        var asking: Deferred<Boolean>? = null
        try { withMicrophone(null) { read ->
            word.reset()
            Log.i("Aurafall", "Waiting for the name")
            val lately = Lately((NAME_MS + ASKS_MS) * SAMPLE_RATE / 1000)
            var askedAt = -ASK_STEPS
            val step = ShortArray(WakeWord.STEP)
            var steps = 0
            var ignoreUntil = 0
            while (true) {
                ensureActive()
                if (!read.fill(step) || steps++ % CALL_STEPS == 0 && isInCall) throw SoundBusy()
                lately.add(step)
                val phrase = word.hear(step)
                if (phrase == Greeting.BYE) ignoreUntil = steps + 12
                val asked = asking
                var since = 0   // steps that were heard after the name
                if (phrase != Greeting.HELLO) {
                    if (asked?.isCompleted == true) {
                        asking = null
                        if (!asked.await() || steps < ignoreUntil) continue
                        since = steps - askedAt
                    } else {
                        if (word.takeMaybe() != null && asked == null && steps >= ignoreUntil && steps - askedAt >= ASK_STEPS) {
                            val heard = lately.last(NAME_MS * SAMPLE_RATE / 1000)
                            askedAt = steps
                            asking = async(Dispatchers.Main) { isName(bytes(heard, heard.size)) }
                        }
                        continue
                    }
                } else if (steps < ignoreUntil) continue
                asking?.cancel()
                asking = null
                followName(read, word, lately, since, live, onLevel, isForUs)?.let { return@withMicrophone it }
                word.reset()
                lately.clear()
            }
            @Suppress("UNREACHABLE_CODE") throw SoundBusy()
        } } finally { asking?.cancel() }
    }

    /** [since]: so many steps in [lately] came after the name. They may have the beginning of a request in them. */
    private suspend fun followName(read: Read, word: WakeWord, lately: Lately, since: Int, live: LiveAudio,
                                   onLevel: (Double) -> Unit, isForUs: suspend () -> Boolean): Said? = coroutineScope {
        val after = lately.last(since * WakeWord.STEP)
        var replayed = 0
        val volume = lately.last(NAME_MS * SAMPLE_RATE / 1000 + after.size).let { voiceLevel(it.copyOf(it.size - after.size)) }
        val answer = async(Dispatchers.Main) { isForUs() }
        // Keep a small overlap for a command that started before detection. A standalone
        // greeting only sends the coordination signal.
        val overlap = lately.last(2 * WakeWord.STEP + after.size).let { it.copyOf(it.size - after.size) }
        val pcm = ByteArrayOutputStream().apply { write(bytes(overlap, overlap.size)) }
        var sent = false
        // The last consonant can outlast the detector. Keep those samples in the
        // overlap, but do not count them as the start of a separate request.
        val end = EndOfSpeech(word.background, atLeast = volume * NEAR, warmUp = 60)
        val frame = ShortArray(FRAME_SAMPLES)
        var verdict = EndOfSpeech.Verdict.LISTENING
        var time = 0
        var endedAt = 0L
        isFinished = false
        try { while (true) {
            if (answer.isCompleted) {
                if (!answer.await()) return@coroutineScope null
                calledAt = volume
                if (!end.heardSpeech && replayed + frame.size > after.size && time >= WAITS_MS && end.quietMs >= DRAWS_BREATH_MS) return@coroutineScope Said(byteArrayOf(), null, goesOn = false)
                if (verdict == EndOfSpeech.Verdict.FINISHED) return@coroutineScope Said(pcm.toByteArray(), null, at = endedAt)
            }
            if (replayed + frame.size <= after.size) {
                after.copyInto(frame, 0, replayed, replayed + frame.size)
                replayed += frame.size
            } else if (!read.fill(frame)) throw SoundBusy()
            time += FRAME_MS
            if (verdict != EndOfSpeech.Verdict.LISTENING) continue   // they have finished, and only the answer is missing
            val chunk = bytes(frame, frame.size)
            pcm.write(chunk)
            val level = loudness(frame, frame.size)
            if (answer.isCompleted) onLevel(level)
            end.patience = live.patience
            verdict = if (isFinished && end.heardSpeech) EndOfSpeech.Verdict.FINISHED else end.hear(level)
            isMidSentence = end.heardSpeech
            if (answer.isCompleted && answer.await() && end.heardSpeech) {
                live.write(if (sent) chunk else pcm.toByteArray(), end)
                sent = true
            }
            endedAt = System.currentTimeMillis()
        } } finally { isMidSentence = false }
        @Suppress("UNREACHABLE_CODE") null
    }

    /**
     * The next thing somebody says while the conversation is on. Null once [isOver]. Noises are left out; [onVoice] hears when a voice begins and ends.
     * Whoever says the name again gets it noted, as the Mac may have heard it too.
     */
    suspend fun recordNext(word: WakeWord, live: LiveAudio, onVoice: (Boolean) -> Unit, onLevel: (Double) -> Unit, isOver: () -> Boolean): Said? = withContext(listener) {
        withMicrophone(null) { read ->
            val frame = ShortArray(FRAME_SAMPLES)
            repeat(ECHO_MS / FRAME_MS) { if (!read.fill(frame)) throw SoundBusy() }
            word.reset()
            val step = ShortArray(WakeWord.STEP)
            var filled = 0
            fun greeting(): Greeting? {
                var found: Greeting? = null
                for (sample in frame) {
                    step[filled++] = sample
                    if (filled == step.size) { filled = 0; found = word.hear(step) }
                }
                return found
            }
            val before = Lately(BEFORE_MS * SAMPLE_RATE / 1000)
            var background = 0.0
            var loud = 0
            var frames = 0
            while (true) {
                ensureActive()
                if (!read.fill(frame) || frames++ % CALL_FRAMES == 0 && isInCall) throw SoundBusy()
                if (isOver()) return@withMicrophone null
                greeting()
                before.add(frame)
                val level = loudness(frame, frame.size)
                val least = maxOf(background * EndOfSpeech.ABOVE_BACKGROUND, EndOfSpeech.QUIETEST_SPEECH, calledAt * NEAR)
                loud = if (background > 0 && level > least) loud + 1 else 0
                background = EndOfSpeech.follow(background, level)
                if (loud < ONSET_FRAMES) continue
                loud = 0
                onVoice(true)
                val pcm = ByteArrayOutputStream().apply { before.last().let { write(bytes(it, it.size)) } }
                val end = EndOfSpeech(background, SHORT_MS, calledAt * NEAR, warmUp = 0)
                isFinished = false
                var nameEnds: Int? = null
                var started = false
                var checkingName = true
                var verdict = EndOfSpeech.Verdict.LISTENING
                while (verdict == EndOfSpeech.Verdict.LISTENING) {
                    ensureActive()
                    if (!read.fill(frame)) throw SoundBusy()
                    val chunk = bytes(frame, frame.size)
                    pcm.write(chunk)
                    // People pause between the two words, so it goes on looking after the sound has begun to go to the Mac. A longer sentence that ends in "bye" is the Mac's.
                    val phrase = if (nameEnds == null && pcm.size() / 32 < GREETING_MS) greeting() else null
                    if (phrase == Greeting.BYE) {
                        onVoice(false)
                        return@withMicrophone Said(byteArrayOf(), null, goodbye = true)
                    }
                    if (phrase == Greeting.HELLO) {
                        nameEnds = pcm.size() / 32
                        checkingName = false
                    }
                    val now = loudness(frame, frame.size)
                    onLevel(now)
                    // After its name in the middle of a conversation nothing goes to the Mac yet, so it can't judge either.
                    val named = nameEnds
                    end.patience = if (named == null) live.patience else if (pcm.size() / 32 - end.quietMs - named < 300) EndOfSpeech.PAUSE_MS else EndOfSpeech.UNSURE_MS
                    verdict = if (isFinished && end.heardSpeech) EndOfSpeech.Verdict.FINISHED else end.hear(now)
                    isMidSentence = end.heardSpeech
                    // Keep a possible standalone greeting private. Once the phrase window
                    // closes, stream the buffered onset and then each new frame.
                    if (pcm.size() / 32 >= 1700 || end.heardSpeech && end.quietMs >= 330) checkingName = false
                    if (!checkingName && nameEnds == null && end.heardSpeech) {
                        live.write(if (started) chunk else pcm.toByteArray(), end)
                        started = true
                    }
                }
                isMidSentence = false
                onVoice(false)
                before.clear()
                if (verdict == EndOfSpeech.Verdict.FINISHED) {
                    val duration = pcm.size() / 32
                    val goesOn = nameEnds == null || duration - nameEnds > end.quietMs + 180
                    return@withMicrophone Said(pcm.toByteArray(), nameEnds, goesOn)
                }
            }
            @Suppress("UNREACHABLE_CODE") null
        }
    }

    /** Waits for all of [frame]. False if the microphone is gone. */
    private suspend fun Read.fill(frame: ShortArray): Boolean = invoke(frame) == frame.size
    private fun bytes(samples: ShortArray, count: Int) = ByteArray(count * 2) { i -> (samples[i / 2].toInt() shr if (i % 2 == 0) 0 else 8).toByte() }

    /** One phrase for [WakeWord.learn], with the pause that somebody may leave in it. Null if nobody said anything. */
    suspend fun lesson(onLevel: (Double) -> Unit): ShortArray? = lesson(LESSON_PAUSE_MS, LESSON_MS, onLevel)
    /** A sentence read aloud, for the Mac to learn the voice from. */
    suspend fun sentence(onLevel: (Double) -> Unit): ByteArray? = lesson(SENTENCE_PAUSE_MS, SENTENCE_MS, onLevel, READS_FIRST_MS)?.let { bytes(it, it.size) }

    private suspend fun lesson(pause: Int, longest: Int, onLevel: (Double) -> Unit, begins: Int = EndOfSpeech.NOTHING_MS): ShortArray? = withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE) { withContext(listener) { withMicrophone(null) { read ->
        val frame = ShortArray(FRAME_SAMPLES)
        val end = EndOfSpeech(nothingAfter = begins, patience = pause)
        val all = ArrayList<ShortArray>()
        var verdict = EndOfSpeech.Verdict.LISTENING
        while (verdict == EndOfSpeech.Verdict.LISTENING && all.size * FRAME_MS < longest) {
            ensureActive()
            if (!read.fill(frame)) throw SoundBusy()
            all += frame.copyOf()
            val level = loudness(frame, frame.size)
            onLevel(level)
            verdict = end.hear(level)
        }
        if (!end.heardSpeech) return@withMicrophone null
        ShortArray(all.size * FRAME_SAMPLES) { all[it / FRAME_SAMPLES][it % FRAME_SAMPLES] }
    } } }

    // MARK: Talking over it

    private var detector: VoiceDetector? = null
    private var ear: TalkOver? = null
    private var triedEar = false
    @Volatile private var isOverhearing = false
    private val testPlayed = Track()

    private fun isPlayed(samples: FloatArray, time: Double) {
        if (isOverhearing) ear?.playing(samples, time)
        if (BuildConfig.DEBUG) synchronized(testPlayed) { testPlayed.add(samples, time); testPlayed.forget(time - 1) }
    }

    /**
     * Listens while this phone says something, until [isOver], and a moment longer as people often begin in its last word. Null if nobody talks over it.
     * [isTheirs] asks the Mac, with the sound since somebody began, and whether the phone already knows how it sounds in this room: what is left of the reply can sound like
     * anything, even "bye". [word] notices "Hey Jarvis" and "bye" sooner; leave it out if the reply itself has the name in it. With [onlyNamed] nothing else counts. [onTaken] stops the reply; then the rest is recorded as in [recordNext].
     */
    suspend fun overhear(word: WakeWord?, live: LiveAudio, onLevel: (Double) -> Unit, isOver: () -> Boolean, onlyNamed: Boolean, isTheirs: suspend (ByteArray, isSure: Boolean, isNamed: Boolean) -> Boolean, onTaken: suspend (Greeting?) -> Boolean): Said? = withContext(listener) {
        if (!triedEar) {
            triedEar = true
            detector = VoiceDetector.load(context)
            ear = detector?.let { TalkOver(it::hear) }
        }
        val ear = ear ?: return@withContext null
        detector?.reset()
        ear.begin()
        word?.reset()
        isOverhearing = true
        try { withMicrophone(null) { read -> coroutineScope {
            val frame = ShortArray(FRAME_SAMPLES)
            val floats = FloatArray(FRAME_SAMPLES)
            val step = ShortArray(WakeWord.STEP)
            var filled = 0
            var look: Deferred<Boolean>? = null
            var after = 0
            var frames = 0
            var found: Greeting? = null
            var isNew = false
            var around = 0.0
            var isAboutName = false
            var talkedAt = 0L
            while (true) {
                ensureActive()
                if (!read.fill(frame) || frames++ % CALL_FRAMES == 0 && isInCall) throw SoundBusy()
                for (i in frame.indices) floats[i] = frame[i] / 32_768f
                val heard = ear.hear(floats, read.time)
                if (word != null) for (sample in heard.sound) {
                    step[filled++] = short(sample)
                    if (filled == step.size) { filled = 0; word.hear(step)?.let { if (found == null) { found = it; isNew = true; word.reset() } } }
                }
                val now = SystemClock.elapsedRealtime()
                around = maxOf(loudness(frame, frame.size), around * 0.97)   // falls to a third in a second
                // Even the last inaudible rest of the reply still has words in it. Whoever talks to the phone is much louder than that, and about as loud as when they called it.
                fun isNear() = voiceLevel(shorts(ear.lately(NEAR_S))) >= maxOf(EndOfSpeech.QUIETEST_SPEECH, calledAt * NEAR, around * OVER)
                val isTalking = heard.isTalking && isNear()
                if (isTalking) talkedAt = now
                if (isNew && !isNear()) { isNew = false; found = null }
                if ((isNew || isTalking && !onlyNamed) && look == null) {
                    isAboutName = isNew
                    isNew = false
                    val words = pcm(if (isAboutName) ear.lately(NAMED_S) else ear.words())
                    val isSure = ear.knowsTheRoom
                    val isNamed = isAboutName
                    look = async(Dispatchers.Main) { isTheirs(words, isSure, isNamed) }
                }
                var isTaken = false
                if (look?.isCompleted == true) { 
                    isTaken = look.await()
                    look = null
                    if (!isTaken && isAboutName || isTaken && !isAboutName) found = null   // the Mac didn't hear the name, or something else is the reason
                }
                if (isOver()) {
                    after += FRAME_MS
                    // The reply is over, so by now a voice can only be somebody else's.
                    if (after >= AFTER_MS && !isTaken) { if (!onlyNamed && ear.isStillTalking() && isNear()) isTaken = true else if (look == null && (after >= AFTER_MS * 4 || !ear.mayBeTalking())) return@coroutineScope null }
                }
                if (!isTaken) continue
                look?.cancel()
                if (!withContext(Dispatchers.Main) { onTaken(found) }) return@coroutineScope null
                if (found == Greeting.BYE) return@coroutineScope Said(byteArrayOf(), null, goodbye = true)
                return@coroutineScope goOn(read, ear, frame, live, onLevel, isNamed = found == Greeting.HELLO, anew = found != null || now - talkedAt > RECENT_MS)
            }
            @Suppress("UNREACHABLE_CODE") null
        } } } finally { isOverhearing = false }
    }

    /** Somebody has talked over the reply: what they have said so far, and the rest until they have finished. */
    private suspend fun goOn(read: Read, ear: TalkOver, frame: ShortArray, live: LiveAudio, onLevel: (Double) -> Unit, isNamed: Boolean, anew: Boolean): Said {
        isFinished = false
        val pcm = ByteArrayOutputStream().apply { write(pcm(ear.words(anew))) }
        val nameEnds = if (isNamed) pcm.size() / 32 else null
        val levels = pcm.toByteArray().let { all -> (0..all.size - 2 * FRAME_SAMPLES step 2 * FRAME_SAMPLES).map { at -> loudness(ShortArray(FRAME_SAMPLES) { i -> ((all[at + 2 * i + 1].toInt() shl 8) or (all[at + 2 * i].toInt() and 0xFF)).toShort() }, FRAME_SAMPLES) } }
        val end = EndOfSpeech(levels.sorted().getOrElse(levels.size / 10) { 0.0 }, pcm.size() / 32 + NOBODY_MS, calledAt * NEAR, warmUp = 0, patience = EndOfSpeech.THINKS_MS)
        if (!isNamed) levels.forEach { end.hear(it) }
        var isSent = false
        var frames = 0
        val floats = FloatArray(FRAME_SAMPLES)
        while (true) {
            currentCoroutineContext().ensureActive()
            if (!read.fill(frame)) throw SoundBusy()
            // The last of the reply is still in the room for a moment.
            val chunk = if (frames < ECHO_FRAMES) {
                for (i in frame.indices) floats[i] = frame[i] / 32_768f
                pcm(ear.hear(floats, read.time).sound + if (++frames == ECHO_FRAMES) ear.rest() else FloatArray(0))
            } else bytes(frame, frame.size)
            pcm.write(chunk)
            val level = loudness(frame, frame.size)
            onLevel(level)
            end.patience = if (nameEnds == null) live.patience else if (pcm.size() / 32 - end.quietMs - nameEnds < 300) EndOfSpeech.PAUSE_MS else EndOfSpeech.UNSURE_MS
            val verdict = if (isFinished && end.heardSpeech) EndOfSpeech.Verdict.FINISHED else end.hear(level)
            isMidSentence = end.heardSpeech
            if (nameEnds == null && end.heardSpeech) {
                live.write(if (isSent) chunk else pcm.toByteArray(), end)
                isSent = true
            }
            // Only its name, and then nothing.
            if (verdict == EndOfSpeech.Verdict.NOTHING) return Said(pcm.toByteArray(), nameEnds, goesOn = nameEnds == null)
            if (verdict == EndOfSpeech.Verdict.FINISHED) return Said(pcm.toByteArray(), nameEnds)
        }
    }
    private fun shorts(samples: FloatArray) = ShortArray(samples.size) { short(samples[it]) }
    private fun short(sample: Float) = (sample * 32_768).toInt().coerceIn(-32_768, 32_767).toShort()
    private fun pcm(samples: FloatArray) = ByteArray(samples.size * 2) { i -> (short(samples[i / 2]).toInt() shr if (i % 2 == 0) 0 else 8).toByte() }

    /** The caller vibrates when the Mac accepts the request. */
    suspend fun record(live: LiveAudio, onLevel: (Double) -> Unit, onRecorded: (ByteArray) -> Unit): ByteArray? = withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE) {
        isFinished = false
        try {
            val headset = connectHeadset()
            play(Tone.START, headset != null)
            val pcm = listen(headset, live, onLevel)
            currentCoroutineContext().ensureActive()
            pcm?.let(onRecorded)
            pcm
        } finally { disconnectHeadset() }
    }

    /** Plays the Mac's recording, or says [text] with the phone's own voice for [lang]. False if the phone has none. */
    suspend fun say(recording: ByteArray?, text: String, lang: Lang, since: Long = SystemClock.elapsedRealtime()): Boolean = withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) {
        if (recording != null && playAll(recording, since)) return@withFocus true
        val spoken = if (text.isEmpty()) null else synthesize(text, lang)
        if (spoken != null && playAll(spoken, since)) return@withFocus true
        play(Tone.PROBLEM, inCall = false)   // nothing on this phone can say it: at least say that something happened
        text.isEmpty()
    }

    /** Plays 16-bit mono sound as it comes, or returns false if none does. */
    suspend fun play(parts: ReceiveChannel<Part>, rate: Int, since: Long, onSentence: (String) -> Unit = {}): Boolean {
        val first = parts.receiveCatching().getOrNull() ?: return false
        if (hasLostHeadphones(since)) return true
        return withFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) { play(first, parts, rate, onSentence) }
    }

    fun close() {
        voice?.shutdown()
        voice = null
    }

    /** Cancels [use] when something else takes over, such as a phone call. */
    private suspend fun <T> withFocus(gain: Int, use: suspend () -> T): T = coroutineScope {
        if (conversation != null) return@coroutineScope use()   // it has the sound already, and [Phone] ends all of it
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

    private suspend fun listen(headset: AudioDeviceInfo?, live: LiveAudio, onLevel: (Double) -> Unit): ByteArray? =
        withContext(Dispatchers.IO) { withMicrophone(headset) { read -> collect(live, onLevel, EndOfSpeech()) { read(it) } } }

    /** Fills part of the array and returns how much, or less than 1 if the microphone is gone. */
    private abstract class Read {
        /** When the last frame began, in seconds of [System.nanoTime]. */
        var time = 0.0; protected set
        abstract suspend operator fun invoke(frame: ShortArray): Int
    }

    @SuppressLint("MissingPermission")   // Phone checks before it gets here
    private suspend fun <T> withMicrophone(headset: AudioDeviceInfo?, use: suspend (Read) -> T): T {
        testRecording(context)?.let { samples ->
            var at = 0
            val began = SystemClock.elapsedRealtime()
            val beganAt = System.nanoTime() / 1e9
            return use(object : Read() {
                override suspend fun invoke(frame: ShortArray): Int {
                    yield()
                    // Holds the thread until that much has been said, as a real microphone does.
                    Thread.sleep((began + (at + frame.size) * 1000L / SAMPLE_RATE - SystemClock.elapsedRealtime()).coerceAtLeast(0))
                    time = beganAt + at.toDouble() / SAMPLE_RATE
                    for (i in frame.indices) frame[i] = samples.getOrElse(at++) { 0 }
                    testEcho(context, frame, synchronized(testPlayed) { testPlayed.part(time - 0.08, frame.size) })
                    return frame.size
                }
            })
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
            var isSilenced = false
            microphone.registerAudioRecordingCallback(context.mainExecutor, object : AudioManager.AudioRecordingCallback() {
                override fun onRecordingConfigChanged(all: List<AudioRecordingConfiguration>) {
                    val now = all.any { it.clientAudioSessionId == microphone.audioSessionId && it.isClientSilenced }
                    if (now != isSilenced) { isSilenced = now; onSilenced(now) }
                }
            })
            microphone.startRecording()
            if (microphone.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw SoundBusy()
            this.microphone = if (microphone.routedDevice?.type.let { it == null || it == AudioDeviceInfo.TYPE_BUILTIN_MIC }) Microphone.PHONE else Microphone.HEADSET
            val stamp = AudioTimestamp()
            var read = 0L
            return use(object : Read() {
                override suspend fun invoke(frame: ShortArray): Int {
                    yield()   // reading holds the thread, and whatever else runs on it has to get its turn
                    val count = microphone.read(frame, 0, frame.size)
                    if (count > 0) {
                        time = if (microphone.getTimestamp(stamp, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) stamp.nanoTime / 1e9 + (read - stamp.framePosition).toDouble() / SAMPLE_RATE
                            else System.nanoTime() / 1e9 - count.toDouble() / SAMPLE_RATE
                        read += count
                    }
                    return count
                }
            })
        } finally {
            isMidSentence = false
            microphone.release()
        }
    }

    private suspend fun collect(live: LiveAudio, onLevel: (Double) -> Unit, end: EndOfSpeech, read: suspend (ShortArray) -> Int): ByteArray? {
        val frame = ShortArray(FRAME_SAMPLES)
        val pcm = ByteArrayOutputStream()
        while (!isFinished) {
            currentCoroutineContext().ensureActive()
            val count = read(frame)
            if (count <= 0) throw SoundBusy()
            val chunk = bytes(frame, count)
            pcm.write(chunk)
            val level = loudness(frame, count)
            onLevel(level)
            end.patience = live.patience
            val verdict = end.hear(level)
            live.write(chunk, end)
            if (isHeld && !end.isFull) continue
            when (verdict) {
                EndOfSpeech.Verdict.LISTENING -> {}
                EndOfSpeech.Verdict.FINISHED -> break
                EndOfSpeech.Verdict.NOTHING -> return null
            }
        }
        return pcm.toByteArray().takeIf { it.size > SAMPLE_RATE }   // less than half a second is a double press, not a request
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
        if (isQuiet) { if (tone == Tone.START) buzz(); return }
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

    /** Of a reply: some of its [sound], or the words of the sentence that begins there. */
    class Part(val sound: ByteArray? = null, val sentence: String? = null)

    private suspend fun play(first: Part, more: ReceiveChannel<Part>, rate: Int, onSentence: (String) -> Unit): Boolean {
        val format = AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()
        val least = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val track = try {
            AudioTrack.Builder().setAudioAttributes(attributes(inCall = false)).setAudioFormat(format).setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(maxOf(least, rate / 4 * 2)).build()
        } catch (e: UnsupportedOperationException) {
            Log.w("Aurafall", "Can't play the reply as it comes", e)
            return false
        }
        return whilePluggedIn { isUnplugged ->
            withContext(Dispatchers.IO) {
                try {
                    val echo = Echo(track, rate, ::isPlayed)
                    track.setVolume(volume)
                    track.play()
                    var written = 0   // frames, and silence where the next sentence isn't there yet, so that it stays known when each of them is heard
                    var said = 0
                    var part: ByteArray? = first.sound
                    var at = 0
                    val sentences = ArrayDeque<Pair<Int, String>>()   // from which frame on they are heard
                    first.sentence?.let { sentences += 0 to it }
                    var isOver = false
                    var overSince = 0L
                    fun put(from: ByteArray, start: Int, count: Int, isSound: Boolean): Int {
                        val done = track.write(from, start, count, AudioTrack.WRITE_NON_BLOCKING)   // never waits in there, so that stopping takes effect at once
                        if (done > 0) { echo.wrote(if (isSound) from else null, start, done); written += done / 2 }
                        return done
                    }
                    val silence = ByteArray(rate / 50 * 2)
                    while (true) {
                        ensureActive()
                        if (isUnplugged.isCompleted) return@withContext true
                        if (part == null && !isOver) {
                            val next = more.tryReceive()
                            part = next.getOrNull()?.let { new -> new.sentence?.let { sentences += written to it }; new.sound }
                            at = 0
                            if (next.isSuccess && part == null) continue
                            if (next.isClosed) { isOver = true; overSince = SystemClock.elapsedRealtime() }
                        }
                        val sound = part
                        if (sound != null) {
                            val count = put(sound, at, sound.size - at, true)
                            if (count < 0) {
                                Log.w("Aurafall", "Can't play the reply ($count)")
                                return@withContext true
                            }
                            at += count
                            said = written
                            if (at >= sound.size) { part = null; continue }
                        } else {
                            val head = track.playbackHeadPosition
                            if (isOver && (head >= said || SystemClock.elapsedRealtime() - overSince > said * 1_000L / rate + VOICE_MS)) break
                            // A short sound only starts once the buffer is full, and `stop` would forget how far it is: silence pushes the last word out.
                            if (isOver || head > 0 && written - head < rate / 20) put(silence, 0, silence.size, false)
                        }
                        val heard = track.playbackHeadPosition
                        while (sentences.isNotEmpty() && sentences.first().first <= heard && heard > 0) onSentence(sentences.removeFirst().second)
                        echo.tick()
                        delay(TICK_MS)
                    }
                    true
                } finally {
                    try { track.pause(); track.flush() } catch (_: IllegalStateException) { }
                    track.release()
                }
            }
        }
    }

    /** Runs [play] and tells it when the headphones go: then not out loud for everyone, as it can still be read in the app. */
    private suspend fun <T> whilePluggedIn(play: suspend (CompletableDeferred<Unit>) -> T): T {
        val isUnplugged = CompletableDeferred<Unit>()
        val unplugged = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                Log.i("Aurafall", "Headphones gone, so the reply stops")
                unpluggedAt = SystemClock.elapsedRealtime()
                isUnplugged.complete(Unit)
            }
        }
        context.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        try { return play(isUnplugged) } finally { context.unregisterReceiver(unplugged) }
    }

    /** So that people can talk over it as well, if it is a plain recording. */
    private suspend fun playAll(recording: ByteArray, since: Long): Boolean {
        if (hasLostHeadphones(since)) return true
        val sound = Wav.read(recording) ?: return play(recording, since)
        val parts = Channel<Part>(1).apply { close() }
        return play(Part(sound.pcm), parts, sound.rate) { }
    }

    /** False if Android can't play it. */
    private suspend fun play(recording: ByteArray, since: Long = SystemClock.elapsedRealtime()): Boolean {
        if (hasLostHeadphones(since)) return true
        val player = MediaPlayer()
        val isPlayed = CompletableDeferred<Boolean>()
        val unplugged = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {   // not out loud for everyone; it can still be read in the app
                Log.i("Aurafall", "Headphones gone, so the reply stops")
                unpluggedAt = SystemClock.elapsedRealtime()
                isPlayed.complete(true)
            }
        }
        context.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        try {
            player.setAudioAttributes(attributes(inCall = false))
            player.setVolume(volume, volume)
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
        val locales = when {
            lang == Lang.ZH -> listOf(Locale.SIMPLIFIED_CHINESE)
            else -> listOf(Locale.US)
        }
        if (locales.none { engine.setLanguage(it) >= TextToSpeech.LANG_AVAILABLE }) return null   // or it would read it with the voice of another language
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

    internal companion object {
        @SuppressLint("InlinedApi")   // older Androids just never report the newest
        val HEADPHONES = setOf(AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_HEARING_AID)
        /** As much from before the name was noticed goes with it; it takes about a second to say. */
        const val NAME_MS = 2_000
        /** Sound kept while the Mac listens to a name that the phone isn't sure of, and so many steps of 80 ms between two questions. */
        const val ASKS_MS = 2_600
        const val ASK_STEPS = 38
        /** As long as it takes to say "bye … Jarvis" with a pause in it, and to notice it. */
        const val GREETING_MS = 2_600
        /** Whoever hasn't gone on this long after the name waits for a sign. */
        const val WAITS_MS = 300
        /** Between the name and what they want people pause for a moment, and while the phone says "Hi" it doesn't hear them. The Mac waits as long. */
        const val DRAWS_BREATH_MS = 500
        /** Loudspeakers and rooms go on sounding for a moment. */
        const val ECHO_MS = 90
        /** Kept from before a voice was noticed. */
        const val BEFORE_MS = 450
        const val ONSET_FRAMES = 2
        const val SHORT_MS = EndOfSpeech.PAUSE_MS
        /** Whoever is this much quieter than the one who said the name is further away, or a television. */
        const val NEAR = 0.15
        const val CALL_STEPS = 12
        const val CALL_FRAMES = 33
        const val BUZZ_MS = 60L
        /** Whoever seemed to talk this long ago may be saying something else by now. */
        const val RECENT_MS = 1_200L
        /** After a reply the microphone stays open this long, and its sound is still taken out for that many frames. */
        const val AFTER_MS = 360
        /** Somebody's words are looked at over the last half second, and have to be this loud compared with the reply in the microphone. */
        const val NEAR_S = 0.6
        const val OVER = 0.06
        /** So many seconds of sound have the name in them once it was noticed. */
        const val NAMED_S = 2.2
        const val ECHO_FRAMES = 14
        const val NOBODY_MS = 1_500
        const val LESSON_PAUSE_MS = 1_000
        const val LESSON_MS = 8_000
        const val SENTENCE_PAUSE_MS = 900
        /** Many read a long sentence to themselves first. */
        const val READS_FIRST_MS = 12_000
        const val SENTENCE_MS = 25_000
        const val HEADSET_MS = 3_000L
        const val VOICE_MS = 5_000L
        const val TICK_MS = 20L
    }
}
