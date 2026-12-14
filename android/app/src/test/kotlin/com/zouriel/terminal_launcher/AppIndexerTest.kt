package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppIndexerTest {

    @Test
    fun includesAppsOnlyLaunchableViaGetLaunchIntentForPackage() {
        val result = AppIndexer.collectLaunchableApps(
            selfPkg = "com.zouriel.terminal_launcher",
            launcherEntries = listOf(
                AppIndexer.RawAppEntry("com.example.clock", "Clock", ".ClockActivity"),
            ),
            launcherAppsEntries = emptyList(),
            extraCategoryEntries = emptyList(),
            installedPackages = listOf(
                "com.example.clock" to "Clock",
                "com.samsung.knox.securefolder" to "Secure Folder",
                "com.example.backgroundservice" to "Background Service",
            ),
            launchIntentForPackage = { pkg ->
                when (pkg) {
                    "com.samsung.knox.securefolder" -> "com.samsung.knox.securefolder.SwitcherActivity"
                    else -> null
                }
            },
        )

        val pkgs = result.map { it["package"] }
        assertEquals(listOf("com.example.clock", "com.samsung.knox.securefolder"), pkgs)
        val sf = result.first { it["package"] == "com.samsung.knox.securefolder" }
        assertEquals("Secure Folder", sf["label"])
        assertEquals("com.samsung.knox.securefolder.SwitcherActivity", sf["activity"])
    }

    @Test
    fun includesLauncherAppsAndExtraCategoriesAndDeduplicates() {
        val result = AppIndexer.collectLaunchableApps(
            selfPkg = "com.zouriel.terminal_launcher",
            launcherEntries = listOf(
                AppIndexer.RawAppEntry("com.zouriel.terminal_launcher", "Terminal Launcher", ".MainActivity"),
                AppIndexer.RawAppEntry("com.example.alpha", "Alpha Primary", ".Main"),
            ),
            launcherAppsEntries = listOf(
                AppIndexer.RawAppEntry("com.example.alpha", "Alpha Duplicate", ".Other"),
                AppIndexer.RawAppEntry("com.example.profileapp", "Work Mail", ".Mail"),
            ),
            extraCategoryEntries = listOf(
                AppIndexer.RawAppEntry("com.example.infoapp", "Info Utility", ".Info"),
            ),
            installedPackages = emptyList(),
            launchIntentForPackage = { null },
        )

        assertEquals(
            listOf("Alpha Primary", "Info Utility", "Work Mail"),
            result.map { it["label"] },
        )
        assertFalse(result.any { it["package"] == "com.zouriel.terminal_launcher" })
        assertTrue(result.any { it["package"] == "com.example.profileapp" })
        assertTrue(result.any { it["package"] == "com.example.infoapp" })
    }
}
