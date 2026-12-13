package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The over-app cards' fonts are the files home draws with, from the Flutter assets in the APK. */
class LauncherFontsTest {
    @Test
    fun defaultFontIsZourielUiJetBrainsMonoWithItsBoldFile() {
        val (regular, bold) = LauncherFonts.assets("jetbrains")
        assertEquals("flutter_assets/packages/zouriel_ui/fonts/JetBrainsMono-Regular.ttf", regular)
        assertEquals("flutter_assets/packages/zouriel_ui/fonts/JetBrainsMono-Bold.ttf", bold)
        // An unknown setting is home's default too.
        assertEquals(LauncherFonts.assets("jetbrains"), LauncherFonts.assets("nonsense"))
    }

    @Test
    fun otherLauncherFontsComeFromTheAppsOwnAssets() {
        assertEquals("flutter_assets/assets/fonts/SpaceMono-Regular.ttf", LauncherFonts.assets("space").first)
        assertEquals("flutter_assets/assets/fonts/IBMPlexMono-Regular.ttf", LauncherFonts.assets("plex").first)
        assertEquals("flutter_assets/assets/fonts/FiraCode-Regular.ttf", LauncherFonts.assets("fira").first)
        assertEquals("flutter_assets/assets/fonts/VT323-Regular.ttf", LauncherFonts.assets("vt323").first)
        // No bold file: emboldened from the regular, as Flutter does.
        assertNull(LauncherFonts.assets("space").second)
    }
}
