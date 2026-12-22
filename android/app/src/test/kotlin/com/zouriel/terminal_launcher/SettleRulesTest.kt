package com.zouriel.terminal_launcher

import com.zouriel.terminal_launcher.SettleRules.Look
import com.zouriel.terminal_launcher.SettleRules.Verdict
import com.zouriel.terminal_launcher.SettleRules.Video
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** When the screen counts as settled: a wrong "settled" makes an agent act on a half-loaded screen. */
class SettleRulesTest {
    private val w = 1080
    private val screen = Box(0, 0, 1080, 2400)
    private val reel = Box(0, 300, 1080, 2300)

    private fun thumb(vararg lit: Box) = ScreenCacheRules.Thumb(135, 300, ByteArray(135 * 300).also { for (b in lit) for (r in b.top / 8 until b.bottom / 8) for (c in b.left / 8 until b.right / 8) it[r * 135 + c] = 90 })
    private fun target(kind: String, b: Box, source: LabelSource = LabelSource.TREE) = Target(kind, "x", b, b.cx, b.cy, source = source)

    @Test fun settledNeedsQuietEventsStillPicturesAndNothingLoading() {
        val ok = Look(600, 0, still = true, inPlace = true)
        assertEquals(Verdict.SETTLED, SettleRules.decide(ok))
        for (not in listOf(ok.copy(eventsIn = 40), ok.copy(still = false), ok.copy(inPlace = false), ok.copy(busy = true), ok.copy(blank = true))) assertEquals("$not", Verdict.WAIT, SettleRules.decide(not))
        // The usual limit; longer only while something says it is loading, or a part has just gone empty.
        assertEquals(Verdict.TIMEOUT, SettleRules.decide(ok.copy(now = 1500, still = false)))
        assertEquals(Verdict.WAIT, SettleRules.decide(ok.copy(now = 1600, busy = true)))
        assertEquals(Verdict.TIMEOUT, SettleRules.decide(ok.copy(now = 5000, busy = true)))
        assertEquals(Verdict.WAIT, SettleRules.decide(ok.copy(now = 2900, blank = true)))
        assertEquals(Verdict.TIMEOUT, SettleRules.decide(ok.copy(now = 3000, blank = true)))
        // Nothing is different yet: a slow app may only be about to react.
        assertEquals(Verdict.WAIT, SettleRules.decide(ok.copy(now = 1700, effect = false)))
        assertEquals(Verdict.SETTLED, SettleRules.decide(ok.copy(now = 2000, effect = false)))
        // Loaded just now, still coming in: not cut off by the usual limit.
        assertEquals(Verdict.WAIT, SettleRules.decide(ok.copy(now = 1900, eventsIn = 30, loadingAt = 1400)))
        assertEquals(Verdict.TIMEOUT, SettleRules.decide(ok.copy(now = 2600, eventsIn = 30, loadingAt = 1400)))
    }

    @Test fun onlyAVideoThatMovedBeforeAndWasNotTappedIsIgnored() {
        val now = listOf(Video(reel, surface = true, moving = false))
        fun ignored(before: List<Video>, landed: Boolean = false, after: List<Video> = now) = SettleRules.ignorable(before, after) { landed }
        assertEquals(listOf(reel), ignored(listOf(Video(reel, true, moving = true))))
        assertEquals("it stood still before", emptyList<Box>(), ignored(listOf(Video(reel, true, moving = false))))
        assertEquals("it wasn't there before", emptyList<Box>(), ignored(emptyList()))
        assertEquals("tapped", emptyList<Box>(), ignored(listOf(Video(reel, true, true)), landed = true))
        assertEquals("only its id says video", emptyList<Box>(), ignored(listOf(Video(reel, false, true)), after = listOf(Video(reel, false, false))))
        assertEquals("it is gone, or elsewhere", emptyList<Box>(), ignored(listOf(Video(reel, true, true)), after = listOf(Video(Box(0, 300, 1080, 900), true, false))))
    }

    @Test fun aTapOnAButtonOverAVideoIsTheButtons() {
        val like = Box(900, 1500, 1040, 1640)
        assertFalse(SettleRules.landedIn(reel, 970, 1570, target("button", like)))
        assertTrue(SettleRules.landedIn(reel, 540, 1300, target("video", reel)))
        assertTrue("the card the video is in", SettleRules.landedIn(reel, 540, 1300, target("item", Box(0, 200, 1080, 2400))))
        assertTrue("a feed scrolled", SettleRules.landedIn(reel, 540, 1300, target("scroll", screen)))
        assertTrue("a bare position", SettleRules.landedIn(reel, 540, 1300, target("point", Box(540, 1300, 541, 1301))))
        assertTrue("a shape in the video", SettleRules.landedIn(reel, 970, 1570, target("icon", like, LabelSource.SHAPE)))
        assertFalse(SettleRules.landedIn(reel, 540, 200, target("button", Box(0, 150, 1080, 250))))
    }

    @Test fun changesOutsideTheIgnoredVideoCount() {
        val inside = thumb(Box(200, 800, 400, 1000)); val outside = thumb(Box(200, 800, 400, 1000), Box(80, 80, 240, 160))
        assertNotNull(SettleRules.changed(thumb(), inside, screen, w))
        assertNull(SettleRules.changed(thumb(), inside, screen, w, listOf(reel)))
        assertEquals(Box(80, 80, 240, 160), SettleRules.changed(thumb(), outside, screen, w, listOf(reel)))
        assertNull("the status bar is not in the area", SettleRules.changed(thumb(), thumb(Box(800, 0, 1000, 40)), Box(0, 64, 1080, 2400), w))
        assertNull("one cell is noise", SettleRules.changed(thumb(), thumb(Box(80, 80, 88, 88)), screen, w))
        // Playing or paused is the same question about the video's own part.
        assertNotNull(SettleRules.changed(thumb(), inside, reel, w)); assertNull(SettleRules.changed(inside, inside, reel, w))
    }

    @Test fun aBlinkingCursorIsNotAChangeButTextIs() {
        val field = Box(0, 2200, 900, 2320)
        val cursor = thumb(Box(96, 2224, 104, 2288))
        assertNotNull(SettleRules.changed(thumb(), cursor, screen, w))
        assertNull(SettleRules.changed(thumb(), cursor, screen, w, field = field))
        assertNotNull(SettleRules.changed(thumb(), thumb(Box(96, 2224, 160, 2288)), screen, w, field = field))
        assertNotNull(SettleRules.changed(thumb(), thumb(Box(96, 1000, 104, 1064)), screen, w, field = field))
    }

    @Test fun aScreenThatWasEmptiedIsNotDone() {
        assertTrue(SettleRules.emptied(0.0, .5))
        assertTrue("a page with little on it, cleared", SettleRules.emptied(.62, .81))
        assertFalse("as empty as before", SettleRules.emptied(.62, .62))
        assertFalse("one row less", SettleRules.emptied(.5, .58))
        assertFalse(SettleRules.emptied(0.0, .2))
    }

    @Test fun aSmallThingGoingRoundInAnEmptyPlaceIsASpinner() {
        val a = Box(480, 592, 600, 680); val b = Box(480, 560, 584, 688)
        assertTrue(SettleRules.spins(a, b, w, emptyList()))
        assertFalse("seen once", SettleRules.spins(null, b, w, emptyList()))
        assertFalse("the tree knows it", SettleRules.spins(a, b, w, listOf(Box(400, 500, 700, 700))))
        assertFalse("elsewhere: something moving along", SettleRules.spins(a, Box(700, 592, 820, 680), w, emptyList()))
        assertFalse("digits of a clock", SettleRules.spins(Box(300, 500, 700, 560), Box(300, 500, 700, 560), w, emptyList()))
    }

    @Test fun aPictureThatDidNotComeInTimeProvesNothing() {
        assertTrue(SettleRules.still(compared = true, moved = false, late = true))
        assertFalse(SettleRules.still(compared = true, moved = true, late = false))
        assertTrue("an app that can't be photographed", SettleRules.still(compared = false, moved = false, late = false))
        assertFalse(SettleRules.still(compared = false, moved = false, late = true))
        val l = Look(1620, 0, still = false, inPlace = true, loadingAt = 1620)
        assertEquals("one more try", Verdict.WAIT, SettleRules.decide(l))
        assertEquals(Verdict.TIMEOUT, SettleRules.decide(l.copy(now = 3200, loadingAt = 1620)))
    }

    @Test fun theReplySaysHowItEnded() {
        assertEquals("settled", SettleRules.line(Verdict.SETTLED, 640, emptyList(), null, null, false, null))
        assertEquals("settled (ignored moving video 0,300-1080,2300)", SettleRules.line(Verdict.SETTLED, 900, listOf(reel), null, null, false, null))
        assertEquals("video paused, settled", SettleRules.line(Verdict.SETTLED, 700, emptyList(), null, null, false, false))
        assertTrue("no effect" in SettleRules.line(Verdict.SETTLED, 2010, emptyList(), null, null, false, null, effect = false))
        assertEquals("video playing", SettleRules.line(Verdict.TIMEOUT, 1500, emptyList(), reel, null, false, true))
        assertEquals("still moving after 1.5 s at 0,300-1080,2300", SettleRules.line(Verdict.TIMEOUT, 1512, emptyList(), reel, null, false, null))
        assertEquals("still loading after 5.0 s (a spinner)", SettleRules.line(Verdict.TIMEOUT, 5010, emptyList(), reel, "a spinner", false, null))
        assertTrue("may still be loading" in SettleRules.line(Verdict.TIMEOUT, 3000, emptyList(), null, null, true, null))
    }

    // ------------------------------------------------- ticking spots

    private val all = screen.area
    private val line = Box(200, 304, 416, 336)
    private fun ticks(vararg at: Long, box: Box = line, pkg: String = "app") = SettleRules.Ticking().also { t -> for (x in at) t.seen(pkg, x, listOf(box), all) }

    @Test fun onlyWhatChangedTwiceInAShortTimeTicks() {
        assertEquals(listOf(line), ticks(1000, 1500).known("app", 3000))
        assertEquals("once", emptyList<Box>(), ticks(1000).known("app", 1200))
        assertEquals("twice, far apart", emptyList<Box>(), ticks(1000, 4000).known("app", 4100))
        assertEquals("another app", emptyList<Box>(), ticks(1000, 1500).known("other", 1600))
        assertEquals("long ago", emptyList<Box>(), ticks(1000, 1500).known("app", 90_000))
        assertEquals("a big part", emptyList<Box>(), ticks(1000, 1500, box = Box(0, 300, 1080, 900)).known("app", 1600))
        val two = ticks(1000, 1500); for (x in listOf(5000L, 5400L)) two.seen("app", x, listOf(Box(0, 672, 192, 872)), all)
        assertEquals("one stopped, the other goes on", listOf(Box(0, 672, 192, 872)), two.known("app", 5500))
        val t = ticks(1000, 1500); t.rested(); assertEquals("the screen came to rest", emptyList<Box>(), t.known("app", 1600))
        val u = ticks(1000, 1500); u.rested(listOf(line)); assertEquals(listOf(line), u.known("app", 1600))
    }

    @Test fun placesFarApartAreSeparateSpots() {
        val found = SettleRules.spots(thumb(), thumb(line, Box(800, 1600, 880, 1680), Box(840, 2000, 848, 2008)), screen, w)
        assertEquals(listOf(line, Box(800, 1600, 880, 1680)), found)
        assertEquals(1, SettleRules.spots(thumb(), thumb(line, Box(800, 1600, 880, 1680)), screen, w, listOf(line)).size)
    }

    @Test fun aSpotIsIgnoredOnlyWhenTheActionWasElsewhere() {
        val heart = target("button", Box(860, 2050, 1080, 2190)); val spinner = Box(960, 160, 1056, 260)
        fun ignored(b: Box, t: Target = heart, x: Int = t.x, y: Int = t.y, empty: Double = 0.0) = SettleRules.ignorableSpots(listOf(b), x, y, t, empty, all, w)
        assertEquals(listOf(line), ignored(line))
        assertEquals("tapped", emptyList<Box>(), ignored(line, target("point", Box(300, 320, 301, 321))))
        assertEquals("in the tapped card", emptyList<Box>(), ignored(line, target("item", Box(0, 280, 1080, 500))))
        assertEquals("in the scrolled list", emptyList<Box>(), ignored(line, target("scroll", screen)))
        assertEquals("too big", emptyList<Box>(), ignored(Box(0, 300, 1080, 500)))
        assertEquals(listOf(spinner), ignored(spinner))
        assertEquals("a spinner on an empty page", emptyList<Box>(), ignored(spinner, empty = .6))
        assertEquals("a line of text on one is no spinner", listOf(line), ignored(line, empty = .6))
        // Its part of the picture no longer keeps the screen from being at rest; anything else does.
        val quiet = listOf(SettleRules.grown(line, w))
        assertNull(SettleRules.changed(thumb(), thumb(line), screen, w, quiet))
        assertNotNull(SettleRules.changed(thumb(), thumb(line, Box(80, 900, 400, 960)), screen, w, quiet))
    }

    @Test fun aSpinnerFromBeforeCountsAsLoadingUnlessItIsTheSameTickingOne() {
        val b = Box(960, 160, 1056, 260)
        assertTrue(SettleRules.sameSpinners(listOf(7L to b), listOf(7L to b), listOf(b), w))
        assertFalse("another page's", SettleRules.sameSpinners(listOf(7L to b), listOf(8L to b), listOf(b), w))
        assertFalse("a second one", SettleRules.sameSpinners(listOf(7L to b), listOf(7L to b, 9L to Box(400, 1200, 600, 1400)), listOf(b), w))
        assertFalse("not seen turning before", SettleRules.sameSpinners(listOf(7L to b), listOf(7L to b), emptyList(), w))
    }

    /** The look of the slow page: a small spinner at the top went round before the tap too; the rows go and come 1.5 s later. */
    @Test fun aSmallSpinnerDoesNotEndTheWaitForTheRows() {
        val spinner = Box(960, 160, 1056, 260); val next = target("button", Box(0, 350, 400, 490))
        fun at(ms: Long, empty: Double): Verdict {
            val spots = SettleRules.ignorableSpots(listOf(spinner), next.x, next.y, next, empty, all, w)
            val a = thumb(); val b = thumb(spinner)
            val moved = SettleRules.changed(a, b, screen, w, spots.map { SettleRules.grown(it, w) })
            return SettleRules.decide(Look(ms, 0, SettleRules.still(true, moved != null, false), inPlace = true, blank = SettleRules.emptied(.1, empty)))
        }
        for (ms in listOf(500L, 900L, 1400L, 1600L)) assertEquals("at $ms, the rows gone", Verdict.WAIT, at(ms, .55))
        assertEquals("they are there", Verdict.SETTLED, at(1900, .1))
    }

    @Test fun theWholeTextThatTicksIsMeant() {
        assertTrue(SettleRules.ticks(Box(200, 295, 700, 345), listOf(line), all))
        assertTrue("the header it is part of", SettleRules.ticks(Box(180, 200, 880, 360), listOf(line), all))
        assertFalse("the page", SettleRules.ticks(screen, listOf(line), all))
        assertFalse(SettleRules.ticks(Box(200, 400, 700, 450), listOf(line), all))
    }

    @Test fun theEventsOfATickingTextAloneDoNotCount() {
        assertEquals(0, SettleRules.eventsLeft(120, wasQuiet = true, spots = listOf(line), same = true))
        assertEquals("nothing is known to tick", 120, SettleRules.eventsLeft(120, true, emptyList(), true))
        assertEquals("events all the time", 120, SettleRules.eventsLeft(120, false, listOf(line), true))
        assertEquals("a list is filling", 120, SettleRules.eventsLeft(120, true, listOf(line), false))
    }

    @Test fun theReplyNamesTheTickingSpot() {
        assertEquals("settled (ignored ticking spot 200,304-416,336)", SettleRules.line(Verdict.SETTLED, 640, emptyList(), null, null, false, null, spots = listOf(line)))
        assertEquals("settled (ignored moving video 0,300-1080,2300, ignored ticking spot 200,304-416,336)", SettleRules.line(Verdict.SETTLED, 640, listOf(reel), null, null, false, null, spots = listOf(line)))
    }
}
