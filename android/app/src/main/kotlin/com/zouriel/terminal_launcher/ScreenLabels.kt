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
data class LabelsRequest(val all: Boolean = false, val image: Boolean = false, val path: String? = null, val find: String? = null)

/** Android-free grammar of the label commands. Unit-tested. */
object LabelArgs {
    const val USAGE = "usage: phone screen labels [--all] [--json] [--image [path]]"
    const val ACTIONS = "usage: phone screen tap|long-press <LABEL> [--quiet] | type <LABEL> \"text\" [--enter] [--quiet] | scroll <LABEL> up|down [--quiet]"

    fun labels(args: List<String>): LabelsRequest {
        var r = LabelsRequest()
        var i = 0
        while (i < args.size) {
            when (args[i]) {
                "--all" -> r = r.copy(all = true)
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

    data class Action(val verb: String, val label: String, val text: String = "", val enter: Boolean = false, val quiet: Boolean = false)

    /**
     * [args] (after "screen") as an action on a label; null when it is one of
     * the older forms (`tap 10 20`, `type some words`, `scroll down`).
     * [known]: a label by that name was given out.
     */
    fun action(args: List<String>, known: (String) -> Boolean): Action? {
        val verb = args.firstOrNull() ?: return null
        if (verb !in setOf("tap", "long-press", "type", "scroll")) return null
        val name = args.getOrNull(1) ?: return if (verb == "long-press") phoneFail(ACTIONS) else null
        if (!LabelBook.looksLikeName(name)) {
            if (verb == "long-press") phoneFail("$name is not a label; $ACTIONS")
            // Letters, not a position: say what a label looks like.
            if (verb == "tap" && name.toFloatOrNull() == null && !name.startsWith("-")) phoneFail("$name is not a label (one or two letters, see: phone screen labels); to tap by words: phone screen tap-text \"$name\"")
            return null
        }
        if (verb == "scroll" && name.lowercase() in setOf("up", "down")) return null
        val upper = name.uppercase()
        if (verb == "type") {
            // Plain text to type may be a short word: only a name given out before, in capitals, with one text after it.
            val rest = args.drop(2).filter { it != "--quiet" && it != "--enter" }
            if (name != upper || rest.size != 1 || !known(name)) return null
            return Action(verb, name, rest[0], "--enter" in args.drop(2), "--quiet" in args.drop(2))
        }
        val rest = args.drop(2).filter { it != "--quiet" }
        val quiet = "--quiet" in args.drop(2)
        if (verb == "scroll") {
            if (rest.singleOrNull() !in setOf("up", "down")) phoneFail(ACTIONS)
            return Action(verb, upper, rest[0], quiet = quiet)
        }
        if (rest.isNotEmpty()) phoneFail(ACTIONS)
        return Action(verb, upper, quiet = quiet)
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
    /** A read right after a change waits this long at most for things to stop moving. */
    private const val STEADY_MS = 800L
    /** `labels` waits this long in all for a screen to stop moving, then answers anyway. */
    private const val LABELS_STEADY_MS = 600L
    /** `type` on something that isn't a text field: how long one may take to open after the tap. */
    private const val INPUT_MS = 1500L
    private const val OCR_WIDTH = 720
    /** Cells of 8 px on a 1080 px screen: one digit changing is several. */
    private const val FINE_COLS = 135
    const val DEFAULT_IMAGE = "/tmp/phone-labels/labels.jpg"

    class Screen(
        val gen: Long, val pkg: String, val width: Int, val height: Int, val labels: List<Label>, val texts: List<String>,
        val keyboard: Boolean, /** The app keeps its screen from accessibility. */ val hidden: Boolean, /** The tree says little here: the picture was used. */ val visual: Boolean,
        val at: Long, val treeMs: Long, val visualMs: Long, internal val nodes: Map<String, AccessibilityNodeInfo>,
        /** A popup or dialog is in front. */ val popup: Boolean = false, /** Things were still moving when it was read. */ val moving: Boolean = false,
        /** Words the picture shows beside a popup, over a page that wasn't read before: nothing to act on. */ val besideWords: List<String> = emptyList(),
    ) {
        fun find(name: String) = labels.firstOrNull { it.name == name }
    }

    private class Window(val nodes: List<TreeNode>, val infos: List<AccessibilityNodeInfo>, val bounds: Rect, val at: Long)

    /** The app's own window as last read with nothing in front of it: what shows beside a popup of the same app. */
    private class Under(val pkg: String, val window: Window) { @Volatile var confirmed = false }
    private var under: Under? = null

    val gate = LabelGate()
    private val book = LabelBook()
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
        picture = null; lastThumb = null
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
        return name(service, tree(service, watching, all, force), watching)
    }

    /** What the accessibility tree says is on screen, not yet named. */
    private class Tree(/** Without what is behind a popup. */ val result: LabelRules.Result, val infos: List<AccessibilityNodeInfo>, val pkg: String, val width: Int, val height: Int,
                       val keyboard: Boolean, val overlays: List<Box>, val bars: List<Box>, val hidden: Boolean, val startedAt: Long, val readAt: Long,
                       /** Beside the popup in front; empty: there is none. */ val outside: List<Box>,
                       /** With what is behind the popup, if that was read before. */ val whole: LabelRules.Result?, val under: Under?,
                       /** Windows above the app that tell what is in them. */ val told: List<Box>)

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
            windows += TreeWindow(covers)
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
        if (outside.isEmpty()) under = biggest?.let { (name, window) -> Under(name, window) }
        else {
            for (i in appWindows) windows[i] = windows[i].copy(popup = true)
            behind = under?.takeIf { it.pkg == front?.first }
            if (behind != null) {
                val base = nodes.size
                val more = behind.window.nodes.map { it.copy(parent = if (it.parent < 0) -1 else it.parent + base, window = windows.size) }
                whole = LabelRules.targets(nodes + more, windows + TreeWindow(listOf(boxOf(behind.window.bounds)), behind = true), width, height)
            }
        }
        val result = LabelRules.targets(nodes, windows, width, height)
        // A menu over the app (both told about): the picture adds nothing in it.
        val told = if (outside.isNotEmpty()) emptyList() else appWindows.dropLast(1).filter { i ->
            windows[i].covers.sumOf { it.area } < LabelRules.POPUP_SHARE * width * height && nodes.indices.any { nodes[it].window == i && (nodes[it].text ?: nodes[it].desc) != null }
        }.flatMap { windows[it].covers }

        return Tree(result, infos, pkg, width, height, keyboard, overlays,
            windows.filter { !it.listed && !it.ignored }.flatMap { it.covers }, hidden && infos.isEmpty(), t0, SystemClock.uptimeMillis(),
            outside, whole, behind, told)
    }

    private fun locked(service: AccessibilityService) = service.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true

    /** [motion]: also look whether the picture is moving. */
    private fun name(service: SnapchatAccessibilityService, read: Tree, watching: Boolean, moving: Boolean = false, motion: Boolean = false): Screen {
        var tree = read.result
        val pkg = read.pkg; val width = read.width; val height = read.height; val overlays = read.overlays
        val t0 = read.startedAt; val t1 = read.readAt
        val gap = LabelRules.gap(tree.known + overlays + read.bars + read.outside + read.told, width, height, service.statusBarHeight(),
            height - service.navigationBarHeight())
        val silent = LabelRules.silentRows(tree.targets, width).filter { row -> tree.known.none { it.overlap(row) > row.area / 8 } }
        val unnamed = LabelRules.unnamed(tree.targets)
        // What was behind the popup may have changed since: the picture has to agree, once. If it doesn't, or was never read, only the words there are told.
        val doubt = if (read.under?.confirmed == true) emptyList() else read.outside
        var besideWords = emptyList<String>()
        if (read.under?.confirmed == true) read.whole?.let { tree = it }
        var targets = tree.targets
        var usedPicture = false
        var pictureMoves = false
        if ((doubt.isNotEmpty() || gap != null || silent.isNotEmpty() || unnamed.isNotEmpty()) && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            look(service, pkg, width, height, gap, silent, unnamed, doubt, overlays, watching, motion)?.let { p ->
                if (doubt.isNotEmpty() && p.beside == doubt) {
                    val seen = p.texts.filter { t -> doubt.any { it.has(t.box.cx, t.box.cy) } }
                    val whole = read.whole
                    if (whole != null && LabelRules.stillThere(whole.texts + whole.targets.filter { it.behind }.map { it.text }, seen)) { read.under!!.confirmed = true; tree = whole }
                    else {
                        if (under === read.under) under = null
                        besideWords = LabelRules.readable(seen)
                    }
                }
                usedPicture = gap != null || silent.isNotEmpty() || unnamed.isNotEmpty()
                pictureMoves = p.moving
                targets = LabelRules.merge(tree.targets, tree.known, p.texts, p.shapes, width, height, overlays + read.bars + read.outside, read.told)
            }
        }
        val now = SystemClock.uptimeMillis()
        val labels = book.assign(targets, now)
        val before = last
        if (before == null || before.pkg != pkg || !LabelRules.diff(before.labels, labels).empty) gen++
        val byName = HashMap<String, AccessibilityNodeInfo>()
        for (l in labels) if (l.target.node in read.infos.indices && !l.target.behind) byName[l.name] = read.infos[l.target.node]
        val screen = Screen(gen, pkg, width, height, labels, tree.texts, read.keyboard, read.hidden, usedPicture, now, t1 - t0, now - t1, byName, read.outside.isNotEmpty(), moving || pictureMoves, besideWords)
        last = screen
        Log.i(TAG, "built gen=$gen nodes=${read.infos.size} labels=${labels.size} tree=${t1 - t0}ms picture=${now - t1}ms" +
            (if (usedPicture) " ocr=${picture?.texts?.size} shapes=${picture?.shapes?.size}" else "") + (if (watching) " watch" else ""))
        return screen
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
    private fun places(t: Tree) = t.result.targets.map { Triple(it.kind, it.x, it.y) }

    // -------------------------------------------------------------- picture

    private class Picture(val pkg: String, val area: Box, val thumb: ScreenCacheRules.Thumb, val texts: List<LabelRules.Seen>, val shapes: List<Box>,
                          /** The parts beside a popup that were read too. */ val beside: List<Box>, val moving: Boolean)
    private var picture: Picture? = null
    private var pictureAt = 0L
    /** The whole screen at the last look, to tell when something moves outside what was read. */
    private var lastThumb: ScreenCacheRules.Thumb? = null
    private var recognizer: TextRecognizer? = null

    /**
     * Text and shapes in the parts the tree is silent about; the last answer
     * again while the picture there is the same. Null: nothing drawn there, or no screenshot.
     */
    private fun look(service: SnapchatAccessibilityService, pkg: String, width: Int, height: Int, gap: Box?, silent: List<Box>, unnamed: List<Target>,
                     beside: List<Box>, overlays: List<Box>, watching: Boolean, motion: Boolean): Picture? {
        val old = picture?.takeIf { it.pkg == pkg }
        val now = SystemClock.uptimeMillis()
        if (watching && old != null && now - pictureAt < VISUAL_MS) return old
        val wanted = listOfNotNull(gap) + silent + unnamed.map { it.box } + beside
        val area = Box(wanted.minOf { it.left }, wanted.minOf { it.top }, wanted.maxOf { it.right }, wanted.maxOf { it.bottom })
        var thumb: ScreenCacheRules.Thumb? = null
        var same = false
        var bitmap: Bitmap? = null
        try {
            PhoneScreenshotCommands.grab(service) { source ->
                val t = ScreenCache.thumbOf(source, width, FINE_COLS)
                thumb = t
                val ignore = PhoneWatchRules.ignoredCells(overlays.map { intArrayOf(it.left, it.top, it.right, it.bottom) }, width, t.cols, t.rows)
                same = old != null && old.area == area && old.beside == beside && !LabelRules.pictureChanged(old.thumb, t, area, width, ignore)
                if (!same) bitmap = PhoneScreenshotCommands.toSoftware(source, OCR_WIDTH, (source.height.toLong() * OCR_WIDTH / source.width).toInt())
            }
        } catch (error: PhoneScreenshotCommands.PhoneScreenshotFailed) {
            Log.w(TAG, "no picture: ${error.message}")
            return old
        }
        pictureAt = SystemClock.uptimeMillis()
        val ignored = PhoneWatchRules.ignoredCells(overlays.map { intArrayOf(it.left, it.top, it.right, it.bottom) }, width, thumb!!.cols, thumb!!.rows)
        val app = Box(0, service.statusBarHeight(), width, height - service.navigationBarHeight())
        val changed = lastThumb?.takeIf { old != null }?.let { LabelRules.pictureChanged(it, thumb!!, app, width, ignored) }
        lastThumb = thumb
        /** Another picture than at the last look: is it still changing? One more look tells ([read]: this look took a while anyway). */
        fun moves(read: Boolean): Boolean {
            if (!motion || !(changed ?: read)) return false
            var moved = false
            try {
                PhoneScreenshotCommands.grab(service) { source ->
                    val next = ScreenCache.thumbOf(source, width, FINE_COLS)
                    moved = LabelRules.pictureChanged(thumb!!, next, app, width, ignored)
                    lastThumb = next
                }
            } catch (_: PhoneScreenshotCommands.PhoneScreenshotFailed) { }
            return moved
        }
        if (same) return old?.let { Picture(it.pkg, it.area, it.thumb, it.texts, it.shapes, it.beside, moves(false)) }.also { picture = it }
        val full = bitmap ?: return old
        try {
            val t = thumb!!
            if (unnamed.isEmpty() && (listOfNotNull(gap) + silent + beside).all { flat(t, it, width) }) return Picture(pkg, area, t, emptyList(), emptyList(), beside, moves(false)).also { picture = it }
            val scale = OCR_WIDTH.toDouble() / width
            val crop = Rect((area.left * scale).toInt(), (area.top * scale).toInt(), (area.right * scale).toInt().coerceAtMost(full.width),
                (area.bottom * scale).toInt().coerceAtMost(full.height))
            // The recognizer wants at least 32 px.
            if (crop.width() < 40) { crop.left = (crop.centerX() - 20).coerceIn(0, full.width - 40); crop.right = crop.left + 40 }
            if (crop.height() < 40) { crop.top = (crop.centerY() - 20).coerceIn(0, full.height - 40); crop.bottom = crop.top + 40 }
            fun onScreen(l: Int, t0: Int, r: Int, b: Int, k: Double = scale) =
                Box(((l + crop.left) / k).toInt(), ((t0 + crop.top) / k).toInt(), ((r + crop.left) / k).toInt(), ((b + crop.top) / k).toInt())
            fun relevant(b: Box) = wanted.any { it.has(b.cx, b.cy) }
            val cut = Bitmap.createBitmap(full, crop.left, crop.top, crop.width(), crop.height())
            val o0 = SystemClock.uptimeMillis()
            val texts = recognize(service, cut).map { LabelRules.Seen(it.text, onScreen(it.box.left, it.box.top, it.box.right, it.box.bottom)) }.filter { relevant(it.box) }
            val o1 = SystemClock.uptimeMillis()
            var shapes = emptyList<Box>()
            if (gap != null) {
                val sw = (cut.width / 2).coerceAtLeast(1); val sh = (cut.height / 2).coerceAtLeast(1)
                val small = Bitmap.createScaledBitmap(cut, sw, sh, true)
                val px = IntArray(sw * sh); small.getPixels(px, 0, sw, 0, 0, sw, sh)
                if (small !== cut) small.recycle()
                shapes = ShapeFinder.find(px, sw, sh).map { onScreen(it.left * 2, it.top * 2, it.right * 2, it.bottom * 2) }.filter { gap.has(it.cx, it.cy) }
            }
            Log.i(TAG, "picture: ocr=${o1 - o0}ms shapes=${SystemClock.uptimeMillis() - o1}ms area=$area")
            if (cut !== full) cut.recycle()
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
        (if (s.keyboard) "  keyboard open" else "") + (if (!s.popup) "" else if (s.labels.any { it.target.behind }) "  popup open" else "  popup open (to use what is beside it, close it: phone screen key back)") + (if (s.moving) "  (screen still moving)" else "") +
        (if (s.hidden) "  (this app hides its screen from accessibility: read off the picture, no states)" else "") +
        (if (!s.hidden && s.labels.any { it.target.source != LabelSource.TREE }) "  (some read off the picture: ocr/shape places are approximate)" else "")

    private fun words(texts: List<String>, max: Int) = LabelRules.cut(texts.joinToString(" | ") { LabelRules.cut(it, 80) }, max)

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
        lines += LabelRules.listing(shown, s.width, s.height, request.all, if (request.all) Int.MAX_VALUE else LabelRules.MAX_LINES)
        if (s.texts.isNotEmpty()) {
            if (request.all) s.texts.mapTo(lines) { "text: $it" } else lines += "text: ${words(s.texts, 240)}"
        }
        if (s.besideWords.isNotEmpty()) lines += besideLine(s)
        var image: String? = null
        if (request.image) { image = request.path ?: DEFAULT_IMAGE; draw(service, root ?: phoneFail("no Linux to write to"), image, s, shown); lines += "image: $image" }
        return PhoneReply(lines.joinToString("\n"), linkedMapOf(
            "package" to s.pkg, "width" to s.width, "height" to s.height, "gen" to s.gen, "keyboard" to s.keyboard, "popup" to s.popup, "moving" to s.moving,
            "labels" to shown.map { LabelRules.json(it, s.width, s.height) }, "text" to s.texts, "text_beside_popup" to s.besideWords.takeIf { it.isNotEmpty() }, "image" to image,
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

    /** Was [name] given out before (its element may be gone)? */
    @Synchronized fun known(name: String) = book.known(name.uppercase()) != null

    private fun resolve(service: SnapchatAccessibilityService, name: String): Pair<Screen, Label> {
        var s = read(service)
        s.find(name)?.let { return s to it }
        // Android's cache may be behind: once more, from scratch.
        s = read(service, force = true)
        s.find(name)?.let { return s to it }
        val was = synchronized(this) { book.known(name) }
            ?: phoneFail("there is no label $name; run phone screen labels")
        phoneFail("$name is no longer on screen (screen changed); run phone screen labels (it was ${LabelRules.brief(Label(name, was))})")
    }

    /** `phone screen tap|long-press|type|scroll <LABEL> ...`. A bridge worker thread. */
    fun act(service: SnapchatAccessibilityService, action: LabelArgs.Action): PhoneReply {
        use()
        val base = last
        var (s, label) = resolve(service, action.label)
        val closed = label.target.behind
        if (closed) {
            s = closePopup(service, label)
            label = s.find(label.name) ?: phoneFail("closed the popup in front, but ${label.name} ${LabelRules.brief(label)} isn't on the screen behind it now; run phone screen labels")
        }
        val t = label.target
        val node = s.nodes[label.name]
        // Where it is this instant (an animation doesn't report every step).
        var x = t.x; var y = t.y
        if (node != null) {
            val r = Rect(); node.getBoundsInScreen(r); val was = Rect(r)
            if (node.refresh()) { node.getBoundsInScreen(r); x += r.centerX() - was.centerX(); y += r.centerY() - was.centerY() }
        }
        x = x.coerceIn(0, s.width - 1); y = y.coerceIn(0, s.height - 1)
        if (!t.enabled && action.verb != "scroll") phoneFail("${label.name} ${LabelRules.brief(label)} is disabled")
        val screenGen = ScreenCache.value
        ScreenCache.action()
        val into = if (action.verb == "type") type(service, s, label, node, x, y, action) else null
        val done = when (action.verb) {
            "tap" -> {
                if (t.kind == "scroll") phoneFail("${label.name} is a scroll area; use: phone screen scroll ${label.name} up|down")
                if (node == null || !node.isClickable || !node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) service.gesture(x.toFloat(), y.toFloat(), x.toFloat(), y.toFloat(), 60)
                "tapped"
            }
            "long-press" -> {
                if (node == null || !node.isLongClickable || !node.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK))
                    service.gesture(x.toFloat(), y.toFloat(), x.toFloat(), y.toFloat(), 700)
                "long-pressed"
            }
            "type" -> "typed into"
            else -> { scroll(service, label, node, t, s, action.text == "down"); "scrolled ${action.text}" }
        }
        val said = (if (closed) "closed the popup in front, then " else "") + "$done ${into ?: "${label.name} ${LabelRules.brief(label)}"}" + if (action.verb == "tap" || action.verb == "long-press") " at $x,$y" else ""
        val data = linkedMapOf<String, Any?>("message" to done, "label" to label.name, "x" to x, "y" to y, "gen" to screenGen)
        if (action.quiet) return PhoneReply(said, data)
        ScreenCache.settle(ScreenCacheRules.MAX_SETTLE_MS)
        // The screen may go off or lock (that was the tap): the action still happened.
        val after = try { steady(service, force = true) } catch (e: com.zouriel.asl.phone.PhoneError) { return PhoneReply("$said\n${e.message}", data) }
        val before = (base ?: s).let { if (it.pkg == s.pkg && !closed) s else it }
        val d = LabelRules.diff(LabelRules.compact(before.labels), LabelRules.compact(after.labels), after.labels)
        val lines = arrayListOf(said)
        val newWords = after.texts - before.texts.toSet()
        if (d.empty && newWords.isEmpty() && before.pkg == after.pkg) lines += "nothing changed on screen (gen ${after.gen})"
        else {
            lines += header(after) + if (after.pkg != before.pkg) "  (was ${before.pkg})" else ""
            lines += LabelRules.diffLines(d, after.width, after.height)
            if (newWords.isNotEmpty()) lines += "text: ${words(newWords, 240)}"
            if (after.besideWords.isNotEmpty() && after.besideWords != before.besideWords) lines += besideLine(after)
        }
        fun rows(l: List<Label>) = l.map { LabelRules.json(it, after.width, after.height) }
        data += mapOf("package" to after.pkg, "labels_gen" to after.gen, "added" to rows(d.added), "changed" to rows(d.changed.map { it.second }),
            "removed" to d.removed.map { it.name }, "text" to newWords)
        return PhoneReply(lines.joinToString("\n"), data)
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
