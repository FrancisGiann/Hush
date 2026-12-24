package app.hush.hush_preflight

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.media.AudioManager
import android.hardware.display.DisplayManager
import android.view.Display
import android.os.BatteryManager
import android.provider.Settings
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import org.json.JSONArray
import org.json.JSONObject
import java.time.DayOfWeek
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/** All mutations run on PreflightWorker's single executor. State is durable before device writes. */
internal object AutomationEngine {
    private const val BOUNDARY = "app.hush.hush_preflight.BOUNDARY"
    private const val COOLDOWN_MS = 60_000L
    private val choices = mapOf(
        "silent" to setOf("keep", "on", "off", "vibrate"),
        "network" to setOf("keep", "5g", "lte"),
        "limiter" to setOf("keep", "on", "off")
    )

    private fun prefs(c: Context) = Store.prefs(c)
    private fun json(c: Context, key: String, fallback: String): String =
        prefs(c).getString(key, fallback) ?: fallback
    private fun profiles(c: Context) = JSONArray(json(c, "profiles", "[]"))
    private fun journal(c: Context) = JSONObject(json(c, "control_journal", "{}"))
    private fun saveJournal(c: Context, j: JSONObject) = Store.save(c, "control_journal" to j.toString())
    private fun saveProfiles(c: Context, p: JSONArray) = Store.save(c, "profiles" to p.toString())
    private fun entries(a: JSONArray) = (0 until a.length()).map { a.getJSONObject(it) }
    private fun profile(c: Context, id: String) = entries(profiles(c)).firstOrNull { it.optString("id") == id }

    fun apps(c: Context): List<Map<String, String>> =
        c.packageManager.getInstalledApplications(0)
            .filter { it.flags and ApplicationInfo.FLAG_SYSTEM == 0 && it.packageName != c.packageName }
            .map { mapOf("package" to it.packageName, "label" to it.loadLabel(c.packageManager).toString()) }
            .sortedBy { it["label"]?.lowercase() }

    fun saveProfile(c: Context, raw: Map<*, *>) {
        val all = profiles(c)
        val id = (raw["id"] as? String)?.takeIf { it.isNotEmpty() } ?: UUID.randomUUID().toString()
        require(id.length <= 64 && id.matches(Regex("[A-Za-z0-9_-]+")))
        val name = (raw["name"] as? String)?.trim().orEmpty()
        require(name.isNotEmpty() && name.length <= 32)
        fun int(key: String) = (raw[key] as? Number)?.toInt() ?: error("Invalid $key")
        val days = int("days")
        val start = int("start")
        val end = int("end")
        require(days in 1..127 && start in 0..1439 && end in 0..1439 && start != end)
        val previous = profile(c, id)
        require(previous != null || all.length() < 50)
        val item = JSONObject().put("id", id).put("name", name).put("days", days)
            .put("start", start).put("end", end).put("enabled", raw["enabled"] as? Boolean ?: true)
            .put("manual", previous?.optBoolean("manual") ?: false)
        for ((key, allowed) in choices) {
            val value = raw[key] as? String ?: "keep"
            require(value in allowed)
            item.put(key, value)
        }
        require(choices.keys.any { item.optString(it) != "keep" }) { "Choose at least one rule" }
        val installed = apps(c).map { it.getValue("package") }.toSet()
        val selected = (raw["apps"] as? List<*>)?.map { it as? String ?: error("Invalid app") }
            .orEmpty().distinct()
        require(selected.size <= 100 && selected.all { it in installed })
        require(item.optString("limiter") != "on" || selected.isNotEmpty()) { "Select at least one app" }
        item.put("apps", JSONArray(selected))
        val index = entries(all).indexOfFirst { it.optString("id") == id }
        if (index < 0) all.put(item) else all.put(index, item)
        saveProfiles(c, all)
    }

    fun editProfile(c: Context, id: String, action: String, delta: Int = 0) {
        val all = profiles(c)
        val index = entries(all).indexOfFirst { it.optString("id") == id }
        require(index >= 0)
        val p = all.getJSONObject(index)
        when (action) {
            "run" -> {
                require(choices.keys.any { p.optString(it, "keep") != "keep" }) { "Choose at least one rule" }
                p.put("manual", true)
            }
            "stop" -> p.put("manual", false)
            "toggle" -> p.put("enabled", !p.optBoolean("enabled"))
            "delete" -> all.remove(index)
            "move" -> {
                require(delta == -1 || delta == 1)
                val dest = index + delta
                if (dest in 0 until all.length()) {
                    val other = all.getJSONObject(dest)
                    all.put(dest, p)
                    all.put(index, other)
                }
            }
            else -> error("Unknown action")
        }
        saveProfiles(c, all)
    }

    private data class Window(val active: Boolean, val next: Long?)

    private fun window(p: JSONObject, now: Long): Window {
        if (!p.optBoolean("enabled", true) || !hasRules(p)) return Window(false, null)
        val zone = ZoneId.systemDefault()
        val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
        val start = p.optInt("start")
        val end = p.optInt("end")
        val days = p.optInt("days")
        var active = false
        var next: Long? = null
        for (offset in -1..8) {
            val date = today.plusDays(offset.toLong())
            val bit = date.dayOfWeek.value - DayOfWeek.MONDAY.value
            if (days and (1 shl bit) == 0) continue
            val from = date.atStartOfDay().plusMinutes(start.toLong()).atZone(zone).toInstant().toEpochMilli()
            val endDate = if (end <= start) date.plusDays(1) else date
            val to = endDate.atStartOfDay().plusMinutes(end.toLong()).atZone(zone).toInstant().toEpochMilli()
            if (now >= from && now < to) active = true
            for (boundary in listOf(from, to)) {
                if (boundary > now && (next == null || boundary < next)) next = boundary
            }
        }
        return Window(active, next)
    }

    private fun sims(c: Context): Map<Int, Int> {
        if (c.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED)
            return emptyMap()
        return try {
            c.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList.orEmpty()
                .filter { it.simSlotIndex in 0..7 && SubscriptionManager.isValidSubscriptionId(it.subscriptionId) }
                .associate { it.simSlotIndex to it.subscriptionId }
        } catch (_: Exception) { emptyMap() }
    }

    private fun battery(c: Context): Int {
        val intent = c.registerReceiver(null, android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        return if (level >= 0 && scale > 0) level * 100 / scale else -1
    }

    private fun boundaryIntent(c: Context): PendingIntent = PendingIntent.getBroadcast(
        c, 20, Intent(c, EngineReceiver::class.java).setAction(BOUNDARY),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun schedule(c: Context, at: Long?): String {
        val manager = c.getSystemService(AlarmManager::class.java)
        val pending = boundaryIntent(c)
        val result = try {
            if (at == null) { manager.cancel(pending); "No boundary scheduled" }
            else if (!AlarmScheduler.allowed(c)) {
                manager.cancel(pending); "Waiting for exact alarm access"
            } else {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
                "Boundary scheduled"
            }
        } catch (e: RuntimeException) { "Alarm scheduling failed: ${e.javaClass.simpleName}" }
        Store.save(c, "schedule_result" to result, "schedule_next" to (at ?: 0L))
        return result
    }

    private fun hasRules(p: JSONObject) = choices.keys.any { p.optString(it, "keep") != "keep" }

    fun state(c: Context): Map<String, Any?> {
        val now = System.currentTimeMillis()
        val list = entries(profiles(c)).map {
            val w = window(it, now)
            val map = mutableMapOf<String, Any>()
            for (key in it.keys()) {
                if (key == "apps") {
                    val a = it.getJSONArray(key)
                    map[key] = (0 until a.length()).map { n -> a.getString(n) }
                } else map[key] = it.get(key)
            }
            map["scheduled"] = w.active && AlarmScheduler.allowed(c)
            map["nextBoundary"] = w.next ?: 0L
            map["hasRules"] = hasRules(it)
            map["policyAccess"] = c.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted
            map["outcome"] = JSONObject(json(c, "profile_results", "{}")).optString(it.optString("id"), "No action recorded")
            map
        }
        return mapOf(
            "profiles" to list,
            "theme" to json(c, "theme", "cobalt"),
            "threshold" to prefs(c).getInt("threshold", 0),
            "battery" to battery(c),
            "cooldownDue" to prefs(c).getLong("cooldown_due", 0),
            "cooldownStarted" to prefs(c).getLong("cooldown_started", 0),
            "cooldownEnded" to prefs(c).getLong("cooldown_ended", 0),
            "cooldownTempBefore" to prefs(c).let {
                if (it.contains("cooldown_temp_before")) it.getInt("cooldown_temp_before", 0) else null
            },
            "cooldownTempAfter" to prefs(c).let {
                if (it.contains("cooldown_temp_after")) it.getInt("cooldown_temp_after", 0) else null
            },
            "cooldownEndReason" to json(c, "cooldown_end_reason", ""),
            "cooldownFinishing" to (json(c, "cooldown_finishing", "") == "yes"),
            "cooldownResult" to json(c, "cooldown_result", "Ready"),
            "cachedResult" to json(c, "cached_result", "Not requested"),
            "engineStatus" to json(c, "engine_status", "Ready"),
            "scheduleResult" to json(c, "schedule_result", "No boundary scheduled"),
            "scheduleNext" to prefs(c).getLong("schedule_next", 0),
            "lastBoundary" to json(c, "last_boundary", "No callback recorded"),
            "cooldownDetails" to json(c, "cooldown_details", "[]"),
            "dns" to dnsState(c),
            "dnsMode" to dnsMode(c),
            "dnsHost" to (Settings.Global.getString(c.contentResolver, "private_dns_specifier") ?: ""),
            "dnsPreferred" to DnsProviders.preferred(c),
            "dnsProviders" to DnsProviders.state(c),
            "dnsPermission" to (c.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED),
            "policyAccess" to c.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted,
            "simAccess" to (c.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED),
            "alarmAccess" to AlarmScheduler.allowed(c),
            "alertState" to AlarmAlerts.state(c),
            "shizuku" to PreflightWorker.permitted(),
            "binder" to try { rikka.shizuku.Shizuku.pingBinder() } catch (_: Exception) { false }
        )
    }

    fun configure(c: Context, theme: String?, threshold: Int?) {
        val edit = prefs(c).edit()
        if (theme != null) { require(theme in setOf("cobalt", "plum", "clay")); edit.putString("theme", theme) }
        if (threshold != null) { require(threshold == 0 || threshold in 15..30); edit.putInt("threshold", threshold) }
        check(edit.commit())
    }

    private fun batteryTemperature(c: Context): Int? = try {
        val battery = c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
            ?.takeIf { it in -500..1000 }
    } catch (_: Exception) { null }

    private fun finishCooldown(c: Context, reason: String, result: String, recoveryWake: Long = 0L,
        finishing: Boolean = true) {
        val p = prefs(c)
        if (p.getLong("cooldown_due", 0) == 0L) return
        val temperature = batteryTemperature(c)
        val edit = p.edit().putLong("cooldown_due", 0L)
            .putLong("cooldown_ended", System.currentTimeMillis())
            .putString("cooldown_end_reason", reason).putString("cooldown_result", result)
        if (temperature == null) edit.remove("cooldown_temp_after")
        else edit.putInt("cooldown_temp_after", temperature)
        if (finishing) edit.putString("cooldown_finishing", "yes")
        else edit.remove("cooldown_finishing")
        if (recoveryWake > 0) edit.putLong("cooldown_recovery_wake", recoveryWake)
        else edit.remove("cooldown_recovery_wake")
        check(edit.commit()) { "Could not persist Cooldown result" }
    }

    fun cooldown(c: Context, start: Boolean) {
        if (start) {
            check(AlarmScheduler.allowed(c)) { "Exact alarm access required" }
            PreflightWorker.sessionIssue()?.let { throw IllegalStateException(it) }
            if (prefs(c).getLong("cooldown_due", 0) != 0L) return
            check(json(c, "cooldown_finishing", "") != "yes") { "Restoration pending" }
            val started = System.currentTimeMillis()
            val due = started + COOLDOWN_MS
            val temperature = batteryTemperature(c)
            // Establish the durable expiry before any setting can be changed.
            val manager = c.getSystemService(AlarmManager::class.java)
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, due, boundaryIntent(c))
            val initial = JSONArray(listOf("Brightness", "Refresh rate", "Battery Saver", "Data Saver", "LTE", "Cached apps")
                .map { JSONObject().put("setting", it).put("result", "Pending") })
            val edit = prefs(c).edit().putLong("cooldown_due", due)
                .putLong("cooldown_started", started).remove("cooldown_ended")
                .remove("cooldown_end_reason").remove("cooldown_temp_after")
                .putString("cooldown_result", "Starting").putString("cooldown_details", initial.toString())
                .putString("cached_result", "Pending")
            if (temperature == null) edit.remove("cooldown_temp_before")
            else edit.putInt("cooldown_temp_before", temperature)
            check(edit.commit()) { "Could not persist Cooldown start" }
            PreflightEvents.changed()
            // The next reconcile applies and journals settings before clearing cached apps
            // in the same scoped Shizuku session.
        } else {
            val originalDue = prefs(c).getLong("cooldown_due", 0)
            if (originalDue == 0L) return
            finishCooldown(c, "stopped", "Restoring", originalDue)
            PreflightEvents.changed()
        }
    }

    fun event(c: Context) {
        val app = c.applicationContext
        PreflightWorker.submit {
            try { reconcile(app) } catch (_: Exception) {
                try { Store.save(app, "engine_status" to "Recovery pending; check permissions") } catch (_: Exception) { }
            } finally { PreflightEvents.changed() }
        }
    }

    private data class Want(val value: String, val owner: String)

    fun reconcile(c: Context) {
        val now = System.currentTimeMillis()
        var due = prefs(c).getLong("cooldown_due", 0)
        if (due > 0 && due <= now) {
            finishCooldown(c, "completed", "Restoring")
            due = 0
        }
        val all = entries(profiles(c))
        val windows = all.map { window(it, now) }
        val recoveryWake = prefs(c).getLong("cooldown_recovery_wake", 0)
        val next = (windows.mapNotNull { it.next } +
            listOfNotNull(due.takeIf { it > now }, recoveryWake.takeIf { it > now })).minOrNull()
        schedule(c, next)
        val active = all.filterIndexed { i, p ->
            hasRules(p) && (p.optBoolean("manual") || (AlarmScheduler.allowed(c) && windows[i].active))
        }
        val outcomes = JSONObject()
        val profileResults = linkedMapOf<String, MutableList<String>>()
        for ((i, p) in all.withIndex()) {
            val id = p.optString("id")
            profileResults[id] = mutableListOf()
            if (!hasRules(p)) profileResults.getValue(id).add("No rules selected; edit this profile")
            else if (!p.optBoolean("manual") && windows[i].active && !AlarmScheduler.allowed(c))
                profileResults.getValue(id).add("Waiting for exact alarm access")
        }
        val cooldownResults = linkedMapOf<String, String>()
        if (due > now) {
            cooldownResults["Brightness"] = "Pending"
            cooldownResults["Refresh rate"] = "Pending"
            cooldownResults["Battery Saver"] = "Pending"
            cooldownResults["Data Saver"] = "Pending"
            cooldownResults["LTE"] = "Pending"
            cooldownResults["Cached apps"] = json(c, "cached_result", "Not requested")
        }
        val simMap = sims(c)
        val defaultData = SubscriptionManager.getDefaultDataSubscriptionId()
        val dataSims = simMap.filterValues { it == defaultData }
        val wants = linkedMapOf<String, Want>()
        val skipped = mutableListOf<String>()
        fun want(key: String, value: String, owner: String) { if (!wants.containsKey(key)) wants[key] = Want(value, owner) }
        val threshold = prefs(c).getInt("threshold", 0)
        val low = threshold > 0 && battery(c) in 0..threshold
        if (due > now || low) {
            for ((slot, sub) in dataSims) want("network|$slot:$sub", "lte", if (due > now) "cooldown" else "battery")
            if (dataSims.isEmpty()) {
                skipped += "Cellular: default data SIM unavailable"
                if (due > now) cooldownResults["LTE"] = "Skipped · default data SIM unavailable"
            }
        }
        val firstSilent = active.firstOrNull { it.optString("silent") != "keep" }
        if (firstSilent != null) {
            val mode = when (firstSilent.optString("silent")) {
                "on" -> AudioManager.RINGER_MODE_SILENT
                "vibrate" -> AudioManager.RINGER_MODE_VIBRATE
                else -> AudioManager.RINGER_MODE_NORMAL
            }
            val label = when (mode) {
                AudioManager.RINGER_MODE_SILENT -> "Silent"
                AudioManager.RINGER_MODE_VIBRATE -> "Vibrate"
                else -> "Ring"
            }
            if (!c.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted) {
                profileResults[firstSilent.optString("id")]?.add("$label · Blocked: grant Notification Policy access")
            } else want("ringer|", mode.toString(), firstSilent.optString("id"))
        }
        val firstNetwork = active.firstOrNull { it.optString("network") != "keep" }
        if (firstNetwork != null) {
            if (dataSims.isEmpty()) {
                skipped += "Cellular: default data SIM unavailable"
                profileResults[firstNetwork.optString("id")]?.add("Cellular · Skipped: default data SIM unavailable")
            }
            for ((slot, sub) in dataSims) want("network|$slot:$sub", firstNetwork.optString("network"), firstNetwork.optString("id"))
        }
        val limiter = active.firstOrNull { it.optString("limiter") != "keep" }
        if (limiter?.optString("limiter") == "on") {
            val selected = limiter.getJSONArray("apps")
            for (i in 0 until selected.length()) {
                val pkg = selected.getString(i)
                want("bucket|$pkg", "45", limiter.optString("id"))
                want("appops|$pkg", "ignore", limiter.optString("id"))
            }
        }
        if (due > now) {
            want("brightness|", "dim", "cooldown")
            want("power|", "1", "cooldown")
            want("data|", "1", "cooldown")
        }
        val j = journal(c)
        val restored = linkedMapOf<String, String>()
        fun process(remote: ISettingsProbe?, sessionIssue: String?) {
            if (due > now) {
                fun skipRate(reason: String) {
                    skipped += "Refresh rate: $reason"
                    cooldownResults["Refresh rate"] = "Skipped · $reason"
                }
                if (remote == null) skipRate(sessionIssue ?: "Shizuku service unavailable")
                else {
                    val display = c.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
                    val modes = display?.supportedModes
                    when {
                        modes == null || modes.isEmpty() -> skipRate("Display modes unreadable")
                        modes.none { it.refreshRate in 59f..61f } -> skipRate("Display has no 60 Hz mode")
                        else -> try {
                            val min = remote.readControl("minRate", "")
                            val peak = remote.readControl("peakRate", "")
                            val minNumber = min.toDoubleOrNull() ?: 0.0
                            val peakNumber = peak.toDoubleOrNull() ?: 0.0
                            if (!valid("minRate", min) || !valid("peakRate", peak) ||
                                (minNumber > 0 && peakNumber > 0 && minNumber > peakNumber)) {
                                skipRate("System min/peak values unreadable")
                            } else {
                                want("minRate|", "60", "cooldown")
                                want("peakRate|", "60", "cooldown")
                            }
                        } catch (_: Exception) { skipRate("System min/peak read failed") }
                    }
                }
            }
            val keys = (j.keys().asSequence().toList() + wants.keys).distinct().sortedBy { key ->
                when {
                    key.startsWith("peakRate|") && wants[key] == null -> -1
                    key.startsWith("minRate|") && wants[key] != null -> -1
                    else -> 0
                }
            }
            try { recoverDns(c) }
            catch (_: Exception) { skipped += "DNS recovery pending; secure settings access unavailable" }
            if (prefs(c).contains("dns_journal")) skipped += "DNS recovery pending"
            for (key in keys) {
                val kind = key.substringBefore('|')
                val w = wants[key]
                val label = when (kind) {
                    "ringer" -> "Ringer mode"
                    "network" -> if (w?.owner == "cooldown" || j.optJSONObject(key)?.optString("owner") == "cooldown") "LTE" else "Cellular"
                    "brightness" -> "Brightness"
                    "minRate", "peakRate" -> "Refresh rate"
                    "power" -> "Battery Saver"
                    "data" -> "Data Saver"
                    else -> kind
                }
                val restoringCooldown = j.optJSONObject(key)?.optString("owner") == "cooldown" &&
                    w?.owner != "cooldown"
                val outcome = try { reconcileControl(c, remote, j, key, w, simMap) }
                catch (e: Exception) {
                    val reason = when {
                        remote == null && kind != "ringer" -> sessionIssue ?: "Shizuku service unavailable"
                        e is SecurityException -> "Android denied access"
                        e.message == "Readback failed" -> "Write could not be verified; recovery pending"
                        e.message == "Automatic brightness" -> "Automatic brightness preserved"
                        e.message == "Unreadable baseline" -> "Setting baseline unreadable"
                        else -> "Setting unavailable or restoration pending"
                    }
                    skipped += "$label: $reason"
                    "Skipped · $reason"
                }
                if (restoringCooldown) restored[label] = outcome
                if (w?.owner == "cooldown") {
                    val prior = cooldownResults[label]
                    if (prior == null || prior == "Pending" || outcome.startsWith("Skipped") ||
                        (outcome.startsWith("Applied") && !prior.startsWith("Skipped"))) cooldownResults[label] = outcome
                } else if (w != null && w.owner != "battery") {
                    profileResults[w.owner]?.add("$label · $outcome")
                }
            }
            // Mark the one-shot before dispatch. A process interruption must never repeat it.
            if (due > now && json(c, "cached_result", "") == "Pending") {
                val result = if (remote == null) "Skipped · ${sessionIssue ?: "Shizuku service unavailable"}" else {
                    Store.save(c, "cached_result" to "Clear requested; result pending")
                    try {
                        check(remote.clearCachedApps())
                        "Cached apps clear requested"
                    } catch (_: Exception) { "Cached apps clear failed" }
                }
                Store.save(c, "cached_result" to result)
                cooldownResults["Cached apps"] = result
            }
        }
        val needsProbe = due > now || wants.keys.any { !it.startsWith("ringer|") } ||
            j.keys().asSequence().any { !it.startsWith("ringer|") }
        var ran = false
        if (needsProbe) {
            val issue = PreflightWorker.sessionIssue()
            if (issue != null) process(null, issue)
            else try { PreflightWorker.withProbe { remote -> ran = true; process(remote, null) } }
            catch (e: Exception) {
                if (!ran) process(null, PreflightWorker.sessionReason(e))
                else skipped += "Shizuku service interrupted"
            }
        } else process(null, null)
        val pending = j.keys().asSequence().toList()
        val pendingCooldown = pending.any { j.optJSONObject(it)?.optString("owner") == "cooldown" }
        if (prefs(c).getString("cooldown_finishing", "") == "yes" && !pendingCooldown) {
            val noOp = json(c, "cooldown_result", "") == "No temporary changes applied"
            val edit = prefs(c).edit().remove("cooldown_finishing").remove("cooldown_recovery_wake")
                .putString("cooldown_result", if (noOp) "No temporary changes applied" else "Restoration finished")
            check(edit.commit())
            if (recoveryWake > now) schedule(c, (windows.mapNotNull { it.next } + listOfNotNull(due.takeIf { it > now })).minOrNull())
            if (!noOp) CompletionAlerts.complete(c)
        }
        if (due > now) {
            val changed = pending.any { j.optJSONObject(it)?.optString("owner") == "cooldown" &&
                j.optJSONObject(it)?.optBoolean("confirmed") == true &&
                j.optJSONObject(it)?.optBoolean("override") != true }
            if (!changed && pendingCooldown) {
                finishCooldown(c, "unavailable", "Restoration pending", due)
            } else if (!changed) {
                finishCooldown(c, "unavailable", "No temporary changes applied", finishing = false)
                schedule(c, windows.mapNotNull { it.next }.minOrNull())
            } else Store.save(c, "cooldown_result" to "Active")
            Store.save(c, "cooldown_details" to JSONArray(cooldownResults.map { (k, v) ->
                JSONObject().put("setting", k).put("result", v)
            }).toString())
        } else if (pendingCooldown) Store.save(c, "cooldown_result" to "Restoration pending")
        if (restored.isNotEmpty()) {
            val rows = try { JSONArray(json(c, "cooldown_details", "[]")) } catch (_: Exception) { JSONArray() }
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                restored[row.optString("setting")]?.let { row.put("result", it) }
            }
            Store.save(c, "cooldown_details" to rows.toString())
        }
        for (p in active) {
            val id = p.optString("id")
            if (profileResults[id].isNullOrEmpty()) profileResults[id]?.add("No setting applied; a higher priority rule may be active")
        }
        for ((id, results) in profileResults) {
            outcomes.put(id, results.joinToString("\n").ifEmpty { "Inactive" })
        }
        Store.save(c, "profile_results" to outcomes.toString())
        refreshTiles(c)
        Store.save(c, "engine_status" to when {
            skipped.isNotEmpty() -> skipped.distinct().joinToString("\n")
            pending.isNotEmpty() -> "${pending.size} controlled or pending setting(s)"
            else -> "No settings pending"
        })
    }

    private fun localRead(c: Context, kind: String): String =
        if (kind == "ringer") c.getSystemService(AudioManager::class.java).ringerMode.toString()
        else error("Unknown local control")

    private fun read(c: Context, remote: ISettingsProbe?, kind: String, target: String, simMap: Map<Int, Int>): String {
        if (kind == "ringer") return localRead(c, kind)
        val arg = if (kind == "network") {
            val parts = target.split(':')
            require(parts.size == 2 && simMap[parts[0].toInt()] == parts[1].toInt()) { "SIM changed" }
            parts[0]
        } else target
        return checkNotNull(remote) { "Shizuku unavailable" }.readControl(kind, arg)
    }

    private fun write(c: Context, remote: ISettingsProbe?, kind: String, target: String,
                      expected: String, value: String, sims: Map<Int, Int>): Boolean {
        if (kind == "ringer") {
            if (localRead(c, kind) != expected) return false
            if ((expected == "0" || value == "0") &&
                !c.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted) return false
            c.getSystemService(AudioManager::class.java).ringerMode = value.toInt()
            return localRead(c, kind) == value
        }
        val arg = if (kind == "network") {
            val p = target.split(':')
            require(p.size == 2 && sims[p[0].toInt()] == p[1].toInt())
            p[0]
        } else target
        return checkNotNull(remote).writeControl(kind, arg, expected, value)
    }

    private fun valid(kind: String, value: String): Boolean = when (kind) {
        "ringer" -> value in setOf(
            AudioManager.RINGER_MODE_SILENT.toString(),
            AudioManager.RINGER_MODE_VIBRATE.toString(),
            AudioManager.RINGER_MODE_NORMAL.toString()
        )
        "brightness" -> value.toIntOrNull() in 10..246
        "minRate", "peakRate" -> value == "null" ||
            value.toDoubleOrNull()?.let { it.isFinite() && (it == 0.0 || it in 30.0..240.0) } == true
        "network" -> value.matches(Regex("[01]{1,62}")) && value.contains('1')
        "bucket" -> value in setOf("10", "20", "30", "40", "45", "50")
        "appops" -> value in setOf("allow", "ignore", "deny", "default", "foreground", "errored")
        "power", "data" -> value == "0" || value == "1"
        else -> false
    }

    private fun desired(kind: String, choice: String, current: String): String = when (kind) {
        "brightness" -> minOf(current.toInt(), 35).toString()
        "network" -> {
            val mask = current.toLong(2)
            val nr = 1L shl (TelephonyManager.NETWORK_TYPE_NR - 1)
            val lte = 1L shl (TelephonyManager.NETWORK_TYPE_LTE - 1)
            require(mask and lte != 0L) { "LTE unavailable" }
            (if (choice == "5g") mask or nr else mask and nr.inv()).toString(2)
        }
        else -> choice
    }

    private fun reconcileControl(c: Context, remote: ISettingsProbe?, j: JSONObject, key: String,
                                 want: Want?, sims: Map<Int, Int>): String {
        val kind = key.substringBefore('|')
        val target = key.substringAfter('|')
        var row = j.optJSONObject(key)
        if (kind == "brightness" && remote != null) {
            val mode = remote.readControl("brightnessMode", "")
            require(mode == "0" || mode == "1") { "Brightness mode unavailable" }
            if (mode == "1") {
                if (row != null) {
                    if (want == null) j.remove(key) else row.put("override", true)
                    saveJournal(c, j)
                }
                throw IllegalStateException("Automatic brightness")
            }
        }
        val current = read(c, remote, kind, target, sims)
        require(valid(kind, current)) { "Unreadable baseline" }
        if (row != null) {
            val original = row.getString("original")
            val last = row.getString("last")
            val prior = row.optString("prior", original)
            require(valid(kind, original) && valid(kind, last) && valid(kind, prior))
            if (row.optBoolean("override")) {
                if (want == null) { j.remove(key); saveJournal(c, j) }
                return "Skipped · newer manual setting preserved"
            }
            if (!row.optBoolean("confirmed") && current == last) {
                row.put("confirmed", true)
                saveJournal(c, j)
            } else if (current != last && (row.optBoolean("confirmed") || current != prior)) {
                row.put("override", true)
                if (want == null) j.remove(key)
                saveJournal(c, j)
                return "Skipped · newer manual setting preserved"
            }
            if (row.optBoolean("restoring") && current == original) {
                j.remove(key); saveJournal(c, j); return "Restored · verified"
            }
        }
        if (want == null && row == null) return "Already set"
        val original = row?.getString("original") ?: current
        val targetValue = if (want == null) original else desired(kind, want.value, original)
        require(valid(kind, targetValue))
        if (current == targetValue) {
            if (want == null && row != null) { j.remove(key); saveJournal(c, j) }
            else if (row != null) { row.put("owner", want!!.owner).put("confirmed", true); saveJournal(c, j) }
            return if (want == null) "Restored · verified"
                else if (row != null && row.optString("owner") == want.owner) "Applied · verified"
                else "Already set · verified"
        }
        if (row == null) row = JSONObject().put("original", original)
        row.put("prior", current).put("last", targetValue).put("confirmed", false)
            .put("restoring", want == null).put("owner", want?.owner ?: row.optString("owner"))
        j.put(key, row)
        saveJournal(c, j)
        if (write(c, remote, kind, target, current, targetValue, sims)) {
            if (want == null) j.remove(key) else row.put("confirmed", true)
            saveJournal(c, j)
            return if (want == null) "Restored · verified" else "Applied · verified"
        } else error("Readback failed")
    }

    fun refreshTiles(c: Context) {
        for (cls in listOf(DnsTile::class.java, CooldownTile::class.java)) {
            try {
                android.service.quicksettings.TileService.requestListeningState(c,
                    android.content.ComponentName(c, cls))
            } catch (_: RuntimeException) { }
        }
    }

    fun dnsMode(c: Context): String = try {
        when (Settings.Global.getString(c.contentResolver, "private_dns_mode")) {
            "hostname" -> "hostname"
            "off" -> "off"
            "opportunistic", null -> "automatic"
            else -> "unknown"
        }
    } catch (_: Exception) { "unknown" }

    fun dnsState(c: Context): String = when (dnsMode(c)) {
        "hostname" -> "Hostname · ${Settings.Global.getString(c.contentResolver, "private_dns_specifier") ?: "Unavailable"}"
        "off" -> "Off"
        "automatic" -> "Automatic"
        else -> "Unavailable"
    }

    fun selectedDnsActive(c: Context): Boolean = dnsMode(c) == "hostname" &&
        Settings.Global.getString(c.contentResolver, "private_dns_specifier")
            .equals(DnsProviders.preferred(c), ignoreCase = true)

    private fun recoverDns(c: Context) {
        if (!prefs(c).contains("dns_journal")) return
        val j = JSONObject(json(c, "dns_journal", "{}"))
        val resolver = c.contentResolver
        for (key in listOf("private_dns_mode", "private_dns_specifier")) {
            if (!j.has(key)) continue
            val entry = j.getJSONObject(key)
            val current = Settings.Global.getString(resolver, key)
            val old = if (entry.isNull("old")) null else entry.getString("old")
            if (current == entry.optString("new")) {
                if (!Settings.Global.putString(resolver, key, old) ||
                    Settings.Global.getString(resolver, key) != old) return
            }
        }
        check(prefs(c).edit().remove("dns_journal").commit())
    }

    fun setDns(c: Context, mode: String, rawHost: String? = null) {
        check(c.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED) {
            "Secure settings permission required"
        }
        require(mode in setOf("hostname", "automatic", "off")) { "Invalid DNS mode" }
        val host = if (mode == "hostname") DnsProviders.hostname(rawHost ?: DnsProviders.preferred(c)) else null
        recoverDns(c)
        check(!prefs(c).contains("dns_journal")) { "DNS recovery pending" }
        val resolver = c.contentResolver
        val changes = linkedMapOf<String, String>()
        if (host != null) changes["private_dns_specifier"] = host
        changes["private_dns_mode"] = when (mode) {
            "hostname" -> "hostname"
            "automatic" -> "opportunistic"
            else -> "off"
        }
        val j = JSONObject()
        for ((key, value) in changes) {
            val old = Settings.Global.getString(resolver, key)
            if (old != value) j.put(key, JSONObject().put("old", old ?: JSONObject.NULL).put("new", value))
        }
        Store.save(c, "dns_journal" to j.toString())
        try {
            for ((key, value) in changes) {
                if (j.has(key)) check(Settings.Global.putString(resolver, key, value))
                check(Settings.Global.getString(resolver, key) == value) { "DNS readback failed" }
            }
            val edit = prefs(c).edit().remove("dns_journal")
            check(edit.commit())
        } catch (e: Exception) { recoverDns(c); throw e }
    }

    fun toggleDns(c: Context) {
        if (selectedDnsActive(c)) setDns(c, "off") else setDns(c, "hostname")
    }
}
