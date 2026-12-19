package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneError
import com.zouriel.terminal_launcher.PhoneWatchRules.Reason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

class PhoneWatchRulesTest {
    private fun parse(vararg a: String) = PhoneWatchRules.parse(a.toList())

    @Test fun noConditionMeansUntilChangeWithTheDefaults() {
        val r = parse()
        assertTrue(r.untilChange)
        assertEquals(2.0, r.fps, 0.0)
        assertEquals(60_000L, r.timeoutMs)
        assertEquals(0, r.sheet)
        assertEquals(.5f, r.scale)
        assertNull(r.out)
        assertTrue(r.needsFrames)
        assertFalse(r.needsText)
    }

    @Test fun conditionsAndOptionsParse() {
        val t = parse("--until-text", "Skip ad", "--timeout", "120")
        assertEquals("Skip ad", t.untilText)
        assertFalse("another condition replaces the default", t.untilChange)
        assertEquals(120_000L, t.timeoutMs)
        // Text-only: no screenshots at all while it waits.
        assertFalse(t.needsFrames)
        assertTrue(t.needsText)
        val both = parse("--until-change", "--until-gone", "Loading", "--until-still", "1.5", "--fps", "4",
            "--sheet", "6", "--out", "/root/w", "--scale", "0.3")
        assertTrue(both.untilChange)
        assertEquals("Loading", both.untilGone)
        assertEquals(1500L, both.untilStillMs)
        assertEquals(4.0, both.fps, 0.0)
        assertEquals(6, both.sheet)
        assertEquals("/root/w", both.out)
        assertEquals(.3f, both.scale)
        // A sheet alone still needs frames even with a text condition.
        assertTrue(parse("--until-text", "x", "--sheet", "4").needsFrames)
    }

    @Test fun badOptionsAreRefusedWithTheUsage() {
        val bad = listOf(
            listOf("--fps", "5"), listOf("--fps", "0"), listOf("--timeout", "601"), listOf("--timeout", "0"),
            listOf("--timeout"), listOf("--sheet", "1"), listOf("--sheet", "17"), listOf("--out", "rel/dir"),
            listOf("--scale", "2"), listOf("--until-text", " "), listOf("--until-still", "0.1"), listOf("--bogus"), listOf("now"),
        )
        for (args in bad) {
            try { PhoneWatchRules.parse(args); fail("accepted $args") } catch (e: PhoneError) {
                assertTrue("$args: ${e.message}", e.message!!.contains("usage: phone screen watch"))
            }
        }
        // The upper limits themselves are fine.
        assertEquals(600_000L, parse("--timeout", "600").timeoutMs)
        assertEquals(16, parse("--sheet", "16").sheet)
    }

    @Test fun untilChangeReturnsOnTheFirstMeaningfulChangeNotTheBaseline() {
        val w = PhoneWatchRules.Watch(parse(), 1000)
        assertTrue("the first frame is the baseline, kept", w.onFrame(1000, null))
        assertNull(w.check(1000))
        // A cursor blink or spinner (below the threshold): dropped, not a change.
        assertFalse(w.onFrame(1500, PhoneWatchRules.CHANGED_CELLS - 1))
        assertNull(w.check(1500))
        assertTrue(w.onFrame(2000, PhoneWatchRules.CHANGED_CELLS))
        assertEquals(Reason.CHANGED, w.check(2000))
        assertEquals(3, w.frames)
        assertEquals(2, w.kept)
        assertEquals(1, w.changes)
    }

    @Test fun itTimesOutWhenNothingHappens() {
        val w = PhoneWatchRules.Watch(parse("--timeout", "5"), 0)
        w.onFrame(0, null)
        var t = 500L
        while (t < 5000) { w.onFrame(t, 0); assertNull("at $t", w.check(t)); t += 500 }
        assertEquals(Reason.TIMEOUT, w.check(5000))
        assertEquals(3, Reason.TIMEOUT.exitCode)
    }

    @Test fun textConditionsFollowTheScreensText() {
        val appear = PhoneWatchRules.Watch(parse("--until-text", "Skip"), 0)
        assertNull("not read yet", appear.check(100, textSeen = null))
        assertNull(appear.check(200, textSeen = false))
        assertEquals(Reason.TEXT, appear.check(300, textSeen = true))
        val gone = PhoneWatchRules.Watch(parse("--until-gone", "Loading"), 0)
        assertNull(gone.check(100, goneSeen = null))
        assertNull(gone.check(200, goneSeen = true))
        assertEquals(Reason.GONE, gone.check(300, goneSeen = false))
        // Text conditions don't return on a picture change unless --until-change is asked too.
        val textOnly = PhoneWatchRules.Watch(parse("--until-text", "Skip", "--sheet", "3"), 0)
        textOnly.onFrame(0, null); textOnly.onFrame(500, 400)
        assertNull(textOnly.check(500, textSeen = false))
        val either = PhoneWatchRules.Watch(parse("--until-text", "Skip", "--until-change"), 0)
        either.onFrame(0, null); either.onFrame(500, 400)
        assertEquals(Reason.CHANGED, either.check(500, textSeen = false))
        assertEquals(Reason.TEXT, either.check(500, textSeen = true))
    }

    @Test fun textMatchesVisibleWordsAnyCase() {
        fun node(text: String?, desc: String? = null, visible: Boolean = true) =
            SnapNode(null, text, desc, visible, 0, 0, 10, 10, false, false)
        val nodes = listOf(node("Video"), node(null, "Skip Ad button"), node("Hidden", visible = false))
        assertTrue(PhoneWatchRules.textOnScreen("skip ad", nodes))
        assertTrue(PhoneWatchRules.textOnScreen("Video", nodes))
        assertFalse(PhoneWatchRules.textOnScreen("Hidden", nodes))
        assertFalse(PhoneWatchRules.textOnScreen("Close", nodes))
    }

    @Test fun stillWaitsForQuietAfterTheLastChange() {
        val w = PhoneWatchRules.Watch(parse("--until-still", "2"), 0)
        w.onFrame(0, null)
        assertNull("one frame proves nothing", w.check(0))
        w.onFrame(500, 50); w.onFrame(1000, 50); w.onFrame(1500, 50)
        assertNull(w.check(3000))
        w.onFrame(3500, 0)
        assertEquals(Reason.STILL, w.check(3500))
    }

    @Test fun framesDontBurstAfterASlowCapture() {
        val w = PhoneWatchRules.Watch(parse("--fps", "2"), 0)
        assertEquals(500, w.nextFrameAt(0, 40))
        // The capture took longer than a period: the next is half a period later, not at once.
        assertEquals(1950, w.nextFrameAt(500, 1700))
        assertEquals(250, PhoneWatchRules.periodMs(4.0))
    }

    @Test fun oneWatchAtATime() {
        val slot = PhoneWatchRules.Slot()
        assertFalse(slot.stop())
        val first = slot.start()
        assertTrue(slot.isCurrent(first))
        // A second watch stops the first.
        val second = slot.start()
        assertFalse(slot.isCurrent(first))
        assertTrue(slot.isCurrent(second))
        // The first ending doesn't end the second.
        slot.finish(first)
        assertTrue(slot.isCurrent(second))
        // `phone screen watch stop`.
        assertTrue(slot.stop())
        assertFalse(slot.isCurrent(second))
        assertFalse(slot.active)
        slot.finish(second)
        assertFalse(slot.stop())
    }

    private fun picture(w: Int, h: Int, grey: (Int, Int) -> Int) = IntArray(w * h) { i ->
        val g = grey(i % w, i / w)
        (0xff shl 24) or (g shl 16) or (g shl 8) or g
    }

    @Test fun theStatusBarClockAndOurOwnPillAreNotAChange() {
        // A 1080 x 2400 screen thumbnailed at 270 x 600: 27 x 60 cells of 40 screen px.
        val base = picture(270, 600) { x, y -> (x * 7 + y * 3) % 200 + 20 }
        val a = ScreenCacheRules.thumb(base, 270, 600)
        val skip = ScreenCacheRules.statusRows(63, 1080)
        // The clock ticking in the status bar, and the battery icon.
        val clock = base.copyOf().also { for (y in 2 until 14) for (x in 10 until 50) it[y * 270 + x] = 0xff000000.toInt() }
        val ticked = ScreenCacheRules.thumb(clock, 270, 600)
        assertTrue("without the skip it would count", ScreenCacheRules.changedCells(a, ticked) >= PhoneWatchRules.CHANGED_CELLS)
        assertEquals(0, ScreenCacheRules.changedCells(a, ticked, skip))
        // The launcher's pill animating at (390..690, 150..250) on screen: left out by its window.
        val pill = base.copyOf().also { for (y in 38 until 62) for (x in 98 until 172) it[y * 270 + x] = 0xffffffff.toInt() }
        val withPill = ScreenCacheRules.thumb(pill, 270, 600)
        assertTrue(ScreenCacheRules.changedCells(a, withPill, skip) >= PhoneWatchRules.CHANGED_CELLS)
        val ignore = PhoneWatchRules.ignoredCells(listOf(intArrayOf(390, 150, 690, 250)), 1080, a.cols, a.rows)
        assertEquals(0, ScreenCacheRules.changedCells(a, withPill, skip, ignore = ignore))
        // A real change elsewhere still counts with the pill ignored.
        val app = pill.copyOf().also { for (y in 300 until 400) for (x in 0 until 270) it[y * 270 + x] = 0xff000000.toInt() }
        assertTrue(ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(app, 270, 600), skip, ignore = ignore) > 100)
        assertNull(PhoneWatchRules.ignoredCells(emptyList(), 1080, 27, 60))
    }

    @Test fun ignoredCellsCoverExactlyTheRectsCells() {
        val m = PhoneWatchRules.ignoredCells(listOf(intArrayOf(40, 40, 80, 80)), 1080, 27, 60)!!
        assertEquals(listOf(27 + 1), m.indices.filter { m[it] })
        // Off-screen parts are clamped, empty rects ignored.
        val edge = PhoneWatchRules.ignoredCells(listOf(intArrayOf(1060, 2390, 1200, 2600), intArrayOf(5, 5, 5, 5)), 1080, 27, 60)!!
        assertEquals(listOf(59 * 27 + 26), edge.indices.filter { edge[it] })
    }

    @Test fun theSheetIsANearSquareGrid() {
        // Six portrait frames (540 x 1200): 4 columns, 2 rows, 360 px cells.
        assertEquals(PhoneWatchRules.Grid(4, 2, 360, 800), PhoneWatchRules.sheetGrid(6, 540, 1200))
        assertEquals(PhoneWatchRules.Grid(2, 1, 540, 1200), PhoneWatchRules.sheetGrid(2, 540, 1200))
        // Landscape: fewer columns.
        assertEquals(2, PhoneWatchRules.sheetGrid(4, 1200, 540).cols)
        assertEquals("+0.0s", PhoneWatchRules.offsetLabel(0))
        assertEquals("+12.3s", PhoneWatchRules.offsetLabel(12_340))
    }

    @Test fun theResultIsOneShortLine() {
        fun node(text: String?, desc: String? = null) = SnapNode(null, text, desc, true, 0, 0, 1, 1, false, false)
        val words = PhoneWatchRules.summary(listOf(node("Settings"), node("Network\n& internet"), node("Settings"), node(null, "Search")))
        assertEquals("Settings | Network & internet | Search", words)
        val long = PhoneWatchRules.summary((1..100).map { node("item $it") })
        assertTrue(long.length <= PhoneWatchRules.SUMMARY_CHARS && long.endsWith("…"))
        assertEquals("changed  1.4s  /tmp/phone-watch/frame-003.jpg  com.android.settings  Settings | Search",
            PhoneWatchRules.line(Reason.CHANGED, 1400, "/tmp/phone-watch/frame-003.jpg", "com.android.settings", "Settings | Search"))
        assertEquals("timeout  60.0s  -  -", PhoneWatchRules.line(Reason.TIMEOUT, 60_000, null, "", ""))
    }

    @Test fun onlyTheWatchsOwnFilesAreCleared() {
        assertTrue(PhoneWatchRules.isWatchFile("frame-001.jpg"))
        assertTrue(PhoneWatchRules.isWatchFile("frame-1234.jpg"))
        assertTrue(PhoneWatchRules.isWatchFile("sheet.jpg"))
        assertTrue(PhoneWatchRules.isWatchFile("sheet.jpg.part"))
        assertFalse(PhoneWatchRules.isWatchFile("notes.txt"))
        assertFalse(PhoneWatchRules.isWatchFile("frame-1.jpg"))
        assertFalse(PhoneWatchRules.isWatchFile("my-sheet.jpg"))
    }

    @Test fun theDocsTellAgentsAboutIt() {
        var here = File(System.getProperty("user.dir")).absoluteFile
        var docs: File? = null
        while (here.parentFile != null && docs == null) {
            docs = listOf("src/main/assets/rootfs-overlay/usr/share/terminal-launcher", "android/app/src/main/assets/rootfs-overlay/usr/share/terminal-launcher")
                .map { File(here, it) }.firstOrNull { it.isDirectory }
            here = here.parentFile
        }
        for (name in listOf("rules.md", "skills/phone/SKILL.md")) {
            assertTrue(name, File(docs, name).readText().contains("phone screen watch"))
        }
        assertTrue(File(docs, "skills/phone/SKILL.md").readText().contains("--until-text \"Skip\" --timeout 120 && phone screen tap-text \"Skip\""))
    }
}
