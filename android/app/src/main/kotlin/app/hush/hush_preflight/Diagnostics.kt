package app.hush.hush_preflight

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.telephony.SubscriptionManager

internal object Diagnostics {
    private fun safeRead(block: () -> String?): String =
        try { block() ?: "Unset" } catch (_: Exception) { "Unavailable" }

    fun snapshot(context: Context, probe: String): Map<String, Any> {
        val resolver = context.contentResolver
        val prefs = Store.prefs(context)
        val simPermission = context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) ==
            PackageManager.PERMISSION_GRANTED
        val sims = if (!simPermission) {
            listOf("Permission required to read active SIMs")
        } else try {
            val active = context.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList
                .orEmpty().sortedBy { it.simSlotIndex }
            if (active.isEmpty()) listOf("No active SIMs reported") else active.map { sim ->
                val value = safeRead {
                    Settings.Global.getString(resolver, "preferred_network_mode" + sim.subscriptionId)
                }
                "SIM slot ${sim.simSlotIndex + 1}: $value (stored value only)"
            }
        } catch (_: Exception) { listOf("Active SIMs unavailable") }
        val battery = try {
            if (context.getSystemService(PowerManager::class.java).isPowerSaveMode) "On" else "Off"
        } catch (_: Exception) { "Unavailable" }
        val data = try {
            when (context.getSystemService(ConnectivityManager::class.java).restrictBackgroundStatus) {
                ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED -> "On"
                ConnectivityManager.RESTRICT_BACKGROUND_STATUS_DISABLED -> "Off"
                ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED -> "App exempt"
                else -> "Unavailable"
            }
        } catch (_: Exception) { "Unavailable" }
        val binder = try { rikka.shizuku.Shizuku.pingBinder() } catch (_: Exception) { false }
        val permitted = PreflightWorker.permitted()
        val due = prefs.getLong("test_due", 0)
        return mapOf(
            "device" to "${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            "build" to Build.DISPLAY,
            "exactAllowed" to AlarmScheduler.allowed(context),
            "testDue" to due,
            "alertState" to AlarmAlerts.state(context),
            "alertResult" to (prefs.getString("test_alert", "Not tested") ?: "Not tested"),
            "alarmResult" to (prefs.getString("test_result", "Not tested") ?: "Not tested"),
            "binder" to binder,
            "permitted" to permitted,
            "probe" to if (permitted) probe else "Not verified",
            "pending" to prefs.contains("journal_original"),
            "restore" to (prefs.getString("restore_result", "Not tested") ?: "Not tested"),
            "write" to (prefs.getString("write_result", "Not tested") ?: "Not tested"),
            "brightness" to safeRead { Settings.System.getString(resolver, Settings.System.SCREEN_BRIGHTNESS) },
            "brightnessMode" to safeRead { Settings.System.getString(resolver, Settings.System.SCREEN_BRIGHTNESS_MODE) },
            "minRate" to safeRead { Settings.System.getString(resolver, "min_refresh_rate") },
            "peakRate" to safeRead { Settings.System.getString(resolver, "peak_refresh_rate") },
            "sims" to sims,
            "simPermission" to simPermission,
            "battery" to battery,
            "data" to data
        )
    }
}
