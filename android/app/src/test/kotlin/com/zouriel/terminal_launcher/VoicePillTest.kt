package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VoicePillTest {
    private class FakeWindow(private val accept: Boolean = true) : PillWindow {
        var added = 0
        var removed = 0
        val rendered = mutableListOf<VoicePillState>()
        val screen = mutableListOf<Boolean>()
        override fun add(): Boolean {
            added++
            return accept
        }
        override fun remove() {
            removed++
        }
        override fun render(state: VoicePillState) {
            rendered.add(state)
        }
        override fun setScreenOn(on: Boolean) {
            screen.add(on)
        }
    }

    private val live = VoicePillState.from(mapOf("on" to true, "phase" to "listening", "tone" to 0xff36d6ffL))

    private fun controller(permitted: () -> Boolean = { true }, accept: Boolean = true): Triple<VoicePillController, MutableList<FakeWindow>, MutableList<Boolean>> {
        val windows = mutableListOf<FakeWindow>()
        val showing = mutableListOf<Boolean>()
        val c = VoicePillController(
            newWindow = { FakeWindow(accept).also { windows.add(it) } },
            permitted = permitted,
            onShowing = { showing.add(it) },
        )
        return Triple(c, windows, showing)
    }

    @Test
    fun stateFromFlutterMapWithDefaults() {
        val s = VoicePillState.from(
            mapOf("on" to true, "phase" to "speaking", "muted" to true, "working" to false, "tone" to 0xffa86bffL, "surface" to 1, "text" to 2, "subtle" to 3),
        )
        assertTrue(s.on)
        assertEquals("speaking", s.phase)
        assertEquals("muted", s.label)
        assertFalse("muted doesn't move", s.animates)
        assertEquals(0xffa86bff.toInt(), s.tone)
        assertEquals(VoicePillState.OFF, VoicePillState.from(null))
        assertEquals("listening", VoicePillState.from(mapOf("on" to true, "phase" to "")).phase)
        assertEquals("working", VoicePillState.from(mapOf("on" to true, "phase" to "thinking", "working" to true)).label)
    }

    @Test
    fun stopAvailabilityIncludesBusyWorkingAndRunActivities() {
        assertTrue(VoicePillState.from(mapOf("on" to true, "busy" to true)).canStop)
        assertTrue(VoicePillState.from(mapOf("on" to true, "working" to true)).canStop)
        for (activity in listOf("thinking", "running", "reading", "editing", "copying", "web", "subAgent")) {
            assertTrue(activity, VoicePillState.from(mapOf("on" to true, "activity" to activity)).canStop)
        }
        assertFalse(VoicePillState.from(mapOf("on" to true, "activity" to "done")).canStop)
    }

    @Test
    fun showsOnlyWithVoiceOnPermissionAndLauncherBehind() {
        assertTrue(VoicePillRules.shouldShow(live, permitted = true, launcherInFront = false))
        assertFalse(VoicePillRules.shouldShow(live, permitted = true, launcherInFront = true))
        assertFalse(VoicePillRules.shouldShow(live, permitted = false, launcherInFront = false))
        assertFalse(VoicePillRules.shouldShow(live.copy(on = false), permitted = true, launcherInFront = false))
        assertFalse(VoicePillRules.shouldShow(null, permitted = true, launcherInFront = false))
    }

    @Test
    fun dropNearAnEdgeTucksOtherwiseStaysOnScreen() {
        val screen = 1080
        val w = 300
        val slop = 60
        assertEquals(PillMode.TUCKED_LEFT to 0, VoicePillRules.settle(40, w, screen, slop))
        assertEquals(PillMode.TUCKED_RIGHT to screen, VoicePillRules.settle(screen - w - 10, w, screen, slop))
        assertEquals(PillMode.PILL to 400, VoicePillRules.settle(400, w, screen, slop))
        assertEquals(PillMode.TUCKED_LEFT to 0, VoicePillRules.settle(-100, w, screen, slop))
    }

    @Test
    fun holdToEndCountsThreeTwoOneThenEnds() {
        assertEquals(3, VoicePillRules.endingIn(0))
        assertEquals(3, VoicePillRules.endingIn(999))
        assertEquals(2, VoicePillRules.endingIn(1000))
        assertEquals(1, VoicePillRules.endingIn(2999))
        assertNull(VoicePillRules.endingIn(3000))
    }

    /**
     * Android's launcher-screen callbacks as [VoicePill] passes them on: a stop
     * reads the screen state first, then reports the stop.
     */
    private class Screens(val c: VoicePillController) {
        fun start(id: Int) = c.launcherStarted(id)
        fun stop(id: Int, screenUsable: Boolean = true, recreating: Boolean = false) {
            c.setScreenOn(screenUsable)
            c.launcherStopped(id, recreating)
        }
        fun destroy(id: Int) = c.launcherDestroyed(id)
    }

    private val home = 1
    private val second = 2

    @Test
    fun windowLifecycleNoLeaksAcrossBackgroundingAndEnd() {
        val (c, windows, showing) = controller()
        val a = Screens(c)
        a.start(home)
        // Voice on with the launcher in front: nothing over other apps.
        c.update(live)
        assertTrue(windows.isEmpty())
        // Another app comes up: one window.
        a.stop(home)
        assertEquals(1, windows.size)
        assertEquals(1, windows[0].added)
        assertEquals(listOf(true), showing)
        // State changes re-render the same window (no second one).
        c.update(live.copy(muted = true))
        c.update(live.copy(phase = "speaking"))
        assertEquals(1, windows.size)
        assertEquals(3, windows[0].rendered.size)
        assertTrue(windows[0].rendered[1].muted)
        // Launcher back: removed, once.
        a.start(home)
        assertEquals(1, windows[0].removed)
        assertFalse(c.showing)
        // Behind again 20 times: never more than one window alive.
        repeat(20) {
            a.stop(home)
            a.start(home)
        }
        assertEquals(21, windows.size)
        assertTrue(windows.all { it.added == 1 && it.removed == 1 })
        // Voice ends while behind another app: the window goes.
        a.stop(home)
        c.update(live.copy(on = false))
        assertFalse(c.showing)
        assertEquals(1, windows.last().removed)
        // clear() with nothing showing is harmless.
        c.clear()
        assertEquals(1, windows.last().removed)
        assertEquals(showing.count { it }, showing.count { !it })
    }

    @Test
    fun clearRemovesTheWindowAndForgetsTheState() {
        val (c, windows, _) = controller()
        val a = Screens(c)
        a.start(home)
        a.stop(home)
        c.update(live)
        assertTrue(c.showing)
        c.clear()
        assertFalse(c.showing)
        assertEquals(1, windows.single().removed)
        assertNull(c.state)
        // Launcher in front and back again: nothing comes back after an end.
        a.start(home)
        a.stop(home)
        assertEquals(1, windows.size)
    }

    @Test
    fun noPermissionNoWindowAndARefusedAddIsNotKept() {
        var allowed = false
        val (c, windows, showing) = controller(permitted = { allowed })
        c.launcherStarted(home)
        c.launcherStopped(home)
        c.update(live)
        assertTrue(windows.isEmpty())
        allowed = true
        c.sync()
        assertEquals(1, windows.size)
        // Permission taken away while showing: removed on the next update.
        allowed = false
        c.update(live.copy(phase = "thinking"))
        assertEquals(1, windows[0].removed)
        assertEquals(listOf(true, false), showing)

        val (refusing, tried, shown) = controller(accept = false)
        refusing.launcherStarted(home)
        refusing.launcherStopped(home)
        refusing.update(live)
        assertFalse(refusing.showing)
        assertEquals(1, tried.size)
        assertTrue("never reported showing", shown.isEmpty())
    }

    @Test
    fun noWindowWhileTheScreenIsOffOrLocked() {
        val (c, windows, showing) = controller()
        val a = Screens(c)
        a.start(home)
        c.update(live)
        // The launcher stops because the screen went off: nothing is added.
        a.stop(home, screenUsable = false)
        assertTrue(windows.isEmpty())
        assertFalse(c.showing)
        // Unlocked into another app (the settle runnable fires, no launcher start): the pill comes.
        c.setScreenOn(true)
        assertEquals(1, windows.size)
        assertTrue(c.showing)
        // Screen off over that app: the window goes, and comes back on unlock.
        c.setScreenOn(false)
        assertFalse(c.showing)
        assertEquals(1, windows[0].removed)
        c.setScreenOn(true)
        assertEquals(2, windows.size)
        assertEquals(listOf(true, false, true), showing)
        // Unlocked straight into the launcher: it starts before the settle runnable.
        c.setScreenOn(false)
        a.start(home)
        c.setScreenOn(true)
        assertFalse(c.showing)
        assertEquals(2, windows.size)
        assertFalse(VoicePillRules.shouldShow(live, permitted = true, launcherInFront = false, screenOn = false))
    }

    // The launcher's screen is a Home activity (singleTop, its own task, one
    // shared engine). Android runs two of them at times, and a new one starts
    // before the old one stops. These replay those callback orders.

    @Test
    fun aSecondLauncherScreenStartingBeforeTheFirstStopsKeepsThePillAway() {
        val (c, windows, _) = controller()
        val a = Screens(c)
        a.start(home)
        c.update(live)
        // The voice button starts a launcher screen in a task of its own: it
        // starts, then the one it covers stops.
        a.start(second)
        a.stop(home)
        assertTrue("launcher still in front", c.launcherInFront)
        assertTrue("no pill over the launcher", windows.isEmpty())
        // Home pressed: the Home task's screen starts, then the other stops.
        a.start(home)
        a.stop(second)
        assertTrue(windows.isEmpty())
        // Only when every launcher screen is behind another app does the pill come.
        a.stop(home)
        assertEquals(1, windows.size)
        assertTrue(c.showing)
        // Back to the launcher through the other task: it goes.
        a.start(second)
        assertFalse(c.showing)
        // The other task's screen is destroyed while home shows: still no pill.
        a.start(home)
        a.stop(second)
        a.destroy(second)
        assertFalse(c.showing)
        assertEquals(1, windows.size)
    }

    @Test
    fun aRebuiltLauncherScreenNeverFlashesThePill() {
        val (c, windows, _) = controller()
        val a = Screens(c)
        a.start(home)
        c.update(live)
        // A config change the screen doesn't handle: stop (changing
        // configurations), destroy, then the new screen starts.
        a.stop(home, recreating = true)
        a.destroy(home)
        assertTrue(windows.isEmpty())
        a.start(second)
        assertTrue("no window added at any point", windows.isEmpty())
        // A rebuild that never finishes stops holding the pill back.
        a.stop(second, recreating = true)
        assertTrue(windows.isEmpty())
        c.recreateTimedOut()
        assertEquals(1, windows.size)
        c.recreateTimedOut()
        assertEquals(1, windows.size)
    }

    @Test
    fun screenOffAndUnlockWithTheLauncherInFrontAddNothing() {
        val (c, windows, _) = controller()
        val a = Screens(c)
        a.start(home)
        c.update(live)
        // Screen off: the launcher stops with the screen unusable.
        c.setScreenOn(false)
        a.stop(home, screenUsable = false)
        // Unlock: the launcher starts, then the settle runnable reports the screen usable.
        a.start(home)
        c.setScreenOn(true)
        assertTrue(windows.isEmpty())
        // Two launcher screens and a screen-off in between: still nothing.
        a.start(second)
        c.setScreenOn(false)
        a.stop(home, screenUsable = false)
        a.start(home)
        a.stop(second, screenUsable = false)
        c.setScreenOn(true)
        assertTrue(windows.isEmpty())
        // Unlocking into another app (every launcher screen stopped): the pill comes.
        c.setScreenOn(false)
        a.stop(home, screenUsable = false)
        c.setScreenOn(true)
        assertEquals(1, windows.size)
    }

    @Test
    fun overlayPermissionRoundTripShowsOnlyOverOtherApps() {
        var allowed = false
        val (c, windows, _) = controller(permitted = { allowed })
        val a = Screens(c)
        a.start(home)
        c.update(live)
        // Settings comes up to grant "display over other apps": no permission yet.
        a.stop(home)
        assertTrue(windows.isEmpty())
        allowed = true
        // Back to the launcher: it starts; Flutter re-sends the state.
        a.start(home)
        c.update(live)
        assertTrue(windows.isEmpty())
        // Another app: now it shows.
        a.stop(home)
        assertEquals(1, windows.size)
    }

    @Test
    fun theAgentsActivityComesWithTheVoiceState() {
        val s = VoicePillState.from(
            mapOf(
                "on" to true,
                "phase" to "thinking",
                "activity" to "needsYou",
                "activityTitle" to "needs you",
                "activityDetail" to "Send it now?",
                // Flutter sends ARGB above 2^31 as a Long.
                "activityTone" to 0xffffc861L,
            ),
        )
        assertTrue(s.hasActivity)
        assertEquals("needsYou", s.activity)
        assertEquals("needs you", s.activityTitle)
        assertEquals("Send it now?", s.activityDetail)
        assertEquals(0xffffc861.toInt(), s.activityTone)
        // An older launcher (or no run yet): no activity, nothing breaks.
        val none = VoicePillState.from(mapOf("on" to true, "phase" to "listening", "activity" to "", "activityTitle" to ""))
        assertFalse(none.hasActivity)
        assertEquals("", none.activityDetail)
        assertEquals(0, none.activityTone)
        assertFalse(VoicePillState.from(mapOf("on" to true)).hasActivity)
    }

    @Test
    fun figmaAuroraPalettesAndThemeTokensMatchSpec() {
        fun phase(name: String, muted: Boolean = false, working: Boolean = false) =
            VoicePillRules.aurora(VoicePillState.from(mapOf("on" to true, "phase" to name, "muted" to muted, "working" to working)))

        assertEquals(VoiceAurora(0xff9fb4ff.toInt(), 0xffe2e8ff.toInt(), 0xff7d8cff.toInt(), 0xff9fb4ff.toInt()), phase("connecting"))
        assertEquals(VoiceAurora(0xff36d6ff.toInt(), 0xff3ef0c8.toInt(), 0xff5b7cff.toInt(), 0xff36d6ff.toInt()), phase("listening"))
        assertEquals(VoiceAurora(0xff2ee6b0.toInt(), 0xff36d6ff.toInt(), 0xff7effd4.toInt(), 0xff2ee6b0.toInt()), phase("hearing"))
        assertEquals(VoiceAurora(0xff7c9cff.toInt(), 0xffb48cff.toInt(), 0xff4fd1ff.toInt(), 0xff7c9cff.toInt()), phase("thinking"))
        assertEquals(VoiceAurora(0xffa86bff.toInt(), 0xffff6bd5.toInt(), 0xff6b8cff.toInt(), 0xffa86bff.toInt()), phase("speaking"))
        assertEquals(VoiceAurora(0xffffb547.toInt(), 0xffff7a45.toInt(), 0xffffd36b.toInt(), 0xffffb547.toInt()), phase("thinking", working = true))
        assertEquals(0xffff8e8e.toInt(), phase("listening", muted = true).border)

        val cocoa = VoicePillState.from(mapOf("on" to true, "surface" to 0xff2f231dL))
        assertEquals(0xff271c17.toInt(), cocoa.cardSurface)
        assertEquals(0xff1f1612.toInt(), cocoa.bg)

        val midnight = VoicePillState.from(mapOf("on" to true, "surface" to 0xff1b1f27L))
        assertEquals(0xff14171d.toInt(), midnight.cardSurface)
        assertEquals(0xff101218.toInt(), midnight.bg)

        val graphite = VoicePillState.from(mapOf("on" to true, "surface" to 0xff2c2c2eL))
        assertEquals(0xff1c1c1e.toInt(), graphite.cardSurface)
        assertEquals(0xff121212.toInt(), graphite.bg)
    }
}
