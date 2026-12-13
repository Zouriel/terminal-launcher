package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.roundToInt

/**
 * The tucked pill's handle, driven as the phone does: touches at screen
 * points, delivered to the overlay window only when they fall in it (in the
 * window's own coordinates), the rest going to the app below.
 */
class VoicePillTuckTest {
    /** Real screens (the overlay's area, bars excluded) and densities. */
    private val screens = listOf(
        Triple(1080, 2274, 2.625f), // 1080 x 2400, 420 dpi
        Triple(720, 1456, 2.0f), // 720 x 1600, small
        Triple(1440, 2984, 3.5f), // 1440 x 3120, 560 dpi
        Triple(1080, 2208, 3.0f), // 1080 x 2340, 480 dpi
    )

    /** The overlay window and its view as one: placement, gesture, and the view's hit testing. */
    private class Phone(val w: Int, val h: Int, density: Float) : PillGestureHost {
        val sizes = PillSizes.of(density)
        val placement = PillPlacement(sizes, w, h)
        val gesture = PillGesture(8 * density, this)
        val calls = mutableListOf<String>()
        var longPressScheduled = false
        var toAppBelow = 0

        override val mode: PillMode get() = placement.mode
        override fun target(x: Float, y: Float) = when (mode) {
            PillMode.PILL -> PillTarget.PILL
            PillMode.OPEN -> PillTarget.CARD
            else -> PillTarget.HANDLE
        }
        override fun open() { calls += "open"; placement.open() }
        override fun close() { calls += "close"; placement.close() }
        override fun toggle() = close()
        override fun untuck() { calls += "untuck"; placement.untuck() }
        override fun mute() { calls += "mute" }
        override fun holdEnd(down: Boolean) { calls += "hold $down" }
        override fun dragStart() { calls += "dragStart"; placement.dragStart() }
        override fun dragBy(dx: Int, dy: Int) = placement.dragBy(dx, dy)
        override fun dragEnd(from: PillMode) { calls += "dragEnd"; placement.dragEnd(from) }
        override fun scheduleLongPress(on: Boolean) { longPressScheduled = on }
        override fun openHistory() { calls += "openHistory" }

        private var captured = false
        private var win = placement.window()

        /** One pointer event at a screen point, routed as the window manager does. */
        fun touch(action: PillTouch, sx: Float, sy: Float) {
            if (action == PillTouch.DOWN) {
                win = placement.window()
                captured = win.containsScreen(sx, sy)
                if (!captured) {
                    toAppBelow++
                    gesture.onTouch(PillTouch.OUTSIDE, 0f, 0f, sx, sy)
                    return
                }
            }
            if (!captured) return
            // The gesture keeps the window it went down in until it ends.
            gesture.onTouch(action, sx - win.x, sy - win.y, sx, sy)
            if (action == PillTouch.UP || action == PillTouch.CANCEL) captured = false
        }

        fun tap(sx: Float, sy: Float, jitter: Float = 0f) {
            touch(PillTouch.DOWN, sx, sy)
            touch(PillTouch.MOVE, sx + jitter, sy - jitter)
            touch(PillTouch.UP, sx + jitter, sy - jitter)
        }

        fun drag(sx: Float, sy: Float, dx: Float, dy: Float, steps: Int = 8, cancel: Boolean = false) {
            touch(PillTouch.DOWN, sx, sy)
            for (i in 1..steps) touch(PillTouch.MOVE, sx + dx * i / steps, sy + dy * i / steps)
            touch(if (cancel) PillTouch.CANCEL else PillTouch.UP, sx + dx, sy + dy)
        }

        /** Drags the pill to a side and lets go: it tucks. */
        fun tuck(right: Boolean) {
            val r = placement.window()
            val toEdge = if (right) (w - r.right).toFloat() + 40 else -(r.x + 40f)
            drag(r.x + r.w / 2f, r.y + r.h / 2f, toEdge, 0f)
            assertEquals(if (right) PillMode.TUCKED_RIGHT else PillMode.TUCKED_LEFT, mode)
        }

        fun dp(v: Float) = sizes.dp(v)
    }

    @Test
    fun figmaTuckTabAndGlowBarDimensionsMatchSpec() {
        for ((_, _, d) in screens) {
            val s = PillSizes.of(d)
            assertEquals((28f * d).roundToInt(), s.handleW)
            assertEquals((72f * d).roundToInt(), s.handleH)
            assertEquals((6f * d).roundToInt(), s.glowW)
            assertEquals((64f * d).roundToInt(), s.glowH)
        }
    }

    @Test
    fun tuckedHandleIsAThumbSizedTargetWhollyOnScreen() {
        for ((w, h, d) in screens) {
            val s = PillSizes.of(d)
            for (side in listOf(PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT)) {
                for (y in listOf(-500, 0, h / 3, h - s.pillH, h + 300)) {
                    val r = PillLayout.tuckedWindow(side, y, s, w, h)
                    val label = "$side y=$y on ${w}x$h @$d: $r"
                    assertTrue("at least 24 dp wide: $label", r.w >= (24 * d).roundToInt())
                    assertTrue("at least 48 dp tall: $label", r.h >= (48 * d).roundToInt())
                    assertTrue("on screen: $label", r.x >= 0 && r.right <= w && r.y >= 0 && r.bottom <= h)
                    if (side == PillMode.TUCKED_LEFT) assertEquals(label, 0, r.x) else assertEquals(label, w, r.right)
                    // A thumb landing anywhere from the very edge to 20 dp in hits it.
                    val mid = r.y + r.h / 2f
                    for (inset in listOf(0.5f, 4 * d, 12 * d, 20 * d)) {
                        val x = if (side == PillMode.TUCKED_LEFT) inset else w - inset
                        assertTrue("hit $inset px in: $label", r.containsScreen(x, mid))
                    }
                }
            }
        }
    }

    @Test
    fun tappingATuckedHandleBringsThePillBack() {
        for ((w, h, d) in screens) {
            for (right in listOf(true, false)) {
                val p = Phone(w, h, d)
                p.tuck(right)
                val handle = p.placement.window()
                // A thumb tap 14 dp in from the edge, with a little jitter.
                val x = if (right) w - p.dp(14f) else p.dp(14f)
                p.tap(x, handle.y + handle.h / 2f, jitter = 2f)
                assertEquals("tap restores ($w @$d, right=$right)", PillMode.PILL, p.mode)
                assertEquals(0, p.toAppBelow)
                val pill = p.placement.window()
                assertTrue("the pill is on screen: $pill", pill.x >= 0 && pill.right <= w)
                assertTrue("clear of the edge it left", if (right) pill.right <= w - p.sizes.margin else pill.x >= p.sizes.margin)
                // And it is a pill again: a tap opens it.
                p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
                assertEquals(PillMode.OPEN, p.mode)
            }
        }
    }

    @Test
    fun pullingAHandleOutBringsThePillOutEvenIfLetGoNearTheEdge() {
        for ((w, h, d) in screens) {
            for (right in listOf(true, false)) {
                val p = Phone(w, h, d)
                p.tuck(right)
                val handle = p.placement.window()
                val x = if (right) w - p.dp(10f) else p.dp(10f)
                // A short pull, 20 dp inward: let go still near the edge.
                p.drag(x, handle.y + handle.h / 2f, if (right) -p.dp(20f) else p.dp(20f), p.dp(6f))
                assertEquals("short pull restores ($w @$d, right=$right)", PillMode.PILL, p.mode)
                assertTrue(p.calls.contains("dragStart"))
                // An edge swipe the system takes for "back" (the drag is cancelled): still out.
                p.tuck(right)
                val again = p.placement.window()
                p.drag(if (right) w - 2f else 2f, again.y + again.h / 2f, if (right) -p.dp(40f) else p.dp(40f), 0f, cancel = true)
                assertEquals("cancelled pull restores", PillMode.PILL, p.mode)
                val pill = p.placement.window()
                assertTrue(pill.x >= 0 && pill.right <= w)
            }
        }
    }

    @Test
    fun touchesOutsideTheWindowReachTheAppBelow() {
        val (w, h, d) = screens[0]
        val p = Phone(w, h, d)
        p.tuck(true)
        // Just inside the handle's inner edge misses nothing; well inside the screen goes below.
        p.tap(w / 2f, h / 2f)
        p.tap(w - p.sizes.handleW - 2f, p.placement.window().y + 10f)
        assertEquals(2, p.toAppBelow)
        assertEquals(PillMode.TUCKED_RIGHT, p.mode)
        // The pill's window is the pill: a tap beside it goes below too.
        p.tap(w - 10f, p.placement.window().y + 10f)
        assertEquals(PillMode.PILL, p.mode)
        val pill = p.placement.window()
        p.tap(pill.x - 20f, pill.y + pill.h / 2f)
        assertEquals(3, p.toAppBelow)
        assertEquals(PillMode.PILL, p.mode)
    }

    @Test
    fun dropRulesFromATuckAndFromThePill() {
        val w = 1080
        val pill = 315
        val slop = 63
        val margin = 32
        // From the pill: as settle.
        assertEquals(PillMode.TUCKED_RIGHT to w, VoicePillRules.release(PillMode.PILL, w - pill - 10, pill, w, slop, margin))
        // From a right tuck, let go near the right edge: out, a margin from it.
        assertEquals(PillMode.PILL to w - pill - margin, VoicePillRules.release(PillMode.TUCKED_RIGHT, w - pill - 10, pill, w, slop, margin))
        // From a right tuck dragged across: tucks on the left.
        assertEquals(PillMode.TUCKED_LEFT to 0, VoicePillRules.release(PillMode.TUCKED_RIGHT, 20, pill, w, slop, margin))
        assertEquals(PillMode.PILL to margin, VoicePillRules.release(PillMode.TUCKED_LEFT, -40, pill, w, slop, margin))
    }

    @Test
    fun startsAtTopCentreAndCanBeDraggedAnywhereOrTucked() {
        val (w, h, d) = screens[0]
        val p = Phone(w, h, d)
        val start = p.placement.window()
        assertEquals((w - p.sizes.pillW) / 2, start.x)
        assertEquals(p.sizes.margin, start.y)

        // Drag down and right into the middle: stays where dropped.
        p.drag(start.x + start.w / 2f, start.y + start.h / 2f, 120f, 320f)
        assertEquals(PillMode.PILL, p.mode)
        val moved = p.placement.window()
        assertEquals(start.x + 120, moved.x)
        assertEquals(start.y + 320, moved.y)

        // Drag from there to the left edge: tucks cleanly.
        p.tuck(right = false)
        assertEquals(PillMode.TUCKED_LEFT, p.mode)

        // With an explicit top inset, dragging upward stops at the inset.
        val inset = 96
        val withInset = PillPlacement(p.sizes, w, h, topInset = inset)
        withInset.dragStart()
        withInset.dragBy(0, -500)
        withInset.dragEnd(PillMode.PILL)
        assertEquals(inset, withInset.window().y)

    }

    @Test
    fun holdingALeftTuckedHandleOpensHistoryOnceWithoutUntucking() {
        val (w, h, d) = screens[0]
        val p = Phone(w, h, d)
        p.tuck(right = false)
        p.calls.clear()
        val handle = p.placement.window()
        val x = handle.x + handle.w / 2f
        val y = handle.y + handle.h / 2f

        p.touch(PillTouch.DOWN, x, y)
        assertTrue(p.longPressScheduled)
        assertTrue(p.gesture.onLongPress())
        assertFalse(p.longPressScheduled)
        p.touch(PillTouch.UP, x, y)

        assertEquals(1, p.calls.count { it == "openHistory" })
        assertFalse(p.calls.contains("untuck"))
        assertEquals(PillMode.TUCKED_LEFT, p.mode)
    }

    @Test
    fun tappingALeftTuckedHandleUntucksWithoutOpeningHistory() {
        val (w, h, d) = screens[0]
        val p = Phone(w, h, d)
        p.tuck(right = false)
        p.calls.clear()
        val handle = p.placement.window()
        val x = handle.x + handle.w / 2f
        val y = handle.y + handle.h / 2f

        p.touch(PillTouch.DOWN, x, y)
        assertTrue(p.longPressScheduled)
        p.touch(PillTouch.UP, x, y)

        assertEquals(listOf("untuck"), p.calls)
        assertEquals(PillMode.PILL, p.mode)
    }

    @Test
    fun draggingALeftTuckedHandleCancelsHistoryLongPress() {
        val (w, h, d) = screens[0]
        val p = Phone(w, h, d)
        p.tuck(right = false)
        p.calls.clear()
        val handle = p.placement.window()
        val x = handle.x + handle.w / 2f
        val y = handle.y + handle.h / 2f

        p.touch(PillTouch.DOWN, x, y)
        assertTrue(p.longPressScheduled)
        p.touch(PillTouch.MOVE, x + p.dp(20f), y)
        assertFalse(p.longPressScheduled)
        assertFalse(p.gesture.onLongPress())
        p.touch(PillTouch.UP, x + p.dp(20f), y)

        assertFalse(p.calls.contains("openHistory"))
        assertTrue(p.calls.contains("dragStart"))
    }
}
