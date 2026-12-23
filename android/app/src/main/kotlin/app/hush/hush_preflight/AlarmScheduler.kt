package app.hush.hush_preflight

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import java.util.UUID

internal object AlarmScheduler {
    const val TEST = "app.hush.hush_preflight.ALARM_TEST"
    const val RESTORE = "app.hush.hush_preflight.RESTORE"
    private const val TEST_CODE = 10
    private const val RESTORE_CODE = 11

    fun allowed(context: Context): Boolean =
        Build.VERSION.SDK_INT < 31 || context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    private fun testUri(id: String): Uri =
        Uri.Builder().scheme("hush").authority("alarm-test").appendPath(id).build()

    private fun intent(context: Context, action: String, testId: String? = null): PendingIntent {
        require(action == TEST || action == RESTORE)
        val broadcast = Intent(context, AlarmReceiver::class.java).setAction(action)
        if (action == TEST && testId != null) broadcast.data = testUri(testId)
        return PendingIntent.getBroadcast(
            context, if (action == TEST) TEST_CODE else RESTORE_CODE, broadcast,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun schedule(context: Context, action: String, at: Long, testId: String? = null) {
        check(allowed(context)) { "Exact alarm permission is required" }
        context.getSystemService(AlarmManager::class.java)
            .setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent(context, action, testId))
    }

    fun cancel(context: Context, action: String, testId: String? = null) {
        context.getSystemService(AlarmManager::class.java).cancel(intent(context, action, testId))
    }

    @Synchronized fun armTest(context: Context) {
        val prefs = Store.prefs(context)
        check(prefs.getLong("test_due", 0) == 0L) { "An alarm test is already pending" }
        check(allowed(context)) { "Exact alarm permission is required" }
        val due = System.currentTimeMillis() + 60_000
        val id = UUID.randomUUID().toString()
        Store.save(context, "test_due" to due, "test_id" to id, "test_result" to "Scheduled",
            "test_alert" to "Not tested")
        try {
            schedule(context, TEST, due, id)
        } catch (e: RuntimeException) {
            clearTest(context, "Could not schedule")
            throw e
        }
    }

    private fun clearTest(context: Context, result: String) {
        check(Store.prefs(context).edit().remove("test_id").putLong("test_due", 0)
            .putString("test_result", result).commit()) { "Could not save alarm test" }
    }

    @Synchronized fun cancelTest(context: Context) {
        val id = Store.prefs(context).getString("test_id", null)
        cancel(context, TEST, id)
        clearTest(context, "Cancelled")
    }

    @Synchronized fun delivered(context: Context, intent: Intent) {
        val prefs = Store.prefs(context)
        val due = prefs.getLong("test_due", 0)
        if (due == 0L || intent.action != TEST) return
        val id = prefs.getString("test_id", null)
        if (intent.data != id?.let(::testUri)) return
        val delta = (System.currentTimeMillis() - due) / 1000
        check(prefs.edit().remove("test_id").putLong("test_due", 0)
            .putString("test_result", "Delivered (${delta}s from target)")
            .putString("test_alert", "Not posted yet").commit()) { "Could not record delivery" }
        // Only this receiver path posts, after the matching delivery has been persisted.
        Store.save(context, "test_alert" to AlarmAlerts.post(context))
    }

    @Synchronized fun rescheduleFuture(context: Context) {
        val prefs = Store.prefs(context)
        val due = prefs.getLong("test_due", 0)
        if (due == 0L) return
        if (due <= System.currentTimeMillis()) {
            Store.save(context, "test_result" to "Overdue; no delivery recorded")
            return
        }
        if (!allowed(context)) {
            Store.save(context, "test_result" to "Waiting for exact alarm access")
            return
        }
        try {
            var id = prefs.getString("test_id", null)
            if (id == null) {
                // Migrate a pending test created by an earlier version.
                cancel(context, TEST)
                id = UUID.randomUUID().toString()
                Store.save(context, "test_id" to id)
            }
            schedule(context, TEST, due, id)
            Store.save(context, "test_result" to "Scheduled")
        } catch (_: RuntimeException) {
            Store.save(context, "test_result" to "Could not reschedule")
        }
    }
}
