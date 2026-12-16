package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * `phone ask`'s chip and bubble: the chip's own window ([AskChipView]) sits
 * on [PillPlacement.pillOnScreen], which must not move while the bubble opens
 * and closes; the bubble grows up out of it, and its full-screen window keeps
 * its size (drawing nothing) for [PillWindowRace.SETTLE_MS] after it closed.
 */
class AskChipTest {
    private class Fx(var holding: () -> Boolean = { false }) : PillEffects {
        override fun changed() {}
        override fun moved() {}
        override fun runFrames() {}
        override fun emit(event: String) {}
        override fun hold(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() {}
        override fun holdShrink(): Boolean = holding()
    }

    // The emulator's overlay area (1080 x 2400 at 420 dpi less the bars).
    private val base = PillSizes.of(2.625f)
    private val areaW = 1080
    private val areaH = 2274

    /** As [AskPillView]'s layoutPill places it. */
    private fun askPlacement(voice: PillRect? = null): PillPlacement {
        val spot = AskPillLayout.spot(base, areaW, areaH, voice)
        val bodyH = AskPillLayout.bodyHeight((150 * base.density).toInt(), spot, (AskPillLayout.MIN_BODY_DP * base.density).toInt())
        return PillPlacement(base, 1, 1).apply {
            setScreen(areaW, areaH, AskPillLayout.sizes(base, areaW, bodyH), spot.topLimit)
            pin(spot.pillX, spot.pillY, up = true)
        }
    }

    @Test
    fun theChipStaysPutWhileTheBubbleOpensAndCloses() {
        for (voice in listOf(null, PillRect((areaW - base.pillW) / 2, areaH - base.margin - base.pillH, base.pillW, base.pillH))) {
            val placement = askPlacement(voice)
            var now = 0L
            var hold = 3
            val fx = Fx { hold-- > 0 }
            val ui = PillInteraction(placement, { now }, fx)
            val chip = placement.pillOnScreen()!!
            assertEquals(placement.window(), chip)
            assertEquals((areaW - base.pillW) / 2, chip.x)

            ui.open()
            assertEquals(PillMode.OPEN, placement.mode)
            val o = placement.open
            assertEquals(chip, placement.pillOnScreen())
            // It opens upwards: the open window's bottom is the chip's.
            assertEquals(chip.bottom, o.window.bottom)
            var frames = 0
            while (ui.frame()) {
                now += 16; frames++
                assertEquals(chip, placement.pillOnScreen())
                val card = o.cardAt(placement.sizes, ui.motion.progress)
                if (ui.motion.progress > 0.0) {
                    assertEquals(chip.x + chip.w / 2.0, o.window.x + (card.left + card.right) / 2.0, 1.0)
                    assertTrue(o.window.y + card.bottom <= chip.bottom + 1)
                }
            }
            assertTrue(frames > 5)

            ui.close()
            var held = 0
            while (ui.frame()) {
                now += 16
                assertEquals(chip, placement.pillOnScreen())
                if (ui.motion.closed) held++
            }
            // The window kept its open size (blank) until holdShrink let go, then went back to the chip.
            assertEquals(3, held)
            assertEquals(PillMode.PILL, placement.mode)
            assertEquals(chip, placement.window())
            assertEquals(chip, placement.pillOnScreen())
        }
    }

    @Test
    fun theBubblesWindowDrawsNothingAroundItsResize() {
        // Growth waits for the open size to have been up SETTLE_MS; nothing drawn at progress 0.
        assertTrue(!PillWindowRace.settled(0L, 1_000L))
        assertTrue(!PillWindowRace.settled(1_000L, 1_000L + PillWindowRace.SETTLE_MS - 1))
        assertTrue(PillWindowRace.settled(1_000L, 1_000L + PillWindowRace.SETTLE_MS))
        assertTrue(!PillWindowRace.drawsBlob(0.0))
        assertTrue(PillWindowRace.drawsBlob(0.01))
    }
}
