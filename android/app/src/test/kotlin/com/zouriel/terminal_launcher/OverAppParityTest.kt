package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pill over other apps doing what the home pill does: a tap on its card
 * opens the full message, a long press asks for history in place (not the
 * launcher), canvases from history reopen there, and files a listed canvas
 * shows are kept.
 */
class OverAppParityTest {
    private class Fx : PillEffects {
        val events = mutableListOf<String>()
        var historyOpened = 0
        override fun changed() {}
        override fun moved() {}
        override fun runFrames() {}
        override fun emit(event: String) { events += event }
        override fun hold(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() { historyOpened++ }
    }

    private fun open(activity: Boolean): Triple<PillInteraction, PillGesture, Fx> {
        val fx = Fx()
        val placement = PillPlacement(PillSizes.of(2.625f), 1080, 2274)
        val ui = PillInteraction(placement, { 0L }, fx, hasActivity = { activity })
        ui.open()
        ui.motion.snap()
        return Triple(ui, PillGesture(20f, ui), fx)
    }

    /** A point on the open card's text (left of the buttons, under the pill). */
    private fun cardPoint(ui: PillInteraction): Pair<Float, Float> {
        val o = ui.placement.open
        val card = o.card(ui.placement.sizes)
        val x = card.left + 12f * 2.625f
        val y = (card.top + card.bottom) / 2f
        assertEquals(PillTarget.CARD, ui.target(x, y))
        return x to y
    }

    @Test
    fun tapOnTheOpenCardAsksForTheFullMessageAndCloses() {
        val (ui, gesture, fx) = open(activity = true)
        assertEquals(PillMode.OPEN, ui.mode)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        gesture.onTouch(PillTouch.UP, x, y, x, y)
        assertEquals(listOf("voicePill:full"), fx.events)
        assertEquals(0.0, ui.motion.target, 0.0)
    }

    @Test
    fun withNothingDoneYetATapOnTheCardOnlyCloses() {
        val (ui, gesture, fx) = open(activity = false)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        gesture.onTouch(PillTouch.UP, x, y, x, y)
        assertTrue(fx.events.isEmpty())
        assertEquals(0.0, ui.motion.target, 0.0)
    }

    @Test
    fun longPressOnTheOpenCardClosesItAndAsksForHistory() {
        val (ui, gesture, fx) = open(activity = true)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        assertTrue(gesture.onLongPress())
        assertEquals(1, fx.historyOpened)
        assertEquals(PillMode.PILL, ui.mode)
        // Letting go afterwards does nothing more.
        gesture.onTouch(PillTouch.UP, x, y, x, y)
        assertTrue(fx.events.isEmpty())
    }

    @Test
    fun longPressAsksFlutterForHistoryInPlaceInsteadOfStartingTheLauncher() {
        val sent = mutableListOf<String>()
        assertFalse("no engine: the launcher is brought forward instead", PillHistoryAsk.ask(null))
        assertTrue(PillHistoryAsk.ask { sent += it })
        assertEquals(listOf("voicePill:historyOverApp"), sent)
    }

    @Test
    fun aCanvasEventRoundTripsEveryKindOfBlock() {
        val update = CanvasUpdate(
            listOf(
                CanvasBlock.Text("b1", listOf(
                    MdNode.Heading(1, listOf(MdRun("Title"))),
                    MdNode.Paragraph(listOf(MdRun("bold", bold = true), MdRun(" link", link = "https://example.com"))),
                    MdNode.Item("1.", 1, listOf(MdRun("item", italic = true))),
                    MdNode.Quote(listOf(MdRun("q", strike = true))),
                    MdNode.Code("kt", "val x = 1"),
                    MdNode.Rule,
                    MdNode.Table(listOf(listOf(listOf(MdRun("a")), listOf(MdRun("b", code = true)))), listOf("l", "r")),
                ), truncated = true),
                CanvasBlock.Mono("b2", "out\nput"),
                CanvasBlock.Gallery("b3", listOf(CanvasImage(path = "/c/show-1-1.img", caption = "one"), CanvasImage(url = "https://example.com/a.png"))),
                CanvasBlock.Video("b4", CanvasVideo(path = "/c/show-1-2.mp4", urls = listOf("u1", "u2"), headers = mapOf("Referer" to "r"), title = "t", caption = "c", page = "p")),
                CanvasBlock.Pdf("b5", "/c/show-1-3.pdf", "doc.pdf", listOf("/c/show-1-3-p0.jpg"), 4, "cap"),
                CanvasBlock.Notice("b6", "couldn't"),
            ),
            title = "All kinds",
            fresh = true,
        )
        assertEquals(update, CanvasJson.parseEvent(CanvasJson.event(update)))
        assertNull(CanvasJson.parseEvent("agentShow:{not json"))
        assertNull(CanvasJson.parseEvent("voicePill:mute"))
    }

    @Test
    fun aHistoryCanvasIsRebuiltFromItsShowsInOrder() {
        val first = CanvasJson.event(CanvasUpdate(listOf(CanvasBlock.Mono("a", "one")), "Report", fresh = true))
        val second = CanvasJson.event(CanvasUpdate(listOf(CanvasBlock.Mono("b", "two"))))
        val doc = PillCards.canvas(listOf(first, second), "")
        assertNotNull(doc)
        assertEquals(listOf("a", "b"), doc!!.blocks.map { it.id })
        assertEquals("Report", doc.title)
        assertTrue("reopened as its own canvas", doc.fresh)
        assertNull(PillCards.canvas(listOf("garbage"), "x"))
    }

    @Test
    fun aMessageShowsAsTextUnderItsTitle() {
        val mono = PillCards.text("$ ls", "a\nb", mono = true)
        assertEquals("$ ls", mono.title)
        assertEquals(listOf(CanvasBlock.Mono("m1", "a\nb")), mono.blocks)
        val empty = PillCards.text("$ true", "  ", mono = true)
        assertEquals("(no output)", (empty.blocks.single() as CanvasBlock.Mono).text)
        val md = PillCards.text("done", "# Hi\n\nthere", mono = false)
        assertTrue(md.blocks.single() is CanvasBlock.Text)
    }

    @Test
    fun theCardShowsOnlyOverAnotherAppWithThePermission() {
        assertTrue(PillCards.canShow(launcherInFront = false, canDraw = true))
        assertFalse(PillCards.canShow(launcherInFront = true, canDraw = true))
        assertFalse(PillCards.canShow(launcherInFront = false, canDraw = false))
    }

    @Test
    fun historyRowsComeFromFlutterMaps() {
        val row = PillHistoryRow.from(mapOf("kind" to "canvas", "title" to "T", "subtitle" to "canvas · now"))
        assertTrue(row.canvas)
        assertEquals("done", row.state)
        assertEquals(PillHistoryRow("entry", "", "", "failed"), PillHistoryRow.from(mapOf("state" to "failed")))
    }

    @Test
    fun filesACanvasInHistoryShowsAreKeptPastTheirAge() {
        val now = 100L * ShowCache.MAX_AGE_MS
        val old = (1..6).map { "show-${now - ShowCache.MAX_AGE_MS - it * 1000}-$it.img" }
        val history = """{"version":1,"entries":[{"events":["agentShow:{\"blocks\":[{\"path\":\"/data/cache/phone-show/${old[4]}\"}]}"]}]}"""
        val kept = ShowCache.inHistory(history)
        assertEquals(setOf(old[4]), kept)
        val stale = ShowCache.stale(old, now, kept)
        // The newest three stay as before; of the rest only the listed one stays.
        assertFalse(old[4] in stale)
        assertEquals(old.drop(3).filter { it != old[4] }.toSet(), stale.toSet())
        // Without history it would have gone.
        assertTrue(old[4] in ShowCache.stale(old, now))
    }

    @Test
    fun keptHistoryFilesAreStillBounded() {
        val now = 100L * ShowCache.MAX_AGE_MS
        val files = (1..4).map { "show-${now - it * 1000}-$it.mp4" }
        val stale = ShowCache.stale(files, now, files.toSet()) { ShowCache.MAX_HISTORY_BYTES / 3 }
        assertEquals(listOf(files[3]), stale)
    }

    @Test
    fun takingKeysOnlyFlipsNotFocusable() {
        // The window manager adds flags of its own (hardware acceleration) to
        // the card's params; taking keys and handing them back keeps them.
        val hw = android.view.WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
        val idle = ViewerFocus.flags(false) or hw
        val using = ViewerFocus.withKeys(idle, true)
        assertTrue(ViewerFocus.takesKeys(using))
        assertFalse(ViewerFocus.takesKeys(idle))
        assertEquals(ViewerFocus.flags(true) or hw, using)
        assertEquals(idle, ViewerFocus.withKeys(using, false))
    }

    @Test
    fun selectionBarSitsAboveTheSelectionOrBelowWhenNoRoom() {
        assertEquals(100 - 10 - 40, TextActionsPlace.y(selTop = 100, selBottom = 130, barH = 40, hostH = 1000, gap = 10))
        assertEquals(30 + 10, TextActionsPlace.y(selTop = 5, selBottom = 30, barH = 40, hostH = 1000, gap = 10))
        // Below, clear of the end handle.
        assertEquals(30 + 10 + 30, TextActionsPlace.y(selTop = 5, selBottom = 30, barH = 40, hostH = 1000, gap = 10, handle = 30))
        // No room above or below (Select all): mid-card, never under a handle or the pill at the top.
        assertEquals(480, TextActionsPlace.y(selTop = 5, selBottom = 995, barH = 40, hostH = 1000, gap = 10, handle = 30))
        assertEquals(480, TextActionsPlace.y(selTop = -400, selBottom = 3000, barH = 40, hostH = 1000, gap = 10, handle = 30))
        assertEquals(150 - 50, TextActionsPlace.x(selLeft = 100, selRight = 200, barW = 100, hostW = 1000))
        assertEquals(0, TextActionsPlace.x(selLeft = 0, selRight = 20, barW = 100, hostW = 1000))
        assertEquals(900, TextActionsPlace.x(selLeft = 980, selRight = 1000, barW = 100, hostW = 1000))
    }

    // ------------------------------------------------------------ swipe down

    private fun gestureAt(clock: LongArray): Triple<PillInteraction, PillGesture, Fx> {
        val fx = Fx()
        val placement = PillPlacement(PillSizes.of(2.625f), 1080, 2274)
        val ui = PillInteraction(placement, { 0L }, fx, hasActivity = { true })
        ui.open()
        ui.motion.snap()
        return Triple(ui, PillGesture(8 * 2.625f, ui, 2.625f) { clock[0] }, fx)
    }

    @Test
    fun aSlowSwipeDownOnTheOpenCardClosesItWithoutOpeningTheMessage() {
        val clock = longArrayOf(0L)
        val (ui, gesture, fx) = gestureAt(clock)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        // 60 dp down over 1.2 s: slow (no fling) but past home's 48 dp.
        for (i in 1..12) {
            clock[0] += 100
            val yy = y + i * 5f * 2.625f
            gesture.onTouch(PillTouch.MOVE, x, yy, x, yy)
        }
        val end = y + 60f * 2.625f
        gesture.onTouch(PillTouch.UP, x, end, x, end)
        assertTrue("no full message on a swipe", fx.events.isEmpty())
        assertEquals(0.0, ui.motion.target, 0.0)
    }

    @Test
    fun aQuickFlickDownClosesTheOpenCard() {
        val clock = longArrayOf(0L)
        val (ui, gesture, fx) = gestureAt(clock)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        clock[0] += 16
        val y1 = y + 12f * 2.625f // 12 dp in 16 ms: a fling
        gesture.onTouch(PillTouch.MOVE, x, y1, x, y1)
        gesture.onTouch(PillTouch.UP, x, y1, x, y1)
        assertTrue(fx.events.isEmpty())
        assertEquals(0.0, ui.motion.target, 0.0)
    }

    @Test
    fun aShortSlowDragOnTheOpenCardNeitherClosesNorTaps() {
        val clock = longArrayOf(0L)
        val (ui, gesture, fx) = gestureAt(clock)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        for (i in 1..4) {
            clock[0] += 200
            val yy = y + i * 5f * 2.625f
            gesture.onTouch(PillTouch.MOVE, x, yy, x, yy)
        }
        val end = y + 20f * 2.625f
        gesture.onTouch(PillTouch.UP, x, end, x, end)
        assertTrue(fx.events.isEmpty())
        assertEquals(PillMode.OPEN, ui.mode)
        assertEquals(1.0, ui.motion.target, 0.0)
    }

    @Test
    fun swipingUpOnTheOpenCardDoesNotClose() {
        val clock = longArrayOf(0L)
        val (ui, gesture, _) = gestureAt(clock)
        val (x, y) = cardPoint(ui)
        gesture.onTouch(PillTouch.DOWN, x, y, x, y)
        for (i in 1..10) {
            clock[0] += 10
            val yy = y - i * 8f * 2.625f
            gesture.onTouch(PillTouch.MOVE, x, yy, x, yy)
        }
        val end = y - 80f * 2.625f
        gesture.onTouch(PillTouch.UP, x, end, x, end)
        assertEquals(1.0, ui.motion.target, 0.0)
    }

    private val d = 2.625f
    private fun swipe() = SwipeToClose(d, 8 * d, 400L)

    @Test
    fun historyHeaderDragDownPast48dpCloses() {
        val s = swipe()
        s.down(100f, 100f, 0L, inContent = false)
        var t = 0L
        for (i in 1..12) {
            t += 100
            assertFalse(s.move(100f, 100f + i * 5 * d, t, atTop = true))
        }
        assertTrue(s.up(100f + 60 * d, t + 100))
        assertTrue(s.closed)
    }

    @Test
    fun historyHeaderShortSlowDragDoesNotClose() {
        val s = swipe()
        s.down(100f, 100f, 0L, inContent = false)
        var t = 0L
        for (i in 1..6) {
            t += 200
            s.move(100f, 100f + i * 5 * d, t, atTop = true)
        }
        assertFalse(s.up(100f + 30 * d, t + 200))
    }

    @Test
    fun scrollingContentThatIsNotAtItsTopScrollsAndNeverCloses() {
        val s = swipe()
        s.down(100f, 300f, 0L, inContent = true)
        var t = 0L
        for (i in 1..30) {
            t += 16
            assertFalse("scrolls back up, never closes", s.move(100f, 300f + i * 12 * d, t, atTop = false))
        }
        assertFalse(s.up(300f + 360 * d, t + 16))
        assertFalse(s.closed)
    }

    @Test
    fun scrollingContentPulledDownPastItsTopCloses() {
        val s = swipe()
        s.down(100f, 300f, 0L, inContent = true)
        var t = 0L
        // Scrolls up to its top first, then is pulled further down.
        for (i in 1..5) {
            t += 16
            assertFalse(s.move(100f, 300f + i * 6 * d, t, atTop = false))
        }
        t += 16
        assertTrue(s.move(100f, 300f + 5 * 6 * d + 11 * d, t, atTop = true))
        assertTrue(s.closed)
    }

    @Test
    fun scrollingContentUpwardsNeverCloses() {
        val s = swipe()
        s.down(100f, 600f, 0L, inContent = true)
        var t = 0L
        for (i in 1..20) {
            t += 16
            assertFalse(s.move(100f, 600f - i * 15 * d, t, atTop = true))
        }
        assertFalse(s.up(600f - 300 * d, t + 16))
    }

    @Test
    fun aLongPressThatSelectsTextNeverCloses() {
        val s = swipe()
        s.down(100f, 300f, 0L, inContent = true)
        // Held still past the long-press time, then dragged down (extending a selection).
        assertFalse(s.move(100f, 300f + 2 * d, 600L, atTop = true))
        assertFalse(s.move(100f, 300f + 40 * d, 700L, atTop = true))
        assertFalse(s.move(100f, 300f + 80 * d, 800L, atTop = true))
        assertFalse(s.up(300f + 80 * d, 900L))
        assertFalse(s.closed)
    }

    @Test
    fun aSidewaysSwipeDoesNotClose() {
        val s = swipe()
        s.down(100f, 300f, 0L, inContent = false)
        assertFalse(s.move(100f + 30 * d, 300f + 10 * d, 16L, atTop = true))
        assertFalse(s.move(100f + 80 * d, 300f + 30 * d, 32L, atTop = true))
        assertFalse(s.up(300f + 60 * d, 48L))
    }
}
