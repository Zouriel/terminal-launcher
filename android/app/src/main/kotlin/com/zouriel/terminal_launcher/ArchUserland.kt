package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import com.zouriel.asl.core.AslConfig
import com.zouriel.asl.core.AslRuntime
import com.zouriel.asl.core.KeepAliveNotificationConfig
import java.util.TimeZone

/** Terminal Launcher's host-specific ASL configuration and runtime factory. */
object ArchUserland {
    @Volatile
    private var cachedConfig: AslConfig? = null

    fun config(context: Context): AslConfig = cachedConfig ?: synchronized(this) {
        cachedConfig ?: buildConfig(context.applicationContext).also { cachedConfig = it }
    }

    private fun buildConfig(context: Context) = AslConfig(
        hostPackageName = context.packageName,
        rootfsDirName = "arch",
        installMarkerName = ".terminal-launcher-rootfs",
        loginProgram = "/usr/local/libexec/tl-login",
        installCheckPaths = listOf("usr/bin/fish"),
        execProgram = "/usr/local/libexec/tl-exec",
        runtimeStateDir = "etc/terminal-launcher",
        packageRepoUrl = null,
        // Preserve the existing user's keep-awake choice during the ASL move.
        keepAlivePrefsName = "terminal_keepalive",
        overlayAssetDirectory = "rootfs-overlay",
        userAgent = "TerminalLauncher",
        prepareRootfs = { rootfs -> RootfsTimezone.sync(rootfs) },
        // This is intentionally evaluated for each proot launch, so a shell
        // opened after Android changes zones always receives the new value.
        sessionEnvironment = { mapOf("TZ" to TimeZone.getDefault().id) },
        notification = KeepAliveNotificationConfig(
            channelId = "terminals",
            channelName = "Terminals",
            channelDescription = "Shown while terminal tabs are open, so Android keeps them running",
            notificationId = 7777,
            title = { count -> if (count == 1) "1 terminal running" else "$count terminals running" },
            text = { awake -> if (awake) "Kept awake: jobs run with the screen off" else "Sleeps with the phone" },
            wakeActionLabel = { awake -> if (awake) "Allow sleep" else "Keep awake" },
            specialUseSubtype = "Keeps the user's open terminal sessions (shells, ssh) running, like a terminal emulator",
            smallIconResId = R.drawable.ic_stat_terminal,
            launchIntent = { host -> Intent(host, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP) },
        ),
    )

    fun runtime(context: Context): AslRuntime = AslRuntime.create(context, config(context))
}
