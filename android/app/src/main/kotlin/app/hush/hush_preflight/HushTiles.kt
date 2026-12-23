package app.hush.hush_preflight

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

abstract class HushTile : TileService() {
    abstract fun active(c: Context): Boolean
    abstract fun toggle(c: Context)
    abstract val iconRes: Int
    open fun subtitle(c: Context): String = ""
    open fun afterStart() {}
    override fun onStartListening() { super.onStartListening(); update() }
    private fun update() {
        qsTile?.let {
            it.icon = Icon.createWithResource(this, iconRes)
            it.state = if (active(this)) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            if (Build.VERSION.SDK_INT >= 29) it.subtitle = subtitle(this)
            it.updateTile()
        }
    }
    override fun onClick() {
        super.onClick()
        val app = applicationContext
        PreflightWorker.submit {
            try {
                val wasActive = active(app)
                toggle(app)
                if (!wasActive && active(app)) {
                    Handler(Looper.getMainLooper()).post { afterStart() }
                }
                AutomationEngine.reconcile(app)
            } catch (e: Exception) {
                try { Store.save(app, "engine_status" to "Tile action failed: ${e.message ?: "access unavailable"}") } catch (_: Exception) { }
            } finally {
                PreflightEvents.changed()
                Handler(Looper.getMainLooper()).post { update() }
            }
        }
    }
}

class DnsTile : HushTile() {
    override val iconRes = R.drawable.ic_dns_tile
    override fun active(c: Context) = AutomationEngine.selectedDnsActive(c)
    override fun subtitle(c: Context) = AutomationEngine.dnsState(c)
    override fun toggle(c: Context) = AutomationEngine.toggleDns(c)
}

class CooldownTile : HushTile() {
    override val iconRes = R.drawable.ic_cooldown_tile
    override fun subtitle(c: Context) = Store.prefs(c).getString("cooldown_result", "Ready") ?: "Ready"
    override fun active(c: Context) = Store.prefs(c).getLong("cooldown_due", 0) > System.currentTimeMillis()
    override fun toggle(c: Context) = AutomationEngine.cooldown(c, !active(c))
    override fun afterStart() {
        // A locked device can still run the native action without opening an Activity.
        if (isLocked) return
        val intent = Intent(this, MainActivity::class.java)
            .putExtra("showCooldown", true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(intent)
            }
        } catch (_: Exception) {
            // The native Cooldown continues if the system declines the launch.
        }
    }
}
