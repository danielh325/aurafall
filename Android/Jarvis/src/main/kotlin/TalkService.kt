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

/** Keeps Aurafall listening for the headset button while the phone is locked. Started while the app is visible, or Android withholds the microphone. */
class TalkService : Service() {
    private val scope = MainScope()
    private lateinit var session: MediaSession
    private var isOn = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.channel), NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null) })   // quieter ones aren't on the lock screen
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
        scope.launch {
            combine(phone.ui, phone.language) { ui, lang -> (ui.isListening || ui.isSpeaking) to shown(ui, lang) }.distinctUntilChanged().collect { (isSounding, shown) ->
                session.setPlaybackState(PlaybackState.Builder()
                    .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP)
                    .setState(if (isSounding) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, 0, 1f).build())
                if (isOn) getSystemService(NotificationManager::class.java).notify(ID, notification(shown))
            }
        }
        scope.launch { phone.ui.map { it.macName == null }.collect { if (it) stopSelf() } }   // unpaired
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            STOP -> phone.stop()
            ENGLISH -> phone.choose(Lang.EN)
            CHINESE -> phone.choose(Lang.ZH)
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
        if (isOn) getSystemService(NotificationManager::class.java).notify(ID, notification(shown(phone.ui.value, phone.language.value)))
    }

    /** Again whenever the app is opened, as the microphone may only have been allowed since. */
    private fun turnOn(): Boolean {
        try {
            val microphone = if (phone.canRecord && Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
            startForeground(ID, notification(shown(phone.ui.value, phone.language.value)), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or microphone)
            phone.connect()
            isOn = true
        } catch (e: IllegalStateException) { cannotStart(e) } catch (e: SecurityException) { cannotStart(e) }
        return isOn
    }

    private fun cannotStart(e: Exception) {
        Log.w("Aurafall", "Can't stay on in the background", e)
        stopSelf()
    }

    override fun onDestroy() {
        phone.disconnect()
        if (Build.VERSION.SDK_INT >= 31) session.setMediaButtonBroadcastReceiver(null)   // turned off means off
        session.release()
        scope.cancel()
        super.onDestroy()
    }

    private data class Shown(val status: String, val isListening: Boolean, val canStop: Boolean, val lang: Lang)
    private fun shown(ui: Ui, lang: Lang) = Shown(ui.publicStatus { getString(it, BuildConfig.NAME) }, ui.isListening, ui.canStop, lang)

    /** Also shown on the lock screen. */
    private fun notification(shown: Shown): Notification = Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_mark)
        .setColor(getColor(R.color.ember))
        .setContentTitle(shown.status)
        .setContentText(getString(if (shown.isListening) R.string.hint_finish else R.string.hint_talk))
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        .addAction(action(R.drawable.ic_mic, getString(R.string.talk), TALK))
        .addAction(when {   // there is only room for three
            shown.canStop -> action(R.drawable.ic_stop, getString(R.string.stop), STOP)
            shown.lang == Lang.ZH -> action(R.drawable.ic_mic, getString(R.string.speak_english), ENGLISH)
            else -> action(R.drawable.ic_mic, getString(R.string.speak_chinese), CHINESE)
        })
        .addAction(action(R.drawable.ic_off, getString(R.string.turn_off), OFF))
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
        private const val STOP = "stop"
        private const val OFF = "off"
        private const val ENGLISH = "english"
        private const val CHINESE = "chinese"

        /** Call while the app is visible, or for a press of the headset button. */
        fun start(context: Context, action: String? = null) { context.startForegroundService(Intent(context, TalkService::class.java).setAction(action)) }
        fun turnOff(context: Context) { context.stopService(Intent(context, TalkService::class.java)) }
    }
}
