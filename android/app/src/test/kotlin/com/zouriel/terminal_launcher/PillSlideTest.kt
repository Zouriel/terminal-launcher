package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The over-app pill opens and closes in place: the pill (the window on top
 * that draws it) never moves, and the blob grows and shrinks centred on it,
 * for the ready pill (the side button's, voice off) and the voice pill.
 */
class PillSlideTest {
    private class Fx(var holding: () -> Boolean = { false }) : PillEffects {
        var changes = 0
        override fun changed() { changes++ }
        override fun moved() {}
        override fun runFrames() {}
        override fun emit(event: String) {}
        override fun hold(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() {}
        override fun holdShrink(): Boolean = holding()
    }

    // A 1080 x 2400 phone at 420 dpi less its status and navigation bars, as the emulator's.
    private val sizes = PillSizes.of(2.625f)
    private val screenW = 1080
    private val screenH = 2274

    private fun centreX(r: PillRect) = r.x + r.w / 2.0
    private fun centreX(b: PillBox, window: PillRect) = window.x + (b.left + b.right) / 2.0

    /** Opens, then closes, the pill on frames 16 ms apart; checks every frame. */
    private fun openAndClose(ready: Boolean, placement: PillPlacement = PillPlacement(sizes, screenW, screenH)) {
        var now = 0L
        val fx = Fx()
        val ui = PillInteraction(placement, { now }, fx, ready = { ready })
        val closed = placement.pillOnScreen()!!
        assertEquals(placement.window(), closed)

        ui.open()
        assertEquals(PillMode.OPEN, placement.mode)
        val o = placement.open
        // The pill doesn't move as the window grows around it.
        assertEquals(closed, placement.pillOnScreen())
        assertEquals(closed, o.pillOnScreen)
        // Centred on the pill: the window, its blob at every step, the full card.
        val centre = centreX(closed)
        assertEquals(centre, centreX(o.window), 1.0)
        var p = -1.0
        var frames = 0
        while (ui.frame()) {
            now += 16
            frames++
            assertEquals(closed, placement.pillOnScreen())
            if (ui.motion.progress > 0.0) assertEquals(centre, centreX(o.cardAt(sizes, ui.motion.progress), o.window), 1.0)
            p = maxOf(p, ui.motion.progress)
        }
        assertTrue("it opened on frames ($frames)", frames > 5 && p >= 1.0)
        assertEquals(centre, centreX(o.card(sizes), o.window), 1.0)
        // Its controls are laid out on that card too: the ready field, or mute and end.
        val c = PillLayout.controls(o, sizes)
        if (ready) {
            val f = PillLayout.readyField(c, sizes, canStop = false)
            assertTrue(f.left >= o.card(sizes).left && f.right <= o.card(sizes).right)
        }

        ui.close()
        while (ui.frame()) {
            now += 16
            assertEquals(PillMode.OPEN, placement.mode)
            assertEquals(closed, placement.pillOnScreen())
            if (ui.motion.progress > 0.0) assertEquals(centre, centreX(o.cardAt(sizes, ui.motion.progress), o.window), 1.0)
        }
        // Closed: back to the pill's own window, the same place.
        assertEquals(PillMode.PILL, placement.mode)
        assertEquals(closed, placement.window())
        assertEquals(closed, placement.pillOnScreen())
    }

    @Test
    fun readyPillOpensAndClosesCentredOnThePill() = openAndClose(ready = true)

    @Test
    fun voicePillOpensAndClosesCentredOnThePill() = openAndClose(ready = false)

    @Test
    fun theDefaultPillSitsTopCentreAndItsWindowGrowsEvenlyBothWays() {
        val placement = PillPlacement(sizes, screenW, screenH)
        val pill = placement.window()
        assertEquals(screenW / 2.0, centreX(pill), 1.0)
        placement.open()
        val o = placement.open
        assertEquals(BlobSide.CENTER, o.side)
        // The window's origin moves left by half the extra width: the jump the window on top hides.
        assertEquals((sizes.openW - sizes.pillW) / 2, pill.x - o.window.x)
        assertEquals(o.window.right - pill.right, pill.x - o.window.x)
        assertEquals(pill.y, o.window.y)
    }

    @Test
    fun aPillNearTheEdgeStillOpensWhereItIs() {
        for (x in listOf(0, 30, screenW - sizes.pillW - 30, screenW - sizes.pillW)) {
            val placement = PillPlacement(sizes, screenW, screenH)
            placement.dragStart()
            placement.dragBy(x - placement.pillX, 0)
            placement.dragEnd(PillMode.PILL)
            if (placement.mode != PillMode.PILL) continue
            val closed = placement.pillOnScreen()!!
            placement.open()
            assertEquals("pill at $x", closed, placement.pillOnScreen())
            placement.close()
            assertEquals("pill at $x", closed, placement.window())
        }
    }

    @Test
    fun noPillOnTopWhileTucked() {
        val placement = PillPlacement(sizes, screenW, screenH)
        placement.dragStart()
        placement.dragBy(-placement.pillX - sizes.pillW / 3, 0)
        placement.dragEnd(PillMode.PILL)
        assertEquals(PillMode.TUCKED_LEFT, placement.mode)
        assertNull(placement.pillOnScreen())
        placement.untuck()
        assertNotNull(placement.pillOnScreen())
    }

    @Test
    fun theWindowKeepsItsOpenSizeUntilItsBlankFrameHasShown() {
        var now = 0L
        var closedAt = 0L
        val fx = Fx()
        fx.holding = {
            if (closedAt == 0L) closedAt = now
            PillWindowRace.holdShrink(closedAt, now)
        }
        val placement = PillPlacement(sizes, screenW, screenH)
        val ui = PillInteraction(placement, { now }, fx)
        ui.open()
        while (ui.frame()) now += 16
        ui.close()
        var held = 0
        while (ui.frame()) {
            now += 16
            if (ui.motion.closed) {
                held++
                // Closed and drawing nothing, still the open window's size.
                assertEquals(PillMode.OPEN, placement.mode)
                assertEquals(placement.open.window, placement.window())
                assertFalse(PillWindowRace.drawsBlob(ui.motion.progress))
            }
        }
        assertTrue("held $held frames", held * 16 >= PillWindowRace.SETTLE_MS)
        assertEquals(PillMode.PILL, placement.mode)
    }

    @Test
    fun raceTimings() {
        assertFalse(PillWindowRace.settled(0L, 1_000L))
        assertFalse(PillWindowRace.settled(1_000L, 1_000L + PillWindowRace.SETTLE_MS - 1))
        assertTrue(PillWindowRace.settled(1_000L, 1_000L + PillWindowRace.SETTLE_MS))
        assertTrue(PillWindowRace.holdShrink(0L, 5_000L))
        assertTrue(PillWindowRace.holdShrink(5_000L, 5_000L + PillWindowRace.SETTLE_MS - 1))
        assertFalse(PillWindowRace.holdShrink(5_000L, 5_000L + PillWindowRace.SETTLE_MS))
        assertFalse(PillWindowRace.drawsBlob(0.0))
        assertTrue(PillWindowRace.drawsBlob(0.01))
    }

    @Test
    fun noMoveAnimationFlag() {
        assertEquals(0x40, OverlayMoves.PRIVATE_FLAG_NO_MOVE_ANIMATION)
        assertEquals(0x40, OverlayMoves.withoutMoveAnimation(0))
        assertEquals(0x41 or 0x1000, OverlayMoves.withoutMoveAnimation(0x1001))
        assertEquals(0x40, OverlayMoves.withoutMoveAnimation(0x40))
    }
}
