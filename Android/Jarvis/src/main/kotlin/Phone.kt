package local.aurafall.phone

import android.Manifest
import android.app.Application
import android.app.KeyguardManager
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import computer.iroh.IrohAndroid
import computer.iroh.SecretKey
import java.io.IOException
import java.security.GeneralSecurityException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.SendChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

class AurafallApp : Application() {
    val phone by lazy { Phone(this) }
}

val Context.phone get() = (applicationContext as AurafallApp).phone

/** Everything the screen, the notification and the headset show or say. */
data class Ui(
    val macName: String? = null,   // null until paired
    val isConnected: Boolean = false,
    val state: MacState? = null,
    val isListening: Boolean = false,
    val level: Double = 0.0,
    val isSending: Boolean = false,
    val isRetrying: Boolean = false,
    val isMacReady: Boolean = true,
    val isWaiting: Boolean = false,
    val isSpeaking: Boolean = false,
    val notice: String? = null,
    val unsent: Request? = null,
    val canRepeat: Boolean = false,
    val microphone: Sound.Microphone = Sound.Microphone.PHONE,
    /** "Hey Jarvis" works at the moment. */
    val waitsForName: Boolean = false,
    /** Between "Hey Jarvis" and "bye": everything said is for the Mac. */
    val isActive: Boolean = false,
    /** What it reads out at the moment. */
    val saying: Saying? = null,
    /** The Mac's last words to this phone, kept while it works on the next request. */
    val latest: String? = null,
) {
    /** Only then is the phone kept awake. */
    val needsPhoneAwake get() = isListening || isSending || isWaiting || isSpeaking
    val canStop get() = needsPhoneAwake || state?.isWorking == true
    /** Tapping the one button now ends what the Mac does or says; holding it still talks. A question is answered by talking, so there it talks. */
    val tapStops get() = canStop && !isListening && state?.confirm == null && state?.question == null
    val isReadyForAgentAlert get() = isConnected && state?.agentAlertsReady == true &&
        !needsPhoneAwake && !state.isWorking

    /** [text] looks up a resource. */
    fun status(text: (Int) -> String) = describe(text, state?.label)
    /** Says nothing about what was asked. */
    fun publicStatus(text: (Int) -> String) = describe(text, null)

    val glows get() = isActive || isListening

    private fun describe(text: (Int) -> String, label: String?) = when {
        isRetrying -> text(if (isMacReady) R.string.status_no_connection else R.string.status_mac_not_ready)
        !isConnected -> text(if (isMacReady) R.string.status_looking else R.string.status_not_open)
        state?.confirm != null -> text(if (state.confirm.secondsLeft == null) R.string.status_confirm else R.string.status_pending)
        state?.question != null -> text(R.string.status_question)
        state?.phase == "error" -> label ?: text(R.string.status_error)
        isWaiting || state?.isWorking == true -> text(R.string.status_pending)
        else -> ""
    }
}

/** The one conversation with the Mac. Runs on the main thread; [TalkService] keeps it alive while the screen is off. */
class Phone(private val context: Context) {
    private val scope = MainScope()
    private val voice = SupervisorJob(scope.coroutineContext.job)
    private val vault = Vault(context)
    private val sound = Sound(context)
    private val state = MutableStateFlow(Ui())
    val ui = state.asStateFlow()
    private val spoken = SpokenLanguage(context)
    val language = spoken.flow
    /** The Mac tells languages apart, so there is nothing to choose. */
    val isLanguageAuto = combine(spoken.isAuto, state) { auto, ui -> auto && ui.state?.isClever != false }
        .stateIn(scope, SharingStarted.Eagerly, spoken.isAuto.value)
    val prefersAuto = spoken.isAuto
    private val awake = Awake(context)
    private val narrator = Narrator()

    /** The Mac's settings, for as long as their page is open. */
    val controls = Controls({ mac }, { AppLanguage.of(context).code }, { context.words(R.string.settings_unanswered) }, { isLocked })
    fun change(work: suspend Controls.() -> Unit) { scope.launch { controls.work() } }

    private val alertPrefs = context.getSharedPreferences("agent-alerts", Context.MODE_PRIVATE)
    private val quietPrefs = context.getSharedPreferences("quiet", Context.MODE_PRIVATE)
    init { sound.quiet = Quiet.of(quietPrefs.getInt("from", -1), quietPrefs.getInt("to", -1)) }
    private val heardAlerts = alertPrefs.getString("heard", null)?.split(' ')?.toMutableList() ?: mutableListOf()
    private var alertWorker: Job? = null
    private var alertPlayback: Deferred<Boolean>? = null

    private var mac: Mac? = null
    private var following: Job? = null
    private var talking: Job? = null
    private var talkingEnded = 0L
    private var outgoing: Job? = null
    private var speaking: Job? = null
    private var patience: Job? = null
    private var lastSign = 0L

    private val onScreen = MutableStateFlow(false)
    val visibility = onScreen.asStateFlow()
    var visible by onScreen::value
    var headsetSession = false
    /** Off the screen it stays in touch, so that alerts come at once. */
    var staysConnected by vault::staysConnected
    /** [TalkService] has the microphone, so this phone may listen while the app isn't on the screen. */
    val holdsMicrophone = MutableStateFlow(false)
    /** [TalkService] is on. */
    var isKept = false
    var pending = if (vault.consented) null else vault.load()
        private set

    init { if (vault.consented) vault.load()?.let(::use) }

    fun decidePrevious(allow: Boolean) {
        val paired = pending ?: return
        pending = null
        if (allow) {
            vault.consented = true
            use(paired)
            connect()
        } else vault.clear()
    }

    val canRecord get() = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun update(change: Ui.() -> Ui) {
        state.update { it.change() }
        awake.hold(state.value.run { needsPhoneAwake || isActive })
    }

    // MARK: Pairing

    private fun use(paired: Paired) {
        controls.forget()
        mac = Mac(route(paired.host, paired.ticket), paired.token)
        update { Ui(macName = paired.name) }
    }

    /** Without a [ticket], or as long as that way doesn't work, it is the [host] on Tailscale, if there is one. */
    private fun route(host: String, ticket: String?): Route {
        val other = if (host.isEmpty()) null else HttpRoute(PairingLink.address(host))
        val direct = ticket?.let {
            IrohAndroid.installAndroidContext(context)
            DirectRoute(it, vault.device { SecretKey.generate().toBytes() })
        }
        return if (direct != null && other != null) EitherRoute(direct, other, scope) else direct ?: other ?: throw IllegalArgumentException("No way to the Mac")
    }

    /** Returns what went wrong, or null. */
    suspend fun pair(link: PairingLink): String? {
        // Two connections of the same phone would get in each other's way.
        val old = mac
        val wasOn = following != null
        disconnect()
        old?.rest()
        return meet(link).also { if (it != null && wasOn) connect() }
    }

    private suspend fun meet(link: PairingLink): String? = try {
        val mac = Mac(route(link.host, link.ticket))
        val welcome = try { mac.pair(link.code, phoneName()) } finally { withContext(NonCancellable) { mac.rest() } }
        val host = link.host.ifEmpty { welcome.host.orEmpty().takeIf { PairingLink.isMac(it) }.orEmpty() }
        val paired = Paired(host, welcome.name ?: link.host.substringBefore('.').ifEmpty { "Mac" }, welcome.token, link.ticket)
        vault.save(paired)
        vault.usedCode = link.code
        use(paired)
        null
    } catch (e: Refused) { e.message } catch (e: IOException) {
        Log.w(TAG, "Pairing failed", e)
        context.words(R.string.pair_no_answer, BuildConfig.NAME)
    } catch (e: GeneralSecurityException) {
        Log.w(TAG, "Can't store the token", e)
        context.words(R.string.pair_not_stored)
    }

    fun isUsed(link: PairingLink) = link.code == vault.usedCode

    private fun phoneName(): String = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
        ?: "${Build.MANUFACTURER} ${Build.MODEL}"

    fun unpair() {
        val old = mac
        forget(null)
        scope.launch {
            try { old?.unpair() } catch (e: Exception) {
                if (e is CancellationException) throw e
                update { copy(notice = context.words(R.string.unpair_no_answer, BuildConfig.NAME)) }
            }
            old?.rest()
        }
    }

    private fun forget(why: String?) {
        vault.clear()
        disconnect()
        mac = null
        controls.forget()
        update { Ui(notice = why) }
    }

    // MARK: Connection

    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val networkChanges = MutableStateFlow(0)
    private var network: Network? = null
    private var transports: List<Boolean> = emptyList()
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(now: Network) {
            if (now == network) return
            network = now
            mac?.hangUp()
            networkChanges.value++
        }
        override fun onCapabilitiesChanged(on: Network, now: NetworkCapabilities) {   // Tailscale stays, but what's under it changed
            val new = (NetworkCapabilities.TRANSPORT_CELLULAR..NetworkCapabilities.TRANSPORT_VPN).map(now::hasTransport) +
                now.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            if (new == transports) return
            transports = new
            networkChanges.value++
        }
    }

    /** Waits before the next try, but no longer than until the network changes. */
    private fun pauser(): suspend (Long) -> Unit {
        var seen = networkChanges.value
        return { time ->
            withTimeoutOrNull(time) { networkChanges.first { it != seen } }
            seen = networkChanges.value
        }
    }

    fun connect() {
        val mac = mac ?: return
        if (following?.isActive == true) return
        network = connectivity.activeNetwork
        connectivity.registerDefaultNetworkCallback(networkCallback, Handler(Looper.getMainLooper()))
        following = scope.launch { follow(mac) }
        listenByItself()
    }

    fun disconnect() {
        if (following == null) return   // the service also calls this as it ends, and would wipe the reason off the screen
        connectivity.unregisterNetworkCallback(networkCallback)
        following?.cancel()
        following = null
        alertWorker?.cancel()
        alertWorker = null
        patience?.cancel()
        standby?.cancel()
        overhearing?.cancel()
        talking?.cancel()
        inLine?.cancel()
        outgoing?.cancel()
        voice.cancelChildren()
        narrator.giveUp()
        underway = null
        sound.release()
        sound.close()
        mac?.let { scope.launch { it.rest() } }
        update { Ui(macName = macName) }
    }

    /** It can be turned off in the notification while the app is open. Whoever then uses the app wants a reply. */
    private fun turnOnAgain() { if (following == null) connect() }

    fun claimHeadsetButton() { if (!state.value.isListening && !state.value.isSpeaking) scope.launch(voice) { sound.claimHeadsetButton() } }

    private suspend fun follow(mac: Mac) {
        val pause = pauser()
        var wait = 1_000L
        while (true) {
            var isClosed = false
            try {
                mac.events { lastSign = SystemClock.elapsedRealtime() }.collect {
                    wait = 1_000
                    show(it)
                }
            } catch (e: IOException) {
                Log.i(TAG, "Connection ended: $e")
                isClosed = e is NotReady
            } catch (e: Refused) {
                if (e.status == 401) return forget(context.words(R.string.removed))
                update { copy(notice = e.message) }
            }
            update { copy(isConnected = false, isMacReady = !isClosed) }
            pause(wait)
            wait = (wait * 2).coerceAtMost(30_000)
        }
    }

    private fun show(new: MacState) {
        if (new.quiet != sound.quiet) {   // kept, for when the Mac can't be asked
            sound.quiet = new.quiet
            quietPrefs.edit().putInt("from", new.quiet?.from ?: -1).putInt("to", new.quiet?.to ?: -1).apply()
        }
        val isExpected = narrator.waiting
        val hasMoved = new.hasMovedSince(state.value.state)
        update { copy(state = new, isConnected = true, latest = new.shown ?: latest) }
        if (hasMoved) {
            // Without anything of ours in the state, the Mac gives the answer as well.
            if (new.heard == null && new.confirm == null && new.question == null) narrator.giveUp()
            leaveToMac()
        }
        if (new.reply != null && new.isClever) spoken.heard(new.lang)
        narrator.next(new)?.let {
            lastReply = it
            // Then only what was just asked for is said, not what comes of a task scheduled earlier.
            if (!(new.isUnasked && sound.isQuiet) && (isExpected || sound.mayInterrupt && SystemClock.elapsedRealtime() > isOverUntil)) speak(it, since = if (isExpected) askedAt else SystemClock.elapsedRealtime())
        }
        // One after the other, so a reply that comes right after it waits until this has been said.
        narrator.meanwhile(new)?.let(::speak)
        if (narrator.beginsCountdown(new)) sound.buzz()
        lastReply?.let { if (it.speech != null && it.speech == new.speech && new.reply != null) lastReply = it.copy(text = new.reply) }   // it may begin before it is written
        update { copy(canRepeat = lastReply != null && lastReply?.text == new.reply && new.confirm == null) }
        waitForReply()
        deliverAgentAlerts()
    }

    /** Wait for an ordinary request or reply to finish, and use the same silence policy as other unsolicited speech. */
    private fun maySpeakAgentAlert(): Boolean = state.value.let { ui ->
        ui.isReadyForAgentAlert && !isPressed.value && speaking?.isActive != true && outgoing?.isActive != true &&
            !narrator.waiting && sound.mayInterrupt && SystemClock.elapsedRealtime() > isOverUntil
    }

    private fun deliverAgentAlerts() {
        val source = mac ?: return
        if (alertWorker?.isActive == true || state.value.state?.agentAlerts.isNullOrEmpty()) return
        alertWorker = scope.launch {
            while (source === mac && state.value.isConnected) {
                val alert = state.value.state?.agentAlerts?.firstOrNull() ?: return@launch
                if (alert.id !in heardAlerts && !showSilently(alert)) {
                    if (!maySpeakAgentAlert() || !playAgentAlert(source, alert)) {
                        delay(2_000)
                        continue
                    }
                }
                try {
                    source.acknowledgeAgentAlert(alert.id)
                } catch (e: Refused) {
                    Log.i(TAG, "Agent alert acknowledgement refused: ${e.status}")
                    return@launch
                } catch (_: IOException) {
                    delay(2_000)
                    continue
                }
                // State updates can arrive after the acknowledgement response.
                withTimeoutOrNull(8_000) {
                    state.first { !it.isConnected || it.state?.agentAlerts?.none { item -> item.id == alert.id } != false }
                }
            }
        }
    }

    /** On silent nothing is said: a notification and a buzz do. False if this one has to be spoken, or nobody could see it. */
    private fun showSilently(alert: AgentAlert): Boolean {
        if (sound.mayInterrupt || !state.value.isReadyForAgentAlert || !News.show(context, alert, visible)) return false
        sound.buzz()
        remember(alert)
        return true
    }

    private fun remember(alert: AgentAlert) {
        heardAlerts.add(alert.id)
        if (heardAlerts.size > 128) heardAlerts.removeAt(0)
        alertPrefs.edit().putString("heard", heardAlerts.joinToString(" ")).apply()
    }

    private suspend fun playAgentAlert(source: Mac, alert: AgentAlert): Boolean {
        val playback = scope.async(voice) {
            // Whoever is near a locked phone only hears that there is something.
            val text = if (isLocked) context.words(R.string.news_locked) else alert.text
            val wav = if (isLocked) null else try { source.speech(alert.id) } catch (_: Refused) { null } catch (_: IOException) { null }
            if (source !== mac || !maySpeakAgentAlert()) return@async false
            update { copy(isSpeaking = true, saying = Saying(text, alert.id)) }
            val ear = overhear(alert.id, text, isAnswer = false)
            try {
                News.show(context, alert, visible)
                val played = sound.say(wav, text, if (text == alert.text) alert.lang else Lang.written(text))
                if (!played) update { copy(notice = listOfNotNull(notice, alert.text).joinToString("\n")) }
                // Remember before acknowledging, so a lost response or reopening the app does not normally replay it.
                remember(alert)
                true
            } catch (_: SoundBusy) { false } finally { ear?.isOver = true; update { copy(isSpeaking = false, saying = null) } }
        }
        alertPlayback = playback
        return try { playback.await() } catch (_: CancellationException) {
            currentCoroutineContext().ensureActive()
            false
        } finally {
            if (!playback.isCompleted) playback.cancel()
            if (alertPlayback === playback) alertPlayback = null
        }
    }

    /** Stays awake for the reply, but not for ever: a job can take an hour, and the reply still wakes the phone. */
    private fun waitForReply() {
        update { copy(isWaiting = narrator.waiting) }
        patience?.cancel()
        if (narrator.waiting) patience = scope.launch {
            delay(PATIENCE_MS)
            update { copy(isWaiting = false) }
        }
    }

    // MARK: Talking

    /** The big button, the notification's button or, with a [key], the headset's: starts, and ends early if already listening. */
    fun press(key: Int? = null) {
        val target = mac ?: return
        if (state.value.isListening) return sound.finishRecording()
        if (!HeadsetButton.wantsToTalk(key ?: KeyEvent.KEYCODE_HEADSETHOOK, state.value.isSpeaking, SystemClock.elapsedRealtime() - sound.connectedAt)) return voice.cancelChildren()
        if (isPressed.value || SystemClock.elapsedRealtime() - talkingEnded < SAME_PRESS_MS) return   // meant to end the recording that just ended
        askedAt = SystemClock.elapsedRealtime()
        if (!canRecord) return tell(context.words(R.string.allow_microphone))
        turnOnAgain()
        voice.cancelChildren()
        overhearing?.cancel()
        freshen()
        isPressed.value = true

        val confirm = state.value.state?.confirm   // what a yes is about, even if the Mac has moved on by the end of it
        val byAnyone = key == null && isLocked   // Talk is on the lock screen too; the headphones' button belongs to whoever wears them
        update { copy(isListening = true, notice = null, unsent = null) }
        talking = scope.launch {
            val pcm = try {
                LiveAudio(this, target, spokenCode).use { live ->
                    sound.record(live, ::hears) { recorded ->
                        update { copy(isListening = false, level = 0.0) }
                        send(live.finish(recorded, confirm, isLocked = byAnyone, isPhoneLocked = isLocked))
                    }
                }
            } catch (e: SoundBusy) {
                return@launch update { copy(notice = context.words(R.string.sound_busy)) }
            } catch (e: CancellationException) {   // a call took the sound away: half a request is not sent, but they should know
                currentCoroutineContext().ensureActive()
                return@launch update { if (isListening) copy(notice = context.words(R.string.sound_busy)) else this }
            } finally {
                isPressed.value = false
                talkingEnded = SystemClock.elapsedRealtime()
                lastTalk = talkingEnded
                update { copy(isListening = false, level = 0.0) }
            }
            if (pcm == null) tell(context.words(R.string.heard_nothing))
        }
    }

    private fun hears(level: Double) = state.update { it.copy(level = level, microphone = sound.microphone) }

    private fun freshen() {
        if (SystemClock.elapsedRealtime() - lastSign <= Mac.SILENCE_MS) return   // the connection died while the phone slept
        mac?.hangUp()
        networkChanges.value++
    }

    private val spokenCode get() = if (isLanguageAuto.value && state.value.state?.isClever == true) Request.AUTO else language.value.code

    /** "Hi" or "bye" in the language spoken last. Null if this app was built without them: then there are notes. */
    private fun greeting(what: String): ByteArray? = try {
        context.assets.open("greetings/$what-${language.value.code}.wav").use { it.readBytes() }
    } catch (_: IOException) { null }

    // MARK: "Hey Jarvis"

    private val settings = context.getSharedPreferences("name", Context.MODE_PRIVATE)
    private val wantsName = MutableStateFlow(settings.getBoolean("handsFree", false))
    /** The user wants to say "Hey Jarvis" to this phone instead of pressing. */
    val listensForName = wantsName.asStateFlow()
    /** How well that works on this phone, since it was last switched on. */
    val tally = Tally(settings)
    /** What happened to "Hey Jarvis" and "bye" on this phone, for when it doesn't work. */
    val diary = Diary(context)
    init {
        WakeWord.onNear = { greeting, sure -> diary.note(Diary.Kind.NEARLY, "${greeting.name.lowercase()} ${(sure * 100).toInt()} %") }
        WakeWord.onHeard = { greeting, sure -> diary.note(Diary.Kind.HEARD, "${greeting.name.lowercase()} ${(sure * 100).toInt()} %") }
        sound.onSilenced = { isSilenced -> diary.note(if (isSilenced) Diary.Kind.BLOCKED else Diary.Kind.FREE) }
    }
    private val isPressed = MutableStateFlow(false)
    /** Somebody reads aloud for the Mac, and nothing else listens. */
    private val isTeaching = MutableStateFlow(false)
    fun teach(on: Boolean) { if (on && state.value.isActive) fallAsleep(); isTeaching.value = on }
    /** Reading aloud for the Mac, so that it knows this voice through this phone. */
    suspend fun voiceState(): VoiceState? = mac?.voice()
    suspend fun beginVoice(mandarin: Boolean): VoiceLessons? = mac?.beginVoice(mandarin)
    suspend fun sentence(onLevel: (Double) -> Unit): ByteArray? = sound.sentence(onLevel)
    suspend fun readAloud(id: String, index: Int, pcm: ByteArray): ReadAloud = (mac ?: throw IOException("Not paired")).readAloud(id, index, pcm)
    suspend fun learnVoice(id: String): VoiceLearned = (mac ?: throw IOException("Not paired")).learnVoice(id)
    /** What came of the last training, to be shown for good. */
    val training = Training(context.getSharedPreferences("voice", Context.MODE_PRIVATE))
    /** Teaching this phone how the user says its name. */
    suspend fun lesson(onLevel: (Double) -> Unit): ShortArray? = sound.lesson(onLevel)
    /** Learns from the recordings, each with what was said. False if that would make it wake up at more of what others say, or helps nothing; then all stays as it was. */
    suspend fun learnVoice(sounds: List<Pair<ShortArray, Greeting>>): Boolean = withContext(Dispatchers.Default) {
        val word = WakeWord.load(context) ?: return@withContext false   // one of its own, as the other may begin to listen again
        val bank = OwnVoice.read(context.assets.open("bank.bin").use { it.readBytes() })
        val weights = OwnVoice.teach(word.untaught, word.use { sounds.map { (sound, kind) -> it.learn(sound, kind) } }, bank) ?: return@withContext false
        OwnVoice.save(context, weights)
        reloadWord()
        true
    }
    fun forgetVoice() { OwnVoice.forget(context); reloadWord() }
    val knowsVoice get() = OwnVoice.isTaught(context)
    @Synchronized private fun reloadWord() { word = null; triedWord = false; nudges.value++ }
    /** Begins to listen anew, after a tap. */
    private val nudges = MutableStateFlow(0)
    private var standby: Job? = null
    private var inLine: Job? = null
    /** When something was last said or done in this conversation. */
    @Volatile private var lastTalk = 0L
    private var word: WakeWord? = null
    private var triedWord = false
    /** Loads for a moment, so not on the main thread. */
    @Synchronized private fun word(): WakeWord? {
        if (!triedWord) { word = WakeWord.load(context); triedWord = true }
        return word
    }
    private val ear = context.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aurafall:name").apply { setReferenceCounted(false) }
    private val isLocked get() = context.getSystemService(KeyguardManager::class.java).isDeviceLocked

    fun listenForName(on: Boolean) {
        if (on == wantsName.value) return
        settings.edit().putBoolean("handsFree", on).apply()
        if (on) tally.clear()
        wantsName.value = on
        if (on) turnOnAgain() else if (state.value.isActive) fallAsleep()
    }

    /** A tap on the bar or the big button: stops what is going on, sends what is being said, or else is "Hey Jarvis" and "bye" with a finger. */
    fun tap() {
        if (state.value.tapStops) return stop()
        if (isPressed.value || state.value.isActive && sound.isMidSentence) return sound.finishRecording()
        toggle()
    }

    private fun toggle() {
        if (!wantsName.value) return press()
        turnOnAgain()
        voice.cancelChildren()
        val isOn = !state.value.isActive
        if (isOn) { sound.forgetCaller(); if (!wakeUp()) return } else fallAsleep()
        scope.launch(voice) { try { sound.mark(isOn) } catch (_: SoundBusy) { } finally { nudges.value++ } }
    }

    /** False if something else, such as a call, needs the sound. */
    private fun wakeUp(): Boolean {
        val isOn = !sound.isInCall && sound.hold { scope.launch { if (state.value.isActive) { voice.cancelChildren(); fallAsleep(); nudges.value++ } } }
        lastTalk = SystemClock.elapsedRealtime()
        calledAt = lastTalk
        update { if (isOn) copy(isActive = true, notice = null, unsent = null) else copy(notice = context.words(R.string.sound_busy)) }
        return isOn
    }

    private fun fallAsleep(keepsSound: Boolean = false) {
        update { copy(isActive = false) }
        if (!keepsSound) sound.release()
    }

    /** The Mac hears them as well, so the rest of the conversation is its own. The phone waits for its name again. */
    private fun leaveToMac() {
        if (!state.value.isActive) return
        fallAsleep()
        nudges.value++
    }

    /** Whenever nobody is using the button and the phone itself is quiet. */
    private fun listenByItself() {
        standby?.cancel()
        standby = scope.launch {
            val mayListen = combine(wantsName, onScreen, holdsMicrophone) { wants, isVisible, holds -> wants && (isVisible || holds) }
            val isTaken = combine(isPressed, isTeaching, isOverhearing) { pressed, teaching, overhears -> pressed || teaching || overhears }
            combine(mayListen, isTaken, state, nudges) { may, pressed, ui, nudge -> (may && !pressed && !ui.isSpeaking) to nudge }.distinctUntilChanged().collectLatest { (on) -> if (on) listenOn() }
        }
    }

    private suspend fun listenOn() {
        val word = if (canRecord) withContext(Dispatchers.Default) { word() } else null
        if (word == null) {
            listenForName(false)
            return tell(context.words(if (canRecord) R.string.name_impossible else R.string.allow_microphone))
        }
        @Suppress("WakelockTimeout") ear.acquire()   // for as long as the user wants it; the notification says so and turns it off
        val clock = scope.launch { while (true) { delay(60_000); tally.listened(60_000) } }
        diary.listens(true)
        try {
            while (true) {
                try { if (state.value.isActive) converse(word) else awaitName(word) } catch (_: SoundBusy) {
                    Log.i(TAG, "Can't listen now")
                    diary.note(Diary.Kind.BUSY)
                    if (state.value.isActive) fallAsleep()   // a call: afterwards it takes the name again
                    hearsNobody()
                    delay(BUSY_MS)
                } finally { hearsNobody() }
            }
        } finally {
            clock.cancel()
            ear.release()
            if (!state.value.isSpeaking && !isPressed.value) diary.listens(false)
        }
    }

    /** The button may have taken over the microphone by now. */
    private fun hearsNobody() = update { if (isPressed.value) copy(waitsForName = false) else copy(waitsForName = false, isListening = false, level = 0.0) }

    private suspend fun awaitName(word: WakeWord) = coroutineScope {
        update { copy(waitsForName = true) }
        LiveAudio(this, mac ?: return@coroutineScope, spokenCode).use { live ->
            val said = sound.waitForName(word, live, ::hears, ::isName) {
                if (!wakeUp()) return@waitForName false
                update { copy(waitsForName = false, isListening = true) }
                answerToName()
                tally.heard()
                true
            }
            update { copy(isListening = false, level = 0.0) }
            lastTalk = SystemClock.elapsedRealtime()
            if (said.goesOn) sendInLine(said, live) else greet()
        }
    }

    private suspend fun greet() { try { sound.greet(greeting("hi")) } catch (_: SoundBusy) { } }

    private suspend fun converse(word: WakeWord) = coroutineScope {
        LiveAudio(this, mac ?: return@coroutineScope, spokenCode).use { live ->
            val said = sound.recordNext(word, live, { hasBegun -> update { copy(isListening = hasBegun) } }, ::hears, ::isOver)
            take(said, live)
        }
    }

    /** Nobody has said anything for a while, and the Mac isn't doing something they may want to stop or hear about. */
    private fun isOver(): Boolean {
        val now = SystemClock.elapsedRealtime()
        if (state.value.run { isSending || isWaiting && state?.phase in WORKING }) lastTalk = now
        return now - lastTalk > QUIET_MS
    }

    /** This phone always answers to its name, at once. The Mac only hears about it, so that it stays quiet. An older one may answer itself, and then it has the conversation. */
    private fun answerToName() {
        freshen()
        scope.launch {
            try {
                if (mac?.called() == Call.MAC) { diary.note(Diary.Kind.MAC); voice.cancelChildren(); leaveToMac() }
            } catch (_: IOException) {
            } catch (e: Refused) { if (e.status == 401) forget(context.words(R.string.removed)) }
        }
    }

    /** The Mac listens again to what this phone isn't sure of. Out of its reach it wasn't the name. */
    private suspend fun isName(pcm: ByteArray): Boolean {
        val status = try { withTimeoutOrNull(ASKS_MS) { mac?.isName(pcm) } } catch (_: IOException) { null } catch (_: Refused) { null }
        diary.note(Diary.Kind.CHECKED, status ?: "no answer")
        return status == "yes"
    }

    /** What was said in the conversation, or null if that is over. */
    private suspend fun take(said: Sound.Said?, live: LiveAudio) {
        if (said == null || said.goodbye) {
            fallAsleep(keepsSound = true)
            try {
                if (said == null) sound.mark(false) else sound.greet(greeting("bye"))
            } catch (_: SoundBusy) {
            } finally { sound.release() }
            return
        }
        if (said.nameEnds != null) {
            answerToName()
            if (!said.goesOn) return greet()
        }
        sendInLine(said, live)
    }

    /** One after the other: whoever goes on talking wants the first thing done as well. */
    private fun sendInLine(said: Sound.Said, live: LiveAudio) {
        val request = live.finish(said.pcm, state.value.state?.confirm, ByItself(said.nameEnds, isCalled(said)), said.at, isLocked)
        val before = inLine
        inLine = scope.launch {
            before?.join()
            send(request)
            outgoing?.join()
        }
    }

    /** When its name or the bar began the conversation, until something was said. Later it may only overhear them. */
    private var calledAt = 0L
    private fun isCalled(said: Sound.Said): Boolean = (said.nameEnds != null || calledAt > 0 && SystemClock.elapsedRealtime() - calledAt < CALLED_FOR_MS).also { calledAt = 0 }

    private var isOverUntil = 0L

    /** The big button goes down: talking starts at once, whether it is held or only tapped. True if it did. */
    fun touch(): Boolean {
        if (state.value.isListening) return false
        press()
        return state.value.isListening.also { sound.isHeld = it }
    }

    /** And up again. After a tap it goes on listening until the user has finished; held, or tapped the second time, it sends. */
    fun letGo(hasStarted: Boolean, wasHeld: Boolean) {
        sound.isHeld = false
        if (hasStarted && !wasHeld || !state.value.isListening) return
        scope.launch {
            if (wasHeld) delay(TAIL_MS)   // people let go while they say the last word
            sound.finishRecording()
        }
    }

    fun speak(lang: Lang) = spoken.speak(lang)
    /** Null leaves it to the Mac. */
    fun choose(lang: Lang?) = spoken.choose(lang)
    /** The language of the app itself; null is the phone's. */
    fun useLanguage(lang: Lang?) {
        AppLanguage.choose(context, lang)
        spoken.follow(AppLanguage.of(context))
    }

    fun type(text: String) {
        val confirm = state.value.state?.confirm ?: return send(Request.typed(text, spokenCode))
        val approve = yesOrNo(text) ?: return update { copy(notice = context.words(R.string.yes_or_no_first)) }
        decide(confirm, approve)
    }

    fun sendAgain() {
        val request = state.value.unsent ?: return
        if (request.timeLeft() > 0) send(request) else update { copy(notice = context.words(R.string.too_long_ago), unsent = null) }
    }

    /** What is on its way and hasn't been answered. The next request takes its place, but it isn't forgotten. */
    private var underway: Request? = null

    private fun send(request: Request) {
        val earlier = underway?.takeIf { it.id != request.id && it.isSpoken && it.confirm == null }
        underway = request
        deliver(request, earlier)
    }

    private fun deliver(request: Request, earlier: Request?) = reach {
        update { copy(isSending = true, notice = null, unsent = null) }
        if (request.confirm == null || !narrator.waiting) narrator.sent()
        // Whoever only spoke doesn't see that it is still trying, and a minute later it would come as a surprise.
        val answer = answered(if (request.byItself == null) request.timeLeft() else request.timeLeft().coerceAtMost(BY_ITSELF_LIMIT_MS + request.duration)) { left -> mac?.say(request, left) }
        if (underway === request) underway = null
        diary.note(Diary.Kind.SENT, listOf(answer?.status ?: "no answer", "${request.duration / 1000} s", answer?.detail.orEmpty()).filter(String::isNotEmpty).joinToString())
        if (request.byItself != null) Log.i(TAG, "Said in the conversation: ${answer?.status}, name in it: ${request.byItself.nameEnds != null}, locked: ${request.isLocked}")
        if (request.byItself != null) lastTalk = if (answer?.status in UNHEARD) lastTalk else SystemClock.elapsedRealtime()
        if (answer == null) {
            if (request.byItself != null && state.value.isActive) { fallAsleep(); nudges.value++ }
            narrator.giveUp()
            if (request.confirm != null) return@reach tell(context.words(R.string.unanswered))
            update { copy(unsent = request) }
            return@reach tell(macProblem ?: context.words(R.string.not_reached), aloud = request.isSpoken)
        }
        if (answer.status == "accepted" || answer.status == "stopped") sound.buzz()
        // The one before never got an answer from the Mac. It may be done twice only if the user wants that.
        if (earlier != null && earlier.timeLeft() > 0) update { copy(unsent = earlier, notice = context.words(R.string.earlier_unsent)) }
        val confirm = request.confirm
        val isBye = request.isSpoken && answer.status == "accepted" && isGoodbye(answer.heard)
        when (if (isBye) "bye" else if (request.byItself != null && answer.status in UNHEARD) "noise" else answer.status) {
            "stopped" -> {
                narrator.giveUp()
                tell(context.words(R.string.stopped), aloud = request.isSpoken)
            }
            "bye" -> {
                isOverUntil = SystemClock.elapsedRealtime() + OVER_MS
                val rest = if (confirm == null) narrator.takeBack() else null   // work under way goes on, and its reply still comes
                val wasActive = state.value.isActive
                if (wasActive) fallAsleep(keepsSound = true)
                scope.launch(voice) {
                    try {
                        talking?.join()
                        sound.greet(greeting("bye"))
                    } catch (_: SoundBusy) {
                    } finally {
                        if (wasActive) { sound.release(); nudges.value++ }
                        rest?.let(::speak)
                    }
                }
            }
            "quiet" -> if (confirm == null) narrator.giveUp()   // "wait" over a reply: it has stopped, and that was all
            "locked" -> tell(context.words(R.string.unlock_first))
            "mac" -> {
                if (confirm == null) narrator.takeBack()?.let(::speak)
                if (request.byItself != null) leaveToMac() else update { copy(notice = context.words(R.string.mac_listens)) }
            }
            // A conversation hears every noise and everybody. Only the name on its own means something.
            "noise" -> {
                if (confirm == null) narrator.takeBack()?.let(::speak)
                if (request.byItself?.nameEnds != null && answer.status == "nothing") scope.launch(voice) { greet() }
                else if (request.byItself?.isCalled == true || request.duration >= LONG_MS)   // more than a noise, so nobody should wait for an answer that never comes
                    if (answer.status == "notYou") mention(context.words(R.string.not_you)) else tell(context.words(R.string.not_caught), aloud = request.byItself?.isCalled == true)
            }
            "nothing", "notYou" -> {
                if (confirm == null) narrator.giveUp()
                val isTheirs = answer.status != "notYou"   // whoever it was, nothing is said about it aloud
                if (isTheirs) tell(context.words(R.string.not_caught), aloud = request.isSpoken) else mention(context.words(R.string.not_you))
                if (confirm != null) askAgain(aloud = request.isSpoken && isTheirs)
            }
            else -> if (confirm == null) narrator.accepted(answer.heard)?.let(::speak) else settle(confirm, answer.heard)
        }
    }

    /** Does what a spoken answer means, unless the Mac understood it itself and has already moved on. */
    private suspend fun settle(confirm: Confirm, heard: String?) {
        val approve = yesOrNo(heard)
        if (approve != null) return confirm(confirm, approve, isOnlyAnswer = false)
        val hasMovedOn = withTimeoutOrNull(SETTLE_MS) { state.first { it.state?.confirm?.id != confirm.id } } != null
        if (!hasMovedOn) askAgain()
    }

    private fun askAgain(aloud: Boolean = true) {
        val confirm = state.value.state?.confirm ?: return   // the one that waits now, perhaps no longer the one they answered
        val lang = state.value.state?.lang ?: Lang.EN
        val question = Narrator.ask(confirm, lang)
        update { copy(notice = listOfNotNull(notice, question).joinToString("\n")) }
        if (aloud && confirm.secondsLeft == null) speak(Line(question, lang = lang))
    }

    private var given: Pair<String, Boolean>? = null

    fun decide(confirm: Confirm, approve: Boolean) {
        voice.cancelChildren()
        update { copy(notice = null) }
        val answer = confirm.id to approve
        val isOnlyAnswer = given != answer   // after a second tap on the same button, the first may have got through
        given = answer
        reach { confirm(confirm, approve, isOnlyAnswer) }
    }

    private suspend fun confirm(confirm: Confirm, approve: Boolean, isOnlyAnswer: Boolean) {
        var tries = 0
        try {
            answered(CONFIRM_LIMIT_MS) { left -> tries++; mac?.confirm(confirm.id, approve, left) } ?: tell(context.words(R.string.unanswered))
        } catch (e: Refused) {
            if (e.status != 409) throw e
            if (isOnlyAnswer && tries == 1) tell(context.words(R.string.no_longer_waiting))   // otherwise an earlier one got through
        }
    }

    fun stop() {
        beQuiet()
        underway = null
        narrator.giveUp()
        reach { answered(STOP_LIMIT_MS) { left -> mac?.stop(left) } ?: tell(context.words(R.string.stop_not_reached)) }
    }

    private fun beQuiet() {
        overhearing?.cancel()
        talking?.cancel()
        inLine?.cancel()
        voice.cancelChildren()
    }

    /** One thing at a time goes to the Mac, and the newest wins: whoever repeats themselves doesn't want it done twice. */
    private fun reach(work: suspend () -> Unit) {
        askedAt = SystemClock.elapsedRealtime()
        turnOnAgain()
        outgoing?.cancel()
        outgoing = scope.launch {
            try { work() } catch (e: Refused) {
                underway = null   // the Mac has said no, so it did get there
                if (e.status == 401) return@launch forget(context.words(R.string.removed))
                narrator.giveUp()
                tell(e.message.orEmpty())
            } finally {
                if (outgoing == coroutineContext.job) {
                    update { copy(isSending = false, isRetrying = false) }
                    waitForReply()
                }
            }
        }
    }

    /** Why the Mac couldn't answer the last try, if it said so. */
    private var macProblem: String? = null

    private suspend fun <T : Any> answered(limit: Long, attempt: suspend (Long) -> T?): T? {
        var tries = 0
        macProblem = null
        return untilAnswered(limit, SystemClock::elapsedRealtime, pauser()) { left ->
            update { copy(isSending = true, isRetrying = tries > 0, isMacReady = macProblem == null) }
            tries++
            try {
                (attempt(left) ?: throw IOException("Not paired")).also { if (!state.value.isConnected) networkChanges.value++ }   // it's back, so follow it again at once
            } catch (e: IOException) {
                macProblem = (e as? NotReady)?.let { it.why ?: context.words(R.string.mac_not_open, BuildConfig.NAME) }
                throw e
            }
        }
    }

    // MARK: Speaking

    fun tell(text: String, aloud: Boolean = true) {
        update { copy(notice = text) }
        if (aloud) speak(Line(text, lang = Lang.written(text)))
    }

    /** Shows something for a moment, without a sound. */
    private fun mention(text: String) {
        update { copy(notice = text) }
        scope.launch {
            delay(MENTION_MS)
            if (state.value.notice == text) update { copy(notice = null) }
        }
    }

    private var lastReply: Line? = null

    /** Says the last reply once more, from the start. */
    fun repeat() {
        val line = lastReply ?: return
        askedAt = SystemClock.elapsedRealtime()
        voice.cancelChildren()
        speak(line)
    }

    // MARK: Scrolling what is watched

    private val livePrefs = context.getSharedPreferences("live-screen", Context.MODE_PRIVATE)
    /** Whether the live screen shows what Jarvis says. */
    val captions = MutableStateFlow(livePrefs.getBoolean("captions", false))
    fun showCaptions(on: Boolean) { captions.value = on; livePrefs.edit().putBoolean("captions", on).apply() }
    /** How large the captions are, and how far one tap scrolls: only on this phone. */
    val captionSize = MutableStateFlow(LiveSize.of(livePrefs.getString("captionSize", null)))
    fun showCaptions(size: LiveSize) { captionSize.value = size; livePrefs.edit().putString("captionSize", size.name).apply() }
    val scrollSize = MutableStateFlow(LiveSize.of(livePrefs.getString("scrollSize", null)))
    fun scrollBy(size: LiveSize) { scrollSize.value = size; livePrefs.edit().putString("scrollSize", size.name).apply() }

    private var viewed: String? = null
    private val scrolls = ScrollTimes(SystemClock::elapsedRealtime)
    private var way = ""

    /** One tap: the Mac's active window moves by [pixels], without a word or the AI. [onTrouble] hears why it doesn't. */
    fun scroll(pixels: Int, onTrouble: (String) -> Unit) {
        val id = scrolls.tap()
        val target = mac ?: return
        val view = viewed ?: return
        scope.launch {
            val why = try {
                way = target.scroll(view, id, pixels)
                return@launch
            } catch (e: Refused) {
                if (e.status == 401) return@launch forget(context.words(R.string.removed))
                if (e.status == 404) context.words(R.string.scroll_old_mac) else e.message.orEmpty()
            } catch (e: NotReady) { e.why ?: context.words(R.string.mac_not_open, BuildConfig.NAME) } catch (_: IOException) { context.words(R.string.status_no_connection) }
            scrolls.failed(id)
            onTrouble(why)
        }
    }

    /** The first picture that shows the scroll [id] is on the phone's screen now. */
    fun sawScroll(id: Int, isVideo: Boolean) {
        val time = scrolls.seen(id) ?: return
        Log.i(TAG, "Scroll $id was seen after $time ms, ${if (isVideo) "video" else "pictures"}, $way")
    }

    /** The live screen was closed. */
    fun stoppedWatching(isVideo: Boolean) { scrolls.summary()?.let { diary.note(Diary.Kind.SCROLL, "$it, ${if (isVideo) "video" else "pictures"}, $way") } }

    /** Pictures of the Mac's screen for as long as somebody collects them, and why there is none at the moment. */
    fun watch(): Flow<Watched> = flow {
        val view = UUID.randomUUID().toString().also { viewed = it }
        val pause = pauser()
        var tag: String? = null
        while (true) {
            val mac = mac ?: return@flow
            try {
                val picture = mac.watch(view, tag) ?: continue
                tag = picture.tag
                emit(Watched(picture = picture))
                if (tag == null) delay(1_000)
            } catch (e: Refused) {
                if (e.status == 401) return@flow forget(context.words(R.string.removed))
                return@flow emit(Watched(why = e.message, isOver = true))
            } catch (e: IOException) {
                val why = if (e is NotReady) e.why ?: context.words(R.string.mac_not_open, BuildConfig.NAME) else context.words(R.string.status_no_connection)
                emit(Watched(why = why))
                pause(2_000)
            }
        }
    }

    /** Whether the screen comes as a video, which it does without Tailscale. */
    val films get() = mac?.isDirect == true

    /** Shows the Mac's screen on [player] until it is over for good; [onChange] hears why there is nothing at the moment, null once there is. */
    suspend fun film(player: Player, onScroll: (Int) -> Unit, onChange: (Watched?) -> Unit) {
        val view = UUID.randomUUID().toString().also { viewed = it }
        val pause = pauser()
        while (true) {
            val mac = mac ?: return
            try {
                var isShown = false
                val began = SystemClock.elapsedRealtime()
                player.restart()
                val why = mac.film(view) { frame, shown ->
                    player.show(frame) {
                        shown()
                        frame.scroll?.let(onScroll)
                        if (!isShown) { isShown = true; Log.i(TAG, "The Mac's screen after ${SystemClock.elapsedRealtime() - began} ms"); scope.launch { onChange(null) } }
                    }
                }
                return onChange(Watched(why = why, isOver = true))
            } catch (e: Refused) {
                if (e.status == 401) return forget(context.words(R.string.removed))
                if (e.status == 404) return   // an older Mac has no video, so it comes as pictures
                return onChange(Watched(why = e.message, isOver = true))
            } catch (e: IOException) {
                Log.i(TAG, "The live screen broke off: $e")
                onChange(Watched(why = (e as? NotReady)?.why ?: context.words(R.string.status_no_connection)))
                if (!mac.isDirect) return   // now it comes through Tailscale, as pictures
                pause(1_000)
            }
        }
    }

    /** When they last wanted something, with headphones on or not. */
    private var askedAt = 0L

    /** If headphones have gone [since] then, it is only shown: it was not meant for everyone. */
    private fun speak(line: Line, since: Long = askedAt) {
        val alert = alertPlayback
        alert?.cancel()
        val previous = speaking
        speaking = scope.launch(voice) {
            previous?.join()
            alert?.join()
            talking?.join()
            state.first { !it.isListening }
            if (sound.hasLostHeadphones(since)) return@launch
            update { copy(isSpeaking = true, saying = Saying(line.text, line.speech)) }
            val ear = overhear(line.speech, line.text, isAnswer = true)
            try {
                val isSaid = line.speech?.let { sayAsItComes(it, line, since) } ?: sound.say(line.speech?.let { recording(it) }, line.text, line.lang, since)
                if (!isSaid) context.words(if (line.lang.isChinese) R.string.no_voice_zh else R.string.no_voice_en).let { why ->
                    update { if (notice?.contains(why) == true) this else copy(notice = listOfNotNull(notice, why).joinToString("\n")) }
                }
            } catch (e: SoundBusy) { Log.i(TAG, "Not spoken: ${e.message}") } finally { ear?.isOver = true; update { copy(isSpeaking = false, saying = null) } }
        }
    }

    private class Ear { @Volatile var isOver = false }
    private val isOverhearing = MutableStateFlow(false)
    private var overhearing: Job? = null

    /**
     * Listens while the phone reads out [text], for whoever talks over it, if it listens for its name anyway. Over an answer any words will do, once the Mac finds that
     * they are somebody's own; over news nobody asked for, only its name. Then the reply stops, and what they say is the next request.
     */
    private fun overhear(speech: String?, text: String, isAnswer: Boolean): Ear? {
        val target = mac ?: return null
        if (!wantsName.value || !canRecord || !onScreen.value && !holdsMicrophone.value || isPressed.value || isTeaching.value || sound.isInCall) return null
        val ear = Ear()
        val before = overhearing
        isOverhearing.value = true
        overhearing = scope.launch {
            val self = coroutineContext.job
            try {
                before?.join()
                isOverhearing.value = true
                val word = withContext(Dispatchers.Default) { word() }?.takeUnless { "jarvis" in text.lowercase() }   // it would hear its own
                LiveAudio(this, target, spokenCode).use { live ->
                    val isTheirs: suspend (ByteArray, Boolean, Boolean) -> Boolean = { pcm, isSure, isNamed ->
                        try { target.isTheirs(speech.orEmpty(), pcm, isSure, isNamed, spokenCode).also { diary.note(if (it) Diary.Kind.OVER else Diary.Kind.NOT_OVER) } }
                        catch (_: IOException) { false } catch (_: Refused) { false }   // an older Mac doesn't know: then only the name counts
                    }
                    val said = sound.overhear(word, live, ::hears, { ear.isOver }, onlyNamed = !isAnswer, isTheirs) { found ->
                        if (!state.value.isActive && found != Greeting.BYE && !wakeUp()) return@overhear false
                        voice.cancelChildren()
                        update { copy(isListening = found != Greeting.BYE, waitsForName = false) }
                        true
                    } ?: return@use
                    lastTalk = SystemClock.elapsedRealtime()
                    update { copy(isListening = false, level = 0.0) }
                    take(said, live)
                }
            } catch (_: SoundBusy) {
            } finally {
                if (overhearing === self) { isOverhearing.value = false; if (!isPressed.value) update { copy(isListening = false, level = 0.0) } }
            }
        }
        return ear
    }

    /** Plays the Mac's sound from the first sentence on, while the rest is still being made. Null if the Mac can't do that or this phone can't play it. */
    private suspend fun sayAsItComes(id: String, line: Line, since: Long): Boolean? = coroutineScope {
        val parts = Channel<Sound.Part>(Channel.UNLIMITED)
        val rest = async { fetch(id, line.text, parts) }
        val isPlayed = sound.play(parts, Mac.SPEECH_RATE, since) { sentence -> update { copy(saying = saying?.takeIf { it.speech == id }?.run { copy(begun = begun + sentence) } ?: saying) } }
        val unread = rest.await()
        when {
            !unread.isNullOrEmpty() -> sound.say(null, unread, line.lang, since)
            isPlayed -> true
            else -> null
        }
    }

    /** Hands on a reply's sound; after a break it goes on where it was. Returns what of [text] the phone has to read itself, or null if the Mac refuses. */
    private suspend fun fetch(id: String, text: String, parts: SendChannel<Sound.Part>): String? {
        var got = 0
        try {
            return untilAnswered(SPEECH_LIMIT_MS, SystemClock::elapsedRealtime, pauser()) {
                val mac = mac ?: throw IOException("Not paired")
                mac.speechParts(id, got, { parts.trySend(Sound.Part(sentence = it)) }) { got += it.size; parts.trySend(Sound.Part(it)) }
            } ?: if (got == 0) lastReply?.takeIf { it.speech == id }?.text ?: text else ""   // out of reach: what is left is on the screen, and starting over would say things twice
        } catch (e: Refused) {
            Log.i(TAG, "No sound that comes in parts: ${e.status}")
            return null
        } finally { parts.close() }
    }

    private suspend fun recording(id: String): ByteArray? = try {
        untilAnswered(SPEECH_LIMIT_MS, SystemClock::elapsedRealtime, pauser()) { mac?.speech(id) ?: throw IOException("Not paired") }
    } catch (e: Refused) {
        Log.w(TAG, "No recording of the reply", e)
        null
    }

    private companion object {
        const val TAG = "Aurafall"
        const val CONFIRM_LIMIT_MS = 120_000L   // then the Mac takes it as no
        const val STOP_LIMIT_MS = 20_000L
        const val CALLED_FOR_MS = 20_000L   // as long as somebody takes to begin and to finish a sentence
        const val SPEECH_LIMIT_MS = 15_000L
        const val SETTLE_MS = 1_500L
        const val PATIENCE_MS = 600_000L
        const val SAME_PRESS_MS = 600L
        const val TAIL_MS = 200L
        const val OVER_MS = 20_000L
        /** After this long without a word the conversation is over. */
        const val QUIET_MS = 120_000L
        const val BUSY_MS = 3_000L
        const val ASKS_MS = 2_000L
        const val MENTION_MS = 6_000L
        const val BY_ITSELF_LIMIT_MS = 20_000L
        const val LONG_MS = 3_000
        val WORKING = setOf("thinking", "acting")
        val UNHEARD = setOf("nothing", "notYou")
    }
}

/** How often the name was heard, and for how long this phone has listened: what tells whether it works in somebody's pocket. */
class Tally(private val prefs: SharedPreferences) {
    val time get() = prefs.getLong("time", 0)
    val calls get() = prefs.getInt("calls", 0)

    fun listened(time: Long) = prefs.edit().putLong("time", this.time + time).apply()
    fun heard() = prefs.edit().putInt("calls", calls + 1).apply()
    fun clear() = prefs.edit().remove("time").remove("calls").remove("mistakes").remove("unanswered").apply()
}

/** What the view of the Mac's screen has to show. */
class Watched(val picture: Picture? = null, val why: String? = null, val isOver: Boolean = false)

/** Keeps the processor and Wi-Fi on. The time limit is only a safety net. */
private class Awake(context: Context) {
    private val processor = context.getSystemService(PowerManager::class.java)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aurafall:request").apply { setReferenceCounted(false) }
    @Suppress("DEPRECATION")   // Android turns it into its successor where there is one
    private val wifi = context.getSystemService(WifiManager::class.java)
        .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "aurafall:request").apply { setReferenceCounted(false) }

    fun hold(on: Boolean) {
        if (on && !processor.isHeld) { processor.acquire(LIMIT_MS); wifi.acquire() }
        if (!on && processor.isHeld) processor.release()
        if (!on && wifi.isHeld) wifi.release()
    }

    private companion object { const val LIMIT_MS = 900_000L }
}
