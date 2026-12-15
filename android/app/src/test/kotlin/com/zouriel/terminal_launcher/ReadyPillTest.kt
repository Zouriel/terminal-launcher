package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The side button's long press: voice with the screen off or locked, the
 * ready pill (voice off, a field and the mic) with it on and unlocked; and
 * the ready pill behaving as the voice pill does, with its own mic and close.
 */
class ReadyPillTest {
    private fun press(
        voiceOn: Boolean = false,
        screenOn: Boolean = true,
        locked: Boolean = false,
        launcherInFront: Boolean = false,
        engineListening: Boolean = true,
        canDraw: Boolean = true,
    ) = VoicePillRules.assistPress(voiceOn, screenOn, locked, launcherInFront, engineListening, canDraw)

    @Test
    fun screenOffOrLockedTurnsVoiceOnAsBefore() {
        assertEquals(AssistPress.VOICE, press(screenOn = false))
        assertEquals(AssistPress.VOICE, press(locked = true))
        assertEquals(AssistPress.VOICE, press(screenOn = false, locked = true))
        assertEquals(AssistPress.VOICE, press(screenOn = false, launcherInFront = true))
        assertEquals(AssistPress.VOICE, press(locked = true, launcherInFront = true))
    }

    @Test
    fun screenOnAndUnlockedSummonsTheReadyPillOrTheHomeBar() {
        assertEquals(AssistPress.READY_PILL, press())
        assertEquals(AssistPress.READY_HOME, press(launcherInFront = true))
        // Home needs no overlay permission.
        assertEquals(AssistPress.READY_HOME, press(launcherInFront = true, canDraw = false))
    }

    @Test
    fun voiceAlreadyOnStaysTheToggleOff() {
        assertEquals(AssistPress.VOICE, press(voiceOn = true))
        assertEquals(AssistPress.VOICE, press(voiceOn = true, launcherInFront = true))
    }

    @Test
    fun withNobodyToAnswerOrNoOverlayTheButtonStaysVoice() {
        assertEquals(AssistPress.VOICE, press(engineListening = false))
        assertEquals(AssistPress.VOICE, press(engineListening = false, launcherInFront = true))
        assertEquals(AssistPress.VOICE, press(canDraw = false))
    }

    @Test
    fun aPressThatWokeTheScreenCountsAsScreenOff() {
        assertFalse(VoicePillRules.screenOnForPress(interactive = false, sinceScreenOnMs = 60_000))
        assertFalse(VoicePillRules.screenOnForPress(interactive = true, sinceScreenOnMs = 0))
        assertFalse(VoicePillRules.screenOnForPress(interactive = true, sinceScreenOnMs = VoicePillRules.WAKE_GRACE_MS - 1))
        assertTrue(VoicePillRules.screenOnForPress(interactive = true, sinceScreenOnMs = VoicePillRules.WAKE_GRACE_MS))
        assertTrue("never seen off: on", VoicePillRules.screenOnForPress(interactive = true, sinceScreenOnMs = null))
    }

    private val ready = VoicePillState.from(mapOf("on" to false, "ready" to true, "phase" to "off"))

    @Test
    fun readyStateFromFlutter() {
        assertTrue(ready.ready)
        assertTrue(ready.idle)
        assertEquals("ready", ready.label)
        assertFalse(ready.animates)
        // Voice on wins: the voice pill as ever.
        val voice = VoicePillState.from(mapOf("on" to true, "ready" to true))
        assertFalse(voice.idle)
        assertFalse(VoicePillState.from(mapOf("on" to true)).ready)
    }

    @Test
    fun shouldShowWithTheReadyState() {
        assertTrue(VoicePillRules.shouldShow(ready, permitted = true, launcherInFront = false))
        assertFalse(VoicePillRules.shouldShow(ready, permitted = true, launcherInFront = true))
        assertFalse(VoicePillRules.shouldShow(ready, permitted = false, launcherInFront = false))
        assertFalse(VoicePillRules.shouldShow(ready, permitted = true, launcherInFront = false, screenOn = false))
        assertFalse(VoicePillRules.shouldShow(ready.copy(ready = false), permitted = true, launcherInFront = false))
    }

    @Test
    fun outsideTapPutsTheIdleReadyPillAwayButOnlyClosesItWhileTheAgentWorks() {
        assertTrue(VoicePillRules.readyDismisses(ready))
        assertFalse(VoicePillRules.readyDismisses(ready.copy(busy = true)))
        assertFalse(VoicePillRules.readyDismisses(ready.copy(activity = "running")))
        assertTrue(VoicePillRules.readyDismisses(ready.copy(activity = "done")))
        assertFalse("voice on is never dismissed this way", VoicePillRules.readyDismisses(ready.copy(on = true)))
    }

    @Test
    fun typedRequestEvent() {
        assertEquals("voicePill:send:open the settings", VoicePillEvents.send("  open the settings "))
        assertNull(VoicePillEvents.send("   "))
    }

    private class FakeWindow : PillWindow {
        var added = 0
        var removed = 0
        val rendered = mutableListOf<VoicePillState>()
        override fun add(): Boolean {
            added++
            return true
        }
        override fun remove() {
            removed++
        }
        override fun render(state: VoicePillState) {
            rendered.add(state)
        }
        override fun setScreenOn(on: Boolean) {}
    }

    @Test
    fun controllerShowsTheReadyPillAndDismissTakesItDownAtOnce() {
        val windows = mutableListOf<FakeWindow>()
        val c = VoicePillController(newWindow = { FakeWindow().also { windows += it } }, permitted = { true })
        c.launcherStopped(1)
        c.update(ready)
        assertTrue(c.showing)
        assertEquals(1, windows.single().added)
        // Voice comes on from the mic: the same window, now the voice pill.
        c.update(ready.copy(on = true, ready = false, phase = "listening"))
        assertTrue(c.showing)
        assertEquals(1, windows.size)
        assertFalse(windows.single().rendered.last().idle)
        // Back to ready, then put away.
        c.update(ready)
        c.dismissReady()
        assertFalse(c.showing)
        assertEquals(1, windows.single().removed)
        // Launcher in front: never over it.
        c.update(ready)
        c.launcherStarted(2)
        assertFalse(c.showing)
    }

    // The ready card's controls: mic and close where mute and end are, no camera, stop where the camera is.

    private class Fx : PillEffects {
        val events = mutableListOf<String>()
        override fun changed() {}
        override fun moved() {}
        override fun runFrames() {}
        override fun emit(event: String) { events += event }
        override fun hold(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() {}
    }

    private fun openReady(canStop: Boolean = false, dismissible: Boolean = true): Triple<PillInteraction, PillGesture, Fx> {
        val fx = Fx()
        val placement = PillPlacement(PillSizes.of(2.625f), 1080, 2274)
        val ui = PillInteraction(placement, { 0L }, fx, canStop = { canStop }, ready = { true }, dismissible = { dismissible })
        ui.open()
        ui.motion.snap()
        return Triple(ui, PillGesture(20f, ui), fx)
    }

    private fun tap(g: PillGesture, x: Float, y: Float) {
        g.onTouch(PillTouch.DOWN, x, y, x, y)
        g.onTouch(PillTouch.UP, x, y, x, y)
    }

    @Test
    fun readyCardMicStartsVoiceAndCloseDismisses() {
        val (ui, gesture, fx) = openReady()
        val c = PillLayout.controls(ui.placement.open, ui.placement.sizes)
        assertEquals(PillTarget.MIC, ui.target(c.mute.centerX, c.mute.centerY))
        assertEquals(PillTarget.CLOSE, ui.target(c.end.centerX, c.end.centerY))
        // No camera on the ready card: that spot is the card (or the field over it).
        assertEquals(PillTarget.CARD, ui.target(c.camera.centerX, c.camera.centerY))
        tap(gesture, c.mute.centerX, c.mute.centerY)
        assertEquals(listOf(VoicePillEvents.VOICE), fx.events)
        tap(gesture, c.end.centerX, c.end.centerY)
        assertEquals(listOf(VoicePillEvents.VOICE, VoicePillEvents.DISMISS), fx.events)
    }

    @Test
    fun readyCardStopSitsWhereTheCameraIsWhileTheAgentWorks() {
        val (ui, gesture, fx) = openReady(canStop = true)
        val c = PillLayout.controls(ui.placement.open, ui.placement.sizes)
        assertEquals(PillTarget.STOP, ui.target(c.camera.centerX, c.camera.centerY))
        tap(gesture, c.camera.centerX, c.camera.centerY)
        assertEquals(listOf("voicePill:stop"), fx.events)
    }

    @Test
    fun outsideTapDismissesTheIdleReadyPillOrOnlyClosesIt() {
        val (_, gesture, fx) = openReady(dismissible = true)
        gesture.onTouch(PillTouch.OUTSIDE, 0f, 0f, 0f, 0f)
        assertEquals(listOf(VoicePillEvents.DISMISS), fx.events)

        val (ui2, gesture2, fx2) = openReady(dismissible = false)
        gesture2.onTouch(PillTouch.OUTSIDE, 0f, 0f, 0f, 0f)
        assertTrue(fx2.events.isEmpty())
        assertEquals(0.0, ui2.motion.target, 0.0)
    }

    @Test
    fun readyFieldSitsLeftOfTheMicOrTheStop() {
        val (ui, _, _) = openReady()
        val s = ui.placement.sizes
        val c = PillLayout.controls(ui.placement.open, s)
        val card = ui.placement.open.card(s)
        val f = PillLayout.readyField(c, s, canStop = false)
        assertTrue(f.left >= card.left)
        assertTrue(f.right <= c.mute.left + s.dp(2f) + 0.01f)
        assertEquals(c.mute.centerY, (f.top + f.bottom) / 2f, 0.01f)
        val withStop = PillLayout.readyField(c, s, canStop = true)
        assertTrue(withStop.right < f.right)
        assertTrue(withStop.right <= c.camera.left + s.dp(2f) + 0.01f)
        // Lines above and below it, within the card.
        val lines = PillLayout.readyLines(c, s, ready)
        assertEquals("agent ready", lines[0].text)
        assertTrue(lines[0].baseline < f.top)
        assertTrue(lines[1].baseline > f.bottom && lines[1].baseline < card.bottom)
    }

    @Test
    fun voicePillOutsideTapStillOnlyCloses() {
        val fx = Fx()
        val placement = PillPlacement(PillSizes.of(2.625f), 1080, 2274)
        val ui = PillInteraction(placement, { 0L }, fx)
        ui.open()
        ui.motion.snap()
        // Its buttons are still mute and end.
        val c = PillLayout.controls(placement.open, placement.sizes)
        assertEquals(PillTarget.MUTE, ui.target(c.mute.centerX, c.mute.centerY))
        assertEquals(PillTarget.END, ui.target(c.end.centerX, c.end.centerY))
        PillGesture(20f, ui).onTouch(PillTouch.OUTSIDE, 0f, 0f, 0f, 0f)
        assertTrue(fx.events.isEmpty())
        assertEquals(0.0, ui.motion.target, 0.0)
    }
}
