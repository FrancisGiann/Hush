package app.hush.hush_preflight

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.IBinder
import rikka.shizuku.Shizuku
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.UUID

internal object PreflightWorker {
    private val executor = Executors.newSingleThreadExecutor()
    private const val RESTORE_DELAY = 20_000L

    fun submit(task: () -> Unit) = executor.execute(task)

    fun sessionIssue(): String? = try {
        when {
            !Shizuku.pingBinder() -> "Shizuku is not running"
            Shizuku.isPreV11() -> "Shizuku version is unsupported"
            Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED -> "Shizuku permission is required"
            else -> null
        }
    } catch (_: RuntimeException) { "Shizuku connection is unavailable" }

    fun permitted(): Boolean = sessionIssue() == null

    fun <T> withProbe(block: (ISettingsProbe) -> T): T {
        sessionIssue()?.let { throw IllegalStateException(it) }
        // A fresh tag prevents a subsequent bind from reaching a service still shutting down.
        val args = Shizuku.UserServiceArgs(
            ComponentName("app.hush.hush_preflight", SettingsProbe::class.java.name)
        ).tag("settings_probe_${UUID.randomUUID()}").version(2).daemon(false).processNameSuffix("settings_probe")
        val latch = CountDownLatch(1)
        val remote = AtomicReference<ISettingsProbe>()
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                remote.set(ISettingsProbe.Stub.asInterface(binder))
                latch.countDown()
            }
            override fun onServiceDisconnected(name: ComponentName) {
                remote.set(null)
                latch.countDown()
            }
        }
        try {
            try { Shizuku.bindUserService(args, connection) }
            catch (e: RuntimeException) { throw IllegalStateException("Shizuku service bind failed", e) }
            check(latch.await(4, TimeUnit.SECONDS)) { "Shizuku service timed out" }
            return block(checkNotNull(remote.get()) { "Shizuku service disconnected" })
        } finally {
            try { Shizuku.unbindUserService(args, connection, true) } catch (_: RuntimeException) { }
        }
    }

    fun sessionReason(e: Exception): String = when (e.message) {
        "Shizuku service bind failed", "Shizuku service timed out", "Shizuku service disconnected",
        "Shizuku is not running", "Shizuku version is unsupported", "Shizuku permission is required",
        "Shizuku connection is unavailable" -> e.message!!
        else -> "Shizuku service failed"
    }

    fun probe(): String = try {
        withProbe { remote ->
            val brightness = remote.readSetting(0).toIntOrNull()
            val mode = remote.readSetting(1).toIntOrNull()
            if (brightness in 0..255 && mode in 0..1) "Verified" else "Read returned unsupported values"
        }
    } catch (_: Exception) { "Read unavailable" }

    fun testBrightness(context: Context): String {
        val prefs = Store.prefs(context)
        check(!prefs.contains("journal_original")) { "A restoration is already pending" }
        check(AlarmScheduler.allowed(context)) { "Exact alarm access is required for restoration" }
        return withProbe { remote ->
            val mode = remote.readSetting(1)
            val original = remote.readSetting(0).toIntOrNull()
            check(mode == "0" && original != null && original in 10..245) {
                "Requires manual brightness between 10 and 245"
            }
            val expected = original + 1
            val due = System.currentTimeMillis() + RESTORE_DELAY
            Store.save(context, "journal_original" to original, "journal_expected" to expected,
                "journal_due" to due, "restore_result" to "Restoration pending",
                "write_result" to "Write not yet verified")
            try {
                AlarmScheduler.schedule(context, AlarmScheduler.RESTORE, due)
            } catch (e: RuntimeException) {
                Store.clearJournal(context, "No write made: restoration alarm unavailable")
                throw e
            }
            // A failure after this point leaves the journal available for reconciliation.
            val verified = remote.writeBrightness(original, expected)
            if (verified) {
                Store.save(context, "write_result" to "Brightness +1 verified; restoring in 20 seconds")
            } else {
                Store.save(context, "write_result" to "Write could not be verified")
            }
            if (verified) "Brightness +1 verified" else "Write could not be verified"
        }
    }

    fun reconcileAsync(context: Context, finished: () -> Unit = {}) {
        submit {
            try { reconcile(context) } catch (_: Exception) {
                Store.save(context, "restore_result" to "Pending restoration; access unavailable")
            } finally {
                PreflightEvents.changed()
                finished()
            }
        }
    }

    private fun reconcile(context: Context) {
        val prefs = Store.prefs(context)
        if (!prefs.contains("journal_original")) return
        val original = prefs.getInt("journal_original", -1)
        val expected = prefs.getInt("journal_expected", -1)
        val due = prefs.getLong("journal_due", 0)
        if (original !in 10..245 || expected != original + 1 || due <= 0) {
            Store.save(context, "restore_result" to "Invalid journal; manual review required")
            return
        }
        val now = System.currentTimeMillis()
        if (due > now && due - now <= RESTORE_DELAY) {
            if (AlarmScheduler.allowed(context)) {
                AlarmScheduler.schedule(context, AlarmScheduler.RESTORE, due)
            }
            return
        }
        if (!permitted()) {
            Store.save(context, "restore_result" to "Pending restoration; Shizuku unavailable")
            return
        }
        withProbe { remote ->
            val mode = remote.readSetting(1)
            check(mode == "0" || mode == "1") { "Brightness mode unavailable" }
            val current = remote.readSetting(0).toIntOrNull()
            check(current != null && current in 0..255) { "Brightness read unavailable" }
            when {
                current == original -> finish(context, "Original value already present")
                mode != "0" || current != expected -> finish(context, "Newer manual value preserved")
                remote.writeBrightness(expected, original) && remote.readSetting(0) == original.toString() ->
                    finish(context, "Original brightness restored and verified")
                else -> Store.save(context, "restore_result" to "Pending restoration; readback failed")
            }
        }
    }

    private fun finish(context: Context, result: String) {
        Store.clearJournal(context, result)
        AlarmScheduler.cancel(context, AlarmScheduler.RESTORE)
    }
}
