package app.hush.hush_preflight

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import rikka.shizuku.Shizuku

internal object PreflightEvents {
    private val main = Handler(Looper.getMainLooper())
    @Volatile var listener: (() -> Unit)? = null
    fun changed() { main.post { listener?.invoke() } }
}

class PreflightApplication : Application() {
    private val received = Shizuku.OnBinderReceivedListener {
        PreflightWorker.reconcileAsync(this)
        AutomationEngine.event(this)
        PreflightEvents.changed()
    }
    private val dead = Shizuku.OnBinderDeadListener { PreflightEvents.changed() }

    override fun onCreate() {
        super.onCreate()
        Shizuku.addBinderReceivedListenerSticky(received)
        Shizuku.addBinderDeadListener(dead)
        // BATTERY_CHANGED is available only to a live process. Android can defer updates.
        registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                AutomationEngine.event(context)
            }
        }, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    }
}
