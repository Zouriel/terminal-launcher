package com.zouriel.terminal_launcher

import android.content.Context
import android.content.SharedPreferences

object LauncherPrefs {
    const val PREFS_NAME = "terminal_launcher_prefs"
    const val KEY_SNAPCHAT_BLOCKED = "reels_snapchat_blocked"
    const val KEY_SNAPCHAT_RULES_OVERRIDE = "snapchat_rules_override_path"
    private const val KEY_ASK_BUBBLE_X = "ask_bubble_x"
    private const val KEY_ASK_BUBBLE_Y = "ask_bubble_y"
    private const val KEY_OVERLAY_ACCENT = "overlay_accent"
    private const val KEY_OVERLAY_THEME = "overlay_theme"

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

    fun askBubblePosition(context: Context): Pair<Int, Int>? {
        val p = prefs(context)
        if (!p.contains(KEY_ASK_BUBBLE_X) || !p.contains(KEY_ASK_BUBBLE_Y)) return null
        return p.getInt(KEY_ASK_BUBBLE_X, 0) to p.getInt(KEY_ASK_BUBBLE_Y, 0)
    }

    fun setAskBubblePosition(context: Context, x: Int, y: Int) {
        prefs(context).edit().putInt(KEY_ASK_BUBBLE_X, x).putInt(KEY_ASK_BUBBLE_Y, y).apply()
    }

    /** Flutter mirrors Settings.accent here because the accessibility service outlives Flutter. */
    fun overlayAccent(context: Context): Int = prefs(context).getInt(KEY_OVERLAY_ACCENT, 0xff7ce38b.toInt())
    fun setOverlayAccent(context: Context, color: Int) = prefs(context).edit().putInt(KEY_OVERLAY_ACCENT, color).apply()

    /** Theme is mirrored with the accent because Android overlays can outlive Flutter. */
    fun overlayTheme(context: Context): String = prefs(context).getString(KEY_OVERLAY_THEME, "cocoa") ?: "cocoa"
    fun setOverlayTheme(context: Context, theme: String) = prefs(context).edit()
        .putString(KEY_OVERLAY_THEME, if (theme in setOf("cocoa", "midnight", "graphite")) theme else "cocoa").apply()
}
