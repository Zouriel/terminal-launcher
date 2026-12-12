package com.zouriel.terminal_launcher

import java.io.File
import java.nio.file.Files
import java.util.TimeZone

/** Keeps the guest's zoneinfo-based clock aligned with Android's current zone. */
object RootfsTimezone {
    data class Resolution(val zoneId: String, val localtimeTarget: String?)

    /**
     * Prefer the phone's Olson file.  If the rootfs does not include it, an
     * integral offset can still use the portable Etc/GMT file (whose sign is
     * deliberately the inverse of UTC's sign).  Fractional offsets retain TZ
     * in the session environment even when no fixed TZif fallback exists.
     */
    fun resolve(rootfs: File, zoneId: String, offsetMillis: Int): Resolution {
        val cleanId = zoneId.takeIf(::isSafeZoneId) ?: "UTC"
        val zoneFile = File(rootfs, "usr/share/zoneinfo/$cleanId")
        if (zoneFile.isFile) return Resolution(cleanId, "/usr/share/zoneinfo/$cleanId")

        val seconds = offsetMillis / 1000
        if (seconds % 3600 == 0) {
            val hours = seconds / 3600
            val name = when {
                hours == 0 -> "Etc/GMT"
                hours > 0 -> "Etc/GMT-$hours"
                else -> "Etc/GMT+${-hours}"
            }
            if (File(rootfs, "usr/share/zoneinfo/$name").isFile) {
                return Resolution(cleanId, "/usr/share/zoneinfo/$name")
            }
        }
        return Resolution(cleanId, null)
    }

    fun sync(rootfs: File, zone: TimeZone = TimeZone.getDefault()) {
        if (!rootfs.isDirectory) return
        val resolution = resolve(rootfs, zone.id, zone.getOffset(System.currentTimeMillis()))
        val localtime = File(rootfs, "etc/localtime").toPath()
        try {
            // Never leave a former zone in place when the new one needs the
            // TZ-only fallback.
            Files.deleteIfExists(localtime)
            if (resolution.localtimeTarget != null) {
                localtime.parent?.let(Files::createDirectories)
                Files.createSymbolicLink(localtime, File(resolution.localtimeTarget).toPath())
            }
            File(rootfs, "etc/timezone").apply {
                parentFile?.mkdirs()
                writeText("${resolution.zoneId}\n")
            }
        } catch (_: Throwable) {
            // A read-only or interrupted rootfs must not prevent a shell from
            // starting; TZ is still supplied through the clean environment.
        }
    }

    private fun isSafeZoneId(id: String): Boolean =
        id.matches(Regex("[A-Za-z0-9_+\\-/]+")) && !id.contains("..")
}
