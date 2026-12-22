package com.zouriel.terminal_launcher

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityWindowInfo
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

/** `phone screen watch` options (see [PhoneWatchRules.USAGE]). */
data class WatchRequest(
    val fps: Double = PhoneWatchRules.DEFAULT_FPS,
    /** Explicit `--until-change`, or no other condition given. */
    val untilChange: Boolean = true,
    val untilText: String? = null,
    val untilGone: String? = null,
    val untilStillMs: Long? = null,
    val timeoutMs: Long = PhoneWatchRules.DEFAULT_TIMEOUT_S * 1000L,
    /** Contact sheet of the last N kept frames (0: none). */
    val sheet: Int = 0,
    /** Linux folder for the frames; null: [PhoneWatchRules.DEFAULT_DIR]. */
    val out: String? = null,
    val scale: Float = .5f,
    /** Print label changes as they happen (see [ScreenLabels]); frames only where a condition needs them. */
    val labels: Boolean = false,
    /** The `phone` script's name for this watch, to fetch its label lines by. */
    val feed: String? = null,
) {
    /** Frames are only captured when something needs them (a text-only watch reads just the screen's text). */
    val needsFrames get() = (untilChange && !labels) || untilStillMs != null || sheet > 0
    val needsText get() = untilText != null || untilGone != null
}

/**
 * Android-free rules for `phone screen watch`: the grammar, when a watch is
 * done, which frames are kept, the single-watch slot, the contact sheet's
 * grid and the one-line result. Unit-tested.
 */
object PhoneWatchRules {
    const val USAGE = "usage: phone screen watch [--fps 2] [--until-change] [--until-text \"X\"] [--until-gone \"X\"] " +
        "[--until-still <sec>] [--timeout <sec, default 60, max 600>] [--sheet N] [--out DIR] [--scale 0.5] [--labels] | phone screen watch stop"
    const val DEFAULT_FPS = 2.0
    const val MAX_FPS = 4.0
    const val MIN_FPS = 0.2
    const val DEFAULT_TIMEOUT_S = 60
    const val MAX_TIMEOUT_S = 600
    const val MAX_SHEET = 16
    const val DEFAULT_DIR = "/tmp/phone-watch"
    /**
     * A frame is kept (a "meaningful change") when at least this many thumbnail
     * cells changed against the last kept frame (a cell is 1/27 of the screen
     * width; a blinking cursor moves one, a timer's digit ticking two or more).
     * The same as tapon's "the screen looks different".
     */
    const val CHANGED_CELLS = ScreenCacheRules.CHANGED_CELLS
    /** How often the screen's text is read again while it is unchanged (web pages don't always report changes). */
    const val TEXT_REFRESH_MS = 1000L
    /** How often a text condition checks the screen counter. */
    const val TEXT_POLL_MS = 100L
    /** How often our own overlay windows (the pill, the question bubble) are looked up, to leave them out of the diff. */
    const val OVERLAY_REFRESH_MS = 1000L
    const val SUMMARY_CHARS = 240

    enum class Reason(val word: String, val exitCode: Int) {
        CHANGED("changed", 0),
        TEXT("text appeared", 0),
        GONE("text gone", 0),
        STILL("still", 0),
        TIMEOUT("timeout", 3),
        STOPPED("stopped", 4),
        SCREEN_OFF("screen off", 5),
    }

    fun parse(args: List<String>): WatchRequest {
        var fps = DEFAULT_FPS
        var change = false
        var text: String? = null
        var gone: String? = null
        var still: Long? = null
        var timeout = DEFAULT_TIMEOUT_S * 1000L
        var sheet = 0
        var out: String? = null
        var scale = .5f
        var labels = false
        var feed: String? = null
        var i = 0
        fun value(): String = args.getOrNull(++i) ?: phoneFail("${args[i - 1]} needs a value; $USAGE")
        while (i < args.size) {
            when (val arg = args[i]) {
                "--fps" -> fps = value().toDoubleOrNull()?.takeIf { it in MIN_FPS..MAX_FPS }
                    ?: phoneFail("--fps must be from $MIN_FPS to ${MAX_FPS.toInt()}; $USAGE")
                "--until-change" -> change = true
                "--until-text" -> text = value().takeIf { it.isNotBlank() } ?: phoneFail("--until-text needs text; $USAGE")
                "--until-gone" -> gone = value().takeIf { it.isNotBlank() } ?: phoneFail("--until-gone needs text; $USAGE")
                "--until-still" -> still = value().toDoubleOrNull()?.takeIf { it in .5..MAX_TIMEOUT_S.toDouble() }
                    ?.let { (it * 1000).toLong() } ?: phoneFail("--until-still must be from 0.5 to $MAX_TIMEOUT_S seconds; $USAGE")
                "--timeout" -> timeout = value().toDoubleOrNull()?.takeIf { it > 0 && it <= MAX_TIMEOUT_S }
                    ?.let { (it * 1000).toLong() } ?: phoneFail("--timeout must be from 1 to $MAX_TIMEOUT_S seconds; $USAGE")
                "--sheet" -> sheet = value().toIntOrNull()?.takeIf { it in 2..MAX_SHEET }
                    ?: phoneFail("--sheet must be from 2 to $MAX_SHEET frames; $USAGE")
                "--out" -> out = value().takeIf { it.startsWith("/") } ?: phoneFail("--out must be an absolute folder; $USAGE")
                "--scale" -> scale = value().toFloatOrNull()?.takeIf { it in .1f..1f }
                    ?: phoneFail("--scale must be from 0.1 to 1; $USAGE")
                "--labels" -> labels = true
                "--feed" -> feed = value()
                else -> phoneFail("unknown option $arg; $USAGE")
            }
            i++
        }
        val other = text != null || gone != null || still != null
        // Following labels goes on until the timeout unless told when to stop.
        return WatchRequest(fps, change || (!other && !labels), text, gone, still, timeout, sheet, out, scale, labels, feed)
    }

    fun periodMs(fps: Double): Long = (1000.0 / fps).toLong().coerceAtLeast(1)

    /** Is [wanted] on the screen: visible text or description containing it (any case), as `wait-text` matches. */
    fun textOnScreen(wanted: String, nodes: List<SnapNode>): Boolean =
        ScreenText.matches(wanted, nodes.filter { it.visible }.map { it.text to it.desc }).isNotEmpty()

    /**
     * One watch's progress, fed frames and text checks; says when it is done.
     * Times are one clock in ms; the watch started at [startMs].
     */
    class Watch(private val request: WatchRequest, private val startMs: Long) {
        var changes = 0
            private set
        var frames = 0
            private set
        var kept = 0
            private set
        private var lastChangeAt = startMs

        /**
         * A frame [changedCells] away from the last kept one (null: the first
         * frame, the baseline). True when it is kept (the baseline always is).
         */
        fun onFrame(now: Long, changedCells: Int?): Boolean {
            frames++
            if (changedCells == null) { kept++; return true }
            if (changedCells < CHANGED_CELLS) return false
            kept++; changes++; lastChangeAt = now
            return true
        }

        /** The labels changed (a `--labels` watch's idea of a change). */
        fun onLabels(now: Long) { changes++; lastChangeAt = now }

        /** [textSeen] / [goneSeen]: whether --until-text / --until-gone text is on screen now (null: not known yet). */
        fun check(now: Long, textSeen: Boolean? = null, goneSeen: Boolean? = null): Reason? = when {
            request.untilText != null && textSeen == true -> Reason.TEXT
            request.untilGone != null && goneSeen == false -> Reason.GONE
            request.untilChange && changes > 0 -> Reason.CHANGED
            request.untilStillMs != null && frames > 1 && now - lastChangeAt >= request.untilStillMs -> Reason.STILL
            now - startMs >= request.timeoutMs -> Reason.TIMEOUT
            else -> null
        }

        /** When the next frame is due, given the one just taken was due at [due] and taken at [now]: no backlog bursts. */
        fun nextFrameAt(due: Long, now: Long): Long {
            val period = periodMs(request.fps)
            val next = due + period
            return if (next <= now) now + period / 2 else next
        }
    }

    /**
     * One watch at a time: starting one stops the one before it (its next
     * check sees it is no longer current); `stop` stops whatever is running.
     */
    class Slot {
        private val ids = AtomicLong()
        private val running = AtomicLong(0)
        fun start(): Long = ids.incrementAndGet().also { running.set(it) }
        fun isCurrent(id: Long) = running.get() == id
        /** The watch [id] ended on its own. */
        fun finish(id: Long) { running.compareAndSet(id, 0) }
        /** True when a watch was running. */
        fun stop(): Boolean = running.getAndSet(0) != 0L
        val active get() = running.get() != 0L
    }

    /**
     * Thumbnail cells (square, [screenWidth] / [cols] screen pixels, row by
     * row) touched by any of [rects] (left, top, right, bottom in screen
     * pixels): the launcher's own overlays, left out of the diff. Null: none.
     */
    fun ignoredCells(rects: List<IntArray>, screenWidth: Int, cols: Int, rows: Int): BooleanArray? {
        if (rects.isEmpty() || screenWidth <= 0) return null
        val cell = screenWidth.toDouble() / cols
        val out = BooleanArray(cols * rows)
        var any = false
        for (r in rects) {
            if (r.size < 4 || r[2] <= r[0] || r[3] <= r[1]) continue
            val c0 = (r[0] / cell).toInt().coerceIn(0, cols - 1)
            val c1 = ((r[2] - 1) / cell).toInt().coerceIn(0, cols - 1)
            val r0 = (r[1] / cell).toInt().coerceAtLeast(0)
            val r1 = ((r[3] - 1) / cell).toInt().coerceAtMost(rows - 1)
            for (row in r0..r1) for (col in c0..c1) { out[row * cols + col] = true; any = true }
        }
        return if (any) out else null
    }

    /**
     * Label lines on their way to the script that shows them: it asks again and
     * again ([take] waits for the next ones) until the watch has ended.
     */
    class Feed(val key: String) {
        private val lines = java.util.concurrent.LinkedBlockingQueue<String>(2000)
        @Volatile private var ended = false
        fun add(more: List<String>) { more.forEach { lines.offer(it) } }
        fun end() { ended = true }
        /** What came since the last call, waiting up to [waitMs] for something; and whether more may come. */
        fun take(waitMs: Long): Pair<List<String>, Boolean> {
            val end = System.nanoTime() + waitMs * 1_000_000
            val out = ArrayList<String>()
            while (out.isEmpty()) {
                val over = ended
                lines.poll(50, java.util.concurrent.TimeUnit.MILLISECONDS)?.let { out += it }
                if (out.isEmpty() && (over || System.nanoTime() >= end)) return out to !over
            }
            lines.drainTo(out)
            return out to true
        }
    }

    data class Grid(val cols: Int, val rows: Int, val cellW: Int, val cellH: Int)

    /** A near-square grid for [n] frames of [frameW] x [frameH], at most [maxWidth] wide. */
    fun sheetGrid(n: Int, frameW: Int, frameH: Int, maxWidth: Int = 1440): Grid {
        val count = n.coerceAtLeast(1)
        val ratio = frameH.toDouble() / frameW.coerceAtLeast(1)
        val cols = kotlin.math.ceil(kotlin.math.sqrt(count * ratio)).toInt().coerceIn(1, count)
        val rows = (count + cols - 1) / cols
        val cellW = (maxWidth / cols).coerceAtMost(frameW.coerceAtLeast(1)).coerceAtLeast(1)
        val cellH = (cellW * ratio).toInt().coerceAtLeast(1)
        return Grid(cols, rows, cellW, cellH)
    }

    fun offsetLabel(ms: Long) = String.format(Locale.US, "+%.1fs", ms / 1000.0)

    /** The screen's words, briefly: visible texts and descriptions, once each, joined with " | ". */
    fun summary(nodes: List<SnapNode>, maxChars: Int = SUMMARY_CHARS): String {
        val seen = LinkedHashSet<String>()
        for (n in nodes) {
            if (!n.visible) continue
            for (v in listOf(n.text, n.desc)) {
                val t = v?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
                if (t.isNotEmpty()) seen += t
            }
        }
        val all = seen.joinToString(" | ")
        return if (all.length <= maxChars) all else all.take(maxChars - 1).trimEnd() + "…"
    }

    /** The result line: reason, seconds since the start, frame (Linux path), app, screen words. */
    fun line(reason: Reason, elapsedMs: Long, frame: String?, pkg: String?, words: String): String =
        listOf(reason.word, String.format(Locale.US, "%.1fs", elapsedMs / 1000.0), frame ?: "-", pkg?.ifEmpty { null } ?: "-", words)
            .joinToString("  ").trimEnd()

    /** Which of the files a watch wrote are its own (cleared at the next start, never anything else in --out). */
    fun isWatchFile(name: String) = Regex("^(frame-\\d{3,}\\.jpg|sheet\\.jpg)(\\.part)?$").matches(name)
}

/** `phone screen watch ...` on Android: a bridge worker thread blocks here until the watch ends. */
object PhoneWatch {
    private const val TAG = "PhoneWatch"
    val slot = PhoneWatchRules.Slot()
    /** Frame files kept on disk besides those the sheet needs. */
    private const val SPARE_FILES = 4

    fun command(service: SnapchatAccessibilityService, rootfs: File, args: List<String>): PhoneReply {
        if (args.firstOrNull() == "stop") {
            if (args.size != 1) phoneFail(PhoneWatchRules.USAGE)
            return PhoneReply.done(if (slot.stop()) "watch stopped" else "no watch running")
        }
        if (args.firstOrNull() == "feed") return feed(args.getOrNull(1) ?: phoneFail(PhoneWatchRules.USAGE))
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) phoneFail("phone screen watch needs Android 11 (API 30) or newer")
        val request = PhoneWatchRules.parse(args)
        val guestDir = request.out ?: PhoneWatchRules.DEFAULT_DIR
        val dir = File(try { PhoneBridgeServer.mapPath(rootfs, guestDir) } catch (e: IllegalArgumentException) { phoneFail("--out: ${e.message}") })
        if (!dir.isDirectory && !dir.mkdirs()) phoneFail("couldn't create $guestDir")
        dir.listFiles()?.filter { PhoneWatchRules.isWatchFile(it.name) }?.forEach { it.delete() }
        val id = slot.start()
        try {
            return Run(service, rootfs, request, dir, guestDir, id).go()
        } finally { slot.finish(id) }
    }

    @Volatile private var feed: PhoneWatchRules.Feed? = null

    /** The next label lines of the watch [key]: "more" or "end", then the lines. "wait": it hasn't started yet. */
    private fun feed(key: String): PhoneReply {
        val end = SystemClock.uptimeMillis() + 1000
        var f = feed
        while (f?.key != key) {
            if (SystemClock.uptimeMillis() >= end) return PhoneReply.done("wait")
            Thread.sleep(20); f = feed
        }
        val (lines, more) = f!!.take(5000)
        return PhoneReply((listOf(if (more) "more" else "end") + lines).joinToString("\n"), mapOf("more" to more, "lines" to lines))
    }

    private class Kept(val file: File, val atMs: Long)

    private class Run(
        val service: SnapchatAccessibilityService, val rootfs: File, val request: WatchRequest,
        val dir: File, val guestDir: String, val id: Long,
    ) {
        val power: PowerManager? = service.getSystemService(PowerManager::class.java)
        val start = SystemClock.uptimeMillis()
        val watch = PhoneWatchRules.Watch(request, start)
        val screenW = service.screenSize().first
        val skipRows = ScreenCacheRules.statusRows(service.statusBarHeight(), screenW)
        var lastKept: ScreenCacheRules.Thumb? = null
        var ignore: BooleanArray? = null
        var ignoreAt = Long.MIN_VALUE
        var frameNo = 0
        val kept = ArrayDeque<Kept>()
        var lastFile: Kept? = null
        var grabs = 0
        var grabMs = 0L

        val feedTo = request.feed?.takeIf { request.labels }?.let { PhoneWatchRules.Feed(it) }
        /** The labels last told about, and every line told (for a caller that doesn't fetch them live). */
        var shown: ScreenLabels.Screen? = null
        val told = ArrayList<String>()

        fun go(): PhoneReply {
            if (!request.labels) return follow()
            if (feedTo != null) feed = feedTo
            ScreenLabels.gate.watch(true, SystemClock.uptimeMillis())
            try { return follow() } finally {
                ScreenLabels.gate.watch(false, SystemClock.uptimeMillis()); ScreenLabels.use()
                feedTo?.end()
            }
        }

        fun tell(lines: List<String>) { if (feedTo != null) feedTo.add(lines) else if (told.size < 1000) told += lines }

        /** Reads the labels again when something changed, and tells what is new. */
        fun labelStep() {
            val now = SystemClock.uptimeMillis()
            if ((ScreenLabels.buildIn(now) ?: return) > 0) return
            val s = try { ScreenLabels.read(service, watching = true) } catch (e: com.zouriel.asl.phone.PhoneError) {
                // Locked, or between two windows: try again shortly.
                Thread.sleep(200); return
            }
            val before = shown
            shown = s
            if (before == null) {
                tell(listOf(ScreenLabels.header(s)) + LabelRules.listing(LabelRules.compact(s.labels), s.width, s.height, text = ScreenLabels.reading(s)))
                ScreenLabels.tell(LabelRules.compact(s.labels))
                return
            }
            val d = LabelRules.diff(LabelRules.compact(before.labels), LabelRules.compact(s.labels), s.labels)
            val text = LabelRules.newText(ScreenLabels.reading(before), ScreenLabels.reading(s))
            if (d.empty && text.isEmpty() && before.pkg == s.pkg) return
            ScreenLabels.tell(d.added + d.changed.map { it.second })
            watch.onLabels(now)
            tell(listOf(PhoneWatchRules.offsetLabel(now - start) + (if (before.pkg != s.pkg) "  app ${s.pkg}" else "")) + LabelRules.diffLines(d, s.width, s.height, text = text))
        }

        fun follow(): PhoneReply {
            var nextFrame = start
            var textGen = Long.MIN_VALUE
            var textAt = Long.MIN_VALUE
            var textSeen: Boolean? = null
            var goneSeen: Boolean? = null
            var reason: PhoneWatchRules.Reason
            while (true) {
                val now = SystemClock.uptimeMillis()
                if (!slot.isCurrent(id)) { reason = PhoneWatchRules.Reason.STOPPED; break }
                if (power?.isInteractive == false) { reason = PhoneWatchRules.Reason.SCREEN_OFF; break }
                if (request.needsText && (ScreenCache.value != textGen || now - textAt >= PhoneWatchRules.TEXT_REFRESH_MS)) {
                    val fresh = now - textAt >= PhoneWatchRules.TEXT_REFRESH_MS
                    textGen = ScreenCache.value; textAt = now
                    service.watchNodes(fresh)?.second?.let { nodes ->
                        textSeen = request.untilText?.let { PhoneWatchRules.textOnScreen(it, nodes) }
                        goneSeen = request.untilGone?.let { PhoneWatchRules.textOnScreen(it, nodes) }
                    }
                }
                if (request.labels) labelStep()
                if (request.needsFrames && now >= nextFrame) {
                    frame()
                    nextFrame = watch.nextFrameAt(nextFrame, SystemClock.uptimeMillis())
                }
                val done = watch.check(SystemClock.uptimeMillis(), textSeen, goneSeen)
                if (done != null) { reason = done; break }
                val after = SystemClock.uptimeMillis()
                var nap = if (request.needsFrames) nextFrame - after else PhoneWatchRules.TEXT_POLL_MS
                if (request.needsText) nap = minOf(nap, PhoneWatchRules.TEXT_POLL_MS)
                nap = minOf(nap, start + request.timeoutMs - after)
                if (request.labels) {
                    val due = ScreenLabels.buildIn(after)
                    if (due != null) nap = minOf(nap, due.coerceAtLeast(10))
                    else if (nap > 0) { ScreenLabels.awaitEvent(if (request.needsText || request.needsFrames) nap else minOf(nap, 500)); continue }
                }
                if (nap > 0) Thread.sleep(nap)
            }
            return finish(reason)
        }

        /** One capture: thumbnail diff against the last kept frame; a kept frame is written to a file. */
        fun frame() {
            val at = SystemClock.uptimeMillis()
            refreshIgnore(at)
            try {
                val waited = PhoneScreenshotCommands.grab(service) { source ->
                    val thumb = ScreenCache.thumbOf(source, screenW)
                    val changed = lastKept?.let { ScreenCacheRules.changedCells(it, thumb, skipRows, ignore = ignore) }
                    if (watch.onFrame(at, changed)) {
                        lastKept = thumb
                        save(source, at - start)
                    }
                }
                grabs++; grabMs += waited
            } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) {
                Log.w(TAG, "frame failed: ${error.message}")
            }
        }

        fun save(source: Bitmap, offsetMs: Long) {
            val file = File(dir, String.format(Locale.US, "frame-%03d.jpg", ++frameNo))
            val part = File(dir, file.name + ".part")
            val bitmap = PhoneScreenshotCommands.toSoftware(source, request.scale)
            try { part.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 75, it) } }
            finally { bitmap.recycle() }
            if (!part.renameTo(file)) { part.delete(); return }
            val k = Kept(file, offsetMs)
            kept.addLast(k); lastFile = k
            // Only the frames the sheet can use (and a few more) stay on disk.
            while (kept.size > maxOf(request.sheet, 1) + SPARE_FILES) kept.removeFirst().file.delete()
        }

        /** Our own overlay windows (the pill, the question bubble): their cells are left out of the diff. */
        fun refreshIgnore(now: Long) {
            if (now - ignoreAt < PhoneWatchRules.OVERLAY_REFRESH_MS) return
            ignoreAt = now
            val rects = try {
                service.windows.filter { w ->
                    (w.type == AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY || w.type == AccessibilityWindowInfo.TYPE_SYSTEM) &&
                        try { w.root?.packageName?.toString() == service.packageName } catch (_: Exception) { false }
                }.map { w -> Rect().also(w::getBoundsInScreen).let { intArrayOf(it.left, it.top, it.right, it.bottom) } }
            } catch (_: Exception) { emptyList() }
            val base = lastKept
            val cols = base?.cols ?: ScreenCacheRules.THUMB_COLS
            val rows = base?.rows ?: 200
            ignore = PhoneWatchRules.ignoredCells(rects, screenW, cols, rows)
        }

        fun finish(reason: PhoneWatchRules.Reason): PhoneReply {
            // The frame the answer is about: the changed frame itself, else the screen as it is now.
            if ((!request.labels || request.needsFrames) && reason != PhoneWatchRules.Reason.CHANGED && reason != PhoneWatchRules.Reason.SCREEN_OFF &&
                reason != PhoneWatchRules.Reason.STOPPED) {
                try {
                    PhoneScreenshotCommands.grab(service) { source -> save(source, SystemClock.uptimeMillis() - start) }
                } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) { Log.w(TAG, "last frame failed: ${error.message}") }
            }
            val elapsed = SystemClock.uptimeMillis() - start
            val screen = if (reason == PhoneWatchRules.Reason.SCREEN_OFF) null else service.watchNodes(fresh = true)
            val pkg = screen?.first ?: ScreenCache.appPkg
            val words = screen?.second?.let { PhoneWatchRules.summary(it) }.orEmpty()
            val frame = lastFile?.let { guest(it.file) }
            val lines = (told + PhoneWatchRules.line(reason, elapsed, frame, pkg, words)).toMutableList()
            var sheetPath: String? = null
            if (request.sheet > 0 && kept.isNotEmpty()) {
                val frames = kept.toList().takeLast(request.sheet)
                sheetPath = sheet(frames)?.let(::guest)
                if (sheetPath != null) lines += "sheet  $sheetPath  ${frames.size} frames " +
                    "${PhoneWatchRules.offsetLabel(frames.first().atMs)}..${PhoneWatchRules.offsetLabel(frames.last().atMs)}"
            }
            Log.i(TAG, "${reason.word} after ${elapsed}ms: frames=${watch.frames} kept=${watch.kept} grabs=$grabs avgCapture=${if (grabs > 0) grabMs / grabs else 0}ms")
            val data = linkedMapOf<String, Any?>(
                "reason" to reason.word, "exit" to reason.exitCode, "elapsed" to elapsed / 1000.0, "frame" to frame,
                "package" to pkg, "text" to words, "sheet" to sheetPath, "frames" to watch.frames, "kept" to watch.kept,
                "changes" to watch.changes, "labels" to told.takeIf { it.isNotEmpty() }, "kept_frames" to kept.map { mapOf("path" to guest(it.file), "at" to it.atMs / 1000.0) },
            )
            return PhoneReply(lines.joinToString("\n"), data)
        }

        /** The contact sheet: [frames] in a grid, each labelled with its time since the start. */
        fun sheet(frames: List<Kept>): File? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(frames.last().file.path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val grid = PhoneWatchRules.sheetGrid(frames.size, bounds.outWidth, bounds.outHeight)
            val gap = 6
            val sheet = Bitmap.createBitmap(grid.cols * grid.cellW + (grid.cols + 1) * gap,
                grid.rows * grid.cellH + (grid.rows + 1) * gap, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(sheet)
                canvas.drawColor(Color.rgb(24, 24, 24))
                val filter = Paint(Paint.FILTER_BITMAP_FLAG)
                val textSize = (grid.cellW / 9f).coerceIn(18f, 44f)
                val label = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; this.textSize = textSize; isFakeBoldText = true }
                val back = Paint().apply { color = Color.argb(190, 0, 0, 0) }
                frames.forEachIndexed { i, k ->
                    val x = gap + (i % grid.cols) * (grid.cellW + gap)
                    val y = gap + (i / grid.cols) * (grid.cellH + gap)
                    val sample = BitmapFactory.Options().apply {
                        inSampleSize = Integer.highestOneBit((bounds.outWidth / grid.cellW).coerceAtLeast(1))
                    }
                    BitmapFactory.decodeFile(k.file.path, sample)?.let { bmp ->
                        try { canvas.drawBitmap(bmp, null, Rect(x, y, x + grid.cellW, y + grid.cellH), filter) } finally { bmp.recycle() }
                    }
                    val text = "${i + 1}  ${PhoneWatchRules.offsetLabel(k.atMs)}"
                    val pad = textSize / 3
                    canvas.drawRect(x.toFloat(), y.toFloat(), x + label.measureText(text) + 2 * pad, y + textSize + 2 * pad, back)
                    canvas.drawText(text, x + pad, y + pad + textSize * .85f, label)
                }
                val out = File(dir, "sheet.jpg")
                val part = File(dir, "sheet.jpg.part")
                part.outputStream().use { sheet.compress(Bitmap.CompressFormat.JPEG, 80, it) }
                return if (part.renameTo(out)) out else null
            } catch (error: Exception) {
                Log.w(TAG, "sheet failed", error); return null
            } finally { sheet.recycle() }
        }

        fun guest(file: File): String {
            val root = rootfs.canonicalFile.toPath()
            val target = file.canonicalFile.toPath()
            if (target.startsWith(root)) return "/" + root.relativize(target).toString()
            // --out under /sdcard: mapPath sent it to /storage/emulated/0.
            return guestDir.trimEnd('/') + "/" + file.name
        }
    }
}
