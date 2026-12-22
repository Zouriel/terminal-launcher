package com.zouriel.terminal_launcher

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.os.CancellationSignal
import android.telephony.TelephonyManager
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.handlers.CommsText
import com.zouriel.asl.phone.android.appLabel
import com.zouriel.asl.phone.android.hasPermission
import com.zouriel.asl.phone.android.needPermission
import com.zouriel.asl.phone.needsPermission
import com.zouriel.asl.phone.phoneFail
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

data class LaunchableApp(val label: String, val pkg: String)

/** Text and choices for location, signal and apps: pure, so they are unit-tested. */
object DeviceText {
    /** The best provider for a fresh fix among the [enabled] ones. */
    fun locationProvider(enabled: List<String>, sdk: Int, fine: Boolean): String? {
        val order = if (fine) listOf("fused", "gps", "network") else listOf("fused", "network")
        return order.firstOrNull { it in enabled && (it != "fused" || sdk >= 31) }
    }

    fun location(lat: Double, lon: Double, accuracy: Float?, time: Long, provider: String, source: String, now: Long): PhoneReply {
        val age = ((now - time) / 1000).coerceAtLeast(0)
        val how = if (source == "current") "current fix" else "last known, ${CommsText.duration(age)} old"
        return PhoneReply(
            "$lat, $lon" + (accuracy?.let { " (within ${it.toInt()} m)" } ?: "") + "\n$how, from $provider",
            mapOf(
                "lat" to lat, "lon" to lon, "accuracyMeters" to accuracy, "time" to time, "ageSeconds" to age,
                "provider" to provider, "source" to source,
            ),
        )
    }

    /** TelephonyManager.NETWORK_TYPE_* by number. */
    fun networkType(type: Int): String = when (type) {
        1 -> "GPRS"
        2 -> "EDGE"
        3 -> "UMTS"
        4 -> "CDMA"
        5, 6, 12 -> "EVDO"
        7 -> "1xRTT"
        8 -> "HSDPA"
        9 -> "HSUPA"
        10 -> "HSPA"
        11 -> "iDEN"
        13 -> "LTE"
        14 -> "eHRPD"
        15 -> "HSPA+"
        16 -> "GSM"
        17 -> "TD-SCDMA"
        18 -> "Wi-Fi calling"
        19 -> "LTE-CA"
        20 -> "NR"
        else -> "none"
    }

    fun signal(carrier: String, network: String, level: Int?, dbm: Int?): PhoneReply = PhoneReply(
        listOfNotNull(
            carrier.ifEmpty { "(no carrier)" }, network, level?.let { "signal $it/4" }, dbm?.let { "$it dBm" },
        ).joinToString("  "),
        mapOf("carrier" to carrier, "network" to network, "level" to level, "dbm" to dbm),
    )

    fun apps(apps: List<LaunchableApp>) = PhoneReply.list(
        sorted(apps), "no apps",
        { mapOf("label" to it.label, "package" to it.pkg) },
        { "${it.label}  ${it.pkg}" },
    )

    fun sorted(apps: List<LaunchableApp>) = apps.distinctBy { it.pkg }.sortedBy { it.label.lowercase() }

    /** By package, then exact label, then the only label containing [target]. */
    fun pickApp(target: String, apps: List<LaunchableApp>): LaunchableApp {
        val list = sorted(apps)
        list.firstOrNull { it.pkg == target }?.let { return it }
        list.firstOrNull { it.label.equals(target, ignoreCase = true) }?.let { return it }
        val partial = list.filter { it.label.contains(target, ignoreCase = true) }
        if (partial.size == 1) return partial.single()
        if (partial.isEmpty()) phoneFail("no app called $target; see: phone apps")
        phoneFail("$target matches several apps: ${partial.joinToString(", ") { "${it.label} (${it.pkg})" }}")
    }

    /** `phone uninstall`: the app as for launch, but never the launcher itself. */
    fun uninstallTarget(target: String, apps: List<LaunchableApp>, own: String = AppUninstall.SELF): LaunchableApp {
        if (AppUninstall.isSelf(target, own)) phoneFail(AppUninstall.SELF_REFUSAL)
        // The launcher may not list itself: add it, so naming it gets the refusal.
        val all = if (apps.any { AppUninstall.isSelf(it.pkg, own) }) apps else apps + LaunchableApp(AppUninstall.LABEL, own)
        val app = pickApp(target, all)
        if (AppUninstall.isSelf(app.pkg, own)) phoneFail(AppUninstall.SELF_REFUSAL)
        return app
    }

    fun media(app: String, title: String, artist: String, playing: Boolean, positionMs: Long, durationMs: Long): PhoneReply {
        fun clock(ms: Long) = "%d:%02d".format(ms / 60000, ms / 1000 % 60)
        val what = listOf(title.ifEmpty { "(no title)" }, artist).filter { it.isNotEmpty() }.joinToString(" - ")
        return PhoneReply(
            "${if (playing) "playing" else "paused"}: $what\n$app  ${clock(positionMs)} / ${clock(durationMs)}",
            mapOf(
                "app" to app, "title" to title, "artist" to artist, "playing" to playing,
                "positionMs" to positionMs, "durationMs" to durationMs,
            ),
        )
    }
}

/** `phone media | location | apps | launch | uninstall | signal | screen`. */
class DeviceCommands(private val context: Context, private val rootfs: java.io.File? = null) : PhoneCommandHandler {
    override val names = setOf("media", "location", "apps", "launch", "uninstall", "signal", "screen")

    override fun handle(args: List<String>): PhoneReply = when (args[0]) {
        "media" -> media(args.drop(1))
        "location" -> if (args.size == 1) location() else phoneFail("usage: phone location")
        "apps" -> if (args.size == 1) DeviceText.apps(launchable()) else phoneFail("usage: phone apps")
        "launch" -> if (args.size >= 2) launch(args.drop(1).joinToString(" ")) else phoneFail("usage: phone launch <package-or-name>")
        "uninstall" -> if (args.size >= 2) uninstall(args.drop(1).joinToString(" ")) else phoneFail("usage: phone uninstall <package-or-name>")
        "signal" -> if (args.size == 1) signal() else phoneFail("usage: phone signal")
        else -> {
            val service = SnapchatAccessibilityService.instance
                ?: phoneFail(needsPermission("reading and controlling the screen", "accessibility"))
            if (args.getOrNull(1) == "watch" && rootfs != null) {
                PhoneWatch.command(service, rootfs, args.drop(2))
            } else if (args.getOrNull(1) in setOf("gen", "settle", "snap", "check", "clear") && rootfs != null) {
                ScreenCache.command(service, rootfs, args.drop(1))
            } else if (args.getOrNull(1) == "labels") {
                ScreenLabels.labels(service, rootfs, args.drop(2))
            } else service.phoneScreen(args.drop(1))
        }
    }

    private fun launchable(): List<LaunchableApp> {
        val pm = context.packageManager
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return pm.queryIntentActivities(main, 0).map { LaunchableApp(it.loadLabel(pm).toString(), it.activityInfo.packageName) }
    }

    private fun launch(target: String): PhoneReply {
        val app = DeviceText.pickApp(target, launchable())
        val intent = context.packageManager.getLaunchIntentForPackage(app.pkg) ?: phoneFail("${app.label} can't be opened")
        ScreenCache.action()
        ScreenLabels.launched(SnapchatAccessibilityService.instance, app.pkg)
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return PhoneReply.done("launched ${app.label}", mapOf("package" to app.pkg, "label" to app.label))
    }

    private fun uninstall(target: String): PhoneReply {
        val app = DeviceText.uninstallTarget(target, launchable(), context.packageName)
        if (!AppUninstall.start(context, app.pkg)) phoneFail("couldn't ask Android to uninstall ${app.label}")
        ScreenCache.action()
        return PhoneReply.done(
            "asking Android to uninstall ${app.label} (the user confirms or cancels on the phone)",
            mapOf("package" to app.pkg, "label" to app.label),
        )
    }

    private fun location(): PhoneReply {
        val fine = context.hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        if (!fine && !context.hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)) {
            phoneFail(needsPermission("location", "location"))
        }
        val manager = context.getSystemService(LocationManager::class.java)
        if (Build.VERSION.SDK_INT >= 28 && !manager.isLocationEnabled) {
            phoneFail("Location is off on the phone; turn it on in the quick settings")
        }
        val enabled = manager.getProviders(true)
        var source = "current"
        var fix: Location? = null
        val provider = DeviceText.locationProvider(enabled, Build.VERSION.SDK_INT, fine)
        if (Build.VERSION.SDK_INT >= 30 && provider != null) {
            val got = AtomicReference<Location?>()
            val done = CountDownLatch(1)
            val cancel = CancellationSignal()
            try {
                manager.getCurrentLocation(provider, cancel, { it.run() }) { got.set(it); done.countDown() }
                if (!done.await(10, TimeUnit.SECONDS)) cancel.cancel()
                fix = got.get()
            } catch (_: SecurityException) {
            } catch (_: IllegalArgumentException) {
            }
        }
        if (fix == null) {
            source = "last-known"
            fix = enabled.mapNotNull { try { manager.getLastKnownLocation(it) } catch (_: SecurityException) { null } }
                .maxByOrNull { it.time }
        }
        val found = fix ?: phoneFail("no location fix; keep the launcher on screen, turn Location on and try again (outdoors is faster)")
        return DeviceText.location(
            found.latitude, found.longitude, if (found.hasAccuracy()) found.accuracy else null, found.time,
            found.provider.orEmpty(), source, System.currentTimeMillis(),
        )
    }

    @android.annotation.SuppressLint("MissingPermission") // needPermission checks it
    private fun signal(): PhoneReply {
        context.needPermission("signal details", "phone", Manifest.permission.READ_PHONE_STATE)
        val phone = context.getSystemService(TelephonyManager::class.java) ?: phoneFail("this phone has no mobile radio")
        @Suppress("DEPRECATION")
        val type = if (Build.VERSION.SDK_INT >= 30) phone.dataNetworkType else phone.networkType
        val strength = if (Build.VERSION.SDK_INT >= 28) phone.signalStrength else null
        val dbm = if (Build.VERSION.SDK_INT >= 29) {
            strength?.cellSignalStrengths?.firstOrNull()?.dbm?.takeIf { it != Int.MAX_VALUE }
        } else null
        return DeviceText.signal(phone.networkOperatorName.orEmpty(), DeviceText.networkType(type), strength?.level, dbm)
    }

    private fun media(args: List<String>): PhoneReply {
        val usage = "usage: phone media [status|play|pause|toggle|next|prev|seek <ms>]"
        val action = args.firstOrNull() ?: "status"
        val seek = if (action == "seek") args.getOrNull(1)?.toLongOrNull() ?: phoneFail(usage) else null
        if (action !in listOf("status", "play", "pause", "toggle", "next", "prev", "seek") || args.size > 2) phoneFail(usage)
        val sessions = context.getSystemService(MediaSessionManager::class.java)
            .getActiveSessions(ComponentName(context, MediaNotificationListenerService::class.java))
        val controller = pickSession(sessions) ?: phoneFail("nothing is playing")
        val controls = controller.transportControls
        when (action) {
            "play" -> controls.play()
            "pause" -> controls.pause()
            "toggle" -> if (controller.playbackState?.state == PlaybackState.STATE_PLAYING) controls.pause() else controls.play()
            "next" -> controls.skipToNext()
            "prev" -> controls.skipToPrevious()
            "seek" -> controls.seekTo(seek!!.coerceAtLeast(0))
        }
        // The player takes a moment to report what it did.
        if (action != "status") Thread.sleep(400)
        val metadata = controller.metadata
        val state = controller.playbackState
        return DeviceText.media(
            appLabel(context, controller.packageName),
            metadata?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty(),
            metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST).orEmpty(),
            state?.state == PlaybackState.STATE_PLAYING,
            state?.position?.coerceAtLeast(0) ?: 0,
            metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.coerceAtLeast(0) ?: 0,
        )
    }

    private fun pickSession(sessions: List<MediaController>) =
        sessions.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: sessions.firstOrNull()
}
