package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Log
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile

/**
 * Workbook, the app that lists agent sessions and has the calls to and from them. When it is
 * installed, its script (it comes inside that app) runs here in Arch, so the sessions of this
 * phone are listed too, and `phone talk` goes through it. Without it nothing here runs.
 */
object Workbook {
    const val PACKAGE = "com.zouriel.workbook"
    private const val TAG = "Workbook"
    private const val SCRIPT = "usr/local/bin/workbook"
    private const val LINKED = "workbook_linked"

    private var keeper: Thread? = null
    private var running = ""

    /** Installed, and from the same maker as this app: only then its script is run. */
    fun installed(context: Context): PackageInfo? = try {
        val pm = context.packageManager
        if (pm.checkSignatures(context.packageName, PACKAGE) != PackageManager.SIGNATURE_MATCH) null
        else pm.getPackageInfo(PACKAGE, 0)
    } catch (_: PackageManager.NameNotFoundException) { null }

    /** Runs the script while Workbook is there. Cheap when it runs already. */
    fun keep(context: Context) {
        val app = context.applicationContext
        synchronized(this) {
            val version = installed(app)?.lastUpdateTime?.toString().orEmpty()
            if (keeper?.isAlive == true) {
                // Updated or removed: the script ends without its file, and the loop goes on or stops.
                if (version != running) File(ArchUserland.runtime(app).rootfs, SCRIPT).delete()
                return
            }
            if (version.isEmpty() && !File(ArchUserland.runtime(app).rootfs, SCRIPT).exists()) return
            keeper = Thread({ run(app) }, "workbook").apply { isDaemon = true; start() }
        }
    }

    private fun run(context: Context) {
        val runtime = ArchUserland.runtime(context)
        val script = File(runtime.rootfs, SCRIPT)
        var pause = 2L
        while (runtime.isInstalled()) {
            val info = installed(context) ?: break
            val began = System.nanoTime()
            try {
                synchronized(this) { running = info.lastUpdateTime.toString() }
                put(info, script)
                val p = start(context, "env", "WORKBOOK_NAME=phone", "/$SCRIPT", "serve", "--attached")
                p.inputStream.bufferedReader().forEachLine { Log.i(TAG, it.take(200)) }
                p.waitFor()
            } catch (e: Exception) {
                Log.w(TAG, "not running: $e")
            }
            pause = if (System.nanoTime() - began > 60_000_000_000) 2 else minOf(pause * 2, 300)
            try { Thread.sleep(pause * 1000) } catch (_: InterruptedException) { return }
        }
        if (installed(context) == null) script.delete()
    }

    private fun put(app: PackageInfo, script: File) {
        val info = app.applicationInfo ?: error("no package")
        val name = Build.SUPPORTED_ABIS.first().let { "lib/$it/libworkbook.so" }
        val tmp = File(script.path + ".new")
        val apks = listOf(info.sourceDir) + info.splitSourceDirs.orEmpty()
        val found = apks.any { apk ->
            ZipFile(apk).use { zip ->
                val e = zip.getEntry(name) ?: return@use false
                if (script.exists() && script.length() == e.size && script.lastModified() >= app.lastUpdateTime) return
                zip.getInputStream(e).use { from -> tmp.outputStream().use { from.copyTo(it) } }
                true
            }
        }
        if (!found) error("no script for this phone in Workbook")
        tmp.setExecutable(true, false)
        if (!tmp.renameTo(script)) error("can't write $script")
    }

    private fun start(context: Context, vararg argv: String): Process {
        val c = ArchUserland.runtime(context).execCommand(argv.toList()) ?: error("Arch isn't set up")
        return ProcessBuilder(listOf(c.executable) + c.arguments)
            .directory(File(c.workingDirectory)).redirectErrorStream(true)
            .apply { environment().clear(); environment().putAll(c.environment) }
            .start()
    }

    /** Opens Workbook; the first time also with what adds this phone to it. Not on the main thread. */
    fun open(context: Context): Boolean {
        val info = installed(context) ?: return false
        val open = context.packageManager.getLaunchIntentForPackage(PACKAGE) ?: return false
        val prefs = context.getSharedPreferences("workbook", Context.MODE_PRIVATE)
        if (prefs.getLong(LINKED, 0) != info.firstInstallTime) {
            val said = try { link(context) } catch (_: Exception) { "" }
            if (said == "connected") prefs.edit().putLong(LINKED, info.firstInstallTime).apply()
            if (said.startsWith("workbook://")) open.setAction(Intent.ACTION_VIEW).setData(Uri.parse(said))
        }
        return try {
            context.startActivity(open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: Exception) { false }
    }

    private fun link(context: Context): String {
        if (!ArchUserland.runtime(context).isInstalled()) return ""
        keep(context)
        repeat(4) {
            val p = start(context, "/$SCRIPT", "link")
            if (!p.waitFor(5, TimeUnit.SECONDS)) { p.destroy(); return "" }
            val said = p.inputStream.bufferedReader().readText().trim().lines().last()
            if (p.exitValue() == 0) return said
            Thread.sleep(700) // just installed: it is still starting
        }
        return ""
    }
}
