package app.hush.hush_preflight

import android.content.Context
import android.content.SharedPreferences

internal object Store {
    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences("preflight", Context.MODE_PRIVATE)

    fun save(context: Context, vararg values: Pair<String, Any>) {
        val edit = prefs(context).edit()
        for ((key, value) in values) {
            when (value) {
                is String -> edit.putString(key, value)
                is Long -> edit.putLong(key, value)
                is Int -> edit.putInt(key, value)
                else -> error("Unsupported preference type")
            }
        }
        check(edit.commit()) { "Could not persist preflight state" }
    }

    fun clearJournal(context: Context, result: String) {
        check(prefs(context).edit().remove("journal_original").remove("journal_expected")
            .remove("journal_due").putString("restore_result", result).commit()) {
            "Could not clear restoration journal"
        }
    }
}
