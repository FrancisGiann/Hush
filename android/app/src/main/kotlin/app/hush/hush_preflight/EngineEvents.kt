package app.hush.hush_preflight

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import java.util.concurrent.atomic.AtomicBoolean

class EngineReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action !in setOf("app.hush.hush_preflight.BOUNDARY", Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED,
                android.app.AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED)) return
        val pending = goAsync()
        val done = AtomicBoolean(false)
        val handler = Handler(Looper.getMainLooper())
        val finish = Runnable { if (done.compareAndSet(false, true)) pending.finish() }
        handler.postDelayed(finish, 8_000)
        PreflightWorker.submit {
            try {
                if (action == "app.hush.hush_preflight.BOUNDARY") {
                    Store.save(context, "last_boundary" to "Callback received at ${java.text.DateFormat.getDateTimeInstance().format(java.util.Date())}")
                }
                AutomationEngine.reconcile(context.applicationContext)
            }
            catch (_: Exception) {
                try { Store.save(context, "engine_status" to "Recovery pending; check permissions") } catch (_: Exception) { }
            } finally {
                PreflightEvents.changed()
                handler.removeCallbacks(finish)
                finish.run()
            }
        }
    }
}

internal object CompletionAlerts {
    fun complete(c: Context) {
        val manager = c.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 33 &&
            c.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED) return
        try {
            val channel = NotificationChannel("cooldown_complete", "Cooldown completion",
                NotificationManager.IMPORTANCE_DEFAULT)
            channel.enableVibration(false)
            manager.createNotificationChannel(channel)
            if (manager.getNotificationChannel(channel.id)?.importance == NotificationManager.IMPORTANCE_NONE) return
            val open = PendingIntent.getActivity(c, 13, Intent(c, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            manager.notify(302, Notification.Builder(c, channel.id)
                .setSmallIcon(R.drawable.ic_alarm_test).setContentTitle("Cooldown finished")
                .setContentText("Hush finished restoring its temporary settings.")
                .setContentIntent(open).setAutoCancel(true).setTimeoutAfter(8_000).build())
            vibrate(c)
        } catch (_: RuntimeException) { }
    }

    fun vibrate(c: Context) {
        try {
            val vibrator = c.getSystemService(Vibrator::class.java) ?: return
            if (vibrator.hasVibrator()) vibrator.vibrate(
                VibrationEffect.createOneShot(120, VibrationEffect.DEFAULT_AMPLITUDE),
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
        } catch (_: RuntimeException) { }
    }
}
