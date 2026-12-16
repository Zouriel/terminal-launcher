package com.zouriel.terminal_launcher

import android.view.accessibility.AccessibilityEvent
import com.zouriel.terminal_launcher.ScreenCacheRules.Count
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenCacheRulesTest {
    private val own = "com.zouriel.terminal_launcher"
    private val sys: (String) -> Boolean = { it == "com.android.systemui" || it == "com.google.android.inputmethod.latin" }
    private fun count(type: Int, pkg: String?, app: String? = "org.telegram", ownInFront: Boolean = false) =
        ScreenCacheRules.count(type, pkg, app, own, ownInFront, sys)

    @Test fun eventsOfTheAppInFrontCountOursAndOthersDont() {
        val state = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        val content = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        val scrolled = AccessibilityEvent.TYPE_VIEW_SCROLLED
        assertEquals(Count.YES, count(content, "org.telegram"))
        assertEquals(Count.YES, count(scrolled, "org.telegram"))
        // Another app's content (a status bar clock, a background app): not the screen in front.
        assertEquals(Count.NO, count(content, "com.android.systemui"))
        assertEquals(Count.NO, count(content, "com.other"))
        // A new window: counted, and its app is followed from now on; the shade or keyboard count without taking over.
        assertEquals(Count.YES_NEW_APP, count(state, "com.android.settings"))
        assertEquals(Count.YES, count(state, "com.android.systemui"))
        assertEquals(Count.YES, count(state, "com.google.android.inputmethod.latin"))
        // Our own overlays (the pill, the question bubble) never count; our own screen only when it is in front.
        assertEquals(Count.NO, count(content, own, app = own))
        assertEquals(Count.NO, count(state, own))
        assertEquals(Count.YES_NEW_APP, count(state, own, ownInFront = true))
        assertEquals(Count.YES, count(content, own, app = own, ownInFront = true))
        // Other event kinds and events without a package don't.
        assertEquals(Count.NO, count(AccessibilityEvent.TYPE_VIEW_CLICKED, "org.telegram"))
        assertEquals(Count.NO, count(content, null))
    }

    @Test fun settleWaitsForQuietAndForTheFirstReactionAfterAnAction() {
        fun wait(now: Long, lastEvent: Long, lastAction: Long = 0, start: Long = 1000, max: Long = 1500) =
            ScreenCacheRules.settleWait(now, start, max, lastEvent, lastAction)
        // Nothing happening and no recent action: settled at once.
        assertEquals(0, wait(now = 1000, lastEvent = 500))
        // An event 50 ms ago: another 100 ms of quiet needed.
        assertEquals(100, wait(now = 1000, lastEvent = 950))
        // Just tapped, no event since: wait for the app to react (up to 800 ms after the tap).
        assertEquals(780, wait(now = 1000, lastEvent = 500, lastAction = 980))
        // The app reacted after the tap: back to the 150 ms of quiet.
        assertEquals(140, wait(now = 1000, lastEvent = 990, lastAction = 980))
        // The tap was long ago (no reaction): settled.
        assertEquals(0, wait(now = 1900, lastEvent = 500, lastAction = 1000))
        // A longer quiet (background snapshots): 400 ms.
        assertEquals(350, ScreenCacheRules.settleWait(1000, 1000, 3000, 950, 0, quietMs = 400))
        // Never past the cap.
        assertEquals(50, wait(now = 2450, lastEvent = 2440))
        assertEquals(0, wait(now = 2500, lastEvent = 2499))
    }

    private fun picture(w: Int, h: Int, grey: (Int, Int) -> Int) = IntArray(w * h) { i ->
        val g = grey(i % w, i / w)
        (0xff shl 24) or (g shl 16) or (g shl 8) or g
    }

    @Test fun theThumbnailAveragesSquareCells() {
        // 270 x 600 (a 1080 x 2400 screen at a quarter): 27 x 60 cells of 10 x 10.
        val half = picture(270, 600) { x, _ -> if (x < 135) 0 else 200 }
        val t = ScreenCacheRules.thumb(half, 270, 600)
        assertEquals(27, t.cols)
        assertEquals(60, t.rows)
        assertEquals(0, t.grey(0, 0))
        assertEquals(200, t.grey(26, 59))
        // The cell across the edge (x 130..139) is half and half.
        assertEquals(100, t.grey(13, 30))
        // 1080 x 2340 at a quarter (270 x 585): 58 whole rows.
        assertEquals(58, ScreenCacheRules.thumb(picture(270, 585) { _, _ -> 9 }, 270, 585).rows)
    }

    @Test fun changesAreCellsThatMovedPastTheThresholdBelowTheStatusBar() {
        val base = picture(270, 600) { _, y -> if (y / 20 % 2 == 0) 240 else 30 }
        val a = ScreenCacheRules.thumb(base, 270, 600)
        assertEquals(0, ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(base.copyOf(), 270, 600)))
        // A blinking cursor: 1 x 12 px in one cell moves it ~25 grey levels at most... one cell.
        val cursor = base.copyOf().also { for (y in 300 until 312) it[y * 270 + 100] = 0xff000000.toInt() }
        assertTrue(ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(cursor, 270, 600)) < ScreenCacheRules.CHANGED_CELLS)
        // A notification over the top quarter: many.
        val banner = base.copyOf().also { for (y in 20 until 150) for (x in 0 until 270) it[y * 270 + x] = 0xff808080.toInt() }
        assertTrue(ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(banner, 270, 600)) > 100)
        // The status bar's clock (the top rows) is skipped.
        val clock = base.copyOf().also { for (y in 0 until 20) for (x in 200 until 260) it[y * 270 + x] = 0xff000000.toInt() }
        val skip = ScreenCacheRules.statusRows(63, 1080)
        assertEquals(2, skip)
        assertTrue(ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(clock, 270, 600)) >= ScreenCacheRules.CHANGED_CELLS)
        assertEquals(0, ScreenCacheRules.changedCells(a, ScreenCacheRules.thumb(clock, 270, 600), skip))
        // The phone turned: everything changed.
        val turned = ScreenCacheRules.thumb(picture(600, 270) { _, _ -> 0 }, 600, 270)
        assertEquals(27 * 60, ScreenCacheRules.changedCells(a, turned))
    }

    @Test fun theVerdictNeedsTheSameCounterAppAndPicture() {
        assertEquals(true to "unchanged", ScreenCacheRules.verdict(5, "p", 5, "p", 0))
        assertEquals(true to "unchanged", ScreenCacheRules.verdict(5, "p", 5, "p", 1))
        assertFalse(ScreenCacheRules.verdict(null, null, 5, "p", null).first)
        assertEquals(false to "the screen changed (3 events)", ScreenCacheRules.verdict(5, "p", 8, "p", null))
        assertEquals(false to "another app is in front", ScreenCacheRules.verdict(5, "p", 5, "q", 0))
        assertEquals(false to "the screen looks different (2 cells)", ScreenCacheRules.verdict(5, "p", 5, "p", 2))
        assertEquals(false to "couldn't compare the screen", ScreenCacheRules.verdict(5, "p", 5, "p", null))
    }
}
