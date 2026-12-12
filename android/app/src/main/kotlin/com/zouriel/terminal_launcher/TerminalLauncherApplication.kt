package com.zouriel.terminal_launcher

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import com.zouriel.asl.flutter.AslFlutterPlugin

class TerminalLauncherApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AslFlutterPlugin.registerHostConfig(ArchUserland.config(this))
        val timezoneChanged = object : BroadcastReceiver() {
            override fun onReceive(context: android.content.Context, intent: Intent) {
                ArchUserland.runtime(context).let { RootfsTimezone.sync(it.rootfs) }
            }
        }
        val filter = IntentFilter(Intent.ACTION_TIMEZONE_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(timezoneChanged, filter, RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(timezoneChanged, filter)
        }
    }
}
