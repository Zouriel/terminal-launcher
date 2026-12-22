package com.zouriel.terminal_launcher

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.util.concurrent.atomic.AtomicLong

/**
 * Pure rules for the screen cache `tapon` uses (no Android types, unit-tested):
 * which accessibility events count as "the screen changed", how long to wait
 * for the screen to settle, and the small grey thumbnail that catches changes
 * the events miss (a notification over the app, a canvas redrawing).
 */
object ScreenCacheRules {
    /** The screen is settled after this long without a counted event. */
    const val QUIET_MS = 150L
    /** Longest settle by default (`phone screen settle [max_ms]`). */
    const val MAX_SETTLE_MS = 1500L
    /** After an action, how long to wait for the app's first reaction before calling it settled (an emulator took 0.7 s). */
    const val FIRST_EVENT_MS = 800L

    /** The thumbnail: this many columns of square cells (27 x 60 on a 1080 x 2400 screen). */
    const val THUMB_COLS = 27
    /** The screenshot is scaled on the GPU to this width first; cells are box averages of it (10 x 10 px). */
    const val THUMB_BASE_WIDTH = 270
    /** A cell "changed" when its average grey moved by more than this (0-255). */
    const val CELL_DIFF = 16
    /** The screen changed when at least this many cells changed (one blinking cursor moves one). */
    const val CHANGED_CELLS = 2

    enum class Count { NO, YES, YES_NEW_APP }

    /**
     * Does an event count as the screen changing? Window state changes always
     * do (one of an app's own makes it the app followed); content changes and
     * scrolls only from the app in front ([appPkg]). The launcher's own
     * overlays (the pill, the question bubble) never count, its own screen only
     * while it is the app in front ([ownInFront]). [systemUi]: a package that
     * changes the screen without becoming the app in front (status bar, shade,
     * keyboard).
     */
    fun count(type: Int, pkg: String?, appPkg: String?, ownPkg: String, ownInFront: Boolean, systemUi: (String) -> Boolean): Count {
        if (pkg == null) return Count.NO
        if (pkg == ownPkg && !ownInFront) return Count.NO
        return when (type) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> if (systemUi(pkg)) Count.YES else Count.YES_NEW_APP
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED, AccessibilityEvent.TYPE_VIEW_SCROLLED ->
                if (pkg == appPkg) Count.YES else Count.NO
            else -> Count.NO
        }
    }

    /**
     * How much longer to wait (0: settled or out of time). [start]: when the
     * wait began; [lastEvent] / [lastAction]: uptimes of the last counted event
     * and the last tap/key/scroll/launch (0: never). Right after an action with
     * no event since, waits up to [FIRST_EVENT_MS] for the app to react.
     */
    fun settleWait(now: Long, start: Long, maxMs: Long, lastEvent: Long, lastAction: Long,
                   quietMs: Long = QUIET_MS, firstEventMs: Long = FIRST_EVENT_MS): Long {
        val left = start + maxMs - now
        if (left <= 0) return 0
        if (lastAction > 0 && lastEvent <= lastAction && now - lastAction < firstEventMs) {
            return minOf(lastAction + firstEventMs - now, left)
        }
        val quiet = lastEvent + quietMs - now
        return if (quiet > 0) minOf(quiet, left) else 0
    }

    /** A grey thumbnail: [cols] x [rows] cell averages, row by row. */
    class Thumb(val cols: Int, val rows: Int, val cells: ByteArray) {
        fun grey(col: Int, row: Int) = cells[row * cols + col].toInt() and 0xff
    }

    /**
     * The thumbnail of an ARGB picture [w] x [h]: square cells of w / [cols]
     * pixels, each its average grey (the bottom remainder is left out).
     */
    fun thumb(argb: IntArray, w: Int, h: Int, cols: Int = THUMB_COLS): Thumb {
        val cell = (w / cols).coerceAtLeast(1)
        val rows = (h / cell).coerceAtLeast(1)
        val out = ByteArray(cols * rows)
        for (r in 0 until rows) for (c in 0 until cols) {
            var sum = 0L
            var n = 0
            for (y in r * cell until minOf((r + 1) * cell, h)) {
                val base = y * w
                for (x in c * cell until minOf((c + 1) * cell, w)) {
                    val p = argb[base + x]
                    // Rec. 601 luma in integers.
                    sum += (((p shr 16) and 0xff) * 299 + ((p shr 8) and 0xff) * 587 + (p and 0xff) * 114) / 1000
                    n++
                }
            }
            out[r * cols + c] = (if (n == 0) 0 else (sum / n).toInt()).toByte()
        }
        return Thumb(cols, rows, out)
    }

    /**
     * How many cells differ by more than [threshold], skipping the top
     * [skipRows] rows (the status bar: its clock ticks) and the cells set in
     * [ignore] (row by row, e.g. the launcher's own pill). Different shapes
     * (the phone turned): every cell.
     */
    fun changedCells(a: Thumb, b: Thumb, skipRows: Int = 0, threshold: Int = CELL_DIFF, ignore: BooleanArray? = null): Int {
        if (a.cols != b.cols || a.rows != b.rows) return a.cols * a.rows
        var n = 0
        for (r in skipRows.coerceAtLeast(0) until a.rows) for (c in 0 until a.cols) {
            if (ignore != null && ignore.getOrElse(r * a.cols + c) { false }) continue
            if (kotlin.math.abs(a.grey(c, r) - b.grey(c, r)) > threshold) n++
        }
        return n
    }

    /** Rows of [cellPx]-pixel cells (in a [baseWidth]-wide picture of a [screenWidth] screen) the status bar covers. */
    fun statusRows(statusBarPx: Int, screenWidth: Int, baseWidth: Int = THUMB_BASE_WIDTH, cols: Int = THUMB_COLS): Int {
        if (statusBarPx <= 0 || screenWidth <= 0) return 0
        val cellScreenPx = screenWidth.toDouble() / cols
        return kotlin.math.ceil(statusBarPx / cellScreenPx).toInt().coerceAtLeast(0)
    }

    /** `phone screen check` verdict: (fresh, reason). */
    fun verdict(snapGen: Long?, snapPkg: String?, gen: Long, pkg: String?, changed: Int?): Pair<Boolean, String> = when {
        snapGen == null -> false to "no snapshot"
        snapPkg != pkg -> false to "another app is in front"
        gen != snapGen -> false to "the screen changed (${gen - snapGen} events)"
        changed == null -> false to "couldn't compare the screen"
        changed >= CHANGED_CELLS -> false to "the screen looks different ($changed cells)"
        else -> true to "unchanged"
    }
}

/**
 * The screen counter and the last snapshot, for `tapon`'s cache. The counter is
 * one increment per counted event (no polling, no timers); snapshots are only
 * taken when an agent asks (`phone screen snap`), one at a time, overwritten,
 * and dropped on screen off or when the agent goes idle.
 */
object ScreenCache {
    /** Where snapshot files live inside Linux (`tapon` writes and reads them). */
    const val GUEST_DIR = "tmp/tapon-cache"

    private val gen = AtomicLong()
    @Volatile var lastEventAt = 0L
        private set
    @Volatile var lastActionAt = 0L
        private set
    /** The app in front, as the counter follows it. */
    @Volatile var appPkg: String? = null
        private set
    @Volatile private var keyboard: String? = null

    class Snap(val id: Long, val gen: Long, val pkg: String?, val thumb: ScreenCacheRules.Thumb, val skipRows: Int)
    @Volatile private var snap: Snap? = null
    // Ids start from the clock: snapshot files in /tmp outlive an app restart, and a read-ahead map
    // written for an old snapshot must never match a new one by id.
    private val snapIds = AtomicLong(System.currentTimeMillis())
    @Volatile private var rootfs: File? = null

    val value: Long get() = gen.get()

    /** The last counted event, for `phone --json screen gen` (diagnosing what keeps changing). */
    @Volatile private var lastType = 0
    @Volatile private var lastClass: CharSequence? = null
    @Volatile private var lastPkg: String? = null

    /** Every accessibility event (main thread): an increment at most. */
    fun onEvent(type: Int, pkg: String?, ownPkg: String, className: CharSequence? = null) {
        if (type != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && type != AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED &&
            type != AccessibilityEvent.TYPE_VIEW_SCROLLED) return
        val counted = ScreenCacheRules.count(type, pkg, appPkg, ownPkg, AskHome.inFront) {
            it == "com.android.systemui" || it == keyboard
        }
        if (counted == ScreenCacheRules.Count.NO) return
        if (counted == ScreenCacheRules.Count.YES_NEW_APP) appPkg = pkg
        lastEventAt = SystemClock.uptimeMillis()
        lastType = type; lastClass = className; lastPkg = pkg
        gen.incrementAndGet()
    }

    /** The keyboard's package (its windows don't take over as the app in front). */
    fun refreshKeyboard(context: android.content.Context) {
        keyboard = try {
            android.provider.Settings.Secure.getString(context.contentResolver, android.provider.Settings.Secure.DEFAULT_INPUT_METHOD)
                ?.substringBefore('/')
        } catch (_: Exception) { null }
    }

    /** Right after an action the app wasn't told about here (`phone open`): wait for its reaction unless one just came. */
    private fun afterAction() { if (SystemClock.uptimeMillis() - lastEventAt > 300) action() }

    /** A tap, key, scroll, launch or open was just sent: the next settle waits for the app's reaction. */
    fun action() { lastActionAt = SystemClock.uptimeMillis() }

    /** Drop the snapshot and its files (screen off, agent idle, `phone screen clear`). */
    fun clear() {
        snap = null
        rootfs?.let { root -> File(root, GUEST_DIR).listFiles()?.forEach { it.delete() } }
    }

    /** Waits for the screen to settle; returns the ms waited and whether it settled. */
    fun settle(maxMs: Long, quietMs: Long = ScreenCacheRules.QUIET_MS): Pair<Long, Boolean> {
        val start = SystemClock.uptimeMillis()
        while (true) {
            val now = SystemClock.uptimeMillis()
            val wait = ScreenCacheRules.settleWait(now, start, maxMs, lastEventAt, lastActionAt, quietMs)
            if (wait <= 0) return (now - start) to (now - start < maxMs)
            Thread.sleep(wait)
        }
    }

    /** [cols]: finer than the usual cells, to notice a single digit. */
    fun thumbOf(source: Bitmap, screenWidth: Int, cols: Int = ScreenCacheRules.THUMB_COLS): ScreenCacheRules.Thumb {
        val w = ScreenCacheRules.THUMB_BASE_WIDTH
        val h = (source.height.toLong() * w / source.width.coerceAtLeast(1)).toInt().coerceAtLeast(1)
        val small = PhoneScreenshotCommands.toSoftware(source, w, h)
        try {
            val px = IntArray(w * h)
            small.getPixels(px, 0, w, 0, 0, w, h)
            return ScreenCacheRules.thumb(px, w, h, cols)
        } finally { small.recycle() }
    }

    /** `phone screen gen | settle | snap | check | clear` (args after "screen"). A bridge worker thread. */
    fun command(service: SnapchatAccessibilityService, root: File, args: List<String>): PhoneReply {
        rootfs = root
        val usage = "usage: phone screen gen | settle [max_ms] [quiet_ms] [--after-action] | snap [--scale 0.1-1] [--quality 1-100] [--max ms] [--quiet ms] [--after-action] | check | clear"
        return when (args.firstOrNull()) {
            "gen" -> {
                val g = value
                PhoneReply("$g ${appPkg.orEmpty()}", mapOf("gen" to g, "package" to appPkg.orEmpty(),
                    "last_event" to mapOf("type" to AccessibilityEvent.eventTypeToString(lastType), "package" to lastPkg,
                        "class" to lastClass?.toString(), "ago_ms" to (SystemClock.uptimeMillis() - lastEventAt))))
            }
            "settle" -> {
                val rest = args.drop(1).filter { it != "--after-action" }
                if (rest.size < args.size - 1) afterAction()
                val max = rest.getOrNull(0)?.let { it.toLongOrNull()?.takeIf { v -> v in 0..10_000 } ?: phoneFail(usage) }
                    ?: ScreenCacheRules.MAX_SETTLE_MS
                val quiet = rest.getOrNull(1)?.let { it.toLongOrNull()?.takeIf { v -> v in 10..5_000 } ?: phoneFail(usage) }
                    ?: ScreenCacheRules.QUIET_MS
                val (waited, settled) = settle(max, quiet)
                PhoneReply("${if (settled) "settled" else "still changing"} after $waited ms (gen $value)",
                    mapOf("waited" to waited, "settled" to settled, "gen" to value))
            }
            "snap" -> snap(service, root, args.drop(1), usage)
            "check" -> check(service)
            "clear" -> { clear(); PhoneReply.done("cleared") }
            else -> phoneFail(usage)
        }
    }

    private fun snap(service: SnapchatAccessibilityService, root: File, args: List<String>, usage: String): PhoneReply {
        var scale = .25f
        var quality = 70
        var max = ScreenCacheRules.MAX_SETTLE_MS
        var quiet = ScreenCacheRules.QUIET_MS
        var i = 0
        while (i < args.size) {
            when (args[i]) {
                "--scale" -> scale = args.getOrNull(++i)?.toFloatOrNull()?.takeIf { it in .1f..1f } ?: phoneFail(usage)
                "--quality" -> quality = args.getOrNull(++i)?.toIntOrNull()?.takeIf { it in 1..100 } ?: phoneFail(usage)
                "--max" -> max = args.getOrNull(++i)?.toLongOrNull()?.takeIf { it in 0..10_000 } ?: phoneFail(usage)
                // Right after an action the app wasn't told about here (`phone open`): wait for its reaction
                // unless one came in the last moment.
                "--quiet" -> quiet = args.getOrNull(++i)?.toLongOrNull()?.takeIf { it in 10..5_000 } ?: phoneFail(usage)
                "--after-action" -> afterAction()
                else -> phoneFail(usage)
            }
            i++
        }
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.R) phoneFail("snapshots need Android 11 or newer")
        val t0 = SystemClock.uptimeMillis()
        refreshKeyboard(service)
        val dir = File(root, GUEST_DIR)
        if (!dir.isDirectory && !dir.mkdirs()) phoneFail("couldn't make /$GUEST_DIR")
        val image = File(dir, "shot.jpg")
        val part = File(dir, "shot.jpg.part")
        val (screenW, screenH) = service.screenSize()
        var thumb: ScreenCacheRules.Thumb? = null
        var imageW = 0
        var imageH = 0
        var waited = 0L
        var settled: Boolean
        var g0: Long
        var captureMs: Long
        var shotDone: Long
        var listing: PhoneReply
        var tries = 0
        // Settle, then picture and text; if the screen moved meanwhile (an app still loading in bursts),
        // again, so the snapshot is one screen (at most 3 times, about [max] + 1 s in all).
        while (true) {
            tries++
            val (w, ok) = settle((t0 + max - SystemClock.uptimeMillis()).coerceAtLeast(if (tries > 1) quiet else 0), quiet)
            waited += w; settled = ok
            g0 = value
            captureMs = try {
                PhoneScreenshotCommands.grab(service) { source ->
                    thumb = thumbOf(source, screenW)
                    val bitmap = PhoneScreenshotCommands.toSoftware(source, scale)
                    imageW = bitmap.width; imageH = bitmap.height
                    try { part.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it) } }
                    finally { bitmap.recycle() }
                }
            } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) {
                part.delete(); phoneFail(error.message ?: "the screenshot failed")
            }
            shotDone = SystemClock.uptimeMillis()
            listing = service.phoneScreen(emptyList())
            if (value == g0 || tries >= 3 || SystemClock.uptimeMillis() - t0 > max + 1000) break
        }
        if (!part.renameTo(image)) phoneFail("couldn't write /$GUEST_DIR/shot.jpg")
        val pkg = (listing.data as? Map<*, *>)?.get("package") as? String
        val statusPx = service.statusBarHeight()
        val id = snapIds.incrementAndGet()
        val previous = snap
        val changedVsLast = previous?.let { ScreenCacheRules.changedCells(it.thumb, thumb!!, it.skipRows) } ?: -1
        snap = Snap(id, g0, appPkg, thumb!!, ScreenCacheRules.statusRows(statusPx, screenW))
        val end = SystemClock.uptimeMillis()
        val json = LinkedHashMap<String, Any?>()
        json["id"] = id
        json["gen"] = g0
        json["moved"] = value != g0
        json["changed_vs_last"] = changedVsLast
        json["tries"] = tries
        json["settled"] = settled
        json["settle_ms"] = waited
        json["capture_ms"] = captureMs
        json["shot_ms"] = shotDone - t0 - waited
        json["tree_ms"] = end - shotDone
        json["total_ms"] = end - t0
        json["image"] = "/$GUEST_DIR/shot.jpg"
        json["image_width"] = imageW
        json["image_height"] = imageH
        (listing.data as? Map<*, *>)?.forEach { (k, v) -> if (k is String) json[k] = v }
        if (pkg == null) json["package"] = appPkg.orEmpty()
        json["width"] = screenW
        json["height"] = screenH
        return PhoneReply("snapshot $id: gen $g0, ${if (settled) "settled" else "not settled"} after $waited ms, total ${end - t0} ms", json)
    }

    private fun check(service: SnapchatAccessibilityService): PhoneReply {
        val t0 = SystemClock.uptimeMillis()
        val s = snap
        val g = value
        var changed: Int? = null
        // No screenshot when the counter already tells.
        if (s != null && s.gen == g && s.pkg == appPkg && android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
            val (screenW, _) = service.screenSize()
            try {
                PhoneScreenshotCommands.grab(service) { source ->
                    changed = ScreenCacheRules.changedCells(s.thumb, thumbOf(source, screenW), s.skipRows)
                }
            } catch (_: PhoneScreenshotCommands.PhoneScreenshotFailed) { }
        }
        // The counter again: an event during the screenshot.
        val (fresh, reason) = ScreenCacheRules.verdict(s?.gen, s?.pkg, value, appPkg, changed)
        val ms = SystemClock.uptimeMillis() - t0
        return PhoneReply("${if (fresh) "fresh" else "stale"}: $reason ($ms ms)", mapOf(
            "fresh" to fresh, "reason" to reason, "id" to (s?.id ?: 0L), "gen" to g, "package" to appPkg.orEmpty(),
            "changed_cells" to (changed ?: -1), "ms" to ms,
        ))
    }
}
