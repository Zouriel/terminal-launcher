package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.roundToInt

/**
 * The pill opening into the app's blob. Reference numbers come from the Dart
 * sources the Kotlin is ported from: Flutter's SpringSimulation with the
 * rail's `blobSpring` (mass 1, stiffness 260, damping 24) and zouriel_ui's
 * `uiBlobPieces`, run once and printed.
 */
class VoicePillBlobTest {
    private val eps = 1e-9

    @Test
    fun springMatchesFlutterSpringSimulation() {
        val open = BlobSpring(0.0, 1.0, 0.0)
        val close = BlobSpring(1.0, 0.0, 0.0)
        assertEquals(0.0, open.x(0.0), eps)
        assertEquals(0.0, open.dx(0.0), eps)
        assertEquals(0.21526078551336147, open.x(0.050), eps)
        assertEquals(6.794680369866619, open.dx(0.050), eps)
        assertEquals(0.823408175646863, open.x(0.150), eps)
        assertEquals(3.986384900944478, open.dx(0.150), eps)
        assertEquals(1.011667311600919, open.x(0.400), eps)
        assertEquals(-0.18265556363902274, open.dx(0.400), eps)
        assertEquals(0.7847392144866385, close.x(0.050), eps)
        assertEquals(0.17659182435313697, close.x(0.150), eps)
        assertEquals(-0.01166731160091899, close.x(0.400), eps)
        // Settles (Flutter's isDone, tolerance 1e-3) first at 580 ms.
        assertFalse(open.isDone(0.579))
        assertTrue(open.isDone(0.580))
        // Started mid-way with velocity (a retarget).
        val mid = BlobSpring(0.4, 0.0, 2.5)
        assertEquals(0.23686128406513698, mid.x(0.1), eps)
        assertEquals(-2.9428633587357176, mid.dx(0.1), eps)
    }

    private fun piece(l: Double, t: Double, r: Double, b: Double, radius: Double = 0.0, side: Int = 0) =
        if (side != 0) BlobPiece(l, t, l + radius, t + radius, radius, side) else BlobPiece(l, t, r, b, radius)

    private fun assertPieces(expected: List<BlobPiece>, actual: List<BlobPiece>) {
        assertEquals("$actual", expected.size, actual.size)
        for ((e, a) in expected.zip(actual)) {
            assertEquals("$a", e.filletSide, a.filletSide)
            assertEquals("$a", e.left, a.left, 1e-9)
            assertEquals("$a", e.top, a.top, 1e-9)
            assertEquals("$a", e.right, a.right, 1e-9)
            assertEquals("$a", e.bottom, a.bottom, 1e-9)
            assertEquals("$a", e.radius, a.radius, 1e-9)
        }
    }

    private fun pieces(side: BlobSide, p: Double) = BlobShape.pieces(240.0, 120.0, 28.0, 112.0, side, p, 16.0, 8.0)

    @Test
    fun blobPiecesMatchZourielUi() {
        assertPieces(listOf(piece(60.0, 0.0, 180.0, 28.0, 14.0)), pieces(BlobSide.CENTER, 0.0))
        assertPieces(
            listOf(
                piece(60.0, 0.0, 180.0, 28.0, 14.0),
                piece(37.0, 21.0, 203.0, 84.0, 16.0),
                piece(60.0, 14.0, 120.0, 21.0),
                piece(60.0, 21.0, 0.0, 0.0, 7.0, side = -1),
                piece(120.0, 14.0, 180.0, 21.0),
                piece(180.0, 21.0, 0.0, 0.0, 7.0, side = 1),
            ),
            pieces(BlobSide.CENTER, 0.5),
        )
        assertPieces(
            listOf(
                piece(60.0, 0.0, 180.0, 28.0, 14.0),
                piece(0.0, 28.0, 240.0, 140.0, 16.0),
                piece(60.0, 14.0, 120.0, 28.0),
                piece(60.0, 28.0, 0.0, 0.0, 8.0, side = -1),
                piece(120.0, 14.0, 180.0, 28.0),
                piece(180.0, 28.0, 0.0, 0.0, 8.0, side = 1),
            ),
            pieces(BlobSide.CENTER, 1.0),
        )
        assertPieces(
            listOf(
                piece(60.0, 0.0, 180.0, 28.0, 14.0),
                piece(51.8, 18.2, 188.2, 61.6, 16.0),
                piece(67.8, 14.0, 120.0, 18.2),
                piece(120.0, 14.0, 172.2, 18.2),
            ),
            pieces(BlobSide.CENTER, 0.3),
        )
        assertPieces(
            listOf(
                piece(0.0, 0.0, 120.0, 28.0, 14.0),
                piece(9.8, 18.2, 146.2, 61.6, 16.0),
                piece(9.8, 14.0, 60.0, 34.2),
                piece(60.0, 14.0, 120.0, 18.2),
                piece(120.0, 18.2, 0.0, 0.0, 4.199999999999999, side = 1),
            ),
            pieces(BlobSide.LEFT, 0.3),
        )
        // Overshoot: only the card's bottom edge moves.
        assertPieces(
            listOf(
                piece(120.0, 0.0, 240.0, 28.0, 14.0),
                piece(0.0, 28.0, 240.0, 143.36, 16.0),
                piece(120.0, 14.0, 180.0, 28.0),
                piece(120.0, 28.0, 0.0, 0.0, 8.0, side = -1),
                piece(180.0, 14.0, 240.0, 44.0),
            ),
            pieces(BlobSide.RIGHT, 1.03),
        )
    }

    @Test
    fun motionOpensOnTheSpringSettlesAndStops() {
        val m = BlobMotion()
        m.to(1.0, 1000)
        var t = 1000L
        var frames = 0
        var peak = 0.0
        val seen = mutableMapOf<Long, Double>()
        while (m.frame(t)) {
            frames++
            peak = maxOf(peak, m.progress)
            seen[t - 1000] = m.progress
            t += 10
            assertTrue("runs away", frames < 200)
        }
        assertEquals(0.21526078551336147, seen[50]!!, 1e-9)
        assertEquals(0.823408175646863, seen[150]!!, 1e-9)
        assertEquals(1.011667311600919, seen[400]!!, 1e-9)
        assertEquals("stops once settled (580 ms)", 1580L, t)
        assertTrue("overshoots like the rail's blob", peak > 1.02 && peak < 1.0 + 6.0 / 112)
        assertEquals(1.0, m.progress, 0.0)
        assertFalse(m.animating)
        assertFalse("no frames once still", m.frame(t + 16))

        // Closing never bounces: it stops at the pill, 224 ms in.
        m.to(0.0, t)
        val from = t
        while (m.frame(t)) {
            assertTrue(m.progress > 0)
            t += 1
        }
        assertEquals(224L, t - from)
        assertTrue(m.closed)
        assertEquals(0.0, m.progress, 0.0)
    }

    @Test
    fun aRetargetMidWayKeepsMovingSmoothly() {
        val m = BlobMotion()
        m.to(1.0, 0)
        m.frame(100)
        val at = m.progress
        // Tapped closed while opening: carries on from there, with its speed.
        m.to(0.0, 100)
        m.frame(100)
        assertEquals(at, m.progress, 1e-12)
        m.frame(116)
        val expected = BlobSpring(at, 0.0, BlobSpring(0.0, 1.0).dx(0.1)).x(0.016)
        assertEquals(expected, m.progress, 1e-12)
        assertTrue("still rising for a moment", m.progress > at)
        // Hidden mid-way: straight to the end, still.
        m.snap()
        assertTrue(m.closed)
    }

    /** The pill's window and view as the phone drives them: touches at screen points, a display-frame clock. */
    private class Phone(val w: Int, val h: Int, density: Float) : PillEffects {
        var clock = 0L
        val placement = PillPlacement(PillSizes.of(density), w, h)
        var canStop = false
        val ui = PillInteraction(placement, { clock }, this) { canStop }
        val gesture = PillGesture(8 * density, ui)
        val events = mutableListOf<String>()
        var holding = false
        var longPressScheduled = false
        var historyOpened = 0
        var animating = false
        var frames = 0
        var toAppBelow = 0
        val windows = mutableListOf<PillRect>()
        private var win = placement.window()
        private var captured = false

        override fun changed() { windows += placement.window() }
        override fun moved() {}
        override fun runFrames() { animating = true }
        override fun emit(event: String) { events += event }
        override fun canStartOpen() = true
        override fun hold(down: Boolean) { holding = down }
        override fun scheduleLongPress(on: Boolean) { longPressScheduled = on }
        override fun openHistory() { historyOpened++ }

        /** Display frames every 16 ms until the blob is still. */
        fun frames(maxMs: Long = 2000): Long {
            val start = clock
            while (animating) {
                clock += 16
                frames++
                animating = ui.frame()
                assertTrue("animation ends", clock - start <= maxMs)
            }
            return clock - start
        }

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
            gesture.onTouch(action, sx - win.x, sy - win.y, sx, sy)
        }

        fun tap(sx: Float, sy: Float) {
            touch(PillTouch.DOWN, sx, sy)
            touch(PillTouch.UP, sx, sy)
        }

        /** A point in the open window's coordinates, on screen. */
        fun onScreen(x: Float, y: Float) = Pair(placement.window().x + x, placement.window().y + y)
    }

    @Test
    fun tappingThePillOpensTheBlobWithControlsAndClosesBack() {
        for ((w, h, d) in listOf(Triple(1080, 2274, 2.625f), Triple(720, 1456, 2f), Triple(1440, 2984, 3.5f))) {
            val p = Phone(w, h, d)
            val s = p.placement.sizes
            val pill = p.placement.window()
            assertEquals(PillRect(pill.x, pill.y, s.pillW, s.pillH), pill)
            p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
            // The window grows to the open blob at once; the pill stays where it was.
            assertEquals(PillMode.OPEN, p.ui.mode)
            val open = p.placement.window()
            assertEquals(s.openW, open.w)
            assertEquals(s.pillH + s.bodyH + s.slack, open.h)
            assertTrue("on screen", open.x >= 0 && open.right <= w && open.y >= 0 && open.bottom <= h)
            assertEquals(pill, p.placement.open.pillOnScreen)
            // Controls ignore touches until the card has grown.
            val c = PillLayout.controls(p.placement.open, s)
            val (mx, my) = p.onScreen(c.mute.centerX, c.mute.centerY)
            p.clock += 16
            p.ui.frame()
            p.tap(mx, my)
            assertTrue("no mute on a barely open blob", p.events.isEmpty())
            // Reopen (that tap closed it) and let it settle.
            p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
            p.frames()
            assertEquals(PillMode.OPEN, p.ui.mode)
            assertEquals(1.0, p.ui.motion.progress, 0.0)
            p.ui.open()
            p.frames()
            assertEquals(PillMode.OPEN, p.ui.mode)
            // Mute.
            p.tap(mx, my)
            assertEquals(listOf("voicePill:mute"), p.events)
            // Hold end: the countdown runs while held, stops when let go.
            val (ex, ey) = p.onScreen(c.end.centerX, c.end.centerY)
            p.touch(PillTouch.DOWN, ex, ey)
            assertTrue(p.holding)
            p.touch(PillTouch.MOVE, ex + 3, ey)
            p.touch(PillTouch.UP, ex + 3, ey)
            assertFalse(p.holding)
            assertEquals(PillMode.OPEN, p.ui.mode)
            // A tap off the blob but inside its window (beside the pill tab) closes it.
            val o = p.placement.open
            val besideX = if (o.pillLeft > s.dp(8f)) o.pillLeft / 2f else o.pillLeft + o.pillW + (o.window.w - o.pillLeft - o.pillW) / 2f
            val (bx, by) = p.onScreen(besideX, o.pill.centerY)
            p.tap(bx, by)
            assertEquals("open while closing", PillMode.OPEN, p.ui.mode)
            val ms = p.frames()
            assertTrue("closes in about 224 ms: $ms", ms in 224L..240L)
            // Closed: the window is the pill again, where it was.
            assertEquals(PillMode.PILL, p.ui.mode)
            assertEquals(pill, p.placement.window())
            assertEquals(pill, p.windows.last())
            assertEquals(0, p.toAppBelow)
            // Open again, then a tap elsewhere on screen reaches the app below and closes it.
            p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
            p.frames()
            p.tap(5f, h - 5f)
            assertEquals(1, p.toAppBelow)
            p.frames()
            assertEquals(PillMode.PILL, p.ui.mode)
            assertEquals(pill, p.placement.window())
        }
    }

    @Test
    fun theBlobOpensUpwardNearTheBottomAndToTheSideNearAnEdge() {
        val (w, h, d) = Triple(1080, 2274, 2.625f)
        val s = PillSizes.of(d)
        for (px in listOf(0, s.margin, w / 2 - s.pillW / 2, w - s.pillW - s.margin, w - s.pillW)) {
            for (py in listOf(0, h / 3, h - s.pillH - 10, h - s.pillH)) {
                val o = PillLayout.openWindow(px, py, s, w, h)
                val label = "pill at $px,$py: $o"
                assertTrue(label, o.window.x >= 0 && o.window.right <= w && o.window.y >= 0 && o.window.bottom <= h)
                assertEquals("the pill stays put: $label", PillRect(px, py, s.pillW, s.pillH), o.pillOnScreen)
                assertEquals(label, py + s.openH > h, o.flipped)
                // The fully open card lies inside the window and next to the pill.
                val card = o.card(s)
                assertTrue(label, card.left >= 0 && card.right <= o.window.w && card.top >= 0 && card.bottom <= o.window.h)
                if (o.flipped) assertEquals(label, o.pill.top, card.bottom, 0.01f) else assertEquals(label, o.pill.bottom, card.top, 0.01f)
            }
        }
        assertEquals(BlobSide.LEFT, PillLayout.openWindow(0, 0, s, w, h).side)
        assertEquals(BlobSide.RIGHT, PillLayout.openWindow(w - s.pillW, 0, s, w, h).side)
        assertEquals(BlobSide.CENTER, PillLayout.openWindow(w / 2 - s.pillW / 2, 0, s, w, h).side)
    }

    @Test
    fun nothingMovesWhileNobodyCanWatch() {
        val p = Phone(1080, 2274, 2.625f)
        val pill = p.placement.window()
        p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
        p.clock += 16
        p.ui.frame()
        // Screen off mid-open: it jumps open and stops.
        p.ui.settleNow()
        assertFalse(p.ui.motion.animating)
        assertEquals(1.0, p.ui.motion.progress, 0.0)
        // Closing, then hidden: straight to the pill, window back to its size.
        p.ui.close()
        p.clock += 16
        p.ui.frame()
        p.ui.settleNow()
        assertEquals(PillMode.PILL, p.ui.mode)
        assertEquals(pill, p.placement.window())
    }

    @Test
    fun labelsForEachPhase() {
        fun label(phase: String, muted: Boolean = false, working: Boolean = false) =
            VoicePillState.from(mapOf("on" to true, "phase" to phase, "muted" to muted, "working" to working)).label
        assertEquals("you're speaking", label("hearing"))
        assertEquals("listening", label("listening"))
        assertEquals("speaking", label("speaking"))
        assertEquals("muted", label("hearing", muted = true))
        assertEquals("working", label("thinking", working = true))
        // A phase this side doesn't know yet is shown as it comes.
        assertEquals("dreaming", label("dreaming"))
    }

    @Test
    fun defaultPositionIsTopCentreAccountingForTopInset() {
        for ((w, h, d) in listOf(Triple(1080, 2274, 2.625f), Triple(720, 1456, 2f), Triple(1440, 2984, 3.5f))) {
            val s = PillSizes.of(d)
            val p = Phone(w, h, d)
            val pill = p.placement.window()
            assertEquals("horizontally centred on ${w}x$h", (w - s.pillW) / 2, pill.x)
            assertEquals("margin below top on ${w}x$h", s.margin, pill.y)

            p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
            assertEquals(PillMode.OPEN, p.ui.mode)
            assertEquals(BlobSide.CENTER, p.placement.open.side)
            assertFalse("opens downward from top", p.placement.open.flipped)

            val inset = 96
            val withInset = PillPlacement(s, w, h, topInset = inset)
            assertEquals((w - s.pillW) / 2, withInset.window().x)
            assertEquals(inset + s.margin, withInset.window().y)
        }
    }

    @Test
    fun tappingThePillOpensItWithTheAgentsActivityBesideMuteAndEnd() {
        val state = VoicePillState.from(
            mapOf(
                "on" to true,
                "phase" to "listening",
                "text" to 0xffeee4d6L,
                "subtle" to 0xffbfae9eL,
                "activity" to "reading",
                "activityTitle" to "reading",
                "activityDetail" to "lib/main.dart",
                "activityTone" to 0xff7cc0ffL,
            ),
        )
        for ((w, h, d) in listOf(Triple(1080, 2274, 2.625f), Triple(720, 1456, 2f), Triple(1440, 2984, 3.5f))) {
            val p = Phone(w, h, d)
            val s = p.placement.sizes
            val pill = p.placement.window()
            p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
            p.frames()
            assertEquals(PillMode.OPEN, p.ui.mode)
            assertEquals(1f, PillLayout.contentAlpha(p.ui.motion.progress), 0f)
            val c = PillLayout.controls(p.placement.open, s)
            val card = p.placement.open.card(s)
            val lines = PillLayout.cardLines(c, s, state, null)
            // The activity: its title in the state's colour, its detail, then the voice line.
            assertEquals(listOf("reading", "lib/main.dart", "voice listening"), lines.map { it.text })
            assertEquals(0xff7cc0ff.toInt(), lines[0].color)
            assertTrue(lines[0].bold)
            assertEquals(0xffeee4d6.toInt(), lines[1].color)
            assertEquals(0xffbfae9e.toInt(), lines[2].color)
            // Left of mute and end, on the card, one under the other.
            assertTrue(c.labelX < c.mute.left)
            for ((a, b) in lines.zipWithNext()) assertTrue("$a above $b", b.baseline - a.baseline >= s.dp(b.sizeDp))
            assertTrue(lines.first().baseline - s.dp(13f) >= card.top)
            assertTrue(lines.last().baseline + s.dp(3f) <= card.bottom)
            // Holding end: the countdown replaces the voice line.
            val ending = PillLayout.cardLines(c, s, state, 2).last()
            assertEquals("ending in 2", ending.text)
            assertEquals(VoicePillRules.END_RED, ending.color)
            // No activity yet: the voice title and its caption, as before.
            val voiceOnly = PillLayout.cardLines(c, s, VoicePillState.from(mapOf("on" to true, "phase" to "speaking")), null)
            assertEquals(listOf("speaking", "hold end to stop"), voiceOnly.map { it.text })
            assertEquals(listOf(c.labelBaseline, c.captionBaseline), voiceOnly.map { it.baseline })
        }
    }

    @Test
    fun longPressOnPillBodyOpensHistoryWhileEndControlStaysHoldToEnd() {
        val p = Phone(1080, 2274, 2.625f)
        val s = p.placement.sizes
        val pill = p.placement.window()
        val px = pill.x + pill.w / 2f
        val py = pill.y + pill.h / 2f

        // Long press on the closed pill body opens history and consumes the gesture (no open on UP).
        p.touch(PillTouch.DOWN, px, py)
        assertTrue(p.longPressScheduled)
        assertTrue(p.gesture.onLongPress())
        assertEquals(1, p.historyOpened)
        assertFalse(p.longPressScheduled)
        p.touch(PillTouch.UP, px, py)
        assertEquals(PillMode.PILL, p.ui.mode)

        // Dragging past slop cancels long press so drag never fires history.
        p.touch(PillTouch.DOWN, px, py)
        assertTrue(p.longPressScheduled)
        p.touch(PillTouch.MOVE, px + 50f, py + 20f)
        assertFalse(p.longPressScheduled)
        assertFalse(p.gesture.onLongPress())
        p.touch(PillTouch.UP, px + 50f, py + 20f)
        assertEquals(1, p.historyOpened)
        assertEquals(PillMode.PILL, p.ui.mode)

        // Tapping opens the blob; hold-to-end stays ONLY on the end control and never triggers long press.
        val movedPill = p.placement.window()
        p.tap(movedPill.x + movedPill.w / 2f, movedPill.y + movedPill.h / 2f)
        assertFalse(p.longPressScheduled)
        p.frames()
        assertEquals(PillMode.OPEN, p.ui.mode)
        val c = PillLayout.controls(p.placement.open, s)
        val (ex, ey) = p.onScreen(c.end.centerX, c.end.centerY)
        p.touch(PillTouch.DOWN, ex, ey)
        assertTrue(p.holding)
        assertFalse("end button never schedules history long press", p.longPressScheduled)
        assertFalse(p.gesture.onLongPress())
        assertEquals(1, p.historyOpened)
        p.touch(PillTouch.UP, ex, ey)
        assertFalse(p.holding)

        // Mute button also does not schedule history long press.
        val (mx, my) = p.onScreen(c.mute.centerX, c.mute.centerY)
        p.touch(PillTouch.DOWN, mx, my)
        assertFalse(p.longPressScheduled)
        p.touch(PillTouch.UP, mx, my)

        // Long press on the open pill tab or card body opens history and settles the blob closed.
        val o = p.placement.open
        val (tx, ty) = p.onScreen(o.pill.centerX, o.pill.centerY)
        p.touch(PillTouch.DOWN, tx, ty)
        assertTrue(p.longPressScheduled)
        assertTrue(p.gesture.onLongPress())
        assertEquals(2, p.historyOpened)
        assertEquals(PillMode.PILL, p.ui.mode)
        p.touch(PillTouch.UP, tx, ty)

        // Reopen and long press on the card body outside controls.
        val after = p.placement.window()
        p.tap(after.x + after.w / 2f, after.y + after.h / 2f)
        p.frames()
        val card = p.placement.open.card(s)
        val (cx, cy) = p.onScreen(card.left + s.dp(8f), card.top + s.dp(8f))
        p.touch(PillTouch.DOWN, cx, cy)
        assertTrue(p.longPressScheduled)
        assertTrue(p.gesture.onLongPress())
        assertEquals(3, p.historyOpened)
        assertEquals(PillMode.PILL, p.ui.mode)
        p.touch(PillTouch.UP, cx, cy)
    }

    @Test
    fun figmaPillAndExpandedBlobDimensionsMatchSpec() {
        for ((w, h, d) in listOf(Triple(1080, 2274, 2.625f), Triple(720, 1456, 2f), Triple(1440, 2984, 3.5f))) {
            val s = PillSizes.of(d)
            assertEquals((120f * d).roundToInt(), s.pillW)
            assertEquals((27.5f * d).roundToInt(), s.pillH)
            assertEquals((10f * d).roundToInt(), s.pillRadius)
            assertEquals((340f * d).roundToInt(), s.openW)
            assertEquals((104f * d).roundToInt(), s.bodyH)
            assertEquals((135.7f * d).roundToInt(), s.openH)

            val o = PillLayout.openWindow((w - s.pillW) / 2, s.margin, s, w, h)
            val card = o.card(s)
            val c = PillLayout.controls(o, s)
            assertEquals(s.dp(22f), c.button, 0.01f)
            assertEquals(card.left + s.dp(16f), c.labelX, 0.01f)
            assertEquals(card.right - s.dp(92f), c.mute.centerX, 0.01f)
            assertEquals(card.right - s.dp(38f), c.end.centerX, 0.01f)
            assertEquals(card.top + s.dp(52f), c.mute.centerY, 0.01f)
            assertEquals(card.top + s.dp(52f), c.end.centerY, 0.01f)
            assertTrue("mute and end touch boxes do not overlap", c.mute.right <= c.end.left)
            // The camera sits left of mute, stop (while working) left of the camera.
            assertEquals(card.right - s.dp(146f), c.camera.centerX, 0.01f)
            assertEquals(c.mute.centerY, c.camera.centerY, 0.01f)
            assertTrue("camera and mute touch boxes do not overlap", c.camera.right <= c.mute.left)
            assertTrue("stop and camera touch boxes do not overlap", c.stop.right <= c.camera.left)
            assertTrue("room for the title left of the buttons", c.stop.left - c.labelX >= s.dp(80f))
        }
    }

    @Test
    fun theCameraButtonInTheOpenPillAsksForAPhotoAndCloses() {
        val p = Phone(1080, 2274, 2.625f)
        val s = p.placement.sizes
        val pill = p.placement.window()
        p.tap(pill.x + pill.w / 2f, pill.y + pill.h / 2f)
        p.frames()
        assertEquals(1.0, p.ui.motion.progress, 0.0)
        val c = PillLayout.controls(p.placement.open, s)
        assertEquals(PillTarget.CAMERA, PillLayout.openTarget(p.placement.open, s, 1.0, c.camera.centerX, c.camera.centerY))
        // Not before the card has grown enough for its controls.
        assertTrue(PillLayout.openTarget(p.placement.open, s, 0.3, c.camera.centerX, c.camera.centerY) != PillTarget.CAMERA)
        val (cx, cy) = p.onScreen(c.camera.centerX, c.camera.centerY)
        p.tap(cx, cy)
        assertEquals(listOf("voicePill:camera"), p.events)
        // The blob closes behind the camera.
        p.frames()
        assertEquals(PillMode.PILL, p.ui.mode)
        assertEquals(pill, p.placement.window())
    }

    @Test
    fun openPlacementKeepsEveryPillExactlyOnScreenAndSupportsArbitraryOffsets() {
        val s = PillSizes.of(2f)
        val screenW = 720
        val screenH = 1456
        val xs = listOf(0, s.margin, 40, screenW - s.pillW - 40, screenW - s.pillW - s.margin, screenW - s.pillW)
        for (x in xs) {
            val y = if (x == 40) screenH - s.pillH else s.margin
            val o = PillLayout.openWindow(x, y, s, screenW, screenH)
            assertEquals(PillRect(x, y, s.pillW, s.pillH), o.pillOnScreen)
            assertTrue(o.pillLeft in 0..(o.window.w - o.pillW))
            assertEquals(x, o.window.x + o.pillLeft)
            for (p in listOf(0.0, 0.2, 0.6, 1.0)) {
                val first = BlobShape.pieces(o.window.w.toDouble(), o.pillW.toDouble(), o.pillH.toDouble(), s.bodyH.toDouble(), o.side, p, s.radius.toDouble(), s.fillet.toDouble(), s.pillRadius.toDouble(), o.pillLeft.toDouble()).first()
                assertEquals(o.pillLeft.toDouble(), first.left, 1e-9)
                assertEquals(o.pillLeft.toDouble() + o.pillW, first.right, 1e-9)
            }
        }
    }

    @Test
    fun drawGuardHoldsTheOldVisualUntilWindowResizeCompletes() {
        val s = PillSizes.of(2f)
        val o = PillLayout.openWindow(0, s.margin, s, 720, 1456)
        assertTrue(PillDrawGuard.keepClosedPill(PillMode.OPEN, s.pillW, s.pillH, s, o))
        assertFalse(PillDrawGuard.keepClosedPill(PillMode.OPEN, o.window.w, o.window.h, s, o))
        assertTrue(PillDrawGuard.keepOpenLayout(PillMode.PILL, o.window.w, o.window.h, s, o))
        assertFalse(PillDrawGuard.keepOpenLayout(PillMode.PILL, s.pillW, s.pillH, s, o))
    }

    @Test
    fun stopIsOnlyHitWhenAllowedAndDoesNotStartEndOrHistory() {
        val p = Phone(1080, 2274, 2.625f)
        val s = p.placement.sizes
        p.tap(p.placement.window().x + s.pillW / 2f, p.placement.window().y + s.pillH / 2f)
        p.frames()
        val c = PillLayout.controls(p.placement.open, s)
        p.canStop = false
        assertTrue(PillLayout.openTarget(p.placement.open, s, 1.0, c.stop.centerX, c.stop.centerY) != PillTarget.STOP)
        p.canStop = true
        assertEquals(PillTarget.STOP, PillLayout.openTarget(p.placement.open, s, 1.0, c.stop.centerX, c.stop.centerY, true))
        val (sx, sy) = p.onScreen(c.stop.centerX, c.stop.centerY)
        p.touch(PillTouch.DOWN, sx, sy)
        p.touch(PillTouch.UP, sx, sy)
        assertTrue(p.events.contains("voicePill:stop"))
        assertFalse(p.holding)
        assertEquals(0, p.historyOpened)
        assertTrue(c.stop.right <= c.mute.left)
    }

    @Test
    fun openAfterDragAndAfterTuckNeverJumpsAndLayoutDuringCloseNeverReopens() {
        val (w, h, d) = Triple(1080, 2274, 2.625f)
        val p = Phone(w, h, d)
        val s = p.placement.sizes

        // Drag left to tuck, untuck, then open: pill must stay at exact untucked position on frame 0 and close back to it.
        val start = p.placement.window()
        p.touch(PillTouch.DOWN, start.x + start.w / 2f, start.y + start.h / 2f)
        p.touch(PillTouch.MOVE, 10f, start.y + 200f)
        p.touch(PillTouch.UP, 10f, start.y + 200f)
        assertEquals(PillMode.TUCKED_LEFT, p.ui.mode)
        val tucked = p.placement.window()
        p.tap(tucked.x + tucked.w / 2f, tucked.y + tucked.h / 2f)
        assertEquals(PillMode.PILL, p.ui.mode)
        val untucked = p.placement.window()
        p.tap(untucked.x + untucked.w / 2f, untucked.y + untucked.h / 2f)
        assertEquals(PillMode.OPEN, p.ui.mode)
        assertEquals("zero jump after untuck", untucked, p.placement.open.pillOnScreen)
        p.frames()

        // Closing: an extra layout callback mid-close must NOT re-open the blob!
        p.ui.close()
        assertEquals(0.0, p.ui.motion.target, 0.0)
        p.ui.startOpenIfReady()
        assertEquals("startOpenIfReady ignored while closing", 0.0, p.ui.motion.target, 0.0)
        p.frames()
        assertEquals(PillMode.PILL, p.ui.mode)
        assertEquals(untucked, p.placement.window())

        // Drag to right edge to tuck, untuck, open: zero jump on right side too.
        p.touch(PillTouch.DOWN, untucked.x + untucked.w / 2f, untucked.y + untucked.h / 2f)
        p.touch(PillTouch.MOVE, w - 5f, h - 100f)
        p.touch(PillTouch.UP, w - 5f, h - 100f)
        assertEquals(PillMode.TUCKED_RIGHT, p.ui.mode)
        val tuckedR = p.placement.window()
        p.tap(tuckedR.x + tuckedR.w / 2f, tuckedR.y + tuckedR.h / 2f)
        val untuckedR = p.placement.window()
        p.tap(untuckedR.x + untuckedR.w / 2f, untuckedR.y + untuckedR.h / 2f)
        assertEquals("zero jump after right untuck", untuckedR, p.placement.open.pillOnScreen)
        p.frames()
        p.ui.close()
        p.frames()
        assertEquals(untuckedR, p.placement.window())
    }
}
