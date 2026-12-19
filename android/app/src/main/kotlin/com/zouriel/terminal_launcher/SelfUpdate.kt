package com.zouriel.terminal_launcher

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

// Self-update from the GitHub releases of the public repo: a check (when the
// launcher opens, at most hourly, from Dart; and once a day from an alarm),
// a notification when a newer version is out, and on "Update" the APK for
// this phone's ABI downloaded to the cache, checked against SHA256SUMS when
// the release has one, and handed to Android's installer. Nothing is ever
// uninstalled: the user confirms Android's Install screen once.

/** The pure part: versions, release JSON, the APK for an ABI, checksums. */
object UpdateLogic {
    const val REPO = "Zouriel/terminal-launcher"
    const val LATEST_URL = "https://api.github.com/repos/$REPO/releases/latest"
    fun tagUrl(version: String) = "https://api.github.com/repos/$REPO/releases/tags/v${clean(version)}"

    data class Asset(val name: String, val url: String)
    data class Release(val version: String, val notes: String, val assets: List<Asset>)

    /** `v1.10.56`, `1.10.56+4098` -> `1.10.56`. */
    fun clean(version: String): String = version.trim().removePrefix("v").removePrefix("V").substringBefore('+').substringBefore('-')

    /** Major, minor, patch; null when [version] isn't X.Y.Z (a missing part is 0). */
    fun parse(version: String): List<Int>? {
        val parts = clean(version).split('.')
        if (parts.isEmpty() || parts.size > 3) return null
        val nums = parts.map { it.toIntOrNull()?.takeIf { n -> n >= 0 } ?: return null }
        return nums + List(3 - nums.size) { 0 }
    }

    /** Negative, zero or positive as [a] is older than, the same as or newer than [b]; null if either isn't a version. */
    fun compare(a: String, b: String): Int? {
        val x = parse(a) ?: return null
        val y = parse(b) ?: return null
        for (i in 0 until 3) if (x[i] != y[i]) return x[i].compareTo(y[i])
        return 0
    }

    fun isNewer(latest: String, current: String): Boolean = (compare(latest, current) ?: 0) > 0

    /** A published release (not a draft or pre-release) with a version tag; null otherwise. */
    fun parseRelease(json: String): Release? = try {
        val o = JSONObject(json)
        val tag = o.optString("tag_name")
        if (o.optBoolean("draft") || o.optBoolean("prerelease") || parse(tag) == null) {
            null
        } else {
            val arr = o.optJSONArray("assets")
            val assets = if (arr == null) emptyList() else (0 until arr.length()).mapNotNull { i ->
                val a = arr.optJSONObject(i) ?: return@mapNotNull null
                val name = a.optString("name")
                val url = a.optString("browser_download_url")
                if (name.isEmpty() || !url.startsWith("https://")) null else Asset(name, url)
            }
            Release(clean(tag), o.optString("body").takeUnless { o.isNull("body") }.orEmpty(), assets)
        }
    } catch (_: Exception) {
        null
    }

    /** The release's ABI suffix for an Android ABI (`arm64-v8a` -> `arm64`); null for one it doesn't build. */
    fun abiSuffix(abi: String): String? = when (abi) {
        "arm64-v8a" -> "arm64"
        "x86_64" -> "x86_64"
        else -> null
    }

    fun apkName(version: String, abi: String): String? = abiSuffix(abi)?.let { "terminal-launcher-${clean(version)}-$it.apk" }

    /** The APK for the first of [abis] (Build.SUPPORTED_ABIS, preferred first) that the release has. */
    fun pickApk(release: Release, abis: List<String>): Asset? {
        for (abi in abis) {
            val name = apkName(release.version, abi) ?: continue
            release.assets.firstOrNull { it.name == name }?.let { return it }
        }
        return null
    }

    fun sumsAsset(release: Release): Asset? = release.assets.firstOrNull { it.name == "SHA256SUMS" }

    /** [fileName]'s hash in a `sha256sum` listing (`<hex>  name` or `<hex> *name`); null when it isn't listed. */
    fun sha256For(sums: String, fileName: String): String? {
        for (line in sums.lineSequence()) {
            val m = Regex("""^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$""").find(line.trim()) ?: continue
            if (m.groupValues[2].substringAfterLast('/') == fileName) return m.groupValues[1].lowercase()
        }
        return null
    }

    fun sha256(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            digest.update(buf, 0, n)
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /** True when there is no expected hash or the file matches it. */
    fun verified(file: File, expected: String?): Boolean =
        expected == null || file.inputStream().use { sha256(it) }.equals(expected, ignoreCase = true)

    /** The "update available" notification is posted once per version. */
    fun shouldNotify(latest: String, current: String, notified: String?): Boolean =
        isNewer(latest, current) && (notified == null || isNewer(latest, notified))

    /** When the daily alarm first fires: a day after the last check, but not in the next minute. */
    fun firstAlarmAt(nowMs: Long, lastCheckMs: Long, dayMs: Long = AlarmManager.INTERVAL_DAY): Long =
        maxOf(nowMs + 60_000L, lastCheckMs + dayMs)
}

/** The phone side: network, the saved state, notifications, download and the installer. */
object SelfUpdate {
    private const val TAG = "TerminalLauncher"
    private const val PREFS = "self_update"
    private const val CHANNEL = "app_update"
    private const val NOTIFY_ID = 7600
    private const val ALARM_CODE = 7601

    /** The download running now (one at a time). */
    @Volatile private var downloading: String? = null

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun currentVersion(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    /** This version, and whether the app was installed fresh (never updated) or updated. */
    fun installInfo(context: Context): Map<String, Any?> {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf(
            "version" to UpdateLogic.clean(info.versionName ?: ""),
            "freshInstall" to (info.firstInstallTime == info.lastUpdateTime),
            "abis" to Build.SUPPORTED_ABIS.toList(),
        )
    }

    private fun get(url: String, accept: String = "application/vnd.github+json"): String? {
        val c = URL(url).openConnection() as HttpURLConnection
        return try {
            c.connectTimeout = 15_000
            c.readTimeout = 20_000
            c.setRequestProperty("Accept", accept)
            c.setRequestProperty("User-Agent", "terminal-launcher-update")
            if (c.responseCode != 200) null else c.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
        } finally {
            c.disconnect()
        }
    }

    /**
     * Asks GitHub for the latest release (network: off the main thread). Saves
     * it, notifies once per newer version when [notify], and returns what
     * Dart's UpdateChecker reads. Null when GitHub can't be reached.
     */
    fun check(context: Context, notify: Boolean): Map<String, Any?>? {
        val json = try { get(UpdateLogic.LATEST_URL) } catch (e: Exception) { Log.w(TAG, "update check: ${e.javaClass.simpleName}"); null }
            ?: return null
        val release = UpdateLogic.parseRelease(json) ?: return null
        val current = UpdateLogic.clean(currentVersion(context))
        val apk = UpdateLogic.pickApk(release, Build.SUPPORTED_ABIS.toList())
        val sums = UpdateLogic.sumsAsset(release)
        val p = prefs(context)
        p.edit()
            .putString("latest", release.version)
            .putString("notes", release.notes)
            .putString("apkUrl", apk?.url)
            .putString("apkName", apk?.name)
            .putString("sumsUrl", sums?.url)
            .putLong("checkedAt", System.currentTimeMillis())
            .apply()
        val newer = UpdateLogic.isNewer(release.version, current)
        if (notify && apk != null && UpdateLogic.shouldNotify(release.version, current, p.getString("notified", null))) {
            notifyAvailable(context, release.version)
            p.edit().putString("notified", release.version).apply()
        }
        if (!newer) cancelNotification(context)
        return mapOf(
            "current" to current,
            "latest" to release.version,
            "newer" to newer,
            "notes" to release.notes,
            "apkUrl" to apk?.url,
            "apkName" to apk?.name,
            "sumsUrl" to sums?.url,
        )
    }

    /** The notes of release [version] (Markdown), or null when they can't be fetched. */
    fun notes(version: String): String? = try {
        get(UpdateLogic.tagUrl(version))?.let { UpdateLogic.parseRelease(it)?.notes }
    } catch (_: Exception) {
        null
    }

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    private fun channel(context: Context) {
        manager(context)?.createNotificationChannel(
            NotificationChannel(CHANNEL, "App updates", NotificationManager.IMPORTANCE_DEFAULT),
        )
    }

    private fun openLauncher(context: Context): PendingIntent = PendingIntent.getActivity(
        context, NOTIFY_ID, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun receiverIntent(context: Context, action: String, code: Int): PendingIntent = PendingIntent.getBroadcast(
        context, code, Intent(context, UpdateReceiver::class.java).setAction(action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun base(context: Context) = NotificationCompat.Builder(context, CHANNEL)
        .setSmallIcon(R.drawable.ic_stat_terminal)
        .setContentIntent(openLauncher(context))

    private fun post(context: Context, builder: NotificationCompat.Builder) {
        channel(context)
        try { manager(context)?.notify(NOTIFY_ID, builder.build()) } catch (e: Exception) { Log.w(TAG, "update notification: ${e.javaClass.simpleName}") }
    }

    fun cancelNotification(context: Context) { manager(context)?.cancel(NOTIFY_ID) }

    fun notifyAvailable(context: Context, version: String) {
        val text = "Tap Update, or type: update install"
        post(context, base(context)
            .setContentTitle("Update available: $version")
            .setContentText(text)
            .setAutoCancel(true)
            .addAction(0, "Update", receiverIntent(context, UpdateReceiver.ACTION_INSTALL, NOTIFY_ID + 10)))
    }

    private fun progress(context: Context, version: String, done: Long, total: Long) {
        val pct = if (total > 0) (done * 100 / total).toInt() else 0
        post(context, base(context)
            .setContentTitle("Downloading $version")
            .setContentText(if (total > 0) "$pct%" else "${done / (1024 * 1024)} MB")
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setProgress(100, pct, total <= 0))
    }

    private fun failed(context: Context, text: String) {
        post(context, base(context).setContentTitle("Update failed").setContentText(text).setAutoCancel(true)
            .addAction(0, "Retry", receiverIntent(context, UpdateReceiver.ACTION_INSTALL, NOTIFY_ID + 11)))
    }

    /**
     * Downloads the latest APK and opens the installer (a background thread).
     * Returns at once with what to tell the user.
     */
    fun install(context: Context): String {
        val app = context.applicationContext
        val p = prefs(app)
        val current = UpdateLogic.clean(currentVersion(app))
        val latest = p.getString("latest", null)
        if (latest == null || !UpdateLogic.isNewer(latest, current)) {
            // Nothing known yet (or stale): check first, then go on if there is one.
            Thread({
                val info = check(app, notify = false)
                if (info?.get("newer") == true) download(app) else if (info == null) failed(app, "couldn't reach GitHub")
            }, "self-update").start()
            return "checking for an update..."
        }
        downloading?.let { return "already downloading $it" }
        Thread({ download(app) }, "self-update").start()
        return "downloading $latest..."
    }

    private fun download(context: Context) {
        val p = prefs(context)
        val version = p.getString("latest", null) ?: return
        val url = p.getString("apkUrl", null)
        val name = p.getString("apkName", null)
        if (url == null || name == null) { failed(context, "no APK for this phone in $version"); return }
        synchronized(this) {
            if (downloading != null) return
            downloading = version
        }
        try {
            val dir = File(context.cacheDir, "updates").apply { mkdirs() }
            // Older downloads go.
            dir.listFiles()?.forEach { if (it.name != name) it.delete() }
            val target = File(dir, name)
            val expected = p.getString("sumsUrl", null)?.let { sums ->
                val text = get(sums, accept = "application/octet-stream") ?: throw IllegalStateException("couldn't read SHA256SUMS")
                UpdateLogic.sha256For(text, name) ?: throw IllegalStateException("$name isn't in SHA256SUMS")
            }
            if (!(target.isFile && target.length() > 0 && expected != null && UpdateLogic.verified(target, expected))) {
                fetch(context, url, target, version)
            }
            if (!UpdateLogic.verified(target, expected)) {
                target.delete()
                failed(context, "the download didn't match SHA256SUMS")
                return
            }
            p.edit().putString("readyApk", target.absolutePath).putString("readyVersion", version).apply()
            openInstaller(context)
        } catch (e: Exception) {
            Log.w(TAG, "update download: ${e.javaClass.simpleName}: ${e.message}")
            failed(context, e.message ?: "download failed")
        } finally {
            downloading = null
        }
    }

    private fun fetch(context: Context, url: String, target: File, version: String) {
        val part = File(target.path + ".part")
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 15_000
            c.readTimeout = 30_000
            c.instanceFollowRedirects = true
            c.setRequestProperty("User-Agent", "terminal-launcher-update")
            if (c.responseCode != 200) throw IllegalStateException("download failed (HTTP ${c.responseCode})")
            val total = c.contentLengthLong
            var done = 0L
            var shownAt = 0L
            progress(context, version, 0, total)
            c.inputStream.use { input ->
                part.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        val now = System.currentTimeMillis()
                        if (now - shownAt > 500) { shownAt = now; progress(context, version, done, total) }
                    }
                }
            }
            if (total > 0 && done != total) throw IllegalStateException("download cut short")
            if (!part.renameTo(target)) throw IllegalStateException("couldn't store the download")
        } finally {
            c.disconnect()
            part.delete()
        }
    }

    private fun installerIntent(context: Context, apk: File): Intent {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apk)
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    private fun unknownSourcesIntent(context: Context) = Intent(
        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"),
    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    /**
     * Android's installer for the downloaded APK. Without "install unknown apps"
     * for the launcher, its settings page opens first; [resumed] goes on when
     * the launcher is back. A notification can do either too, in case Android
     * doesn't let a background start through.
     */
    fun openInstaller(context: Context) {
        val p = prefs(context)
        val apk = p.getString("readyApk", null)?.let(::File)?.takeIf { it.isFile } ?: return
        val version = p.getString("readyVersion", null) ?: "the update"
        val allowed = context.packageManager.canRequestPackageInstalls()
        val intent = if (allowed) installerIntent(context, apk) else unknownSourcesIntent(context)
        p.edit().putBoolean("awaitingPermission", !allowed).apply()
        post(context, base(context)
            .setContentTitle(if (allowed) "$version is ready to install" else "Allow installing $version")
            .setContentText(if (allowed) "Tap to install" else "Allow \"Install unknown apps\" for Terminal Launcher, then come back")
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(
                context, NOTIFY_ID + 1, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )))
        try {
            context.startActivity(intent)
        } catch (e: Exception) {
            Log.w(TAG, "update installer: ${e.javaClass.simpleName}")
        }
    }

    /** The launcher is in front again: after granting "install unknown apps", the installer opens. */
    fun resumed(context: Context) {
        val p = prefs(context)
        if (!p.getBoolean("awaitingPermission", false)) return
        if (!context.packageManager.canRequestPackageInstalls()) return
        p.edit().putBoolean("awaitingPermission", false).apply()
        openInstaller(context)
    }

    /** At start: an update that is now installed leaves no notification or APK behind. */
    fun cleanUp(context: Context) {
        val p = prefs(context)
        val ready = p.getString("readyVersion", null) ?: p.getString("latest", null) ?: return
        val current = UpdateLogic.clean(currentVersion(context))
        if (UpdateLogic.compare(current, ready)?.let { it >= 0 } != true) return
        cancelNotification(context)
        p.edit().remove("readyApk").remove("readyVersion").putBoolean("awaitingPermission", false).apply()
        File(context.cacheDir, "updates").listFiles()?.forEach { it.delete() }
    }

    /** The once-a-day background check (inexact; set again at every start and boot). */
    fun scheduleDaily(context: Context) {
        val app = context.applicationContext
        val am = app.getSystemService(AlarmManager::class.java) ?: return
        val at = UpdateLogic.firstAlarmAt(System.currentTimeMillis(), prefs(app).getLong("checkedAt", 0L))
        am.setInexactRepeating(AlarmManager.RTC, at, AlarmManager.INTERVAL_DAY, receiverIntent(app, UpdateReceiver.ACTION_CHECK, ALARM_CODE))
    }
}

/** The daily check's alarm and the notification's Update button. */
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            ACTION_CHECK -> {
                val pending = goAsync()
                Thread({
                    try { SelfUpdate.check(context.applicationContext, notify = true) } finally { pending.finish() }
                }, "self-update-check").start()
            }
            ACTION_INSTALL -> SelfUpdate.install(context)
        }
    }

    companion object {
        const val ACTION_CHECK = "com.zouriel.terminal_launcher.UPDATE_CHECK"
        const val ACTION_INSTALL = "com.zouriel.terminal_launcher.UPDATE_INSTALL"
    }
}
