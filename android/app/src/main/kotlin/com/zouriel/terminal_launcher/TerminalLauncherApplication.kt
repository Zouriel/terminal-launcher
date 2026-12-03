package com.zouriel.terminal_launcher

import android.app.Application
import com.zouriel.asl.flutter.AslFlutterPlugin

class TerminalLauncherApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AslFlutterPlugin.registerHostConfig(ArchUserland.config(this))
    }
}
