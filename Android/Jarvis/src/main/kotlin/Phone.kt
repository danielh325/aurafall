package local.aurafall.phone

import android.Manifest
import android.app.Application
import android.content.Context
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
import java.io.IOException
import java.security.GeneralSecurityException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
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
) {
    /** Only then is the phone kept awake. */
    val needsPhoneAwake get() = isListening || isSending || isWaiting || isSpeaking
    val canStop get() = needsPhoneAwake || state?.isWorking == true

    /** [text] looks up a resource. */
    fun status(text: (Int) -> String) = describe(text, state?.label)
    /** Says nothing about what was asked. */
    fun publicStatus(text: (Int) -> String) = describe(text, null)

    private fun describe(text: (Int) -> String, label: String?) = when {
        isListening -> text(R.string.status_listening)
        isRetrying -> text(if (isMacReady) R.string.status_no_connection else R.string.status_mac_not_ready)
        isSending -> text(R.string.status_sending)
        state?.confirm != null -> text(R.string.status_confirm)
        state?.question != null -> text(R.string.status_question)
        state?.phase == "error" -> label ?: text(R.string.status_error)
        state?.isWorking == true -> label ?: text(R.string.status_working)
        !isConnected -> text(if (isMacReady) R.string.status_looking else R.string.status_not_open)
        else -> label?.takeIf { it != "Ready" } ?: text(R.string.status_ready)   // that one is simple enough to say in the phone's language
    }
}

/** The one conversation with the Mac. Runs on the main thread; [TalkService] keeps it alive while the screen is off. */
class Phone(private val context: Context) {
    private val scope = MainScope()
    private val voice = SupervisorJob(scope.coroutineContext.job)
    private val vault = Vault(context)
    private val sound = Sound(context)
    private val spoken = SpokenLanguage(context)
    val language = spoken.flow
    private val awake = Awake(context)
    private val narrator = Narrator()
    private val state = MutableStateFlow(Ui())
    val ui = state.asStateFlow()

    private var mac: Mac? = null
    private var following: Job? = null
    private var talking: Job? = null
    private var talkingEnded = 0L
    private var outgoing: Job? = null
    private var speaking: Job? = null
    private var patience: Job? = null
    private var lastSign = 0L

    init { vault.load()?.let(::use) }

    val canRecord get() = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun update(change: Ui.() -> Ui) {
        state.update { it.change() }
        awake.hold(state.value.needsPhoneAwake)
    }

    // MARK: Pairing

    private fun use(paired: Paired) {
        mac = Mac(PairingLink.address(paired.host), paired.token)
        update { Ui(macName = paired.name) }
    }

    /** Returns what went wrong, or null. */
    suspend fun pair(link: PairingLink): String? = try {
        val (token, name) = Mac(PairingLink.address(link.host)).pair(link.code, phoneName())
        val paired = Paired(link.host, name ?: link.host.substringBefore('.'), token)
        vault.save(paired)
        vault.usedCode = link.code
        disconnect()
        use(paired)
        null
    } catch (e: Refused) { e.message } catch (e: IOException) {
        Log.w(TAG, "Pairing failed", e)
        context.getString(R.string.pair_no_answer, BuildConfig.NAME)
    } catch (e: GeneralSecurityException) {
        Log.w(TAG, "Can't store the token", e)
        context.getString(R.string.pair_not_stored)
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
                update { copy(notice = context.getString(R.string.unpair_no_answer, BuildConfig.NAME)) }
            }
        }
    }

    private fun forget(why: String?) {
        vault.clear()
        disconnect()
        mac = null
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
    }

    fun disconnect() {
        if (following == null) return   // the service also calls this as it ends, and would wipe the reason off the screen
        connectivity.unregisterNetworkCallback(networkCallback)
        following?.cancel()
        following = null
        talking?.cancel()
        outgoing?.cancel()
        voice.cancelChildren()
        narrator.giveUp()
        sound.close()
        update { Ui(macName = macName) }
    }

    /** It can be turned off in the notification while the app is open. Whoever then uses the app wants a reply. */
    private fun turnOnAgain() { if (following == null) TalkService.start(context) }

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
                if (e.status == 401) return forget(context.getString(R.string.removed))
                update { copy(notice = e.message) }
            }
            update { copy(isConnected = false, isMacReady = !isClosed) }
            pause(wait)
            wait = (wait * 2).coerceAtMost(30_000)
        }
    }

    private fun show(new: MacState) {
        val isExpected = narrator.waiting
        update { copy(state = new, isConnected = true) }
        narrator.next(new)?.let {
            lastReply = it
            if (isExpected || sound.mayInterrupt) speak(it)
        }
        update { copy(canRepeat = lastReply != null && lastReply?.text == new.reply && new.confirm == null) }
        waitForReply()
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

    /** The big button, the notification's button and the headset's [key]: starts, and ends early if already listening. */
    fun press(key: Int = KeyEvent.KEYCODE_HEADSETHOOK) {
        if (mac == null) return
        if (state.value.isListening) return sound.finishRecording()
        if (!HeadsetButton.wantsToTalk(key, state.value.isSpeaking, SystemClock.elapsedRealtime() - sound.connectedAt)) return voice.cancelChildren()
        if (SystemClock.elapsedRealtime() - talkingEnded < SAME_PRESS_MS) return   // meant to end the recording that just ended
        if (!canRecord) return tell(context.getString(R.string.allow_microphone))
        turnOnAgain()
        voice.cancelChildren()
        if (SystemClock.elapsedRealtime() - lastSign > Mac.SILENCE_MS) {   // the connection died while the phone slept
            mac?.hangUp()
            networkChanges.value++
        }
        val confirm = state.value.state?.confirm   // what a yes is about, even if the Mac has moved on by the end of it
        update { copy(isListening = true, notice = null, unsent = null) }
        talking = scope.launch {
            val pcm = try { sound.record { level -> state.update { it.copy(level = level) } } } catch (e: SoundBusy) {
                return@launch update { copy(notice = context.getString(R.string.sound_busy)) }
            } finally {
                talkingEnded = SystemClock.elapsedRealtime()
                update { copy(isListening = false, level = 0.0) }
            }
            if (pcm == null) tell(context.getString(R.string.heard_nothing)) else send(Request.spoken(pcm, confirm, language.value))
        }
    }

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

    fun choose(lang: Lang) = spoken.choose(lang)

    fun type(text: String) {
        val confirm = state.value.state?.confirm ?: return send(Request.typed(text, language.value))
        val approve = yesOrNo(text) ?: return update { copy(notice = context.getString(R.string.yes_or_no_first)) }
        decide(confirm, approve)
    }

    fun sendAgain() {
        val request = state.value.unsent ?: return
        if (request.timeLeft() > 0) send(request) else update { copy(notice = context.getString(R.string.too_long_ago), unsent = null) }
    }

    private fun send(request: Request) = reach {
        update { copy(isSending = true, notice = null, unsent = null) }
        if (request.confirm == null || !narrator.waiting) narrator.sent()
        val answer = answered(request.timeLeft()) { left -> mac?.say(request, left) }
        if (answer == null) {
            narrator.giveUp()
            if (request.confirm != null) return@reach tell(context.getString(R.string.unanswered))
            update { copy(unsent = request) }
            return@reach tell(macProblem ?: context.getString(R.string.not_reached), aloud = request.isSpoken)
        }
        val confirm = request.confirm
        when (answer.status) {
            "stopped" -> {
                narrator.giveUp()
                tell(context.getString(R.string.stopped), aloud = request.isSpoken)
            }
            "nothing", "notYou" -> {
                if (confirm == null) narrator.giveUp()
                tell(context.getString(if (answer.status == "notYou") R.string.not_you else R.string.not_caught), aloud = request.isSpoken)
                confirm?.let { askAgain(it, aloud = request.isSpoken) }
            }
            else -> if (confirm == null) narrator.accepted(answer.heard)?.let(::speak) else settle(confirm, answer.heard)
        }
    }

    /** Does what a spoken answer means, unless the Mac understood it itself and has already moved on. */
    private suspend fun settle(confirm: Confirm, heard: String?) {
        val approve = yesOrNo(heard)
        if (approve != null) return confirm(confirm, approve, isOnlyAnswer = false)
        val hasMovedOn = withTimeoutOrNull(SETTLE_MS) { state.first { it.state?.confirm?.id != confirm.id } } != null
        if (!hasMovedOn) askAgain(confirm)
    }

    private fun askAgain(confirm: Confirm, aloud: Boolean = true) {
        val lang = state.value.state?.lang ?: Lang.EN
        val question = Narrator.ask(confirm, lang)
        update { copy(notice = listOfNotNull(notice, question).joinToString("\n")) }
        if (aloud) speak(Line(question, lang = lang))
    }

    fun decide(confirm: Confirm, approve: Boolean) {
        voice.cancelChildren()
        update { copy(notice = null) }
        reach { confirm(confirm, approve, isOnlyAnswer = true) }
    }

    private suspend fun confirm(confirm: Confirm, approve: Boolean, isOnlyAnswer: Boolean) {
        var tries = 0
        try {
            answered(CONFIRM_LIMIT_MS) { left -> tries++; mac?.confirm(confirm.id, approve, left) } ?: tell(context.getString(R.string.unanswered))
        } catch (e: Refused) {
            if (e.status != 409) throw e
            if (isOnlyAnswer && tries == 1) tell(context.getString(R.string.no_longer_waiting))   // otherwise an earlier one got through
        }
    }

    fun stop() {
        beQuiet()
        narrator.giveUp()
        reach { answered(STOP_LIMIT_MS) { left -> mac?.stop(left) } ?: tell(context.getString(R.string.stop_not_reached)) }
    }

    private fun beQuiet() {
        talking?.cancel()
        voice.cancelChildren()
    }

    /** One thing at a time goes to the Mac, and the newest wins: whoever repeats themselves doesn't want it done twice. */
    private fun reach(work: suspend () -> Unit) {
        turnOnAgain()
        outgoing?.cancel()
        outgoing = scope.launch {
            try { work() } catch (e: Refused) {
                if (e.status == 401) return@launch forget(context.getString(R.string.removed))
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
                macProblem = (e as? NotReady)?.let { it.why ?: context.getString(R.string.mac_not_open, BuildConfig.NAME) }
                throw e
            }
        }
    }

    // MARK: Speaking

    fun tell(text: String, aloud: Boolean = true) {
        update { copy(notice = text) }
        if (aloud) speak(Line(text, lang = Lang.written(text)))
    }

    private var lastReply: Line? = null

    /** Says the last reply once more, from the start. */
    fun repeat() {
        val line = lastReply ?: return
        voice.cancelChildren()
        speak(line)
    }

    /** Pictures of the Mac's screen for as long as somebody collects them, and why there is none at the moment. */
    fun watch(): Flow<Watched> = flow {
        val view = UUID.randomUUID().toString()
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
                if (e.status == 401) return@flow forget(context.getString(R.string.removed))
                return@flow emit(Watched(why = e.message, isOver = true))
            } catch (e: IOException) {
                val why = if (e is NotReady) e.why ?: context.getString(R.string.mac_not_open, BuildConfig.NAME) else context.getString(R.string.status_no_connection)
                emit(Watched(why = why))
                pause(2_000)
            }
        }
    }

    private fun speak(line: Line) {
        val previous = speaking
        speaking = scope.launch(voice) {
            previous?.join()
            talking?.join()
            update { copy(isSpeaking = true) }
            try {
                val isSaid = sound.say(line.speech?.let { recording(it) }, line.text, line.lang)
                if (!isSaid) context.getString(if (line.lang == Lang.ZH) R.string.no_voice_zh else R.string.no_voice_en).let { why ->
                    update { if (notice?.contains(why) == true) this else copy(notice = listOfNotNull(notice, why).joinToString("\n")) }
                }
            } catch (e: SoundBusy) { Log.i(TAG, "Not spoken: ${e.message}") } finally { update { copy(isSpeaking = false) } }
        }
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
        const val SPEECH_LIMIT_MS = 15_000L
        const val SETTLE_MS = 1_500L
        const val PATIENCE_MS = 600_000L
        const val SAME_PRESS_MS = 600L
        const val TAIL_MS = 200L
    }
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
