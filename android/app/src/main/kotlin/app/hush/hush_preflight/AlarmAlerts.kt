package app.hush.hush_preflight

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.os.Build
import android.provider.Settings

internal object AlarmAlerts {
    private const val CHANNEL = "alarm_test"
    private const val NOTIFICATION_ID = 301

    fun ensureChannel(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(CHANNEL, "Alarm test", NotificationManager.IMPORTANCE_DEFAULT)
        channel.description = "Delivery alerts for the one-time alarm test"
        channel.setSound(Settings.System.DEFAULT_NOTIFICATION_URI,
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
        // Recreating a channel preserves the user's existing settings.
        manager.createNotificationChannel(channel)
    }

    fun state(context: Context): String {
        return try {
            ensureChannel(context)
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                "Permission required"
            } else if (!manager.areNotificationsEnabled()) {
                "Blocked in app settings"
            } else {
                val channel = manager.getNotificationChannel(CHANNEL)
                when {
                    channel == null -> "Channel unavailable"
                    channel.importance == NotificationManager.IMPORTANCE_NONE -> "Blocked in channel settings"
                    channel.importance < NotificationManager.IMPORTANCE_DEFAULT || channel.sound == null ->
                        "Enabled, sound off"
                    else -> "Enabled"
                }
            }
        } catch (_: RuntimeException) { "Unavailable" }
    }

    fun settingsIntent(context: Context, channel: Boolean): Intent =
        if (channel) Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            .putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
        else Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)

    fun post(context: Context): String {
        val state = state(context)
        if (state != "Enabled" && state != "Enabled, sound off") return "Not posted: $state"
        return try {
            val open = PendingIntent.getActivity(context, 12,
                Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val notification = Notification.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_alarm_test)
                .setContentTitle("Hush alarm test")
                .setContentText("The scheduled alarm test was delivered.")
                .setContentIntent(open)
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_REMINDER)
                .build()
            context.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)
            "Notification submitted"
        } catch (_: RuntimeException) { "Not posted: notification error" }
    }
}
