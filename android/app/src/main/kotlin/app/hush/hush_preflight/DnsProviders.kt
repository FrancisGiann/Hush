package app.hush.hush_preflight

import android.content.Context
import org.json.JSONObject
import java.util.Locale

/** Provider settings are local preferences. Reading or saving them never changes Android DNS. */
internal object DnsProviders {
    private val presets = mapOf(
        "nextdns" to mapOf("standard" to "dns.nextdns.io"),
        "adguard" to mapOf(
            "standard" to "dns.adguard-dns.com",
            "unfiltered" to "unfiltered.adguard-dns.com",
            "family" to "family.adguard-dns.com"
        ),
        "cloudflare" to mapOf(
            "standard" to "one.one.one.one",
            "security" to "security.cloudflare-dns.com",
            "family" to "family.cloudflare-dns.com"
        ),
        "google" to mapOf("standard" to "dns.google"),
        "quad9" to mapOf("standard" to "dns.quad9.net"),
        "mullvad" to mapOf("standard" to "dns.mullvad.net")
    )
    private val providers = presets.keys + setOf("nextdns", "custom")

    fun hostname(value: String): String {
        require(value.length in 3..253 && value == value.trim() && value.contains('.') &&
            value.split('.').all { it.length in 1..63 && it.matches(Regex("[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?")) } &&
            value.substringAfterLast('.').matches(Regex("[A-Za-z]{2,63}"))) { "Invalid DNS hostname" }
        return value.lowercase(Locale.ROOT)
    }

    private fun config(provider: String, preset: String, raw: String): JSONObject {
        require(provider in providers) { "Invalid DNS provider" }
        val value = raw.trim().lowercase(Locale.ROOT)
        val host = when {
            provider == "nextdns" && preset == "personal" -> {
                if (value.matches(Regex("[a-f0-9]{6}"))) "$value.dns.nextdns.io"
                else hostname(value).also {
                    val label = it.removeSuffix(".dns.nextdns.io")
                    require(it.endsWith(".dns.nextdns.io") && !label.contains('.') &&
                        (label.matches(Regex("[a-f0-9]{6}")) ||
                            label.matches(Regex("[a-z0-9][a-z0-9-]*-[a-f0-9]{6}")))) { "Invalid DNS hostname" }
                }
            }
            provider == "adguard" && preset == "personal" -> {
                val candidate = if (value.contains('.')) value else "$value.d.adguard-dns.com"
                hostname(candidate).also {
                    val label = it.removeSuffix(".d.adguard-dns.com")
                    require(it.endsWith(".d.adguard-dns.com") && label.isNotEmpty() && !label.contains('.')) {
                        "Invalid DNS hostname"
                    }
                }
            }
            provider == "cloudflare" && preset == "personal" -> {
                val candidate = if (value.contains('.')) value else "$value.cloudflare-gateway.com"
                hostname(candidate).also {
                    val label = it.removeSuffix(".cloudflare-gateway.com")
                    require(it.endsWith(".cloudflare-gateway.com") && label.isNotEmpty() && !label.contains('.')) {
                        "Invalid DNS hostname"
                    }
                }
            }
            provider == "custom" && preset == "custom" -> hostname(value)
            else -> presets[provider]?.get(preset) ?: throw IllegalArgumentException("Invalid DNS provider")
        }
        return JSONObject().put("preset", preset).put("value", when {
            provider == "nextdns" || provider == "custom" || preset == "personal" -> value
            else -> ""
        }).put("host", host)
    }

    private fun legacy(host: String): Pair<String, JSONObject> {
        for ((provider, options) in presets) {
            val preset = options.entries.firstOrNull { it.value.equals(host, true) }?.key
            if (preset != null) return provider to config(provider, preset, "")
        }
        return try {
            when {
                host.endsWith(".dns.nextdns.io", true) -> "nextdns" to config("nextdns", "personal", host)
                host.endsWith(".d.adguard-dns.com", true) -> "adguard" to config("adguard", "personal", host)
                host.endsWith(".cloudflare-gateway.com", true) -> "cloudflare" to config("cloudflare", "personal", host)
                else -> "custom" to config("custom", "custom", host)
            }
        } catch (_: IllegalArgumentException) {
            "custom" to JSONObject().put("preset", "custom").put("value", host).put("host", host)
        }
    }

    fun state(c: Context): Map<String, Any> {
        val p = Store.prefs(c)
        val old = p.getString("dns_preferred", "dns.adguard-dns.com") ?: "dns.adguard-dns.com"
        val (legacyProvider, legacyConfig) = legacy(old)
        val stored = try { JSONObject(p.getString("dns_profiles", "{}") ?: "{}") }
            catch (_: Exception) { JSONObject() }
        val selected = p.getString("dns_provider", legacyProvider)?.takeIf { it in providers } ?: legacyProvider
        val configs = mutableMapOf<String, Map<String, String>>()
        for (provider in providers) {
            val item = stored.optJSONObject(provider) ?: if (provider == legacyProvider) legacyConfig else when (provider) {
                "nextdns" -> JSONObject().put("preset", "personal").put("value", "").put("host", "")
                "custom" -> JSONObject().put("preset", "custom").put("value", "").put("host", "")
                else -> config(provider, "standard", "")
            }
            configs[provider] = (listOf("preset", "value", "host") +
                if (provider in setOf("nextdns", "adguard", "cloudflare")) listOf("personalValue") else emptyList()).associateWith {
                if (it == "personalValue" && !item.has(it) && item.optString("preset") == "personal")
                    item.optString("value") else item.optString(it)
            }
        }
        return mapOf("selected" to selected, "profiles" to configs)
    }

    fun preferred(c: Context): String =
        Store.prefs(c).getString("dns_preferred", "dns.adguard-dns.com") ?: "dns.adguard-dns.com"

    fun save(c: Context, provider: String, preset: String, value: String) {
        val item = config(provider, preset, value)
        val p = Store.prefs(c)
        val stored = JSONObject(p.getString("dns_profiles", "{}") ?: "{}")
        // Retain the pre-provider preference when the user first selects another provider.
        val (legacyProvider, legacyConfig) = legacy(preferred(c))
        if (!stored.has(legacyProvider)) stored.put(legacyProvider, legacyConfig)
        if (provider in setOf("nextdns", "adguard", "cloudflare")) {
            @Suppress("UNCHECKED_CAST")
            val old = (state(c)["profiles"] as Map<String, Map<String, String>>)[provider].orEmpty()
            val personal = if (preset == "personal") item.getString("value")
                else old["personalValue"].orEmpty()
            item.put("personalValue", personal)
        }
        stored.put(provider, item)
        check(p.edit().putString("dns_profiles", stored.toString()).putString("dns_provider", provider)
            .putString("dns_preferred", item.getString("host")).commit()) { "Could not save DNS provider" }
    }
}
