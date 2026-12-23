package app.hush.hush_preflight

import android.Manifest
import android.app.AlarmManager
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.service.quicksettings.TileService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var probe = "Not verified"
    private var navigation: Map<String, String>? = null
    private var tilePreferencesLaunch = false

    private fun acceptNavigation(intent: Intent?) {
        if (intent == null) return
        tilePreferencesLaunch = intent.action == TileService.ACTION_QS_TILE_PREFERENCES
        val destination = when {
            intent.action == TileService.ACTION_QS_TILE_PREFERENCES -> {
                @Suppress("DEPRECATION")
                val component = try { intent.getParcelableExtra<ComponentName>(Intent.EXTRA_COMPONENT_NAME) }
                    catch (_: RuntimeException) { null }
                when (component) {
                    ComponentName(this, DnsTile::class.java) -> "dns"
                    ComponentName(this, CooldownTile::class.java) -> "cooldown"
                    else -> "settings"
                }
            }
            intent.getBooleanExtra("showCooldown", false) -> "cooldownRun"
            else -> return
        }
        navigation = mapOf("id" to UUID.randomUUID().toString(), "destination" to destination)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        acceptNavigation(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        acceptNavigation(intent)
        if (navigation != null) PreflightEvents.changed()
    }
    private val permissionListener = Shizuku.OnRequestPermissionResultListener { request, _ ->
        if (request == SHIZUKU_REQUEST) {
            AutomationEngine.event(this)
            PreflightEvents.changed()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.hush/preflight")
        PreflightEvents.listener = { channel?.invokeMethod("changed", null) }
        Shizuku.addRequestPermissionResultListener(permissionListener)
        channel?.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            fun open(intent: Intent) {
                try { startActivity(intent); result.success(null) }
                catch (_: Exception) { result.error("unavailable", "System settings unavailable", null) }
            }
            when (call.method) {
                "status" -> {
                    val snapshot = Diagnostics.snapshot(this, probe) + mapOf(
                        "engine" to AutomationEngine.state(this),
                        "setupDone" to Store.prefs(this).getBoolean("setup_done_v1", false),
                        "navigation" to navigation)
                    result.success(snapshot)
                }
                "ackNavigation" -> {
                    if (navigation?.get("id") == args["id"]) navigation = null
                    result.success(null)
                }
                "alarmSettings" -> {
                    if (Build.VERSION.SDK_INT >= 31) open(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        Uri.parse("package:$packageName"))) else result.success(null)
                }
                "alarmAlerts" -> {
                    try {
                        val state = AlarmAlerts.state(this)
                        val permission = Manifest.permission.POST_NOTIFICATIONS
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED &&
                            (!Store.prefs(this).getBoolean("asked_notifications", false) ||
                                shouldShowRequestPermissionRationale(permission))) {
                            check(Store.prefs(this).edit().putBoolean("asked_notifications", true).commit())
                            requestPermissions(arrayOf(permission), ALERT_REQUEST)
                            result.success(null)
                        } else open(AlarmAlerts.settingsIntent(this, state != "Permission required" &&
                            state != "Blocked in app settings"))
                    } catch (_: Exception) { result.error("unavailable", "Alarm alert settings unavailable", null) }
                }
                "shizukuPermission" -> {
                    try {
                        check(Shizuku.pingBinder() && !Shizuku.isPreV11())
                        if (!PreflightWorker.permitted()) Shizuku.requestPermission(SHIZUKU_REQUEST)
                        result.success(null)
                    } catch (_: Exception) { result.error("unavailable", "Shizuku permission unavailable", null) }
                }
                "openShizuku" -> {
                    val launch = packageManager.getLaunchIntentForPackage("moe.shizuku.privileged.api")
                    if (launch != null) open(launch)
                    else open(Intent(Intent.ACTION_VIEW, Uri.parse("https://shizuku.rikka.app/guide/setup/")))
                }
                "policySettings" -> open(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
                "simPermission" -> {
                    requestPermissions(arrayOf(Manifest.permission.READ_PHONE_STATE), SIM_REQUEST)
                    result.success(null)
                }
                "setupComplete" -> {
                    check(Store.prefs(this).edit().putBoolean("setup_done_v1", true).commit())
                    result.success(null)
                }
                "tileSetup" -> {
                    val name = args["tile"] as? String
                    val cls = when (name) { "dns" -> DnsTile::class.java; "cooldown" -> CooldownTile::class.java; else -> null }
                    if (cls == null) result.error("invalid", "Unknown tile", null)
                    else if (Build.VERSION.SDK_INT >= 33) {
                        try {
                            getSystemService(StatusBarManager::class.java).requestAddTileService(
                                ComponentName(this, cls), if (name == "dns") "Private DNS" else "Hush Cooldown",
                                Icon.createWithResource(this, if (name == "dns") R.drawable.ic_dns_tile else R.drawable.ic_cooldown_tile), mainExecutor
                            ) { code -> result.success(when (code) {
                                StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED -> "Tile added"
                                StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED -> "Tile already added"
                                else -> "Tile not added. Use Quick Settings Edit to add it."
                            }) }
                        } catch (_: Exception) { result.error("unavailable", "Tile setup unavailable", null) }
                    } else result.success("Use Quick Settings Edit to add the tile")
                }
                "apps", "configure", "saveProfile", "editProfile", "cooldownStart", "cooldownStop",
                "dnsGrant", "dnsToggle", "dnsSet", "dnsProfileSave", "clearCached", "arm", "cancel", "verify", "brightnessTest" -> {
                    PreflightWorker.submit {
                        try {
                            val message: Any? = when (call.method) {
                                "apps" -> AutomationEngine.apps(this)
                                "configure" -> {
                                    AutomationEngine.configure(this, args["theme"] as? String, (args["threshold"] as? Number)?.toInt())
                                    null
                                }
                                "saveProfile" -> { AutomationEngine.saveProfile(this, args); null }
                                "editProfile" -> {
                                    AutomationEngine.editProfile(this, args["id"] as? String ?: error("Missing profile"),
                                        args["action"] as? String ?: error("Missing action"), (args["delta"] as? Number)?.toInt() ?: 0)
                                    null
                                }
                                "cooldownStart", "cooldownStop" -> { AutomationEngine.cooldown(this, call.method == "cooldownStart"); null }
                                "dnsGrant" -> {
                                    check(PreflightWorker.permitted()) { "Shizuku access required" }
                                    check(PreflightWorker.withProbe { it.grantSecureSettings() }) { "Grant failed" }
                                    "Secure settings grant requested"
                                }
                                "dnsToggle" -> { AutomationEngine.toggleDns(this); null }
                                "dnsProfileSave" -> {
                                    val enable = args["enable"] as? Boolean ?: false
                                    if (enable) check(checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) ==
                                        PackageManager.PERMISSION_GRANTED) { "Secure settings permission required" }
                                    DnsProviders.save(this, args["provider"] as? String ?: error("Invalid DNS provider"),
                                        args["preset"] as? String ?: error("Invalid DNS provider"), args["value"] as? String ?: "")
                                    AutomationEngine.refreshTiles(this)
                                    if (enable) AutomationEngine.setDns(this, "hostname")
                                    if (enable) "Provider saved and enabled" else "Provider saved"
                                }
                                "dnsSet" -> {
                                    AutomationEngine.setDns(this, args["mode"] as? String ?: error("Invalid DNS mode"),
                                        args["host"] as? String)
                                    "DNS configuration verified"
                                }
                                "clearCached" -> {
                                    check(Store.prefs(this).getLong("cooldown_due", 0) > System.currentTimeMillis()) {
                                        "Start Cooldown first"
                                    }
                                    check(PreflightWorker.withProbe { it.clearCachedApps() })
                                    "Cached apps clear requested"
                                }
                                "arm" -> { AlarmScheduler.armTest(this); "Alarm scheduled for 60 seconds" }
                                "cancel" -> { AlarmScheduler.cancelTest(this); "Alarm cancelled" }
                                "verify" -> PreflightWorker.probe()
                                else -> PreflightWorker.testBrightness(this)
                            }
                            if (call.method in setOf("configure", "saveProfile", "editProfile", "cooldownStart",
                                    "cooldownStop", "dnsGrant", "dnsToggle", "dnsSet")) AutomationEngine.reconcile(this)
                            runOnUiThread {
                                if (call.method == "verify") probe = message as String
                                result.success(message)
                                PreflightEvents.changed()
                            }
                        } catch (e: Exception) {
                            val message = e.message?.takeIf { it in setOf("Exact alarm access required",
                                "Shizuku access required", "Start Cooldown first", "Secure settings permission required",
                                "DNS recovery pending", "Restoration pending", "Requires manual brightness between 10 and 245",
                                "Choose at least one rule", "Select at least one app", "Invalid DNS hostname",
                                "Invalid DNS mode", "Shizuku is not running", "Shizuku version is unsupported",
                                "Shizuku permission is required", "Shizuku connection is unavailable") }
                                ?: "Operation unavailable; check access and recovery status"
                            runOnUiThread { result.error("unavailable", message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Opening a tile's preferences is navigation only. Avoid initiating device writes here.
        if (!tilePreferencesLaunch) {
            PreflightWorker.reconcileAsync(applicationContext)
            AutomationEngine.event(applicationContext)
        }
        tilePreferencesLaunch = false
        PreflightEvents.changed()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == SIM_REQUEST || requestCode == ALERT_REQUEST) {
            AutomationEngine.event(this)
            PreflightEvents.changed()
        }
    }

    override fun onDestroy() {
        Shizuku.removeRequestPermissionResultListener(permissionListener)
        PreflightEvents.listener = null
        channel?.setMethodCallHandler(null)
        channel = null
        super.onDestroy()
    }

    companion object {
        private const val SHIZUKU_REQUEST = 41
        private const val SIM_REQUEST = 42
        private const val ALERT_REQUEST = 43
    }
}
