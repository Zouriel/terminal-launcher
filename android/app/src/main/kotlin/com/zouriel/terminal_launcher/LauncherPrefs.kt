package com.zouriel.terminal_launcher

import android.content.Context
import android.content.SharedPreferences

object LauncherPrefs {
    const val PREFS_NAME = "terminal_launcher_prefs"
    const val KEY_SNAPCHAT_BLOCKED = "reels_snapchat_blocked"
    const val KEY_SNAPCHAT_RULES_OVERRIDE = "snapchat_rules_override_path"

    fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /** Until when (wall clock ms) Snapchat's screens are recorded, and where. */
    fun snapchatRecordUntil(context: Context): Long = prefs(context).getLong("snapchat_record_until", 0L)
    fun snapchatRecordFile(context: Context): String? = prefs(context).getString("snapchat_record_file", null)
    fun snapchatRecordPackage(context: Context): String = prefs(context).getString("record_package", "com.snapchat.android")!!
    fun setSnapchatRecording(context: Context, until: Long, file: String, pkg: String = "com.snapchat.android") {
        prefs(context).edit().putLong("snapchat_record_until", until).putString("snapchat_record_file", file)
            .putString("record_package", pkg).apply()
    }

    /** TikTok, YouTube, Facebook (by lower-case app name): teach-mode rules on/off. */
    fun isAppReelsBlocked(context: Context, app: String): Boolean = prefs(context).getBoolean("reels_blocked_$app", true)
    fun setAppReelsBlocked(context: Context, app: String, enabled: Boolean) {
        prefs(context).edit().putBoolean("reels_blocked_$app", enabled).apply()
    }

    fun isInstagramBlocked(context: Context): Boolean = prefs(context).getBoolean("reels_instagram_blocked", true)
    fun setInstagramBlocked(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean("reels_instagram_blocked", enabled).apply()
    }

    fun isSnapchatBlocked(context: Context): Boolean =
        prefs(context).getBoolean(KEY_SNAPCHAT_BLOCKED, true)

    fun setSnapchatBlocked(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_SNAPCHAT_BLOCKED, enabled).apply()
    }

    fun getSnapchatRulesOverride(context: Context): String? =
        prefs(context).getString(KEY_SNAPCHAT_RULES_OVERRIDE, null)

    fun setSnapchatRulesOverride(context: Context, path: String?) {
        val editor = prefs(context).edit()
        if (path.isNullOrBlank()) {
            editor.remove(KEY_SNAPCHAT_RULES_OVERRIDE)
        } else {
            editor.putString(KEY_SNAPCHAT_RULES_OVERRIDE, path)
        }
        editor.apply()
    }
}
