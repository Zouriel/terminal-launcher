package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The question pill (`phone ask`): the voice pill's pill and blob pinned at the
 * bottom centre, opening upwards, never overlapping the voice pill.
 */
class AskPillTest {
    private val w = 1080
    private val h = 2274
    private val d = 2.625f
    private val s = PillSizes.of(d)

    @Test
    fun itSitsAtTheBottomCentre() {
        val spot = AskPillLayout.spot(s, w, h)
        assertEquals((w - s.pillW) / 2, spot.pillX)
        assertEquals(h - s.margin - s.pillH, spot.pillY)
        assertEquals(0, spot.topLimit)
    }

    @Test
    fun itRisesAboveAVoicePillDraggedOntoIt() {
        val voice = PillRect((w - s.pillW) / 2 + 40, h - s.pillH - 10, s.pillW, s.pillH)
        val spot = AskPillLayout.spot(s, w, h, voice)
        val ask = PillRect(spot.pillX, spot.pillY, s.pillW, s.pillH)
        assertFalse(AskPillLayout.overlaps(ask, voice))
        assertEquals(voice.y - s.margin - s.pillH, spot.pillY)
        assertEquals("still centred", (w - s.pillW) / 2, spot.pillX)
    }

    @Test
    fun itsBlobStopsShortOfAVoicePillAbove() {
        val voice = PillRect((w - s.pillW) / 2, s.margin, s.pillW, s.pillH)
        val spot = AskPillLayout.spot(s, w, h, voice)
        assertEquals(h - s.margin - s.pillH, spot.pillY)
        assertEquals(voice.bottom + s.margin, spot.topLimit)
        // A tucked voice pill at the right edge is outside the blob's column: no limit.
        val tucked = PillRect(w - s.handleW, 300, s.handleW, s.handleH)
        val open = AskPillLayout.sizes(s, w, s.bodyH).openW
        assertTrue("the handle is right of the open card", tucked.x >= (w + open) / 2)
        assertEquals(0, AskPillLayout.spot(s, w, h, tucked).topLimit)
    }

    @Test
    fun theCardFitsItsContentWithinTheRoomAboveThePill() {
        val spot = AskPillLayout.spot(s, w, h)
        val min = (AskPillLayout.MIN_BODY_DP * d).toInt()
        assertEquals(min, AskPillLayout.bodyHeight(10, spot, min))
        assertEquals(600, AskPillLayout.bodyHeight(600, spot, min))
        val most = AskPillLayout.bodyHeight(100_000, spot, min)
        val sizes = AskPillLayout.sizes(s, w, most)
        assertTrue("tall content scrolls inside the room", most + sizes.slack <= spot.pillY - spot.topLimit)
        assertTrue(kotlin.math.abs((AskPillLayout.OPEN_W_DP * d).toInt() - sizes.openW) <= 1)
        assertEquals("the voice pill's own pill", s.pillW, sizes.pillW)
        assertEquals(s.pillH, sizes.pillH)
        // A narrow screen: the card is never wider than it.
        assertEquals(500, AskPillLayout.sizes(s, 500, 300).openW)
    }

    @Test
    fun forAnyVoicePillPlaceNeitherThePillNorItsOpenBlobOverlapsIt() {
        val content = 900
        for (vx in listOf(0, 200, (w - s.pillW) / 2, w - s.pillW)) {
            for (vy in listOf(0, 400, h / 2, h - 3 * s.pillH, h - s.pillH - s.margin, h - s.pillH)) {
                val voice = PillRect(vx, vy, s.pillW, s.pillH)
                val p = pinned(voice, content)
                val pill = p.window()
                assertFalse("pill clear of $voice", AskPillLayout.overlaps(pill, voice))
                p.open()
                val open = p.window()
                assertTrue("open blob on screen", open.y >= 0 && open.bottom <= h && open.x >= 0 && open.right <= w)
                assertTrue("opens upwards", p.open.flipped)
                if (voice.bottom <= pill.y) {
                    // The drawn card (not the overshoot room) keeps clear of it.
                    val card = p.open.card(p.sizes)
                    val cardOnScreen = PillRect(open.x + card.left.toInt(), open.y + card.top.toInt(), (card.right - card.left).toInt(), (card.bottom - card.top).toInt())
                    assertFalse("open card clear of $voice", AskPillLayout.overlaps(cardOnScreen, voice))
                }
                assertEquals("the pill stays put when open", pill, p.open.pillOnScreen)
            }
        }
    }

    /** A placement as [AskPillView.layoutPill] makes it. */
    private fun pinned(voice: PillRect? = null, contentH: Int = 400): PillPlacement {
        val spot = AskPillLayout.spot(s, w, h, voice)
        val body = AskPillLayout.bodyHeight(contentH, spot, (AskPillLayout.MIN_BODY_DP * d).toInt())
        val p = PillPlacement(s, w, h)
        p.setScreen(w, h, AskPillLayout.sizes(s, w, body), spot.topLimit)
        p.pin(spot.pillX, spot.pillY, up = true)
        return p
    }

    private class Effects : PillEffects {
        var changed = 0
        var animating = false
        val events = mutableListOf<String>()
        override fun changed() { changed++ }
        override fun moved() {}
        override fun runFrames() { animating = true }
        override fun emit(event: String) { events += event }
        override fun hold(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() {}
    }

    @Test
    fun itCannotBeDraggedOrTuckedAndATapOpensAndClosesIt() {
        val p = pinned()
        val fx = Effects()
        var clock = 0L
        val ui = PillInteraction(p, { clock }, fx)
        val gesture = PillGesture(8 * d, ui)
        assertFalse(ui.draggable)
        val start = p.window()
        // A drag to the screen edge: nothing moves, nothing tucks, nothing opens.
        gesture.onTouch(PillTouch.DOWN, 10f, 10f, start.x + 10f, start.y + 10f)
        for (dx in listOf(50, 200, 600)) gesture.onTouch(PillTouch.MOVE, 10f, 10f, start.x + 10f + dx, start.y + 10f - dx)
        gesture.onTouch(PillTouch.UP, 10f, 10f, start.x + 610f, start.y - 590f)
        assertEquals(PillMode.PILL, p.mode)
        assertEquals(start, p.window())
        // The placement itself ignores drags too.
        p.dragStart(); p.dragBy(-900, -900); p.dragEnd(PillMode.PILL)
        assertEquals(start, p.window())
        // Tap: it opens into the blob, above the pill, on the spring.
        gesture.onTouch(PillTouch.DOWN, 10f, 10f, start.x + 10f, start.y + 10f)
        gesture.onTouch(PillTouch.UP, 10f, 10f, start.x + 10f, start.y + 10f)
        assertEquals(PillMode.OPEN, p.mode)
        assertTrue(fx.animating)
        while (fx.animating) { clock += 16; fx.animating = ui.frame() }
        assertEquals(1.0, ui.motion.progress, 0.0)
        assertEquals(start, p.open.pillOnScreen)
        assertTrue("card above the pill", p.open.card(p.sizes).bottom <= p.open.pill.top)
        // Tap the pill again: it closes back to the same place.
        val pill = p.open.pill
        gesture.onTouch(PillTouch.DOWN, pill.centerX, pill.centerY, 0f, 0f)
        gesture.onTouch(PillTouch.UP, pill.centerX, pill.centerY, 0f, 0f)
        fx.animating = true
        while (fx.animating) { clock += 16; fx.animating = ui.frame() }
        assertEquals(PillMode.PILL, p.mode)
        assertEquals(start, p.window())
        assertTrue("no voice pill events", fx.events.isEmpty())
    }

    @Test
    fun aTapOutsideClosesTheOpenBlob() {
        val p = pinned()
        val fx = Effects()
        var clock = 0L
        val ui = PillInteraction(p, { clock }, fx)
        val gesture = PillGesture(8 * d, ui)
        ui.open()
        while (fx.animating) { clock += 16; fx.animating = ui.frame() }
        fx.animating = false
        gesture.onTouch(PillTouch.OUTSIDE, 0f, 0f, 5f, 5f)
        assertEquals(0.0, ui.motion.target, 0.0)
        while (fx.animating) { clock += 16; fx.animating = ui.frame() }
        assertEquals(PillMode.PILL, p.mode)
    }

    @Test
    fun theVoicePillStillDragsAndTucks() {
        val p = PillPlacement(s, w, h)
        val fx = Effects()
        val ui = PillInteraction(p, { 0L }, fx)
        assertTrue(ui.draggable)
        val gesture = PillGesture(8 * d, ui)
        val start = p.window()
        gesture.onTouch(PillTouch.DOWN, 10f, 10f, start.x + 10f, start.y + 10f)
        gesture.onTouch(PillTouch.MOVE, 10f, 10f, -500f, start.y + 10f)
        gesture.onTouch(PillTouch.UP, 10f, 10f, -500f, start.y + 10f)
        assertEquals(PillMode.TUCKED_LEFT, p.mode)
    }
}
