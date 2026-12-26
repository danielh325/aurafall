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
            NotificationChannel(CHANNEL, "Ready to talk", NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null) })   // quieter ones aren't on the lock screen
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
            setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, "Aurafall").build())
            isActive = true
        }
        scope.launch {
            phone.ui.map { (it.isListening || it.isSpeaking) to it.publicStatus }.distinctUntilChanged().collect { (isSounding, status) ->
                session.setPlaybackState(PlaybackState.Builder()
                    .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP)
                    .setState(if (isSounding) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, 0, 1f).build())
                if (isOn) getSystemService(NotificationManager::class.java).notify(ID, notification(status))
            }
        }
        scope.launch { phone.ui.map { it.macName == null }.collect { if (it) stopSelf() } }   // unpaired
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            STOP -> phone.stop()
            OFF -> stopSelf()
            TALK -> { if (isOn || turnOn()) phone.press() }
            WAKE -> if (turnOn()) phone.tell("Press again to talk.")
            else -> if (turnOn()) phone.claimHeadsetButton()
        }
        return START_NOT_STICKY   // restarted from the background it would have no microphone
    }

    /** Again whenever the app is opened, as the microphone may only have been allowed since. */
    private fun turnOn(): Boolean {
        try {
            val microphone = if (phone.canRecord && Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
            startForeground(ID, notification(phone.ui.value.publicStatus), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or microphone)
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

    /** Also shown on the lock screen. */
    private fun notification(status: String): Notification = Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_mark)
        .setColor(getColor(R.color.ember))
        .setContentTitle(status)
        .setContentText(if (status == "Listening") "Press again when you're done" else "Press your headset button to talk")
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        .addAction(action(R.drawable.ic_mic, "Talk", TALK))
        .addAction(action(R.drawable.ic_stop, "Stop", STOP))
        .addAction(action(R.drawable.ic_off, "Turn off", OFF))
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

        /** Call while the app is visible, or for a press of the headset button. */
        fun start(context: Context, action: String? = null) { context.startForegroundService(Intent(context, TalkService::class.java).setAction(action)) }
        fun turnOff(context: Context) { context.stopService(Intent(context, TalkService::class.java)) }
    }
}
