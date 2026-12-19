package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.net.Uri

/**
 * Android's own uninstall confirmation for an app (`uninstall <app>` in the terminal and
 * `phone uninstall <app>`). Android asks the user; nothing is removed without that tap.
 * The launcher itself is never offered: removing it wipes its Linux.
 */
object AppUninstall {
    const val SELF = "com.zouriel.terminal_launcher"
    const val LABEL = "Terminal Launcher"
    const val SELF_REFUSAL = "uninstall: refusing to uninstall Terminal Launcher itself (it would wipe its Linux); use Android Settings if you really mean it"

    fun isSelf(pkg: String, own: String = SELF): Boolean = pkg == own || pkg == SELF

    /** Opens the confirmation for [pkg]; false when it is the launcher or nothing could be opened. */
    fun start(context: Context, pkg: String): Boolean {
        if (pkg.isBlank() || isSelf(pkg, context.packageName)) return false
        return try {
            @Suppress("DEPRECATION") // ACTION_UNINSTALL_PACKAGE is the documented way to ask the user.
            val intent = Intent(Intent.ACTION_UNINSTALL_PACKAGE, Uri.fromParts("package", pkg, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                context.startActivity(Intent(Intent.ACTION_DELETE, Uri.fromParts("package", pkg, null)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                true
            } catch (_: Throwable) { false }
        }
    }
}
