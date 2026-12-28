package local.aurafall.phone

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build

/** Results of tasks and finished chats, to read later what was said, or instead of saying it on a phone that is on silent. */
object News {
    private const val CHANNEL = "news"

    /** On a locked phone it only says that there is something. False if notifications aren't allowed. Whoever [sees] the app needs none. */
    fun show(context: Context, alert: AgentAlert, sees: Boolean): Boolean {
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return false
        val manager = context.getSystemService(NotificationManager::class.java)
        // Without a sound or a buzz of its own, as the app sees to that.
        manager.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.news), NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null); enableVibration(false) })
        if (!manager.areNotificationsEnabled() || manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return false
        if (sees) return true
        fun build(text: String) = Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_mark).setColor(context.getColor(R.color.ember))
            .setContentTitle(context.getString(R.string.app_name)).setContentText(text).setStyle(Notification.BigTextStyle().bigText(text)).setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        manager.notify(alert.id, 2, build(alert.text).setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(build(context.getString(R.string.news_locked)).build()).build())
        return true
    }
}
