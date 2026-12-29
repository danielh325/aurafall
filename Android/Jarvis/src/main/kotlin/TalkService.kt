package local.aurafall.phone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.util.Log
import android.view.KeyEvent
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** The headset button after Android closed the app: starts the service again, which Android allows for a button the user pressed. */
class HeadsetButton : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!context.phone.headsetSession) return
        val key = key(intent)?.takeIf(::isPress) ?: return
        // "Play" may come from a car that has just connected, so that only wakes the app up.
        val action = if (key.keyCode == KeyEvent.KEYCODE_MEDIA_PLAY) TalkService.WAKE else TalkService.TALK
        try { TalkService.start(context, action) } catch (e: IllegalStateException) { Log.w("Aurafall", "Can't start from the headset button", e) }
    }

    companion object {
        /** Headsets send different ones for the same button. */
        private val KEYS = setOf(KeyEvent.KEYCODE_HEADSETHOOK, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_MEDIA_PLAY,
            KeyEvent.KEYCODE_MEDIA_PAUSE, KeyEvent.KEYCODE_MEDIA_STOP)

        @Suppress("DEPRECATION")   // the replacement fails on Android 13
        fun key(intent: Intent): KeyEvent? = intent.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT)?.takeIf { it.keyCode in KEYS }
        fun isPress(key: KeyEvent) = key.action == KeyEvent.ACTION_DOWN && key.repeatCount == 0

        /** Cars and some headsets say "play" by themselves as they connect, and "pause" when they are taken off. Nobody wants to be recorded then. */
        fun wantsToTalk(key: Int, isSpeaking: Boolean, sinceConnected: Long) = when (key) {
            KeyEvent.KEYCODE_MEDIA_PLAY -> sinceConnected > 10_000
            KeyEvent.KEYCODE_MEDIA_PAUSE, KeyEvent.KEYCODE_MEDIA_STOP -> !isSpeaking
            else -> true
        }
    }
}

/**
 * Keeps the connection while the app isn't on the screen, so that alerts come at once. If the user has asked for it, it also listens for the headset button while
 * the phone is locked, or for "Hey Jarvis". Started while the app is visible, or Android withholds the microphone.
 */
class TalkService : Service() {
    private val scope = MainScope()
    private var session: MediaSession? = null   // only for the headset button
    private var isOn = false
    private val bar by lazy { FloatingBar(this, phone) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.channel), NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null) })   // quieter ones aren't on the lock screen
        scope.launch {
            combine(phone.ui, phone.language, phone.isLanguageAuto, phone.listensForName) { ui, _, _, _ -> (ui.isListening || ui.isSpeaking) to shown(ui) }.distinctUntilChanged().collect { (isSounding, _) ->
                showState(isSounding)
                if (isOn) getSystemService(NotificationManager::class.java).notify(ID, notification(shown(phone.ui.value)))
            }
        }
        scope.launch { combine(phone.ui, phone.listensForName, phone.visibility, phone.holdsMicrophone) { ui, listens, isVisible, canListen -> ui.takeIf { listens && !isVisible && canListen } }.collect(bar::show) }
        scope.launch { phone.ui.map { it.macName == null }.collect { if (it) stopSelf() } }   // unpaired
    }

    private fun showState(isSounding: Boolean) = session?.setPlaybackState(PlaybackState.Builder()
        .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP)
        .setState(if (isSounding) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, 0, 1f).build())

    private fun useHeadset() {
        if (session != null) return
        session = MediaSession(this, "Aurafall").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onMediaButtonEvent(intent: Intent): Boolean {
                    val key = HeadsetButton.key(intent) ?: return super.onMediaButtonEvent(intent)
                    if (HeadsetButton.isPress(key)) {
                        Log.i("Aurafall", "Headset button ${key.keyCode}")   // the first thing to look for when a headset doesn't work
                        phone.press(key.keyCode)
                    }
                    return true
                }
            })
            // shortcut: if Android 10 or 11 closes the app, it has to be opened again; setMediaButtonReceiver if someone still needs it
            if (Build.VERSION.SDK_INT >= 31) setMediaButtonBroadcastReceiver(ComponentName(this@TalkService, HeadsetButton::class.java))
            setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, getString(R.string.app_name)).build())
            isActive = true
        }
        showState(false)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val isStay = intent?.action == STAY || intent?.action == NAME_OFF
        if (phone.ui.value.macName == null || (!isStay && intent?.action != OFF && intent?.action != STOP && !phone.canRecord) || (!phone.visible && !isOn && !phone.headsetSession)) {
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent?.action) {
            STAY -> if (!isOn || phone.listensForName.value && session == null) turnOn(withHeadset = false)   // again for the microphone
            NAME_OFF -> phone.listenForName(false)
            STOP -> phone.stop()
            LANGUAGE -> phone.speak(phone.language.value.next)
            OFF -> stopSelf()
            TALK -> { if (isOn || turnOn()) phone.press() }
            WAKE -> if (turnOn()) phone.tell(getString(R.string.press_again))
            else -> if (turnOn()) phone.claimHeadsetButton()
        }
        return START_NOT_STICKY   // restarted from the background it would have no microphone
    }

    /** The phone's language may have changed. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (isOn) getSystemService(NotificationManager::class.java).notify(ID, notification(shown(phone.ui.value)))
    }

    /** Again whenever the app is opened, as the microphone may only have been allowed since. */
    private fun turnOn(withHeadset: Boolean = true): Boolean {
        try {
            if (withHeadset) useHeadset()
            fun start(type: Int) = startForeground(ID, notification(shown(phone.ui.value)), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or type)
            val wantsMicrophone = (withHeadset || phone.listensForName.value) && phone.canRecord
            if (Build.VERSION.SDK_INT < 30) { start(0); phone.holdsMicrophone.value = wantsMicrophone }
            else if (!wantsMicrophone) start(0)
            else try { start(ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE); phone.holdsMicrophone.value = true } catch (e: SecurityException) {
                // The user was quicker to leave the app than Android to start this. The connection stays, and the microphone follows when the app is opened again.
                Log.i("Aurafall", "No microphone in the background yet")
                start(0)
            }
            phone.connect()
            if (withHeadset) phone.headsetSession = true
            phone.isKept = true
            isOn = true
        } catch (e: IllegalStateException) { cannotStart(e) } catch (e: SecurityException) { cannotStart(e) }
        return isOn
    }

    private fun cannotStart(e: Exception) {
        Log.w("Aurafall", "Can't stay on in the background", e)
        stopSelf()
    }

    override fun onDestroy() {
        phone.headsetSession = false
        phone.isKept = false
        phone.holdsMicrophone.value = false
        bar.show(null)
        if (!phone.visible) phone.disconnect()
        if (Build.VERSION.SDK_INT >= 31) session?.setMediaButtonBroadcastReceiver(null)   // turned off means off
        session?.release()
        scope.cancel()
        super.onDestroy()
    }

    private data class Shown(val status: String, val isListening: Boolean, val canStop: Boolean, val isAuto: Boolean, val lang: Lang, val listensForName: Boolean)
    private fun shown(ui: Ui) = Shown(ui.publicStatus { getString(it, BuildConfig.NAME) }, ui.isListening, ui.canStop, phone.isLanguageAuto.value, phone.language.value, phone.listensForName.value)

    /** Also shown on the lock screen. */
    private fun notification(shown: Shown): Notification = Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_mark)
        .setColor(getColor(R.color.ember))
        .setContentTitle(shown.status.ifEmpty { BuildConfig.NAME })
        .setContentText(getString(if (shown.listensForName) R.string.hint_name else if (session == null) R.string.hint_stay else if (shown.isListening) R.string.hint_finish else R.string.hint_talk))
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        .apply {
            val off = action(R.drawable.ic_off, getString(R.string.turn_off), OFF)
            val stop = action(R.drawable.ic_stop, getString(R.string.stop), STOP)
            if (session == null) {   // nobody can talk to the Mac from here
                if (shown.canStop) addAction(stop)
                if (shown.listensForName) addAction(action(R.drawable.ic_name, getString(R.string.name_off), NAME_OFF))   // a microphone that is on has to be easy to turn off
                addAction(off)
                return@apply
            }
            addAction(action(R.drawable.ic_mic, getString(R.string.talk), TALK))
            addAction(when {   // there is only room for three
                shown.canStop -> stop
                shown.listensForName -> action(R.drawable.ic_name, getString(R.string.name_off), NAME_OFF)
                shown.isAuto -> off
                else -> action(R.drawable.ic_mic, getString(shown.lang.next.speak), LANGUAGE)
            })
            if (!shown.isAuto || shown.canStop || shown.listensForName) addAction(off)
        }
        .setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false)
        .setVisibility(Notification.VISIBILITY_PUBLIC)
        .setCategory(Notification.CATEGORY_SERVICE)
        .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
        .build()

    private fun action(icon: Int, title: String, action: String) = Notification.Action.Builder(
        Icon.createWithResource(this, icon), title,
        PendingIntent.getService(this, 0, Intent(this, TalkService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE)).build()

    companion object {
        private const val CHANNEL = "talk"
        private const val ID = 1
        const val TALK = "talk"
        const val WAKE = "wake"
        /** Only keeps the connection. */
        const val STAY = "stay"
        private const val NAME_OFF = "name off"
        private const val STOP = "stop"
        private const val OFF = "off"
        private const val LANGUAGE = "language"

        /** Call while the app is visible, or for a press of the headset button. */
        fun start(context: Context, action: String? = null) { context.startForegroundService(Intent(context, TalkService::class.java).setAction(action)) }
        fun turnOff(context: Context) { context.stopService(Intent(context, TalkService::class.java)) }
    }
}
