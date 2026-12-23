package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pill that comes up by itself while a request typed at home (voice off) runs with another app in front. */
class AutoPillTest {
    private val running = VoicePillState.from(
        mapOf("on" to false, "auto" to true, "phase" to "off", "working" to true, "activity" to "running", "activityTitle" to "$ sleep 5", "activityDetail" to "bash"),
    )
    private val done = running.copy(working = false, activity = "done", activityTitle = "done", activityDetail = "It is open.")

    private class FakeWindow : PillWindow {
        var removed = 0
        override fun add() = true
        override fun remove() { removed++ }
        override fun render(state: VoicePillState) {}
        override fun setScreenOn(on: Boolean) {}
    }

    private fun controller(permitted: Boolean = true): Pair<VoicePillController, MutableList<FakeWindow>> {
        val windows = mutableListOf<FakeWindow>()
        return VoicePillController(newWindow = { FakeWindow().also { windows += it } }, permitted = { permitted }) to windows
    }

    @Test
    fun shownOnlyOverAnotherAppWithTheScreenOnAndThePermission() {
        fun show(permitted: Boolean = true, inFront: Boolean = false, screenOn: Boolean = true) =
            VoicePillRules.shouldShow(running, permitted, inFront, screenOn)
        assertTrue(show())
        assertFalse(show(inFront = true))
        assertFalse(show(permitted = false))
        assertFalse(show(screenOn = false))
        assertFalse(VoicePillRules.shouldShow(running.copy(auto = false), permitted = true, launcherInFront = false))
    }

    @Test
    fun theStateSaysWhatItIs() {
        assertTrue(running.byItself && running.idle && running.animates)
        assertEquals("working", running.label)
        assertFalse("done is still", done.animates)
        // Summoned, or voice on: those pills as ever.
        assertFalse(running.copy(ready = true).byItself)
        assertTrue("summoned at work: the same moving pill", running.copy(ready = true).animates)
        assertFalse(running.copy(on = true).byItself)
        assertFalse(running.copy(on = true).idle)
    }

    @Test
    fun comesUpAsTheLauncherLeavesAndHidesWhenItIsBack() {
        val (c, windows) = controller()
        c.launcherStarted(1)
        c.update(running)
        assertTrue("not over home", windows.isEmpty())
        c.launcherStopped(1)
        assertTrue(c.showing)
        c.launcherStarted(1)
        assertFalse(c.showing)
        c.launcherStopped(1)
        assertTrue("still running: back again", c.showing)
        c.update(done.copy(auto = false))
        assertFalse(c.showing)
    }

    @Test
    fun putAwayItGoesAtOnce() {
        val (c, windows) = controller()
        c.launcherStopped(1)
        c.update(running)
        c.dismissReady()
        assertFalse(c.showing)
        assertEquals(1, windows.single().removed)
    }

    @Test
    fun voiceEndingLeavesARunningRequestsPill() {
        val (c, _) = controller()
        c.launcherStopped(1)
        c.update(running)
        c.voiceEnded()
        assertTrue(c.showing)
        c.update(running.copy(on = true, auto = false))
        c.voiceEnded()
        assertFalse(c.showing)
    }

    @Test
    fun whereTheAnswerGoes() {
        fun route(inFront: Boolean = false, usable: Boolean = true, permitted: Boolean = true, card: Boolean = false, notify: Boolean = true) =
            VoicePillRules.answerRoute(inFront, usable, permitted, card, notify)
        assertEquals(AnswerRoute.CARD, route())
        assertEquals(AnswerRoute.BUSY, route(card = true))
        assertEquals(AnswerRoute.NOTIFY, route(permitted = false))
        assertEquals(AnswerRoute.WAIT, route(permitted = false, notify = false))
        assertEquals("home shows it", AnswerRoute.WAIT, route(inFront = true, permitted = false))
        assertEquals("locked", AnswerRoute.WAIT, route(usable = false))
        assertEquals(listOf("shown", "busy", "notified", "waits"), AnswerRoute.entries.map { it.word })
    }

    @Test
    fun theClosedPillSaysWorkingAndTheStep() {
        val h = 27.5f
        fun lines(s: VoicePillState) = PillLayout.stepLines(s, 1f, h).map { it.text }
        assertEquals(listOf("working…", "$ sleep 5"), lines(running))
        assertEquals(listOf("working…", "reading notes.txt"), lines(running.copy(activity = "reading", activityTitle = "reading", activityDetail = "notes.txt")))
        assertEquals(listOf("done"), lines(done))
        PillLayout.stepLines(running, 1f, h).forEach { assertTrue(it.baseline < h) }
    }

    @Test
    fun voiceAndTheSummonedPillShowTheSameStep() {
        val h = 27.5f
        fun lines(s: VoicePillState) = PillLayout.stepLines(s, 1f, h)
        val typed = running.copy(activityTone = 0xffffb547.toInt())
        for (phase in listOf("thinking", "listening")) {
            val voice = typed.copy(on = true, auto = false, phase = phase)
            assertEquals(phase, lines(typed), lines(voice))
            assertEquals(phase, VoicePillRules.border(typed), VoicePillRules.border(voice))
            assertTrue(voice.atWork && voice.animates && !voice.showsWave)
        }
        val summoned = typed.copy(ready = true, auto = false)
        assertEquals(lines(typed), lines(summoned))
        assertEquals(VoicePillRules.border(typed), VoicePillRules.border(summoned))
    }

    @Test
    fun voiceShowsItsStateOverTheWaveWhenNotAtWork() {
        val h = 27.5f
        val voice = running.copy(on = true, auto = false)
        fun lines(s: VoicePillState) = PillLayout.stepLines(s, 1f, h).map { it.text }
        // The user speaking and the spoken answer show as themselves (Flutter doesn't call those working).
        val talking = voice.copy(working = false)
        assertEquals(listOf("you're speaking"), lines(talking.copy(phase = "hearing")))
        assertEquals(listOf("speaking"), lines(talking.copy(phase = "speaking")))
        assertTrue(talking.copy(phase = "speaking").showsWave)
        // The last run's activity is kept: it isn't work.
        val quiet = voice.copy(phase = "listening", working = false)
        assertEquals(listOf("listening"), lines(quiet))
        assertEquals(listOf("muted"), lines(quiet.copy(muted = true)))
        assertFalse(quiet.copy(muted = true).animates)
        assertEquals(listOf("working… muted", "$ sleep 5"), lines(voice.copy(phase = "thinking", muted = true)))
        // At work with nothing newer to say than the last run's end.
        val after = voice.copy(activity = "done", activityTitle = "done")
        assertEquals(listOf("working…", "helper working"), lines(after.copy(phase = "listening")))
        assertEquals(listOf("working…", "thinking"), lines(after.copy(phase = "thinking", working = false)))
        assertEquals(listOf("agent ready"), lines(done.copy(ready = true, auto = false)))
    }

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

    /** Drags the closed pill by the [steps] (dy each, px) and lets go. */
    private fun drag(swipesAway: Boolean, vararg steps: Int): List<String> {
        val fx = Fx()
        val ui = PillInteraction(PillPlacement(PillSizes.of(2f), 1000, 2000), { 0L }, fx, swipesAway = { swipesAway })
        ui.dragStart()
        steps.forEach { ui.dragBy(0, it) }
        ui.dragEnd(PillMode.PILL)
        return fx.events
    }

    @Test
    fun swipedUpOffTheTopItGoes() {
        // It rests 24 px below the top; 32 px past it is far enough.
        assertEquals(listOf(VoicePillEvents.DISMISS), drag(true, -20, -20, -20))
        assertEquals("only moved to the top", emptyList<String>(), drag(true, -24))
        assertEquals("pulled back down", emptyList<String>(), drag(true, -60, 10))
        assertEquals("moved down", emptyList<String>(), drag(true, 300))
        assertEquals("the voice pill stays", emptyList<String>(), drag(false, -20, -20, -20))
    }
}
