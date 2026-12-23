package app.hush.hush_preflight

import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import java.util.concurrent.atomic.AtomicBoolean

private fun reconcileBroadcast(receiver: BroadcastReceiver, context: Context) {
    val pending = receiver.goAsync()
    val finished = AtomicBoolean(false)
    val handler = Handler(Looper.getMainLooper())
    val finish = Runnable { if (finished.compareAndSet(false, true)) pending.finish() }
    // Broadcasts have a finite execution window. The journal survives interruption.
    handler.postDelayed(finish, 8_000)
    PreflightWorker.reconcileAsync(context.applicationContext) {
        handler.removeCallbacks(finish)
        finish.run()
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            AlarmScheduler.TEST -> {
                AlarmScheduler.delivered(context, intent)
                PreflightEvents.changed()
            }
            AlarmScheduler.RESTORE -> reconcileBroadcast(this, context)
        }
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED &&
            intent.action != AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) return
        AlarmScheduler.rescheduleFuture(context)
        reconcileBroadcast(this, context)
    }
}
