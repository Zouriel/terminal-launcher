package com.zouriel.terminal_launcher

import kotlin.math.abs

/**
 * When the screen has come to rest after an action (no Android types,
 * unit-tested). Calling it too early makes an agent act on a half-loaded
 * screen, so: no counted event for the quiet window, AND two pictures in a row
 * without a change, AND everything in the same place, AND nothing that says it
 * is still loading. What may go on moving: a video the app itself says is
 * one, or a small spot; only if it was moving before the action too and the
 * action was not aimed at it.
 */
object SettleRules {
    /** The usual limit after an action. */
    const val MAX_MS = ScreenCacheRules.MAX_SETTLE_MS
    /** While something says "loading" (a spinner, the words). */
    const val BUSY_MS = 5000L
    /** While a big part of the screen has just become empty. */
    const val BLANK_MS = 3000L
    /** The screen is just as it was before the action: its effect may still come. */
    const val NO_EFFECT_MS = 2000L
    /** An empty part has grown by this share of the screen: something is to come there. */
    const val EMPTIED_SHARE = .12
    /** Once it has loaded, it has this long to come to rest. */
    const val LOADED_MS = 1200L
    /** The first picture after an action: what it does has begun by then. */
    const val FIRST_LOOK_MS = 120L
    /** A picture that hasn't come by then is asked for again. */
    const val PICTURE_MS = 1500L
    /** Two pictures tell whether something moves when they are this far apart. */
    const val PAIR_MIN_MS = 300L
    const val PAIR_MAX_MS = 2500L
    /** Was a video moving before an action: also from an older picture, when nothing has happened on screen since. */
    const val BEFORE_MAX_MS = 10_000L

    /** A video or camera picture on screen. [surface]: the app says so (class, role, description), not just a name that sounds like it. */
    data class Video(val box: Box, val surface: Boolean, val moving: Boolean)

    /** Did the action land in [video] itself? A button drawn over it is the button's; anything uncertain is the video's. */
    fun landedIn(video: Box, x: Int, y: Int, target: Target): Boolean =
        video.has(x, y) && (target.kind == "video" || target.kind == "scroll" || target.kind == "point" || target.source != LabelSource.TREE || target.box.area >= .5 * video.area)

    /** The videos on screen [now] whose movement says nothing about the action: [before] it they were there and moving. */
    fun ignorable(before: List<Video>, now: List<Video>, landed: (Box) -> Boolean): List<Box> =
        now.filter { v -> v.surface && !landed(v.box) && before.any { it.surface && it.moving && it.box.iou(v.box) > .9 } }.map { it.box }

    /** Thumbnail cells wholly or partly in [boxes]; null: none. */
    fun cells(boxes: List<Box>, width: Int, cols: Int, rows: Int) =
        PhoneWatchRules.ignoredCells(boxes.map { intArrayOf(it.left, it.top, it.right, it.bottom) }, width, cols, rows)

    /**
     * The part of [area] (screen pixels) that differs between two pictures;
     * null when nothing does (a single cell is noise). A blinking cursor in
     * [field] (one thin upright line) is not a change.
     */
    fun changed(a: ScreenCacheRules.Thumb, b: ScreenCacheRules.Thumb, area: Box, width: Int, ignore: List<Box> = emptyList(), field: Box? = null): Box? {
        if (a.cols != b.cols || a.rows != b.rows) return area
        val cell = width.toDouble() / a.cols
        val skip = cells(ignore, width, a.cols, a.rows)
        var n = 0; var c0 = a.cols; var c1 = -1; var r0 = a.rows; var r1 = -1
        for (r in (area.top / cell).toInt().coerceAtLeast(0)..((area.bottom - 1) / cell).toInt().coerceAtMost(a.rows - 1))
            for (c in (area.left / cell).toInt().coerceAtLeast(0)..((area.right - 1) / cell).toInt().coerceAtMost(a.cols - 1)) {
                if (skip != null && skip[r * a.cols + c] || abs(a.grey(c, r) - b.grey(c, r)) <= ScreenCacheRules.CELL_DIFF) continue
                n++; c0 = minOf(c0, c); c1 = maxOf(c1, c); r0 = minOf(r0, r); r1 = maxOf(r1, r)
            }
        if (n < ScreenCacheRules.CHANGED_CELLS) return null
        val box = Box((c0 * cell).toInt(), (r0 * cell).toInt(), ((c1 + 1) * cell).toInt().coerceAtMost(width), ((r1 + 1) * cell).toInt())
        if (field != null && c1 - c0 <= 1 && r1 - r0 <= 16 && field.has(box.cx, box.cy)) return null
        return box
    }

    /** A spot that never stands still (a ticking line, a small animation) is at most this much of the screen. */
    const val SPOT_SHARE = .05
    /** It changed twice within this long, before the action. */
    const val TICK_MS = 1500L
    /** How long it is remembered; right before an action it is looked at again anyway. */
    const val TICK_KEEP_MS = 60_000L

    /** The separate places of [area] that differ between two pictures (cells up to [GAP] apart belong together). */
    fun spots(a: ScreenCacheRules.Thumb, b: ScreenCacheRules.Thumb, area: Box, width: Int, ignore: List<Box> = emptyList()): List<Box> {
        if (a.cols != b.cols || a.rows != b.rows) return listOf(area)
        val cell = width.toDouble() / a.cols
        val skip = cells(ignore, width, a.cols, a.rows)
        val on = BooleanArray(a.cols * a.rows)
        for (r in (area.top / cell).toInt().coerceAtLeast(0)..((area.bottom - 1) / cell).toInt().coerceAtMost(a.rows - 1))
            for (c in (area.left / cell).toInt().coerceAtLeast(0)..((area.right - 1) / cell).toInt().coerceAtMost(a.cols - 1)) {
                val i = r * a.cols + c
                on[i] = !(skip != null && skip[i]) && abs(a.grey(c, r) - b.grey(c, r)) > ScreenCacheRules.CELL_DIFF
            }
        val out = ArrayList<Box>()
        val stack = ArrayDeque<Int>()
        for (start in on.indices) {
            if (!on[start]) continue
            var n = 0; var c0 = a.cols; var c1 = 0; var r0 = a.rows; var r1 = 0
            on[start] = false; stack += start
            while (stack.isNotEmpty()) {
                val i = stack.removeLast(); val c = i % a.cols; val r = i / a.cols
                n++; c0 = minOf(c0, c); c1 = maxOf(c1, c); r0 = minOf(r0, r); r1 = maxOf(r1, r)
                for (y in (r - GAP).coerceAtLeast(0)..(r + GAP).coerceAtMost(a.rows - 1)) for (x in (c - GAP).coerceAtLeast(0)..(c + GAP).coerceAtMost(a.cols - 1))
                    if (on[y * a.cols + x]) { on[y * a.cols + x] = false; stack += y * a.cols + x }
            }
            if (n >= ScreenCacheRules.CHANGED_CELLS) out += Box((c0 * cell).toInt(), (r0 * cell).toInt(), ((c1 + 1) * cell).toInt().coerceAtMost(width), ((r1 + 1) * cell).toInt())
        }
        return out
    }
    private const val GAP = 4

    /**
     * Small places that went on changing by themselves while nothing was done.
     * Only what changed at least twice within [TICK_MS] counts, and only once
     * it was seen changing again right before the action ([confirm]).
     */
    class Ticking {
        private class Spot(var box: Box, val at: ArrayDeque<Long>)
        private var pkg = ""
        private val spots = ArrayList<Spot>()

        /** Two pictures of [pkg], the later one from [at], differ at [moved]. */
        fun seen(pkg: String, at: Long, moved: List<Box>, screen: Long) {
            if (pkg != this.pkg) { spots.clear(); this.pkg = pkg }
            for (m in moved) {
                val s = spots.firstOrNull { near(it.box, m) }
                val all = if (s == null) m else hull(s.box, m)
                if (all.area > SPOT_SHARE * screen) { if (s != null) spots -= s; continue }
                if (s == null) spots += Spot(m, ArrayDeque(listOf(at))) else { s.box = all; s.at += at; while (s.at.size > 8) s.at.removeFirst() }
            }
        }

        /** The ones that may be ticking still: not what stopped while others went on. */
        fun known(pkg: String, now: Long): List<Box> = if (pkg != this.pkg || spots.isEmpty()) emptyList()
            else spots.filter { s -> now - s.at.last() <= TICK_KEEP_MS && spots.maxOf { it.at.last() } - s.at.last() <= 2 * TICK_MS && s.at.zipWithNext().any { (a, b) -> b - a <= TICK_MS } }.map { it.box }

        /** The screen came to rest but for [but]: the others don't tick. */
        fun rested(but: List<Box> = emptyList()) { spots.removeAll { s -> but.none { near(it, s.box) } } }

        companion object {
            private fun hull(a: Box, b: Box) = Box(minOf(a.left, b.left), minOf(a.top, b.top), maxOf(a.right, b.right), maxOf(a.bottom, b.bottom))
            fun near(a: Box, b: Box) = a.overlap(b) >= .4 * minOf(a.area, b.area)
        }
    }

    /** Room around a ticking spot: its next picture may be a little wider. */
    fun grown(b: Box, width: Int) = (width / 45).let { Box(b.left - it, b.top - it / 2, b.right + it, b.bottom + it / 2) }

    /**
     * Those of [ticking] (seen changing right before the action) that say nothing about an action
     * at [x], [y] on [target]: small, and neither it nor what it scrolls is there. [empty]: the biggest
     * plain part of the screen now; with little else on it, something going round is a page loading.
     */
    fun ignorableSpots(ticking: List<Box>, x: Int, y: Int, target: Target, empty: Double, screen: Long, width: Int): List<Box> = ticking.filter { b ->
        b.area <= SPOT_SHARE * screen && !grown(b, width).has(x, y) && !(target.box.overlap(b) > 0 && (target.kind == "scroll" || target.box.area < .3 * screen)) &&
            !(empty >= LabelRules.BLANK_SHARE && round(b, width))
    }

    /**
     * A ticking text also sends an event each time. Such an event doesn't count ([eventsIn] becomes 0) when events
     * had gone quiet right before this look ([wasQuiet]) and all that is told outside the ignored [spots]
     * is the [same] on both sides of the picture: then it can only have come from there.
     */
    fun eventsLeft(eventsIn: Long, wasQuiet: Boolean, spots: List<Box>, same: Boolean): Long = if (spots.isNotEmpty() && wasQuiet && same) 0 else eventsIn

    /** Is the thing in [box] what ticks in one of [spots] (its text is often wider than what changes of it)? Not a list or page around it. */
    fun ticks(box: Box, spots: List<Box>, screen: Long) = box.area <= .15 * screen && spots.any { Ticking.near(box, it) }

    /** About square and small: how a spinner looks. */
    private fun round(b: Box, width: Int) = b.width <= width * .22 && b.height <= width * .22 && b.width in b.height / 2..b.height * 2

    /**
     * Are [now]'s spinners (node and place) all ones that were there before the
     * action and only go on turning in the [ignored] spots?
     */
    fun sameSpinners(before: List<Pair<Long, Box>>, now: List<Pair<Long, Box>>, ignored: List<Box>, width: Int): Boolean = now.isNotEmpty() &&
        now.all { (key, box) -> before.any { it.first == key && it.second.iou(box) > .8 } && ignored.any { grown(it, width).overlap(box) >= .5 * minOf(box.area, it.area) } }

    /** What is known at one look, [now] ms on the clock the action happened at 0. */
    data class Look(
        val now: Long,
        /** Ms until events have been quiet (or the app has had time to react at all); 0: they have. */
        val eventsIn: Long,
        /** Two pictures were compared, and nothing outside the ignored videos changed. */
        val still: Boolean,
        /** Two readings of the tree agree on where everything is. */
        val inPlace: Boolean,
        /** Something on screen says it is loading. */
        val busy: Boolean = false,
        /** A big part became empty with the action, or something small goes round where nothing else is (a drawn spinner). */
        val blank: Boolean = false,
        /** Anything is different from before the action. */
        val effect: Boolean = true,
        /** When it was last seen loading or empty, or a picture of it didn't come; 0: never. */
        val loadingAt: Long = 0,
    )

    /**
     * Do the pictures say that nothing changes? [compared]: there were two, and [moved] is what differed.
     * Without two, only if the app can't be photographed at all; a picture that was merely [late] proves nothing.
     */
    fun still(compared: Boolean, moved: Boolean, late: Boolean) = if (compared) !moved else !late

    enum class Verdict { SETTLED, WAIT, TIMEOUT }

    fun limit(l: Look): Long = if (l.busy) BUSY_MS else if (l.blank) BLANK_MS else if (l.loadingAt > 0) maxOf(MAX_MS, l.loadingAt + LOADED_MS) else if (!l.effect) NO_EFFECT_MS else MAX_MS

    fun decide(l: Look): Verdict = when {
        l.eventsIn <= 0 && l.still && l.inPlace && !l.busy && !l.blank && (l.effect || l.now >= NO_EFFECT_MS) -> Verdict.SETTLED
        l.now >= limit(l) -> Verdict.TIMEOUT
        else -> Verdict.WAIT
    }

    /** Has the action emptied the screen? [before] and [now]: the share of its biggest empty part. */
    fun emptied(before: Double, now: Double) = now >= LabelRules.BLANK_SHARE && now - before >= EMPTIED_SHARE

    /** Something small and about square that kept changing in the same place ([last] and [now]), where the tree knows of nothing: a spinner. */
    fun spins(last: Box?, now: Box?, width: Int, known: List<Box>): Boolean {
        fun small(b: Box) = b.width <= width * .22 && b.height <= width * .22 && b.width >= width * .02 && b.width in b.height / 2..b.height * 2
        return last != null && now != null && small(last) && small(now) && last.iou(now) > .4 && known.none { it.overlap(now) > 0 }
    }

    private fun at(b: Box) = "${b.left},${b.top}-${b.right},${b.bottom}"

    /** How the wait ended, for the agent. [video]: the one acted on, now playing or not. */
    fun line(verdict: Verdict, ms: Long, ignored: List<Box>, moving: Box?, busy: String?, blank: Boolean, video: Boolean?, effect: Boolean = true, spots: List<Box> = emptyList()): String {
        val s = "%.1f s".format(java.util.Locale.US, ms / 1000.0)
        val state = video?.let { if (it) "video playing" else "video paused" }
        val rest = when {
            verdict == Verdict.SETTLED && !effect -> "settled, no effect to be seen in $s (if something should still come: --until-text)"
            verdict == Verdict.SETTLED -> "settled" + listOf("moving video" to ignored, "ticking spot" to spots).filter { it.second.isNotEmpty() }
                .joinToString(", ") { (what, where) -> "ignored $what ${where.joinToString(" ") { at(it) }}" }.let { if (it.isEmpty()) "" else " ($it)" }
            busy != null -> "still loading after $s ($busy)"
            blank -> "a part of the screen is empty after $s: it may still be loading (wait for words on it: --until-text)"
            video == true -> return "video playing"
            moving != null -> "still moving after $s at ${at(moving)}"
            else -> "still changing after $s"
        }
        return listOfNotNull(state, rest).joinToString(", ")
    }
}
