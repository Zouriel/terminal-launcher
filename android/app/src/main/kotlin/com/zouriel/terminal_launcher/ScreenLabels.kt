package com.zouriel.terminal_launcher

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Region
import android.graphics.RegionIterator
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.MlKitException
import com.google.mlkit.common.sdkinternal.MlKitContext
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.util.concurrent.TimeUnit

/** `phone screen labels ...` options. */
data class LabelsRequest(val all: Boolean = false, val image: Boolean = false, val path: String? = null, val find: String? = null, val text: Boolean = true)

/** Android-free grammar of the label commands. Unit-tested. */
object LabelArgs {
    const val USAGE = "usage: phone screen labels [--all] [--no-text] [--json] [--image [path]]"
    const val ACTIONS = "usage: phone screen tap|long-press <LABEL|name> | type <LABEL|name> \"text\" [--enter] | scroll <LABEL|name> up|down; each with [--quiet] [--force: also what opens a received snap] [--until-text X] [--until-gone X] [--timeout <sec, default 10>]"

    fun labels(args: List<String>): LabelsRequest {
        var r = LabelsRequest()
        var i = 0
        while (i < args.size) {
            when (args[i]) {
                "--all" -> r = r.copy(all = true)
                "--no-text" -> r = r.copy(text = false)
                "--image" -> {
                    val next = args.getOrNull(i + 1)?.takeIf { !it.startsWith("--") }
                    if (next != null) { if (!next.startsWith("/")) phoneFail("--image needs an absolute path; $USAGE"); i++ }
                    r = r.copy(image = true, path = next)
                }
                "--find" -> r = r.copy(find = args.getOrNull(++i)?.takeIf { it.isNotBlank() } ?: phoneFail(USAGE))
                else -> phoneFail("unknown option ${args[i]}; $USAGE")
            }
            i++
        }
        return r
    }

    /** [label]: a code or a name as given; "" for the position [point]. */
    data class Action(val verb: String, val label: String, val text: String = "", val enter: Boolean = false, val quiet: Boolean = false,
                      val untilText: String? = null, val untilGone: String? = null, val timeoutMs: Long = 10_000, val point: Pair<Int, Int>? = null, val force: Boolean = false) {
        /** [label] as a code, if it can be one. */
        val code: String? get() = label.uppercase().takeIf { LabelBook.looksLikeName(label) }
        val until get() = untilText != null || untilGone != null
    }

    /**
     * [args] (after "screen") as an action on something with a code or a name;
     * null when it is one of the older forms (`tap 10 20`, `type some words`,
     * `scroll down`). [known]: a label with that code is there or was given out;
     * [field]: a text field on screen has exactly that name.
     */
    fun action(args: List<String>, known: (String) -> Boolean, field: (String) -> Boolean = { false }): Action? {
        val verb = args.firstOrNull() ?: return null
        if (verb !in setOf("tap", "long-press", "type", "scroll")) return null
        val rest = ArrayList<String>()
        var a = Action(verb, "")
        var flags = false
        var bad: String? = null
        var i = 1
        while (i < args.size) {
            fun value() = args.getOrNull(++i)?.takeIf { it.isNotBlank() } ?: "".also { bad = "${args[i - 1]} needs a value; $ACTIONS" }
            val flag = args[i]
            when {
                flag == "--quiet" -> a = a.copy(quiet = true)
                flag == "--force" && verb in setOf("tap", "long-press") -> { a = a.copy(force = true); i++; continue }
                flag == "--enter" && verb == "type" -> a = a.copy(enter = true)
                flag == "--until-text" -> a = a.copy(untilText = value())
                flag == "--until-gone" -> a = a.copy(untilGone = value())
                flag == "--timeout" -> value().toDoubleOrNull()?.takeIf { it > 0 && it <= 120 }.let { t -> if (t == null) bad = bad ?: "--timeout must be from 1 to 120 seconds" else a = a.copy(timeoutMs = (t * 1000).toLong()) }
                else -> { rest += flag; i++; continue }
            }
            flags = true; i++
        }
        fun code(s: String) = LabelBook.looksLikeName(s) && s == s.uppercase()
        fun done(name: String, text: String = ""): Action { bad?.let { phoneFail(it) }; return a.copy(label = name, text = text) }
        when (verb) {
            "type" -> {
                // Plain words to type into the focused field stay that: a name needs one text after it, and a sign that it is one.
                if (rest.size != 2) return if (flags && rest.isNotEmpty() && (a.until || rest.size > 2 && code(rest[0]) && known(rest[0]))) phoneFail(ACTIONS) else null
                val (name, text) = rest
                val named = if (code(name)) known(name) || field(name) else flags || name.any { it.isWhitespace() } || text.any { it.isWhitespace() } || field(name)
                return if (named) done(name, text) else null
            }
            "scroll" -> {
                val way = rest.lastOrNull()?.lowercase()
                if (rest.size == 1 && way in setOf("up", "down")) return if (a.until) phoneFail("say what to scroll; $ACTIONS") else null
                if (rest.isEmpty()) return null
                if (rest.size < 2 || way !in setOf("up", "down")) phoneFail(ACTIONS)
                return done(rest.dropLast(1).joinToString(" "), way!!)
            }
            else -> {
                if (rest.isEmpty()) return if (verb == "tap" && !flags) null else phoneFail(ACTIONS)
                val at = rest.map { it.toFloatOrNull() }
                if (rest.size >= 2 && at.all { it != null }) {
                    if (rest.size > 2 || verb != "tap" && !flags) phoneFail(ACTIONS)
                    return if (!flags) null else done("").copy(point = at[0]!!.toInt() to at[1]!!.toInt())
                }
                if (rest.size > 1 && code(rest[0]) && known(rest[0])) phoneFail(ACTIONS)
                return done(rest.joinToString(" "))
            }
        }
    }
}

/**
 * Screen labels: everything tappable on the screen with a short stable name.
 * Built from the accessibility tree when an agent reads it ([LabelGate]), and,
 * where the tree says nothing, from text recognition and simple shapes on a
 * screenshot, all on the phone. Nothing runs when no agent is reading.
 */
object ScreenLabels {
    private const val TAG = "ScreenLabels"
    private const val MAX_NODES = 2500
    /** Read again although nothing was reported changed (web pages don't always say). */
    private const val FRESH_MS = 700L
    /** Android's own node cache is dropped at most this often on a read. */
    private const val HARD_MS = 2000L
    /** A window nothing was reported about is read again after this long in a watch. */
    private const val WINDOW_MS = 3000L
    /** In a watch, the picture is looked at this often at most. */
    private const val VISUAL_MS = 1000L
    /** `--until-*`: how often the screen is read again. */
    private const val UNTIL_MS = 150L
    /** As many labels: the tree tells enough, what the picture adds is text to read. */
    private const val TELLING = 12
    /** A read right after a change waits this long at most for things to stop moving. */
    private const val STEADY_MS = 800L
    /** `labels` waits this long in all for a screen to stop moving, then answers anyway. */
    private const val LABELS_STEADY_MS = 600L
    /** `type` on something that isn't a text field: how long one may take to open after the tap. */
    private const val INPUT_MS = 1500L
    private const val OCR_WIDTH = 720
    /** Cells of 8 px on a 1080 px screen: one digit changing is several. */
    private const val FINE_COLS = 135
    /** What the picture said about a part over another is believed this long. */
    private const val JUDGED_MS = 60_000L
    private const val MAX_ROW_READS = 80
    /** A row the picture showed nothing more in is believed to have nothing this long, whatever moves behind it. */
    private const val NOTHING_MS = 20_000L
    const val DEFAULT_IMAGE = "/tmp/phone-labels/labels.jpg"

    class Screen(
        val gen: Long, val pkg: String, val width: Int, val height: Int, val labels: List<Label>, val texts: List<String>,
        val keyboard: Boolean, /** The app keeps its screen from accessibility. */ val hidden: Boolean, /** The tree says little here: the picture was used. */ val visual: Boolean,
        val at: Long, val treeMs: Long, val visualMs: Long, internal val nodes: Map<String, AccessibilityNodeInfo>,
        /** A popup or dialog is in front. */ val popup: Boolean = false, /** Things were still moving when it was read. */ val moving: Boolean = false,
        /** Words the picture shows beside a popup, over a page that wasn't read before: nothing to act on. */ val besideWords: List<String> = emptyList(),
        /** Everything there is to read. */ val words: List<Words> = emptyList(),
        val videos: List<SettleRules.Video> = emptyList(), /** What says it is still loading. */ val busy: String? = null,
        /** The share of its biggest part in one plain colour (0: none worth it, or not looked at). */ val empty: Double = 0.0,
        /** Everything the tree says is on it, and where. */ internal val looks: Set<Look> = emptySet(),
        /** Its spinners (node, place). */ internal val spinners: List<Pair<Long, Box>> = emptyList(),
    ) {
        fun find(name: String) = labels.firstOrNull { it.name == name }
    }

    /** Something the tree tells, and where it is. */
    data class Look(val what: Any, val box: Box)

    private class Window(val nodes: List<TreeNode>, val infos: List<AccessibilityNodeInfo>, val bounds: Rect, val at: Long)

    /** The app's own window as last read with nothing in front of it: what shows beside a popup of the same app. */
    private class Under(val pkg: String, val window: Window) { @Volatile var confirmed = false }
    private var under: Under? = null

    val gate = LabelGate()
    private var names: File? = null
    private val book = LabelBook { id, at -> try { names?.appendText("$id $at\n") } catch (e: java.io.IOException) { Log.w(TAG, "names not kept: ${e.message}") } }

    /** The names given out for want of the first choice, from before a restart (numbers only: nothing of the screen is kept). */
    private fun recall(service: AccessibilityService) {
        if (names != null) return
        val file = File(service.filesDir, "label-names").also { names = it }
        if (!file.exists()) return
        val lines = try { file.readLines() } catch (_: java.io.IOException) { return }
        val kept = lines.takeLast(2000)
        book.recall(kept.mapNotNull { l -> l.split(' ').let { p -> (p.getOrNull(0)?.toLongOrNull() ?: return@let null) to (p.getOrNull(1)?.toIntOrNull() ?: return@let null) } }.toMap())
        if (lines.size > 4000) try { file.writeText(kept.joinToString("\n", postfix = "\n")) } catch (_: java.io.IOException) { }
    }

    /** An agent was just shown these. */
    @Synchronized fun tell(labels: Collection<Label>) = book.tell(labels)
    private var last: Screen? = null
    private var gen = 0L
    private var hardAt = 0L
    private val windowCache = HashMap<Int, Window>()
    private val dirtyWindows = HashSet<Int>()
    private var allDirty = true
    private val changed = Object()
    private var firstEventAt = 0L
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private var releasePosted = false

    /** Every accessibility event (main thread). With no agent reading: a flag, nothing else. */
    fun onEvent(event: AccessibilityEvent, pkg: String?, ownPkg: String) {
        val now = SystemClock.uptimeMillis()
        if (!gate.active(now)) { gate.event(now); return }
        if (pkg == ownPkg && !AskHome.inFront) return
        gate.event(now)
        synchronized(changed) {
            if (firstEventAt == 0L) firstEventAt = now
            if (event.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED || event.windowId < 0) allDirty = true else dirtyWindows += event.windowId
            changed.notifyAll()
        }
    }

    private class Launch(val from: String?, val to: String, val at: Long)
    @Volatile private var launch: Launch? = null

    /** `phone launch` opens [pkg]: a slow start leaves the old app readable for a second or two. */
    fun launched(service: SnapchatAccessibilityService?, pkg: String) {
        launch = Launch(service?.rootInActiveWindow?.packageName?.toString(), pkg, SystemClock.uptimeMillis())
    }

    /** An agent asked for the screen: awake for the next minute. */
    fun use() {
        val now = SystemClock.uptimeMillis()
        // What happened while asleep was not looked at.
        if (!gate.active(now)) synchronized(changed) { allDirty = true }
        gate.use(now)
        scheduleRelease()
    }

    private fun scheduleRelease(): Unit = synchronized(changed) {
        if (releasePosted) return@synchronized
        releasePosted = true
        main.postDelayed({
            synchronized(changed) { releasePosted = false }
            val left = gate.idleIn(SystemClock.uptimeMillis())
            if (left == 0L) Thread { release() }.start() else scheduleRelease()
        }, (gate.idleIn(SystemClock.uptimeMillis()) ?: LabelGate.ACTIVE_MS) + 50)
    }

    /** Idle, or the screen went off: the nodes, the picture and the text recognizer go (names are kept). */
    @Synchronized fun release() {
        last = null
        under = null
        windowCache.clear()
        picture = null; lastShot = null; shotBefore = null
        judged.clear(); rowReads.clear(); ticking.rested()
        recognizer?.close(); recognizer = null
        synchronized(changed) { allDirty = true; dirtyWindows.clear() }
        gate.spoil()
        Log.i(TAG, "idle: released")
    }

    /** A watch waits here for the next event, at most [ms]. */
    fun awaitEvent(ms: Long) = synchronized(changed) { if (ms > 0 && firstEventAt == 0L) changed.wait(ms) }

    /** Ms until a watch should build again; null: nothing changed and nothing to look at. */
    fun buildIn(now: Long): Long? {
        val s = last ?: return 0
        val first = synchronized(changed) { firstEventAt }
        if (first != 0L) return LabelGate.buildIn(now, s.at, first, gate.lastEventAt)
        // A canvas redraws without telling.
        return if (s.visual) (pictureAt + VISUAL_MS - now).coerceAtLeast(0) else null
    }

    // -------------------------------------------------------------- reading

    private fun boxOf(r: Rect) = Box(r.left, r.top, r.right, r.bottom)

    private fun covers(w: AccessibilityWindowInfo, bounds: Rect): List<Box> {
        if (Build.VERSION.SDK_INT >= 33) {
            val region = Region()
            w.getRegionInScreen(region)
            if (region.isEmpty) return emptyList()
            val out = ArrayList<Box>()
            val it = RegionIterator(region); val r = Rect()
            while (it.next(r)) out += boxOf(r)
            return out
        }
        return listOf(boxOf(bounds))
    }

    private fun readWindow(root: AccessibilityNodeInfo, bounds: Rect, fresh: Boolean): Window {
        val nodes = ArrayList<TreeNode>()
        val infos = ArrayList<AccessibilityNodeInfo>()
        val r = Rect()
        val limit = boxOf(bounds)
        fun add(info: AccessibilityNodeInfo, parent: Int, web: Boolean) {
            if (nodes.size >= MAX_NODES) return
            if (web && fresh) info.refresh()
            info.getBoundsInScreen(r)
            val cls = info.className?.toString().orEmpty()
            val inWeb = web || cls.endsWith("WebView")
            val extras = info.extras
            val at = nodes.size
            nodes += TreeNode(
                parent, 0, boxOf(r).and(limit), cls, info.viewIdResourceName?.substringAfter(":id/")?.takeIf { it.isNotBlank() },
                info.text?.toString(), info.contentDescription?.toString(),
                if (Build.VERSION.SDK_INT >= 26) info.hintText?.toString() else null,
                extras?.getCharSequence("AccessibilityNodeInfo.roleDescription")?.toString()?.takeIf { it.isNotBlank() }
                    ?: extras?.getCharSequence("AccessibilityNodeInfo.chromeRole")?.toString(),
                (info.windowId.toLong() shl 32) or (info.hashCode().toLong() and 0xffffffffL),
                info.isVisibleToUser, info.isClickable, info.isLongClickable, info.isEditable, info.isCheckable, info.isScrollable,
                info.isEnabled, info.isChecked, info.isFocused, info.isSelected, info.isPassword, inWeb,
                info.rangeInfo == null && (cls.endsWith("ProgressBar") || cls.endsWith("ProgressIndicator") || extras?.getCharSequence("AccessibilityNodeInfo.chromeRole")?.toString() == "progressIndicator"),
            )
            infos += info
            val children = ArrayList<AccessibilityNodeInfo>(info.childCount)
            for (i in 0 until info.childCount) info.getChild(i)?.let { children += it }
            // Drawn order (a later sibling covers an earlier one).
            if (!inWeb && children.size > 1) children.sortBy { it.drawingOrder }
            for (c in children) add(c, at, inWeb)
        }
        add(root, -1, false)
        return Window(nodes, infos, Rect(bounds), SystemClock.uptimeMillis())
    }

    /**
     * The screen now. [watching]: only windows with events are read again and
     * the picture at most once a second; otherwise everything is current.
     * [all]: keyboard keys and system bars too.
     */
    @Synchronized fun read(service: SnapchatAccessibilityService, watching: Boolean = false, all: Boolean = false, force: Boolean = false): Screen {
        last?.let { if (!watching && !all && !force && !gate.dirty && !it.visual && SystemClock.uptimeMillis() - it.at < FRESH_MS) return it }
        return name(service, tree(service, watching, all, force), watching, pairMs = SettleRules.BEFORE_MAX_MS)
    }

    /** What the accessibility tree says is on screen, not yet named. */
    private class Tree(/** Without what is behind a popup. */ var result: LabelRules.Result, val infos: List<AccessibilityNodeInfo>, val pkg: String, val width: Int, val height: Int,
                       val keyboard: Boolean, val overlays: List<Box>, val bars: List<Box>, val hidden: Boolean, val startedAt: Long, val readAt: Long,
                       /** Beside the popup in front; empty: there is none. */ val outside: List<Box>,
                       /** With what is behind the popup, if that was read before. */ var whole: LabelRules.Result?, val under: Under?,
                       /** Windows above the app that tell what is in them. */ val told: List<Box>,
                       val nodes: List<TreeNode>, val windows: List<TreeWindow>, /** With what is behind the popup. */ val allNodes: List<TreeNode>, val allWindows: List<TreeWindow>,
                       /** Parts drawn over others that only the picture can judge. */ var open: List<Covered.Cover>)

    // --------------------------------------------- one part over another

    /** What the picture said about one part of a window over another, while both are there and say mostly the same. */
    private class Known(val judged: Covered.Judged, val seenKeys: Set<Long>, val over: Set<String>, val under: Set<String>, val box: Box, val at: Long)
    private val judged = HashMap<Pair<Long, Long>, Known>()
    private class Coverage(val hidden: Set<Int>, val doubtful: Set<Int>, val open: List<Covered.Cover>)

    private fun keyOf(c: Covered.Cover, nodes: List<TreeNode>) = nodes[c.under].key to nodes[c.over].key
    private fun saysOf(at: List<Int>, nodes: List<TreeNode>) = at.mapNotNullTo(HashSet()) { nodes[it].text }

    private fun coverage(nodes: List<TreeNode>, windows: List<TreeWindow>, width: Int, height: Int): Coverage {
        val hidden = HashSet<Int>(); val doubtful = HashSet<Int>(); val open = ArrayList<Covered.Cover>()
        val now = SystemClock.uptimeMillis()
        fun same(a: Set<String>, b: Set<String>) = (a intersect b).size * 2 >= maxOf(a.size, b.size)
        for (c in Covered.find(nodes, windows, width, height)) {
            val k = judged[keyOf(c, nodes)]?.takeIf { now - it.at < JUDGED_MS && it.box == nodes[c.over].box && same(it.over, saysOf(c.said, nodes)) && same(it.under, saysOf(c.told, nodes)) }
            if (k == null) open += c
            when ((k?.judged ?: Covered.judge(c, nodes, null)).verdict) {
                Covered.Verdict.HIDDEN -> hidden += c.nodes
                Covered.Verdict.UNSURE -> c.nodes.filterTo(doubtful) { k == null || nodes[it].key !in k.seenKeys }
                Covered.Verdict.THROUGH -> { }
            }
        }
        return Coverage(hidden, doubtful - hidden, open)
    }

    /** Looks in the picture whether what [read] says lies under something shows through it. */
    private fun judge(service: AccessibilityService, read: Tree, full: Bitmap) {
        val nodes = read.nodes
        val every = read.open.flatMap { it.told + it.said }.map { nodes[it].box.and(Box(0, 0, read.width, read.height)) }.filter { !it.empty }
        if (every.isEmpty()) return
        val o0 = SystemClock.uptimeMillis()
        val part = part(full, hull(every), read.width)
        val seen = recognize(service, part.bitmap).map { LabelRules.Seen(it.text, part.onScreen(it.box)) }
        part.done()
        if (judged.size > 40) judged.clear()
        for (c in read.open) {
            val j = Covered.judge(c, nodes, seen)
            judged[keyOf(c, nodes)] = Known(j, j.seen.mapTo(HashSet()) { nodes[it].key }, saysOf(c.said, nodes), saysOf(c.told, nodes), nodes[c.over].box, SystemClock.uptimeMillis())
            Log.i(TAG, "covered: ${nodes[c.over].id} over ${nodes[c.under].id}: ${j.verdict} seen=${j.seen.size}/${c.told.size} clashes=${c.clashes} ocr=${SystemClock.uptimeMillis() - o0}ms")
        }
        val now = coverage(nodes, read.windows, read.width, read.height)
        read.result = LabelRules.targets(nodes, read.windows, read.width, read.height, now.hidden, now.doubtful)
        read.open = now.open
        if (read.whole != null) read.whole = coverage(read.allNodes, read.allWindows, read.width, read.height).let { LabelRules.targets(read.allNodes, read.allWindows, read.width, read.height, it.hidden, it.doubtful) }
    }

    private fun hull(all: List<Box>) = Box(all.minOf { it.left }, all.minOf { it.top }, all.maxOf { it.right }, all.maxOf { it.bottom })

    // ------------------------------------------------ rows by picture

    /** What was read in one row of a list ([lines]: places from its corner). */
    private class RowRead(val says: String, val top: Int, val height: Int, val small: ByteArray, val lines: List<LabelRules.Seen>, val at: Long)
    private val rowReads = ArrayDeque<RowRead>()

    /** The lines the picture shows in rows whose tree says little; only rows not read before are read. */
    private fun readRows(service: AccessibilityService, read: Tree, thumb: ScreenCacheRules.Thumb, full: Bitmap): Map<Int, List<LabelRules.Seen>> {
        val t0 = SystemClock.uptimeMillis()
        val rows = read.result.sparse.filter { LabelRules.inky(thumb, it, read.width) }
        if (rows.isEmpty()) return emptyMap()
        val out = HashMap<Int, List<LabelRules.Seen>>()
        val todo = ArrayList<Pair<SparseRow, ByteArray>>()
        for (row in rows) {
            val small = small(full, row.box, read.width) ?: continue
            val old = rowReads.firstOrNull { it.says == row.says && kotlin.math.abs(it.height - row.box.height) <= 2 && LabelRules.sameRow(it.small, small) }
                // A row over a moving background with nothing more in it isn't read each time.
                ?: rowReads.firstOrNull { it.lines.isEmpty() && it.says == row.says && it.top == row.box.top && it.height == row.box.height && t0 - it.at < NOTHING_MS }
            if (old == null) todo += row to small
            else out[row.node] = old.lines.map { it.copy(box = Box(it.box.left + row.box.left, it.box.top + row.box.top, it.box.right + row.box.left, it.box.bottom + row.box.top)) }
        }
        val t1 = SystemClock.uptimeMillis()
        if (todo.isNotEmpty()) {
            val part = part(full, hull(todo.map { it.first.box }), read.width)
            val seen = recognize(service, part.bitmap).map { LabelRules.Seen(it.text, part.onScreen(it.box)) }
            part.done()
            for ((row, small) in todo) {
                val lines = LabelRules.rowLines(row, seen)
                out[row.node] = lines
                rowReads.addFirst(RowRead(row.says, row.box.top, row.box.height, small, lines.map { it.copy(box = Box(it.box.left - row.box.left, it.box.top - row.box.top, it.box.right - row.box.left, it.box.bottom - row.box.top)) }, t0))
            }
            while (rowReads.size > MAX_ROW_READS) rowReads.removeLast()
        }
        Log.i(TAG, "rows: ${rows.size} of ${read.result.sparse.size} read by picture, ${todo.size} new, compare=${t1 - t0}ms ocr=${SystemClock.uptimeMillis() - t1}ms")
        return out
    }

    /** [box] in [LabelRules.ROW_COLS] x [LabelRules.ROW_ROWS] greys. */
    private fun small(full: Bitmap, box: Box, width: Int): ByteArray? {
        val k = full.width.toDouble() / width
        val l = (box.left * k).toInt().coerceIn(0, full.width); val t = (box.top * k).toInt().coerceIn(0, full.height)
        val w = (box.width * k).toInt().coerceAtMost(full.width - l); val h = (box.height * k).toInt().coerceAtMost(full.height - t)
        if (w < LabelRules.ROW_COLS || h < LabelRules.ROW_ROWS) return null
        val px = IntArray(w * h); full.getPixels(px, 0, w, l, t, w, h)
        val sum = IntArray(LabelRules.ROW_COLS * LabelRules.ROW_ROWS); val n = IntArray(sum.size)
        for (y in 0 until h) for (x in 0 until w) {
            val i = y * LabelRules.ROW_ROWS / h * LabelRules.ROW_COLS + x * LabelRules.ROW_COLS / w
            val p = px[y * w + x]
            sum[i] += (((p shr 16) and 255) * 299 + ((p shr 8) and 255) * 587 + (p and 255) * 114) / 1000; n[i]++
        }
        return ByteArray(sum.size) { (sum[it] / n[it].coerceAtLeast(1)).toByte() }
    }

    /** A part of the picture cut out for the recognizer, and where its places are on the screen. */
    private class Part(private val full: Bitmap, val bitmap: Bitmap, private val crop: Rect, private val scale: Double) {
        fun onScreen(b: Box) = Box(((b.left + crop.left) / scale).toInt(), ((b.top + crop.top) / scale).toInt(), ((b.right + crop.left) / scale).toInt(), ((b.bottom + crop.top) / scale).toInt())
        fun done() { if (bitmap !== full) bitmap.recycle() }
    }
    private fun part(full: Bitmap, part: Box, width: Int): Part {
        val scale = OCR_WIDTH.toDouble() / width
        val crop = Rect((part.left * scale).toInt(), (part.top * scale).toInt(), (part.right * scale).toInt().coerceAtMost(full.width),
            (part.bottom * scale).toInt().coerceAtMost(full.height))
        // The recognizer wants at least 32 px.
        if (crop.width() < 40) { crop.left = (crop.centerX() - 20).coerceIn(0, full.width - 40); crop.right = crop.left + 40 }
        if (crop.height() < 40) { crop.top = (crop.centerY() - 20).coerceIn(0, full.height - 40); crop.bottom = crop.top + 40 }
        return Part(full, Bitmap.createBitmap(full, crop.left, crop.top, crop.width(), crop.height()), crop, scale)
    }

    private fun tree(service: SnapchatAccessibilityService, watching: Boolean, all: Boolean, force: Boolean, waitingSince: Long = 0): Tree {
        val power = service.getSystemService(PowerManager::class.java)
        if (power?.isInteractive == false) phoneFail("the screen is off; run: phone unlock")
        val t0 = SystemClock.uptimeMillis()
        if (!watching && t0 - hardAt >= HARD_MS || force || waitingSince > 0) {
            hardAt = t0
            if (Build.VERSION.SDK_INT >= 33) service.clearCache()
            windowCache.clear()
        }
        val everything: Boolean
        val dirty: Set<Int>
        synchronized(changed) {
            everything = allDirty || !watching; dirty = dirtyWindows.toSet()
            allDirty = false; dirtyWindows.clear(); firstEventAt = 0L
        }
        gate.built()

        val (width, height) = service.screenSize()
        val launcherInFront = AskHome.inFront
        val infos = ArrayList<AccessibilityNodeInfo>()
        val nodes = ArrayList<TreeNode>()
        val windows = ArrayList<TreeWindow>()
        var keyboard = false
        var pkg = ""
        var hidden = false
        val overlays = ArrayList<Box>()
        val ids = HashSet<Int>()
        val appBounds = ArrayList<Box>()
        val appWindows = ArrayList<Int>()
        var appRead: Pair<String, Window>? = null
        var biggest: Pair<String, Window>? = null
        for (w in service.windows.sortedByDescending { it.layer }) {
            val bounds = Rect(); w.getBoundsInScreen(bounds)
            val covers = covers(w, bounds)
            val ime = w.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD
            if (ime) { keyboard = true; if (!all) { windows += TreeWindow(covers, listed = false); continue } }
            if (w.type == AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER) continue
            val cached = windowCache[w.id]?.takeIf { !everything && w.id !in dirty && it.bounds == bounds && t0 - it.at < WINDOW_MS }
            val root = cached?.infos?.first() ?: w.root ?: run {
                // An app may keep its whole screen from accessibility (Android's own Internet settings do):
                // then only the picture can tell, and nothing is known to be covered.
                val app = w.type == AccessibilityWindowInfo.TYPE_APPLICATION
                if (app && (w.isActive || w.isFocused)) hidden = true
                windows += TreeWindow(if (app) emptyList() else covers, listed = false); null
            } ?: continue
            val name = root.packageName?.toString().orEmpty()
            val app = w.type == AccessibilityWindowInfo.TYPE_APPLICATION
            if (name == service.packageName && !app && !launcherInFront) {
                overlays += boxOf(bounds); windows += TreeWindow(covers, listed = false, ignored = true); continue
            }
            if (!all && !app && LabelRules.edgeHandle(name, boxOf(bounds), width)) { overlays += boxOf(bounds); windows += TreeWindow(covers, listed = false, ignored = true); continue }
            // The status and navigation bars (not the shade, which is as tall as the screen).
            if (!app && name == "com.android.systemui" && bounds.height() < height * .15 && !all) { windows += TreeWindow(covers, listed = false); continue }
            if ((w.isActive || pkg.isEmpty()) && !ime) pkg = name
            val read = cached ?: readWindow(root, bounds, !watching)
            windowCache[w.id] = read; ids += w.id
            if (app) { appBounds += boxOf(bounds); appWindows += windows.size; if (appRead == null || w.isActive) appRead = name to read
                if (biggest.let { it == null || boxOf(it.second.bounds).area < boxOf(bounds).area }) biggest = name to read }
            val base = nodes.size
            read.nodes.mapTo(nodes) { it.copy(parent = if (it.parent < 0) -1 else it.parent + base, window = windows.size) }
            infos += read.infos
            windows += TreeWindow(covers, pkg = name)
        }
        windowCache.keys.retainAll(ids)
        if (infos.isEmpty()) {
            // Between two apps no window can be read for a moment.
            synchronized(changed) { allDirty = true }
            gate.spoil()
            val now = SystemClock.uptimeMillis()
            val from = if (waitingSince > 0) waitingSince else now
            // A window that can't be read is an app that hides it, or one still opening.
            val launching = launch?.let { now - it.at < LabelGate.LAUNCH_MS } == true
            if (!hidden && locked(service)) phoneFail("the phone is locked; run: phone unlock")
            if (now - from < LabelGate.windowWait(hidden, launching)) { Thread.sleep(100); return tree(service, watching, all, force, from) }
        }
        if (infos.isEmpty() && hidden) pkg = ScreenCache.appPkg ?: "?"
        if (infos.isEmpty() && !hidden) phoneFail(if (launch != null) "no screen to read yet: ${launch!!.to} is still opening; try again in a moment" else "no screen to read right now (an app still opening, or is the phone locked?)")
        if (pkg == "com.android.systemui" && locked(service))
            phoneFail("the phone is locked; run: phone unlock")

        // A popup or dialog: Android leaves the app's window behind it out, so that comes from the last read of it.
        val outside = if (hidden) emptyList() else LabelRules.outside(appBounds, width, height, service.statusBarHeight(), height - service.navigationBarHeight())
        val front = appRead
        var whole: LabelRules.Result? = null
        var behind: Under? = null
        var allNodes: List<TreeNode> = nodes
        var allWindows: List<TreeWindow> = windows
        if (outside.isEmpty()) under = biggest?.let { (name, window) -> Under(name, window) }
        else {
            for (i in appWindows) windows[i] = windows[i].copy(popup = true)
            behind = under?.takeIf { it.pkg == front?.first }
            if (behind != null) {
                val base = nodes.size
                val more = behind.window.nodes.map { it.copy(parent = if (it.parent < 0) -1 else it.parent + base, window = windows.size) }
                allNodes = nodes + more
                allWindows = windows + TreeWindow(listOf(boxOf(behind.window.bounds)), behind = true, pkg = behind.pkg)
                whole = coverage(allNodes, allWindows, width, height).let { LabelRules.targets(allNodes, allWindows, width, height, it.hidden, it.doubtful) }
            }
        }
        val over = coverage(nodes, windows, width, height)
        val result = LabelRules.targets(nodes, windows, width, height, over.hidden, over.doubtful)
        // A menu over the app (both told about): the picture adds nothing in it.
        val told = if (outside.isNotEmpty()) emptyList() else appWindows.dropLast(1).filter { i ->
            windows[i].covers.sumOf { it.area } < LabelRules.POPUP_SHARE * width * height && nodes.indices.any { nodes[it].window == i && (nodes[it].text ?: nodes[it].desc) != null }
        }.flatMap { windows[it].covers }

        return Tree(result, infos, pkg, width, height, keyboard, overlays,
            windows.filter { !it.listed && !it.ignored }.flatMap { it.covers }, hidden && infos.isEmpty(), t0, SystemClock.uptimeMillis(),
            outside, whole, behind, told, nodes, windows, allNodes, allWindows, over.open)
    }

    private fun locked(service: AccessibilityService) = service.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true

    private fun appArea(service: SnapchatAccessibilityService, width: Int, height: Int) = Box(0, service.statusBarHeight(), width, height - service.navigationBarHeight())

    /** The parts of the screen the tree tells nothing about, and the elements without a name. */
    private class Silent(val gaps: List<Box>, val rows: List<Box>, val unnamed: List<Target>) { val any get() = gaps.isNotEmpty() || rows.isNotEmpty() || unnamed.isNotEmpty() }
    private fun silent(service: SnapchatAccessibilityService, t: Tree): Silent {
        val app = appArea(service, t.width, t.height)
        return Silent(LabelRules.gaps(t.result.known + t.overlays + t.bars + t.outside + t.told, t.width, t.height, app.top, app.bottom),
            LabelRules.silentRows(t.result.targets, t.width).filter { row -> t.result.known.none { it.overlap(row) > row.area / 8 } },
            LabelRules.unnamed(t.result.targets, t.width.toLong() * t.height))
    }

    private fun empty(t: Tree, thumb: ScreenCacheRules.Thumb, silent: Silent): Double = if (t.hidden || t.outside.isNotEmpty()) 0.0
        else silent.gaps.filter { flat(thumb, it, t.width) }.maxOfOrNull { it.area.toDouble() / (t.width.toLong() * t.height) } ?: 0.0

    /** [motion]: also look whether the picture is moving. [settled]: the pictures were already taken. [pairMs]: how old a picture may tell whether a video plays. */
    private fun name(service: SnapchatAccessibilityService, read: Tree, watching: Boolean, moving: Boolean = false, motion: Boolean = false, settled: Settled? = null, pairMs: Long = SettleRules.PAIR_MAX_MS): Screen {
        recall(service)
        val pkg = read.pkg; val width = read.width; val height = read.height; val overlays = read.overlays
        val pictures = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        var shot = settled?.shot
        // First what is really in front: the rest is about that.
        if (read.open.isNotEmpty() && pictures && !watching) {
            if (shot?.bitmap == null) shot = shoot(service, pkg, width, true)
            shot?.bitmap?.let { judge(service, read, it) }
        }
        var tree = read.result
        val t0 = read.startedAt; val t1 = read.readAt
        val silent = silent(service, read)
        // What was behind the popup may have changed since: the picture has to agree, once. If it doesn't, or was never read, only the words there are told.
        val doubt = if (read.under?.confirmed == true) emptyList() else read.outside
        var besideWords = emptyList<String>()
        if (read.under?.confirmed == true) read.whole?.let { tree = it }
        var targets = tree.targets
        val need = doubt.isNotEmpty() || silent.any
        // Playing or paused: two pictures tell.
        val videos = targets.filter { it.kind == "video" && !it.behind }
        var playing: Map<Box, Boolean> = settled?.playing ?: emptyMap()
        var videoOutside: Box? = null
        if (settled == null && videos.isNotEmpty() && pictures && !watching) {
            val one = shot?.also { it.bitmap?.recycle() } ?: lastShot?.takeIf { it.pkg == pkg && it.at > ScreenCache.lastEventAt && it.at > ScreenCache.lastActionAt && SystemClock.uptimeMillis() - it.at in SettleRules.PAIR_MIN_MS..pairMs } ?: shoot(service, pkg, width, false)
            shot = shoot(service, pkg, width, need || tree.sparse.isNotEmpty())
            if (one != null && shot != null) {
                playing = videos.associate { it.box to (SettleRules.changed(one.thumb, shot.thumb, it.box, width) != null) }
                videoOutside = SettleRules.changed(one.thumb, shot.thumb, appArea(service, width, height), width, videos.map { it.box } + overlays, cursorField(read))
            }
        }
        var rowWords = emptyList<Words>()
        if (tree.sparse.isNotEmpty() && pictures && !watching) {
            if (shot?.bitmap == null) shot = shoot(service, pkg, width, true)
            val rows = shot?.let { p -> p.bitmap?.let { readRows(service, read, p.thumb, it) } }.orEmpty()
            rowWords = rows.flatMap { (node, lines) -> lines.map { Words(it.text, it.box, node, ocr = true) } }
            tree = LabelRules.rowsRead(tree, rows)
            targets = tree.targets
        }
        var usedPicture = false
        var pictureMoves = false
        var ocrWords = emptyList<Words>()
        if (need && pictures) {
            look(service, pkg, width, height, silent, doubt, overlays, watching, motion && settled == null && videos.isEmpty(), shot)?.let { p ->
                if (doubt.isNotEmpty() && p.beside == doubt) {
                    val seen = p.texts.filter { t -> doubt.any { it.has(t.box.cx, t.box.cy) } }
                    val whole = read.whole
                    if (whole != null && LabelRules.stillThere(whole.texts + whole.targets.filter { it.behind }.map { it.text }, seen)) { read.under!!.confirmed = true; tree = whole }
                    else {
                        if (under === read.under) under = null
                        besideWords = LabelRules.readable(seen)
                    }
                }
                usedPicture = silent.any
                pictureMoves = p.moving
                targets = LabelRules.merge(tree.targets, tree.known, p.texts, p.shapes, width, height, overlays + read.bars + read.outside, read.told)
                // Something to read (a chat drawn as a picture): text, not labels. Its words can still be tapped.
                val drawn = targets.filter { it.source == LabelSource.OCR }
                val seen = p.texts.filter { t -> drawn.any { it.text == t.text && it.box.has(t.box.cx, t.box.cy) } }
                val prose = LabelRules.isProse(seen)
                if (seen.isNotEmpty() && !read.hidden && (prose || tree.targets.count { it.kind != "scroll" } >= TELLING)) {
                    val lines = if (prose) seen else seen.filter { t -> drawn.any { it.text == t.text && it.kind == "text" } }
                    ocrWords = LabelRules.paragraphs(lines).map { Words(it.text, it.box, ocr = true) }
                    targets = targets.filter { t -> t.source == LabelSource.TREE || t.source == LabelSource.OCR && !prose && t.kind != "text" ||
                        t.source == LabelSource.SHAPE && lines.none { it.box.overlap(t.box) > 0 } }
                }
            }
        } else if (shot?.bitmap != null) shot.bitmap.recycle()
        val now = SystemClock.uptimeMillis()
        // In a watch no pictures are taken for this: as last seen.
        targets = targets.map { t -> if (t.kind != "video") t else t.copy(playing = playing[t.box] ?: last?.labels?.firstOrNull { it.target.kind == "video" && it.target.box.iou(t.box) > .9 && it.target.pkg == t.pkg }?.target?.playing) }
        val labels = book.assign(targets, pkg)
        val before = last
        if (before == null || before.pkg != pkg || !LabelRules.diff(before.labels, labels).empty) gen++
        val byName = HashMap<String, AccessibilityNodeInfo>()
        for (l in labels) if (l.target.node in read.infos.indices && !l.target.behind) byName[l.name] = read.infos[l.target.node]
        val thumb = shot?.thumb ?: lastShot?.takeIf { silent.gaps.isNotEmpty() && it.pkg == pkg && it.at >= t0 }?.thumb
        val screen = Screen(gen, pkg, width, height, labels, tree.texts + ocrWords.map { it.text }, read.keyboard, read.hidden, usedPicture, now, t1 - t0, now - t1, byName, read.outside.isNotEmpty(),
            moving || pictureMoves || videoOutside != null, besideWords, tree.words + rowWords + ocrWords,
            targets.filter { it.kind == "video" && !it.behind }.map { SettleRules.Video(it.box, it.surface, it.playing == true) }, tree.busy, if (thumb == null) 0.0 else empty(read, thumb, silent), looks(read), tree.spinners)
        last = screen
        Log.i(TAG, "built gen=$gen nodes=${read.infos.size} labels=${labels.size} tree=${t1 - t0}ms picture=${now - t1}ms" +
            (if (usedPicture) " ocr=${picture?.texts?.size} shapes=${picture?.shapes?.size}" else "") + (if (videos.isNotEmpty()) " videos=${screen.videos}" else "") + (if (watching) " watch" else ""))
        return screen
    }

    /** What is on screen and where; the focus alone is no difference. */
    private fun looks(t: Tree): Set<Look> = t.result.targets.mapTo(HashSet()) { Look(listOf(it.kind, it.text, it.enabled, it.checked, it.selected, it.x, it.y), it.box) }.apply { t.result.words.mapTo(this) { Look(it.text, it.box) } }
    private fun beside(all: Collection<Look>, spots: List<Box>, screen: Long) = if (spots.isEmpty()) all else all.filterTo(HashSet()) { !SettleRules.ticks(it.box, spots, screen) }

    /** Where a cursor may blink. */
    private fun cursorField(t: Tree) = t.result.targets.firstOrNull { it.kind == "input" && it.focused }?.box

    // ------------------------------------------------------------- settling

    /** One picture of the screen: small in grey, and for reading ([bitmap], if asked for). */
    private class Shot(val pkg: String, val thumb: ScreenCacheRules.Thumb, val bitmap: Bitmap?, val at: Long)
    private var lastShot: Shot? = null
        set(shot) { shotBefore = field; field = shot }
    /** The one before [lastShot]. */
    private var shotBefore: Shot? = null
    /** The last [shoot] got no answer in time (not: can't be photographed). */
    private var shotLate = false

    private fun shoot(service: SnapchatAccessibilityService, pkg: String, width: Int, read: Boolean): Shot? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        var shot: Shot? = null
        shotLate = false
        try {
            PhoneScreenshotCommands.grab(service, SettleRules.PICTURE_MS) { source ->
                shot = Shot(pkg, ScreenCache.thumbOf(source, width, FINE_COLS), if (read) forReading(source) else null, SystemClock.uptimeMillis())
            }
        } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) {
            shotLate = error is PhoneScreenshotCommands.PhoneScreenshotLate
            Log.w(TAG, "no picture: ${error.message}")
            if (shotLate) return null
        }
        shot?.let { lastShot = Shot(pkg, it.thumb, null, it.at) }
        return shot
    }

    private fun forReading(source: Bitmap) = PhoneScreenshotCommands.toSoftware(source, OCR_WIDTH, (source.height.toLong() * OCR_WIDTH / source.width).toInt())

    /** The screen after an action, and how its waiting ended. */
    private class Settled(val tree: Tree, val shot: Shot?, val playing: Map<Box, Boolean>, val verdict: SettleRules.Verdict, val ms: Long,
                          val ignored: List<Box>, val moving: Box?, val busy: String?, val blank: Boolean, val effect: Boolean, /** Small places that tick, now as before. */ val spots: List<Box>)

    private val ticking = SettleRules.Ticking()

    /**
     * The small places of [s] that go on changing by themselves: seen doing so
     * before, and again right now, before an action. No picture is taken where nothing of the kind is known.
     */
    @Synchronized private fun tickingNow(service: SnapchatAccessibilityService, s: Screen): List<Box> {
        val known = ticking.known(s.pkg, SystemClock.uptimeMillis())
        if (known.isEmpty()) return emptyList()
        val found = LinkedHashSet<Box>()
        fun compare(a: Shot, b: Shot) {
            val moved = SettleRules.spots(a.thumb, b.thumb, appArea(service, s.width, s.height), s.width)
            known.filterTo(found) { k -> moved.any { SettleRules.Ticking.near(k, it) } }
        }
        var before = lastShot?.takeIf { it.pkg == s.pkg }
        // The name was just looked up, often with a picture: that one tells as well as another.
        val older = shotBefore?.takeIf { it.pkg == s.pkg }
        if (older != null && before != null && SystemClock.uptimeMillis() - before.at < SettleRules.PAIR_MIN_MS * 2) compare(older, before)
        for (i in 0 until 2) {
            if (found.size == known.size) break
            val next = shoot(service, s.pkg, s.width, false) ?: break
            before?.let { compare(it, next) }
            before = next
        }
        Log.i(TAG, "ticking before the action: $found of $known")
        return found.toList()
    }

    /**
     * Waits after the action at [since] until the screen has come to rest (see
     * [SettleRules]). [from]: the screen it was done on; [target]: the part acted on; [landed]:
     * whether the action was aimed at that video; [was]: the last picture before it; [ticks]:
     * what was ticking right before the action, at [x], [y] on [on].
     */
    @Synchronized private fun settle(service: SnapchatAccessibilityService, since: Long, from: Screen, target: Box, landed: (Box) -> Boolean, was: Shot?,
                                     ticks: List<Box>, x: Int, y: Int, on: Target): Settled {
        fun now() = SystemClock.uptimeMillis()
        fun eventsIn() = now().let { ScreenCacheRules.settleWait(it, it, Long.MAX_VALUE / 4, ScreenCache.lastEventAt, ScreenCache.lastActionAt) }
        (since + SettleRules.FIRST_LOOK_MS - now()).let { if (it > 0) Thread.sleep(it) }
        val (width, height) = service.screenSize()
        val app = appArea(service, width, height)
        var one = shoot(service, "", width, false)
        var late = shotLate
        var again = false
        var limit = SettleRules.MAX_MS
        var loadingAt = 0L
        var lastMoved: Box? = null
        var effect = false
        while (true) {
            var wasQuiet = false
            while (now() - since < limit) { val wait = eventsIn(); if (wait <= 0) { wasQuiet = true; break }; Thread.sleep(minOf(wait, limit - (now() - since)).coerceAtLeast(1)) }
            // The tree on both sides of the second picture: what slides over a video shows only there.
            val first = tree(service, watching = false, all = false, force = true)
            val silent = silent(service, first)
            val two = shoot(service, first.pkg, width, silent.any || first.outside.isNotEmpty() || first.open.isNotEmpty() || first.result.sparse.isNotEmpty())
            val t = tree(service, watching = false, all = false, force = true)
            val videos = t.result.targets.filter { it.kind == "video" }
            val ignored = SettleRules.ignorable(from.videos, videos.map { SettleRules.Video(it.box, it.surface, false) }, landed)
            late = late || shotLate
            val a = one; val b = two
            val screen = width.toLong() * height
            val share = if (b == null) 0.0 else empty(t, b.thumb, silent(service, t))
            val spots = if (t.pkg != from.pkg) emptyList() else SettleRules.ignorableSpots(ticks, x, y, on, share, screen, width)
            val quiet = spots.map { SettleRules.grown(it, width) }
            val moved = if (a == null || b == null) null else SettleRules.changed(a.thumb, b.thumb, app, width, ignored + t.overlays + quiet, cursorField(t))
            if (a != null && b != null) ticking.seen(t.pkg, b.at, SettleRules.spots(a.thumb, b.thumb, app, width, videos.map { it.box } + t.overlays), screen)
            val blank = SettleRules.spins(lastMoved, moved, width, t.result.known) || b != null && !t.keyboard && SettleRules.emptied(from.empty, share)
            val busy = t.result.busy?.takeIf { !SettleRules.sameSpinners(from.spinners, t.result.spinners, spots, width) }
            lastMoved = moved
            // Drawn screens change without the tree; the target itself only shows that it was touched.
            effect = effect || t.pkg != from.pkg || t.keyboard != from.keyboard || beside(looks(t), quiet, screen) != beside(from.looks, quiet, screen) ||
                was != null && b != null && SettleRules.changed(was.thumb, b.thumb, app, width, videos.map { it.box } + t.overlays + quiet + target) != null
            val look = SettleRules.Look(now() - since, SettleRules.eventsLeft(eventsIn(), wasQuiet, spots, beside(looks(first), quiet, screen) == beside(looks(t), quiet, screen)), SettleRules.still(a != null && b != null, moved != null, late), first.pkg == t.pkg && places(first, quiet) == places(t, quiet), busy != null, blank, effect, loadingAt)
            // Asked for once more, not for ever.
            if (look.busy || blank || late && !again) loadingAt = look.now
            again = late
            val verdict = SettleRules.decide(look.copy(loadingAt = loadingAt))
            Log.i(TAG, "settle ${look.now}ms $verdict events=${look.eventsIn} moved=$moved inPlace=${look.inPlace} busy=$busy blank=$blank effect=$effect ignored=$ignored spots=$spots")
            if (verdict == SettleRules.Verdict.SETTLED) ticking.rested(spots)
            if (verdict != SettleRules.Verdict.WAIT) return Settled(t, two, if (a == null || b == null) emptyMap() else videos.associate { it.box to (SettleRules.changed(a.thumb, b.thumb, it.box, width) != null) },
                verdict, look.now, ignored, moved, busy, blank, effect, spots)
            limit = SettleRules.limit(look.copy(loadingAt = loadingAt))
            two?.bitmap?.recycle()
            if (two != null) one = two
        }
    }

    /**
     * The screen once things have stopped sliding: apps move in with no event
     * for each step, so after a recent change the places are read until two in
     * a row agree; only then are names given and the picture looked at.
     */
    @Synchronized fun steady(service: SnapchatAccessibilityService, all: Boolean = false, force: Boolean = false,
                             since: Long = SystemClock.uptimeMillis(), capMs: Long = STEADY_MS, motion: Boolean = false): Screen {
        var start = since
        val now = SystemClock.uptimeMillis()
        if (now - maxOf(ScreenCache.lastActionAt, ScreenCache.lastEventAt) > 1200 && now - (launch?.at ?: 0) > LabelGate.LAUNCH_MS) {
            last?.let { if (!all && !force && !gate.dirty && !it.visual && now - it.at < FRESH_MS) return it }
            return name(service, tree(service, watching = false, all = all, force = force), watching = false, motion = motion)
        }
        var t = tree(service, watching = false, all = all, force = force)
        launch?.let { l ->
            while (LabelGate.opening(SystemClock.uptimeMillis() - l.at, l.from, l.to, t.pkg)) {
                Thread.sleep(120)
                t = tree(service, watching = false, all = all, force = true)
            }
            launch = null
        }
        // Waiting for a window to open is not waiting for it to stop moving.
        if (SystemClock.uptimeMillis() - now > 300) start = SystemClock.uptimeMillis()
        // Nothing to compare: only the picture shows this app.
        if (t.hidden) return name(service, t, watching = false, motion = motion)
        var still = false
        for (i in 0 until 8) {
            Thread.sleep(90)
            val next = tree(service, watching = false, all = all, force = true)
            still = next.pkg == t.pkg && places(next) == places(t)
            t = next
            if (still || SystemClock.uptimeMillis() - start > capMs) break
        }
        return name(service, t, watching = false, moving = !still, motion = motion && still)
    }

    /** Where everything is; words are left out (a running clock is not a screen still moving). */
    private fun places(t: Tree, except: List<Box> = emptyList()) = t.result.targets.filter { !SettleRules.ticks(it.box, except, t.width.toLong() * t.height) }.map { Triple(it.kind, it.x, it.y) }

    // -------------------------------------------------------------- picture

    private class Picture(val pkg: String, val area: Box, val thumb: ScreenCacheRules.Thumb, val texts: List<LabelRules.Seen>, val shapes: List<Box>,
                          /** The parts beside a popup that were read too. */ val beside: List<Box>, val moving: Boolean)
    private var picture: Picture? = null
    private var pictureAt = 0L
    private var recognizer: TextRecognizer? = null

    /**
     * Text and shapes in the parts the tree is silent about; the last answer
     * again while the picture there is the same. Null: nothing drawn there, or
     * no screenshot. [given]: the picture to read, when it was just taken.
     */
    private fun look(service: SnapchatAccessibilityService, pkg: String, width: Int, height: Int, silent: Silent,
                     beside: List<Box>, overlays: List<Box>, watching: Boolean, motion: Boolean, given: Shot?): Picture? {
        val old = picture?.takeIf { it.pkg == pkg }
        val now = SystemClock.uptimeMillis()
        if (watching && old != null && now - pictureAt < VISUAL_MS) return old
        val before = lastShot?.takeIf { old != null && it.pkg == pkg }
        val every = silent.gaps + silent.rows + silent.unnamed.map { it.box } + beside
        val area = Box(every.minOf { it.left }, every.minOf { it.top }, every.maxOf { it.right }, every.maxOf { it.bottom })
        fun unchanged(t: ScreenCacheRules.Thumb) = old != null && old.area == area && old.beside == beside &&
            !LabelRules.pictureChanged(old.thumb, t, area, width, SettleRules.cells(overlays, width, t.cols, t.rows))
        var thumb = given?.takeIf { it.bitmap != null }?.thumb
        var bitmap: Bitmap? = given?.bitmap
        var same = false
        if (thumb != null) same = unchanged(thumb)
        else try {
            PhoneScreenshotCommands.grab(service, SettleRules.PICTURE_MS) { source ->
                val t = ScreenCache.thumbOf(source, width, FINE_COLS)
                thumb = t
                same = unchanged(t)
                if (!same) bitmap = forReading(source)
            }
            lastShot = Shot(pkg, thumb!!, null, SystemClock.uptimeMillis())
        } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) {
            Log.w(TAG, "no picture: ${error.message}")
            return old
        }
        pictureAt = SystemClock.uptimeMillis()
        val t = thumb!!
        val app = appArea(service, width, height)
        val changed = before?.let { SettleRules.changed(it.thumb, t, app, width, overlays) != null }
        /** Another picture than at the last look: is it still changing? One more look tells ([read]: this look took a while anyway). */
        fun moves(read: Boolean): Boolean {
            if (!motion || !(changed ?: read)) return false
            val next = shoot(service, pkg, width, false) ?: return false
            return SettleRules.changed(t, next.thumb, app, width, overlays) != null
        }
        if (same) { bitmap?.recycle(); return old?.let { Picture(it.pkg, it.area, it.thumb, it.texts, it.shapes, it.beside, moves(false)) }.also { picture = it } }
        val full = bitmap ?: return old
        try {
            // Plain empty parts have nothing to read.
            val gaps = silent.gaps.filter { !flat(t, it, width) }
            val wanted = gaps + (silent.rows + beside).filter { !flat(t, it, width) } + silent.unnamed.map { it.box }
            if (wanted.isEmpty()) return Picture(pkg, area, t, emptyList(), emptyList(), beside, moves(false)).also { picture = it }
            val where = hull(wanted)
            val piece = part(full, where, width)
            val cut = piece.bitmap
            fun relevant(b: Box) = wanted.any { it.has(b.cx, b.cy) }
            val o0 = SystemClock.uptimeMillis()
            val texts = recognize(service, cut).map { LabelRules.Seen(it.text, piece.onScreen(it.box)) }.filter { relevant(it.box) }
            val o1 = SystemClock.uptimeMillis()
            var shapes = emptyList<Box>()
            if (gaps.isNotEmpty()) {
                val sw = (cut.width / 2).coerceAtLeast(1); val sh = (cut.height / 2).coerceAtLeast(1)
                val small = Bitmap.createScaledBitmap(cut, sw, sh, true)
                val px = IntArray(sw * sh); small.getPixels(px, 0, sw, 0, 0, sw, sh)
                if (small !== cut) small.recycle()
                shapes = ShapeFinder.find(px, sw, sh).map { piece.onScreen(Box(it.left * 2, it.top * 2, it.right * 2, it.bottom * 2)) }.filter { b -> gaps.any { it.has(b.cx, b.cy) } }
            }
            Log.i(TAG, "picture: ocr=${o1 - o0}ms shapes=${SystemClock.uptimeMillis() - o1}ms area=$where")
            piece.done()
            return Picture(pkg, area, t, texts, shapes, beside, moves(true)).also { picture = it }
        } finally { full.recycle() }
    }

    /** One plain colour in [gap] (an empty part of a page): nothing to read there. */
    private fun flat(t: ScreenCacheRules.Thumb, gap: Box, width: Int): Boolean {
        val cell = width.toDouble() / t.cols
        var lo = 255; var hi = 0
        for (r in (gap.top / cell).toInt()..((gap.bottom - 1) / cell).toInt().coerceAtMost(t.rows - 1))
            for (c in (gap.left / cell).toInt()..((gap.right - 1) / cell).toInt().coerceAtMost(t.cols - 1)) t.grey(c, r).let { lo = minOf(lo, it); hi = maxOf(hi, it) }
        return hi - lo < 6
    }

    private fun recognize(service: AccessibilityService, bitmap: Bitmap): List<LabelRules.Seen> {
        try {
            // Started here rather than with the app: most sessions never need it.
            val client = recognizer ?: run {
                MlKitContext.initializeIfNeeded(service.applicationContext)
                TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).also { recognizer = it }
            }
            val text = Tasks.await(client.process(InputImage.fromBitmap(bitmap, 0)), 6, TimeUnit.SECONDS)
            return text.textBlocks.flatMap { it.lines }.flatMap { line ->
                LabelRules.splitLine(line.elements.mapNotNull { e -> e.boundingBox?.let { LabelRules.Seen(e.text, boxOf(it)) } })
            }
        } catch (e: MlKitException) { Log.w(TAG, "text recognition failed", e)
        } catch (e: Exception) { Log.w(TAG, "text recognition failed", e) }
        return emptyList()
    }

    // ------------------------------------------------------------- commands

    fun header(s: Screen, count: Int = LabelRules.compact(s.labels).size) = "app ${s.pkg}  screen ${s.width}x${s.height}  gen ${s.gen}  labels $count" +
        (if (s.keyboard) "  keyboard open" else "") + (if (!s.popup) "" else if (s.labels.any { it.target.behind }) "  popup open" else "  popup open (to use what is beside it, close it: phone screen key back)") + (if (s.busy != null) "  (still loading: ${s.busy})" else if (s.moving) "  (screen still moving)" else "") +
        (if (s.hidden) "  (this app hides its screen from accessibility: read off the picture, no states)" else "") +
        (if (!s.hidden && s.labels.any { it.target.source != LabelSource.TREE }) "  (some read off the picture: ocr/shape places are approximate)" else "")

    private fun words(texts: List<String>, max: Int) = LabelRules.cut(texts.joinToString(" | ") { LabelRules.cut(it, 80) }, max)

    /** What there is to read beside the labels [shown]. */
    fun reading(s: Screen, shown: List<Label> = LabelRules.compact(s.labels), full: Boolean = false) = LabelRules.reading(s.words, s.labels, shown, s.width, full)

    private fun besideLine(s: Screen) = "text beside the popup (read off the picture): ${words(s.besideWords, 240)}"

    /** `phone screen labels ...` (args after "labels"). A bridge worker thread. */
    fun labels(service: SnapchatAccessibilityService, root: File?, args: List<String>): PhoneReply {
        val request = LabelArgs.labels(args)
        use()
        val t0 = SystemClock.uptimeMillis()
        // Quiet, or the app's first reaction to what was just done; the rest of the time is for the places to agree.
        ScreenCache.settle(if (ScreenCache.lastEventAt <= ScreenCache.lastActionAt) LABELS_STEADY_MS else LABELS_STEADY_MS * 2 / 3)
        val s = steady(service, all = request.all, since = t0, capMs = LABELS_STEADY_MS, motion = true)
        request.find?.let { wanted ->
            val l = LabelRules.find(wanted, s.labels) ?: phoneFail("no label says \"$wanted\"")
            return PhoneReply(LabelRules.line(l, s.width, s.height), LabelRules.json(l, s.width, s.height) +
                mapOf("package" to s.pkg, "x" to l.target.x, "y" to l.target.y))
        }
        val shown = LabelRules.sorted(if (request.all) s.labels else LabelRules.compact(s.labels))
        val lines = ArrayList<String>()
        lines += header(s, shown.size)
        val text = if (request.text) reading(s, shown, request.all) else emptyList()
        val most = { n: Int -> if (request.all) Int.MAX_VALUE else n }
        lines += LabelRules.listing(shown, s.width, s.height, request.all, most(LabelRules.MAX_LINES), text, most(LabelRules.MAX_TEXT_LINES))
        tell(shown)
        if (s.besideWords.isNotEmpty()) lines += besideLine(s)
        var image: String? = null
        if (request.image) { image = request.path ?: DEFAULT_IMAGE; draw(service, root ?: phoneFail("no Linux to write to"), image, s, shown); lines += "image: $image" }
        return PhoneReply(lines.joinToString("\n"), linkedMapOf(
            "package" to s.pkg, "width" to s.width, "height" to s.height, "gen" to s.gen, "keyboard" to s.keyboard, "popup" to s.popup, "moving" to s.moving,
            "loading" to s.busy, "labels" to shown.map { LabelRules.json(it, s.width, s.height) }, "text" to s.texts,
            "lines" to text.map { mapOf("text" to it.text, "label" to it.label, "y" to it.y, "ocr" to it.ocr, "right" to it.right) }, "text_beside_popup" to s.besideWords.takeIf { it.isNotEmpty() }, "image" to image,
            "tree_ms" to s.treeMs, "picture_ms" to s.visualMs,
        ))
    }

    /** The screenshot with a tag on every label. */
    private fun draw(service: AccessibilityService, root: File, path: String, s: Screen, shown: List<Label>) {
        val file = File(try { PhoneBridgeServer.mapPath(root, path) } catch (e: IllegalArgumentException) { phoneFail("--image: ${e.message}") })
        file.parentFile?.let { if (!it.isDirectory && !it.mkdirs()) phoneFail("couldn't create the folder of $path") }
        try {
            PhoneScreenshotCommands.grab(service) { source ->
                val small = PhoneScreenshotCommands.toSoftware(source, .5f)
                val bitmap = small.copy(Bitmap.Config.ARGB_8888, true); small.recycle()
                try {
                    val k = bitmap.width.toFloat() / s.width
                    val canvas = Canvas(bitmap)
                    val size = bitmap.width / 28f
                    val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; textSize = size; isFakeBoldText = true }
                    val fill = Paint(Paint.ANTI_ALIAS_FLAG)
                    val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.5f }
                    for (l in shown) {
                        val b = l.target.box
                        val color = when (l.target.source) { LabelSource.TREE -> Color.rgb(255, 214, 64); LabelSource.OCR -> Color.rgb(120, 220, 255); else -> Color.rgb(255, 160, 200) }
                        edge.color = color; fill.color = color
                        canvas.drawRect(b.left * k + 1, b.top * k + 1, b.right * k - 1, b.bottom * k - 1, edge)
                        val w = text.measureText(l.name) + 6
                        // Scroll areas at their right edge, so they don't hide the first row's tag.
                        val x = (if (l.target.kind == "scroll") b.right * k - w else b.left * k).coerceIn(0f, bitmap.width - w)
                        val y = (b.top * k).coerceIn(0f, bitmap.height - size - 4)
                        canvas.drawRoundRect(RectF(x, y, x + w, y + size + 4), 4f, 4f, fill)
                        canvas.drawText(l.name, x + 3, y + size, text)
                    }
                    val format = PhoneScreenshotText.formatFor(ScreenshotRequest(path))
                    file.outputStream().use { bitmap.compress(PhoneScreenshotCommands.compressFormat(format), if (format == ScreenshotFormat.PNG) 100 else 80, it) }
                } finally { bitmap.recycle() }
            }
        } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) { phoneFail(error.message ?: "the screenshot failed") }
    }

    /** Is there a label [code], or was there one an agent was told about? */
    @Synchronized fun known(code: String) = book.known(code) != null

    /** Does a text field on screen have exactly this name? */
    fun field(service: SnapchatAccessibilityService, name: String): Boolean = try {
        use()
        read(service).labels.any { it.target.kind == "input" && !it.target.behind && it.name == name || it.target.kind == "input" && listOf(it.target.text, it.target.words).any { w -> w.equals(name, true) } }
    } catch (_: com.zouriel.asl.phone.PhoneError) { false }

    /** The element an action means: by code, else by name. Exit 2 with the choices when a name fits several. */
    private fun resolve(service: SnapchatAccessibilityService, action: LabelArgs.Action): Pair<Screen, Label> {
        action.point?.let { (x, y) -> return read(service).let { it to Label("", Target("point", "", Box(x, y, x + 1, y + 1), x, y)) } }
        var s = read(service)
        val code = action.code
        fun current(): Label? = code?.let { s.find(it) }
        /** By name; a word as short as a code only when something is called exactly that. */
        fun named(): List<Label> = LabelRules.named(action.label, s.labels, action.verb).filter { l -> code == null || listOf(l.target.text, l.target.desc).any { it.equals(action.label, true) } }
        var l = current()
        var names = if (l == null) named() else emptyList()
        if (l == null && names.isEmpty()) {
            // Android's cache may be behind: once more, from scratch.
            s = read(service, force = true)
            l = current()
            if (l == null) names = named()
        }
        if (l != null) {
            val was = synchronized(this) { book.mistaken(l) } ?: return s to l
            tell(listOf(l))
            phoneFail("nothing was done: ${l.name} is ${LabelRules.brief(l)} now (it was ${LabelRules.brief(was)} when you last read the screen); use ${l.name} again if you mean that")
        }
        if (names.size == 1) return s to names[0]
        if (names.size > 1) {
            tell(names)
            throw Several("\"${action.label}\" fits ${names.size} labels; nothing was done. Use one of these codes:\n" +
                names.take(12).joinToString("\n") { LabelRules.line(it, s.width, s.height) } + if (names.size > 12) "\n(${names.size - 12} more)" else "")
        }
        if (code != null) synchronized(this) { book.known(code) }?.let {
            phoneFail("$code is no longer on screen (screen changed); run phone screen labels (it was ${LabelRules.brief(Label(code, it))})") }
        // Only words: they can be touched where they are.
        val words = LabelRules.textNamed(action.label, s.words).filter { code == null || it.text.equals(action.label, true) }
        if (action.verb in setOf("tap", "long-press")) {
            val spots = words.map { asLabel(s, it) }.distinctBy { l -> l.name.ifEmpty { "${l.target.x},${l.target.y}" } }
            if (spots.size == 1) return s to spots[0]
            if (spots.size > 1) {
                tell(spots.filter { it.name.isNotEmpty() })
                throw Several("\"${action.label}\" fits ${spots.size} places; nothing was done. Give more of the words, a code, or a place (phone screen tap X Y):\n" +
                    spots.take(12).joinToString("\n") { l -> if (l.name.isNotEmpty()) LabelRules.line(l, s.width, s.height) else "text \"${l.target.text}\"  px ${l.target.x},${l.target.y}" })
            }
        }
        if (words.isNotEmpty()) phoneFail("\"${LabelRules.cut(words[0].text, 60)}\" is only text on screen (at ${words[0].box.cx},${words[0].box.cy}), nothing to ${action.verb}; what can be used: phone screen labels")
        phoneFail(if (code != null) "there is no label $code, and nothing is called \"${action.label}\"; run phone screen labels" else "nothing on screen is called \"${action.label}\"; run phone screen labels")
    }

    /** The label words are in; for words in none, themselves, touched where their row is. */
    private fun asLabel(s: Screen, w: Words): Label = (if (w.owner < 0) null else s.labels.firstOrNull { it.target.node == w.owner && it.target.kind !in setOf("scroll", "video", "input") })
        ?: LabelRules.touchAt(w, s.labels).let { (x, y) -> Label("", Target("text", LabelRules.cut(w.text), w.row ?: w.box, x, y, source = if (w.ocr) LabelSource.OCR else LabelSource.TREE, plain = !w.ocr, maybe = w.maybe, context = "")) }

    /** Refuses a tap on a Snapchat row that would open (and use up) a received snap. */
    private fun guard(s: Screen, l: Label, force: Boolean) {
        val t = l.target
        if (force || t.kind !in setOf("item", "text", "button") || !t.plain && t.source == LabelSource.TREE && t.box.width < LabelRules.ROW_WIDTH * s.width) return
        val said = listOf(t.text) + if (l.name.isNotEmpty()) s.words.filter { t.node >= 0 && it.owner == t.node }.map { it.text } else s.words.filter { it.box.overlap(t.box) > 0 }.map { "${it.text} ${it.rowSays}" }
        if (NodeWords.opensSnap(t.pkg.ifEmpty { s.pkg }, said.joinToString(" · "), marked = !t.plain && t.source == LabelSource.TREE)) phoneFail("nothing was done: ${NodeWords.SNAP_REFUSED}")
    }

    /** `tap-text` on words nothing pressable is around: touched where they are ([at]: the node found). */
    fun tapWords(service: SnapchatAccessibilityService, wanted: String, at: Rect, force: Boolean): PhoneReply {
        use()
        val s = read(service)
        val w = s.words.filter { it.box.has(at.centerX(), at.centerY()) && it.text.contains(wanted, true) }.minByOrNull { it.box.area } ?: Words(wanted, boxOf(at))
        val l = asLabel(s, w)
        guard(s, l, force)
        ScreenCache.action()
        service.gesture(l.target.x.toFloat(), l.target.y.toFloat(), l.target.x.toFloat(), l.target.y.toFloat(), 60)
        return PhoneReply.done("tapped text \"${LabelRules.cut(w.text)}\" (not marked tappable) at ${l.target.x},${l.target.y}")
    }

    /** A name that fits several labels: the message lists them (exit 2). */
    private class Several(message: String) : Exception(message)

    /** A reply of several lines with an exit code: the bridge has one line for it, the `phone` script breaks it up again. */
    private fun exit(code: Int, text: String) = PhoneReply.exit(code, text.replace('\n', '\u001f'))

    /** `phone screen tap|long-press|type|scroll <LABEL|name> ...`. A bridge worker thread. */
    fun act(service: SnapchatAccessibilityService, action: LabelArgs.Action): PhoneReply {
        use()
        val base = last
        var (s, label) = try { resolve(service, action) } catch (e: Several) { return exit(2, e.message!!) }
        val closed = label.target.behind
        if (closed) {
            s = closePopup(service, label)
            label = s.find(label.name) ?: phoneFail("closed the popup in front, but ${label.name} ${LabelRules.brief(label)} isn't on the screen behind it now; run phone screen labels")
        }
        val t = label.target
        val node = s.nodes[label.name]
        val called = listOf(label.name, LabelRules.brief(label)).filter { it.isNotEmpty() }.joinToString(" ")
        // Where it is this instant (an animation doesn't report every step).
        var x = t.x; var y = t.y
        if (node != null) {
            val r = Rect(); node.getBoundsInScreen(r); val was = Rect(r)
            if (node.refresh()) { node.getBoundsInScreen(r); x += r.centerX() - was.centerX(); y += r.centerY() - was.centerY() }
        }
        x = x.coerceIn(0, s.width - 1); y = y.coerceIn(0, s.height - 1)
        if (!t.enabled && action.verb != "scroll") phoneFail("$called is disabled")
        if (action.verb == "tap") guard(s, label, action.force)
        // Text the condition waits for may be there already; what was just typed doesn't count.
        val typed = action.text.takeIf { action.verb == "type" }
        val hadText = action.untilText?.let { says(s, it, typed) } == true
        val hadGone = action.untilGone?.let { says(s, it, null) } == true
        val screenGen = ScreenCache.value
        val ticks = if (action.quiet && !action.until) emptyList() else tickingNow(service, s)
        val was = lastShot?.takeIf { it.pkg == s.pkg && it.at > ScreenCache.lastEventAt && it.at > ScreenCache.lastActionAt }
        ScreenCache.action()
        val since = ScreenCache.lastActionAt
        val into = if (action.verb == "type") type(service, s, label, node, x, y, action) else null
        val done = when (action.verb) {
            "tap" -> {
                if (t.kind == "scroll") phoneFail("${label.name} is a scroll area; use: phone screen scroll ${label.name} up|down")
                // A video is tapped in its middle: its own click may do something else.
                if (node == null || t.kind == "video" || !node.isClickable || !node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) service.gesture(x.toFloat(), y.toFloat(), x.toFloat(), y.toFloat(), 60)
                "tapped"
            }
            "long-press" -> {
                if (node == null || t.kind == "video" || !node.isLongClickable || !node.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK))
                    service.gesture(x.toFloat(), y.toFloat(), x.toFloat(), y.toFloat(), 700)
                "long-pressed"
            }
            "type" -> "typed into"
            else -> { scroll(service, label, node, t, s, action.text == "down"); "scrolled ${action.text}" }
        }
        val said = (if (closed) "closed the popup in front, then " else "") + "$done ${into ?: called}" + (if (t.plain && t.kind != "point" && into == null) " (not marked tappable)" else "") + if (action.verb == "tap" || action.verb == "long-press") " at $x,$y" else ""
        val data = linkedMapOf<String, Any?>("message" to done, "label" to label.name, "x" to x, "y" to y, "gen" to screenGen)
        if (action.quiet && !action.until) return PhoneReply(said, data)
        // The screen may go off or lock (that was the tap): the action still happened.
        var status: String
        var failed = false
        val after: Screen
        try {
            val landed = { v: Box -> SettleRules.landedIn(v, x, y, t) }
            fun rest(): Screen {
                val r = settle(service, since, s, if (t.kind == "video" || t.kind == "scroll") Box(0, 0, 0, 0) else t.box, landed, was, ticks, x, y, t)
                val video = r.playing.entries.firstOrNull { landed(it.key) }?.value
                status = SettleRules.line(r.verdict, r.ms, r.ignored, r.moving, r.busy, r.blank, video, r.effect || video != null, r.spots)
                data += mapOf("settled" to (r.verdict == SettleRules.Verdict.SETTLED), "settle_ms" to r.ms, "ignored_video" to r.ignored.map { listOf(it.left, it.top, it.right, it.bottom) }, "ignored_spots" to r.spots.map { listOf(it.left, it.top, it.right, it.bottom) }, "video_playing" to video)
                return synchronized(this) { name(service, r.tree, watching = false, moving = r.verdict != SettleRules.Verdict.SETTLED && r.moving != null && video != true, settled = r) }
            }
            status = ""
            if (!action.until) after = rest()
            else {
                val (met, now) = until(service, action, since, hadText, hadGone, typed) { rest() }
                after = now; failed = !met
                val what = listOfNotNull(action.untilText?.let { "\"$it\" on screen" }, action.untilGone?.let { "\"$it\" gone" }).joinToString(", ")
                status = "%s%s after %.1f s".format(java.util.Locale.US, if (met) "" else "timed out: not ", what, (SystemClock.uptimeMillis() - since) / 1000.0)
                data += mapOf("until" to met)
            }
        } catch (e: com.zouriel.asl.phone.PhoneError) { return PhoneReply("$said\n${e.message}", data) }
        val before = (base ?: s).let { if (it.pkg == s.pkg && !closed) s else it }
        val shown = LabelRules.compact(after.labels)
        val d = LabelRules.diff(LabelRules.compact(before.labels), shown, after.labels)
        val text = LabelRules.newText(reading(before), reading(after, shown), counters = true)
        val lines = arrayListOf(said, status)
        if (d.empty && text.isEmpty() && before.pkg == after.pkg) lines += "nothing changed on screen (gen ${after.gen})"
        else {
            lines += header(after) + if (after.pkg != before.pkg) "  (was ${before.pkg})" else ""
            lines += LabelRules.diffLines(d, after.width, after.height, text = text)
            if (after.besideWords.isNotEmpty() && after.besideWords != before.besideWords) lines += besideLine(after)
        }
        tell(d.added + d.changed.map { it.second })
        fun rows(l: List<Label>) = l.map { LabelRules.json(it, after.width, after.height) }
        data += mapOf("package" to after.pkg, "labels_gen" to after.gen, "added" to rows(d.added), "changed" to rows(d.changed.map { it.second }),
            "removed" to d.removed.map { it.name }, "text" to text.map { it.text })
        return if (failed) exit(3, lines.joinToString("\n")) else PhoneReply(lines.joinToString("\n"), data)
    }

    /** Is [wanted] to be read anywhere on [s] (any case)? [typed]: not in the field it was just typed into. */
    private fun says(s: Screen, wanted: String, typed: String?): Boolean {
        fun has(t: String) = t.contains(wanted, true) && (typed == null || t != typed)
        return s.labels.any { l -> !(typed != null && l.target.kind == "input") && (has(l.target.text) || has(l.target.desc)) } || s.words.any { has(it.text) } || s.besideWords.any { has(it) }
    }

    /**
     * Until `--until-text` / `--until-gone` hold, or the timeout. Text that was
     * there before the action tells nothing at first, and neither does the
     * absence of one that may still come: then the screen settles ([rest]) before it counts.
     */
    private fun until(service: SnapchatAccessibilityService, action: LabelArgs.Action, since: Long, hadText: Boolean, hadGone: Boolean, typed: String?, rest: () -> Screen): Pair<Boolean, Screen> {
        var gone = hadGone   // the text to go was seen
        var screen: Screen? = null
        if (hadText) screen = rest()
        while (true) {
            val s = screen ?: read(service, force = true)
            screen = null
            val there = action.untilGone?.let { says(s, it, null) }
            if (there == true) gone = true
            val ok = (action.untilText == null || says(s, action.untilText, typed)) && (there == null || !there && (gone || SystemClock.uptimeMillis() - since > SettleRules.MAX_MS))
            if (ok) return true to s
            if (SystemClock.uptimeMillis() - since >= action.timeoutMs) return false to s
            Thread.sleep(UNTIL_MS)
        }
    }

    /** Back, until the popup in front is gone. */
    private fun closePopup(service: SnapchatAccessibilityService, wanted: Label): Screen {
        for (i in 0 until 2) {   // the first Back may only close the keyboard
            ScreenCache.action()
            service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            val end = SystemClock.uptimeMillis() + 1000
            while (SystemClock.uptimeMillis() < end) {
                Thread.sleep(100)
                val keyboard = last?.keyboard == true
                if (read(service, force = true).popup) { if (keyboard && last?.keyboard == false) break else continue }
                return steady(service, force = true)
            }
            if (last?.keyboard == true) continue
        }
        phoneFail("${wanted.name} ${LabelRules.brief(wanted)} is behind a popup that Back doesn't close; answer the popup first (phone screen labels)")
    }

    /** Types into [label], or into the text field a tap on it opens. Returns the field typed into, in words. */
    private fun type(service: SnapchatAccessibilityService, s: Screen, label: Label, node: AccessibilityNodeInfo?, x: Int, y: Int, action: LabelArgs.Action): String {
        val name = "${label.name} ${LabelRules.brief(label)}"
        if (label.target.kind == "input" && node != null) { fill(service, node, action); return name }
        // A tap would do something else than open a field.
        if (label.target.kind in setOf("switch", "check", "radio", "slider", "scroll")) phoneFail("$name is not a text field")
        val before = service.focusedInput()
        if (node == null || !node.isClickable || !node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) service.gesture(x.toFloat(), y.toFloat(), x.toFloat(), y.toFloat(), 60)
        val end = SystemClock.uptimeMillis() + INPUT_MS
        var field: AccessibilityNodeInfo? = null
        while (field == null && SystemClock.uptimeMillis() < end) {
            Thread.sleep(100)
            // The field that had the focus all along is another one, unless it was tapped.
            field = service.focusedInput()?.takeIf { f -> f != before || Rect().let { f.getBoundsInScreen(it); boxOf(it).overlap(label.target.box) > 0 } }
        }
        if (field == null) phoneFail("tapped $name, but no text field opened; nothing was typed (see what changed: phone screen labels)")
        // Before typing: afterwards its words are the text.
        val opened = try { read(service, force = true).let { now -> now.nodes.entries.firstOrNull { it.value == field }?.let { now.find(it.key) } } } catch (_: com.zouriel.asl.phone.PhoneError) { null }
        fill(service, field, action)
        val into = opened?.let { "${it.name} ${LabelRules.brief(it)}" } ?: "the text field"
        return if (opened?.name == label.name) into else "$into, opened by tapping $name"
    }

    private fun fill(service: SnapchatAccessibilityService, field: AccessibilityNodeInfo, action: LabelArgs.Action) {
        val value = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, action.text) }
        service.openKeyboard(field)
        field.refresh()
        if (!field.isFocused) field.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        if (!field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, value)) {
            Thread.sleep(400)
            if (service.focusedField()?.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, value) != true) phoneFail("the text field refused the text")
        }
        if (action.enter) { Thread.sleep(300); service.pressEnter() }
    }

    private fun scroll(service: SnapchatAccessibilityService, label: Label, node: AccessibilityNodeInfo?, t: Target, s: Screen, down: Boolean) {
        var list = node
        var hops = 0
        while (list != null && !list.isScrollable && hops++ < 30) list = list.parent
        val action = if (down) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        if (list != null) {
            if (!list.performAction(action)) phoneFail("${label.name} can't scroll further ${if (down) "down" else "up"}")
            return
        }
        // Nothing there says it scrolls: a swipe through it.
        val reach = s.height * .25f
        val y0 = (t.y + if (down) reach / 2 else -reach / 2).coerceIn(s.height * .15f, s.height * .85f)
        service.gesture(t.x.toFloat(), y0, t.x.toFloat(), (y0 + if (down) -reach else reach).coerceIn(s.height * .08f, s.height * .92f), 350)
    }

    /**
     * `phone screen scroll up|down` where nothing says it scrolls (a drawn
     * screen, a web page whose tree is missing): a swipe through the middle,
     * and whether the picture moved.
     */
    fun swipeScroll(service: SnapchatAccessibilityService, down: Boolean): String {
        val (w, h) = service.screenSize()
        val x = w / 2
        val from = (h * if (down) .68 else .35).toInt(); val to = (h * if (down) .35 else .68).toInt()
        fun look(): ScreenCacheRules.Thumb? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
            var t: ScreenCacheRules.Thumb? = null
            try { PhoneScreenshotCommands.grab(service) { t = ScreenCache.thumbOf(it, w, FINE_COLS) } } catch (_: PhoneScreenshotCommands.PhoneScreenshotFailed) { }
            return t
        }
        val before = look()
        ScreenCache.action()
        service.gesture(x.toFloat(), from.toFloat(), x.toFloat(), to.toFloat(), 350)
        Thread.sleep(250)
        val after = look()
        val moved = if (before == null || after == null) null
            else LabelRules.pictureChanged(before, after, Box(0, service.statusBarHeight(), w, h - service.navigationBarHeight()), w)
        return "nothing on screen says it scrolls: swiped ${if (down) "up" else "down"} through the middle instead ($x,$from to $x,$to)" +
            when (moved) { true -> "; the screen moved"; false -> "; nothing moved"; null -> "" }
    }
}
