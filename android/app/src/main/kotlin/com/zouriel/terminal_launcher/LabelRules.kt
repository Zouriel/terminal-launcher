package com.zouriel.terminal_launcher

import java.util.Locale
import kotlin.math.abs
import kotlin.math.hypot

/** A rectangle in screen pixels (right and bottom exclusive). */
data class Box(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val width get() = (right - left).coerceAtLeast(0)
    val height get() = (bottom - top).coerceAtLeast(0)
    val area get() = width.toLong() * height
    val empty get() = right <= left || bottom <= top
    val cx get() = (left + right) / 2
    val cy get() = (top + bottom) / 2

    fun and(o: Box) = Box(maxOf(left, o.left), maxOf(top, o.top), minOf(right, o.right), minOf(bottom, o.bottom))
    fun has(x: Int, y: Int) = x in left until right && y in top until bottom
    fun overlap(o: Box): Long = and(o).let { if (it.empty) 0 else it.area }
    /** Intersection over union, 0..1. */
    fun iou(o: Box): Double { val i = overlap(o); val u = area + o.area - i; return if (u <= 0) 0.0 else i.toDouble() / u }

    /** What is left of this without [o]: up to four pieces that don't overlap. */
    fun minus(o: Box): List<Box> {
        val i = and(o)
        if (i.empty) return listOf(this)
        return listOf(Box(left, top, right, i.top), Box(left, i.bottom, right, bottom),
            Box(left, i.top, i.left, i.bottom), Box(i.right, i.top, right, i.bottom)).filter { !it.empty }
    }
}

/** One accessibility node as the label rules see it, in pre-order (children after their parent, in drawing order). */
data class TreeNode(
    val parent: Int,
    val window: Int,
    val box: Box,
    val cls: String = "",
    val id: String? = null,
    val text: String? = null,
    val desc: String? = null,
    val hint: String? = null,
    /** Role words an app or web page gives ("link", "Tab"). */
    val role: String? = null,
    /** Android's own identity of the node (window + source id), 0: unknown. */
    val key: Long = 0,
    val visible: Boolean = true,
    val clickable: Boolean = false,
    val longClickable: Boolean = false,
    val editable: Boolean = false,
    val checkable: Boolean = false,
    val scrollable: Boolean = false,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val focused: Boolean = false,
    val selected: Boolean = false,
    val password: Boolean = false,
    /** Inside a web page: drawing order is unknown there. */
    val web: Boolean = false,
    /** A progress bar or spinner that doesn't say how far it is. */
    val busy: Boolean = false,
)

/** A window, topmost first. [covers]: the screen areas it takes touches in. */
data class TreeWindow(
    val covers: List<Box>,
    /** Its elements are listed (false: it only covers what is below: the keyboard, the status bar). */
    val listed: Boolean = true,
    /** The launcher's own pill or bubble over another app: neither listed nor covering. */
    val ignored: Boolean = false,
    /** The app's own window behind a popup of its own, as it was last read (Android tells nothing about it now). */
    val behind: Boolean = false,
    /** A popup or dialog: where nothing in it can be pressed, its words get the labels. */
    val popup: Boolean = false,
    /** The app it belongs to. */
    val pkg: String = "",
)

enum class LabelSource(val word: String) { TREE("tree"), OCR("ocr"), SHAPE("shape") }

/** Something on screen worth a label, before it has a name. */
data class Target(
    val kind: String,
    val text: String,
    val box: Box,
    val x: Int,
    val y: Int,
    val id: String? = null,
    val source: LabelSource = LabelSource.TREE,
    val enabled: Boolean = true,
    /** Null: not something that can be on or off. */
    val checked: Boolean? = null,
    val focused: Boolean = false,
    val selected: Boolean = false,
    /** What stays the same while this element exists. */
    val signature: String = "",
    /** The signature without its words. */
    val shape: String = "",
    val key: Long = 0,
    /** In a scrolling list, whose rows are reused for other items. */
    val inList: Boolean = false,
    /** Index of its [TreeNode]; -1 for ocr/shape. */
    val node: Int = -1,
    /** Only its long press does anything. */
    val longOnly: Boolean = false,
    /** For a shape: the words next to or under it, which often say what it is. */
    val beside: String = "",
    /** The words above it that tell it from another with the same words ("Font size"); "" when nothing else reads the same. */
    val context: String = "",
    /** Its place in its window's tree, by child numbers; "": none. */
    val slot: String = "",
    /** For a shape: 0 is the most button-like. */
    val rank: Int = 0,
    /** Behind a popup: only reachable once that is closed. */
    val behind: Boolean = false,
    val cls: String = "",
    /** The app whose window it is in; "": the one in front. */
    val pkg: String = "",
    /** What names it whatever is typed in it or set on it; null: [text]. */
    val words: String? = null,
    /** Its description, where that isn't already [text]. */
    val desc: String = "",
    /** A video or camera picture: whether it moves (null: not known). */
    val playing: Boolean? = null,
    val camera: Boolean = false,
    /** The app itself says it is a video surface (its class, role or description), not only its id. */
    val surface: Boolean = false,
) {
    val state: String get() = listOfNotNull(
        playing?.let { if (it) "playing" else "paused" },
        checked?.let { if (kind == "switch") (if (it) "on" else "off") else if (it) "checked" else "unchecked" },
        "selected".takeIf { selected }, "focused".takeIf { focused }, "disabled".takeIf { !enabled },
    ).joinToString(",")
}

/** [uid]: the element behind the name; the same name with another uid is another element. */
data class Label(val name: String, val target: Target, val uid: Long = 0)

/** Words on screen that are not a label themselves: a message, a caption. */
data class Words(
    val text: String, val box: Box,
    /** The node of the label they are in; -1: none. */
    val owner: Int = -1,
    val behind: Boolean = false,
    /** Read off the picture. */
    val ocr: Boolean = false,
)

/** Android-free rules for `phone screen labels`: which elements get a label, where to tap them, how they read. Unit-tested. */
object LabelRules {
    /** Smaller than this (px) on either side after clipping: not worth a label. */
    const val MIN_SIDE = 8
    /** A container this much of the screen (with things of its own inside) is not a target. */
    const val CONTAINER_SHARE = .6
    const val MAX_LABELS = 400
    const val TEXT_CHARS = 40
    /** Up to here a label's words are given whole; longer ones are cut at [TEXT_CHARS], with the rest as text under it. */
    const val WHOLE_CHARS = 60
    const val MAX_LINES = 100
    /** Lines of plain text listed without `--all`, and how long one may be. */
    const val MAX_TEXT_LINES = 60
    const val LINE_CHARS = 100
    /** A long passage goes on for this many lines. */
    const val PASSAGE_LINES = 4
    /** Shapes listed without `--all`. */
    const val MAX_ICONS = 15
    /** App windows covering less of the screen than this: a popup or dialog is in front. */
    const val POPUP_SHARE = .85
    const val PICTURE_LINE = "-- read off the picture --"
    const val BEHIND_LINE = "-- behind the popup (acting on one closes the popup first) --"

    fun gridOf(px: Int, size: Int): Int = if (size <= 0) 0 else ((px * 1000L + size / 2) / size).toInt().coerceIn(0, 1000)
    /** A 0-1000 grid point to pixels, exactly as `tapn` does. */
    fun pxOf(grid: Int, size: Int): Int = ((grid.toLong() * size + 500) / 1000).toInt().coerceIn(0, (size - 1).coerceAtLeast(0))

    /** One line; a line said twice (a tooltip merged with the text it repeats) once. */
    private fun clean(s: String?) = s?.lineSequence()?.map { it.replace(BLANKS, " ").trim() }?.filter { it.isNotEmpty() }?.distinct()?.joinToString(" ").orEmpty()
    private val BLANKS = Regex("[\\s\\u200b-\\u200f\\u202a-\\u202e\\u2066-\\u2069\\ufffc]+")

    fun kindOf(n: TreeNode): String {
        val c = n.cls.substringAfterLast('.')
        val role = n.role?.lowercase(Locale.US).orEmpty()
        return when {
            n.editable -> "input"
            c.contains("Switch") || c.contains("ToggleButton") || role == "switch" -> "switch"
            c.contains("RadioButton") || role.contains("radio") -> "radio"
            c.contains("CheckBox") || c.contains("CheckedTextView") || role.contains("checkbox") -> "check"
            c.contains("SeekBar") || role == "slider" -> "slider"
            role.contains("link") -> "link"
            role.contains("tab") && !role.contains("table") -> "tab"
            n.checkable -> "check"
            n.scrollable && !n.clickable -> "scroll"
            c.endsWith("Button") || role.contains("button") -> "button"
            c == "Spinner" -> "menu"
            c.endsWith("Image") || c.endsWith("ImageView") -> "image"
            else -> "item"
        }
    }

    private fun actionable(n: TreeNode) = n.clickable || n.longClickable || n.editable || n.checkable || n.scrollable

    private fun ownText(n: TreeNode): String = when {
        n.password -> clean(n.desc).ifEmpty { clean(n.hint) }.ifEmpty { "password" }
        else -> clean(n.text).ifEmpty { clean(n.desc) }.ifEmpty { clean(n.hint) }
    }

    class Result(val targets: List<Target>, /** Words on screen that belong to no label. */ val texts: List<String>,
                 /** Boxes of everything the tree tells about (labels and words), for the gap finder. */ val known: List<Box>,
                 /** All words on screen, also those in labels, in tree order. */ val words: List<Words> = emptyList(),
                 /** What shows that something is still loading ("Loading…", "a spinner"); null: nothing. */ val busy: String? = null)

    // ------------------------------------------------------------- video

    private val VIDEO_CLASS = Regex("(Surface|Texture|Video|Player|Preview|Camera)View$|ExoPlayer|VideoSurface")
    private val VIDEO_WORDS = Regex("\\b(video|reel|live ?stream|viewfinder|camera preview)\\b", RegexOption.IGNORE_CASE)
    private val VIDEO_ID = Regex("(^|_)(video|player|reel|reels|clips|viewfinder|texture|surface)(_|$)|camera_?preview", RegexOption.IGNORE_CASE)
    private val PREVIEW = Regex("preview|viewfinder", RegexOption.IGNORE_CASE)
    private val CAMERA = Regex("camera|viewfinder|preview", RegexOption.IGNORE_CASE)
    private val MAP = Regex("(^|_|\\b)maps?(_|\\b|$)", RegexOption.IGNORE_CASE)
    /** Smaller than this share of the screen: a thumbnail, not worth treating as a video. */
    const val VIDEO_SHARE = .04
    /** One only its description or id tells about has to be this big. */
    const val VIDEO_HINT_SHARE = .15

    /**
     * Is this a video or camera surface? True: its class, role or description
     * says so, or, as many apps' surfaces tell no class of their own, it is a
     * bare one ([leaf]) with such an id; false: a container that sounds like one; null: no.
     */
    fun videoSurface(n: TreeNode, share: Double, leaf: Boolean = false, pkg: String = ""): Boolean? {
        if (share < VIDEO_SHARE || n.editable || n.scrollable) return null
        val c = n.cls.substringAfterLast('.')
        if (n.role.equals("video", true)) return true
        if (MAP.containsMatchIn(n.id.orEmpty()) || MAP.containsMatchIn(n.desc.orEmpty())) return null
        if (VIDEO_CLASS.containsMatchIn(c)) return true
        if (share < VIDEO_HINT_SHARE || !n.text.isNullOrBlank()) return null
        if (n.desc != null && VIDEO_WORDS.containsMatchIn(n.desc)) return true
        if (n.id == null) return null
        return if (VIDEO_ID.containsMatchIn(n.id) || "camera" in pkg && PREVIEW.containsMatchIn(n.id)) leaf else null
    }

    /** Where [b] is on the screen, for a picture without a name. */
    fun place(b: Box, width: Int, height: Int): String = when {
        b.area >= .75 * width * height -> "full screen"
        b.cy < height / 3 -> "top of the screen"
        b.cy > height * 2 / 3 -> "bottom of the screen"
        else -> "middle of the screen"
    }

    private val LOADING = Regex("^(still )?(loading|please wait|connecting|buffering|fetching)\\b.{0,24}$", RegexOption.IGNORE_CASE)

    /**
     * The labelled elements of a screen [width] x [height]. [windows] topmost
     * first; [nodes] of all windows, each window's in pre-order.
     */
    fun targets(nodes: List<TreeNode>, windows: List<TreeWindow>, width: Int, height: Int): Result {
        val screen = Box(0, 0, width, height)
        val n = nodes.size
        // Clip each node to the screen and to what scrolls around it.
        val clip = arrayOfNulls<Box>(n)      // what its children may show in
        val box = Array(n) { i ->
            val node = nodes[i]
            val around = if (node.parent >= 0) clip[node.parent]!! else screen
            val b = node.box.and(around)
            clip[i] = if (node.scrollable || node.cls.endsWith("WebView")) b else around
            b
        }
        // End of each subtree (pre-order), so "inside" is one comparison.
        val end = IntArray(n) { it + 1 }
        for (i in n - 1 downTo 0) nodes[i].parent.let { if (it >= 0) end[it] = maxOf(end[it], end[i]) }
        fun inside(child: Int, parent: Int) = child in (parent + 1) until end[parent]
        fun shown(i: Int) = nodes[i].visible && box[i].width >= MIN_SIDE && box[i].height >= MIN_SIDE &&
            windows[nodes[i].window].let { it.listed && !it.ignored }

        // What windows above take away.
        fun above(window: Int): List<Box> = (0 until window).filter { !windows[it].ignored }.flatMap { windows[it].covers }
        val aboveOf = windows.indices.map { above(it) }
        fun subtract(from: List<Box>, by: List<Box>): List<Box> {
            var left = from
            for (o in by) {
                if (left.isEmpty()) break
                left = left.flatMap { it.minus(o) }.filter { it.width >= MIN_SIDE && it.height >= MIN_SIDE }
                if (left.size > 24) left = left.sortedByDescending { it.area }.take(24)
            }
            return left
        }
        val seen = arrayOfNulls<List<Box>>(n)
        fun visibleParts(i: Int): List<Box> = seen[i] ?: subtract(listOf(box[i]), aboveOf[nodes[i].window]).also { seen[i] = it }

        var picked = (0 until n).filter { actionable(nodes[it]) && shown(it) && visibleParts(it).isNotEmpty() }

        // Covered inside its own window by something pressable drawn later (a sheet's backdrop, a floating bar).
        val pressable = picked.filter { nodes[it].clickable && !nodes[it].web }
        val covered = HashSet<Int>()
        for (i in picked) {
            if (nodes[i].web) continue
            val over = pressable.filter { e -> e > i && nodes[e].window == nodes[i].window && !inside(e, i) && box[e].overlap(box[i]) > 0 }
            if (over.isEmpty()) continue
            val left = subtract(visibleParts(i), over.map { box[it] })
            if (left.isEmpty()) covered += i else seen[i] = left
        }
        picked = picked.filter { it !in covered }

        // Words of the subtree, not going into [stop] elements.
        fun words(i: Int, stop: Set<Int>): List<String> {
            val out = LinkedHashSet<String>()
            var j = i + 1
            while (j < end[i]) {
                if (j in stop) { j = end[j]; continue }
                val m = nodes[j]
                if (m.visible && !m.password) (clean(m.text).ifEmpty { clean(m.desc) }).takeIf { it.isNotEmpty() }?.let { out += it }
                j++
            }
            return out.toList()
        }

        val keep = LinkedHashSet(picked)
        val stateFrom = HashMap<Int, Int>()
        val nameOf = HashMap<Int, String>()
        fun nearestPicked(i: Int): Int { var p = nodes[i].parent; while (p >= 0 && p !in keep) p = nodes[p].parent; return p }
        fun press(i: Int) = nodes[i].clickable || nodes[i].longClickable
        fun special(i: Int) = nodes[i].editable || nodes[i].scrollable

        // Innermost first, so chains of wrappers collapse in one pass.
        for (d in picked.reversed()) {
            if (d !in keep || special(d)) continue
            val c = nearestPicked(d)
            if (c < 0 || special(c) || !nodes[c].clickable) continue
            if (!press(d)) {   // a check box or switch the row toggles
                if (nodes[d].checkable) stateFrom.putIfAbsent(c, stateFrom[d] ?: d)
                keep -= d
                continue
            }
            val outside = ownText(nodes[c]).let { own -> (if (own.isEmpty()) emptyList() else listOf(own)) + words(c, setOf(d)) }.toSet()
            val mine = ownText(nodes[d]).ifEmpty { words(d, emptySet()).joinToString(" ") }
            val siblings = keep.count { it != d && inside(it, c) && !inside(it, d) }
            if (siblings > 0) continue
            val sameWords = outside.isEmpty() || (mine.isNotEmpty() && outside.all { it == mine || mine.contains(it) }) ||
                (mine.isEmpty() && !nodes[d].checkable && box[c].iou(box[d]) > .8)
            if (!sameWords || kindOf(nodes[d]) == "switch" && outside.isNotEmpty()) continue
            // One target: the outer one, unless it is a much bigger wrapper or only the inner one says what it is.
            val outerSaysMore = kindOf(nodes[c]) != "item" || kindOf(nodes[d]) == "item"
            if (outerSaysMore && box[c].area <= box[d].area * 4) { keep -= d; if (nodes[d].checkable) stateFrom.putIfAbsent(c, d) }
            else keep -= c
        }
        // Whole-screen containers of other targets.
        for (c in keep.toList()) {
            if (special(c)) continue
            if (box[c].area > CONTAINER_SHARE * screen.area && keep.any { inside(it, c) && !nodes[it].scrollable }) keep -= c
        }

        val kept = keep.toSet()
        val used = HashSet<Int>()     // nodes whose words a label shows
        fun nameFor(i: Int): String = nameOf.getOrPut(i) {
            ownText(nodes[i]).takeIf { it.isNotEmpty() }?.let { return@getOrPut it }
            if (nodes[i].scrollable && !nodes[i].clickable) return@getOrPut ""
            val stop = kept.filter { inside(it, i) }.toSet()
            words(i, stop).ifEmpty { if (stop.isEmpty()) emptyList() else words(i, emptySet()).take(1) }.joinToString(" · ")
        }
        val out = ArrayList<Target>()
        val slots = slots(nodes)
        // The same kind and words more than once: each is told apart by what is above it.
        val twins = kept.filter { !(nodes[it].scrollable && !nodes[it].clickable) && nameFor(it).isNotEmpty() }.groupBy { kindOf(nodes[it]) to nameFor(it) }.values.filter { it.size > 1 }
        val contextOf = HashMap<Int, String>()
        fun textOf(j: Int) = if (nodes[j].password) "" else clean(nodes[j].text).ifEmpty { clean(nodes[j].desc) }
        for (same in twins) {
            val own = nameFor(same[0])
            fun usable(j: Int, i: Int) = j != i && !inside(j, i) && shown(j) && textOf(j).let { it.isNotEmpty() && it != own } && kept.none { k -> !inside(i, k) && (k == j || inside(j, k)) && !special(k) }
            val said = same.associateWith { i ->
                // The biggest part of the screen with this one and none of the others: its first words are its title.
                var g = i
                while (nodes[g].parent >= 0 && same.none { it != i && inside(it, nodes[g].parent) }) g = nodes[g].parent
                (g until end[g]).firstOrNull { usable(it, i) }
                    ?: (0 until n).filter { nodes[it].window == nodes[i].window && box[it].bottom <= box[i].cy && !inside(i, it) && usable(it, i) }
                        .minWithOrNull(compareBy({ box[i].top - box[it].bottom }, { abs(box[it].cx - box[i].cx) }))
            }.mapValues { (_, j) -> j?.let { textOf(it) }.orEmpty() }
            if (said.values.toSet().size > 1) contextOf += said
        }
        for (i in kept.toList()) {
            val node = nodes[i]
            var name = nameFor(i)
            var kind = kindOf(node)
            val stateNode = stateFrom[i]?.let { nodes[it] } ?: node
            if (stateNode !== node && kind in setOf("item", "button")) kind = kindOf(stateNode)
            if (name.isEmpty() && kind != "scroll") {
                // Named by the row it is in ("Wi-Fi" for the switch beside it).
                var p = node.parent; var hops = 0
                while (p >= 0 && hops < 4 && name.isEmpty()) {
                    if (kept.count { inside(it, p) && !nodes[it].scrollable } > 2 || box[p].area > screen.area / 4) break
                    val w = if (p in kept) nameFor(p) else (listOf(ownText(nodes[p])).filter { it.isNotEmpty() } + words(p, setOf(i))).firstOrNull().orEmpty()
                    if (w.length <= 80) name = w
                    p = nodes[p].parent; hops++
                }
            }
            // The tap point: the centre of the part that shows, off any labelled thing inside it.
            val inner = kept.filter { inside(it, i) && !nodes[it].scrollable }.map { box[it] }
            val parts = visibleParts(i)
            val free = subtract(parts, inner).ifEmpty { parts }
            val b = Box(parts.minOf { it.left }, parts.minOf { it.top }, parts.maxOf { it.right }, parts.maxOf { it.bottom })
            val at = if (free.any { it.has(b.cx, b.cy) }) b else free.maxByOrNull { it.area }!!
            var p = node.parent
            val path = StringBuilder()
            var inList = false
            while (p >= 0) {
                val m = nodes[p]
                if (m.scrollable) inList = true
                path.append('/').append(m.cls.substringAfterLast('.')); m.id?.let { path.append('#').append(it) }
                p = m.parent
            }
            val shape = "$kind|${node.cls}|${node.id.orEmpty()}|$path"
            // What is typed into a field, or where a slider stands, doesn't make it another element.
            val words = if (node.editable) clean(node.hint).ifEmpty { clean(node.desc) } else if (kind == "slider") clean(node.desc) else name
            out += Target(kind, name, b, at.cx, at.cy, node.id, LabelSource.TREE, node.enabled,
                stateNode.checked.takeIf { stateNode.checkable || kind == "switch" }, node.focused, node.selected,
                "$shape|$words", shape, node.key, inList, i, !node.clickable && node.longClickable && !node.editable && !node.checkable && !node.scrollable,
                context = contextOf[i].orEmpty(), slot = slots[i], behind = windows[node.window].behind, cls = node.cls, pkg = windows[node.window].pkg, words = words,
                desc = clean(node.desc).takeIf { it != name }.orEmpty())
            if (kind != "scroll") { used += i; for (j in i + 1 until end[i]) if (j !in kept) used += j }
        }

        // A popup with nothing to press in it (a tip): what it says is its label.
        for ((at, w) in windows.withIndex()) {
            if (!w.popup || !w.listed || w.ignored || kept.any { nodes[it].window == at && !(nodes[it].scrollable && !nodes[it].clickable) }) continue
            for (i in 0 until n) {
                val node = nodes[i]
                if (node.window != at || !shown(i) || textOf(i).isEmpty() || i in used) continue
                val b = visibleParts(i).maxByOrNull { it.area } ?: continue
                out += Target("text", textOf(i), b, b.cx, b.cy, node.id, signature = "text|${node.cls}|${node.id.orEmpty()}|${textOf(i)}",
                    shape = "text|${node.cls}|${node.id.orEmpty()}", key = node.key, node = i, slot = slots[i], cls = node.cls, pkg = w.pkg)
                for (j in i until end[i]) used += j
            }
        }

        // Video and camera pictures. Not the surface a browser or a whole app is drawn on: that has a page, or words all over it.
        val pages = (0 until n).filter { nodes[it].cls.endsWith("WebView") && shown(it) }
        fun drawnOn(i: Int) = nodes[i].role?.lowercase(Locale.US) != "video" && (pages.any { !inside(i, it) && box[it].overlap(box[i]) > .5 * box[i].area } ||
            (0 until n).filter { it != i && nodes[it].window == nodes[i].window && shown(it) && (textOf(it).isNotEmpty() || it in kept) && box[it].area < .3 * box[i].area }
                .sumOf { box[it].overlap(box[i]) } > .4 * box[i].area)
        val surfaces = HashMap<Int, Boolean>()
        for (i in 0 until n) if (shown(i) && visibleParts(i).isNotEmpty()) videoSurface(nodes[i], box[i].area.toDouble() / screen.area, end[i] == i + 1, windows[nodes[i].window].pkg)?.let { if (!drawnOn(i)) surfaces[i] = it }
        val videoAt = ArrayList<Pair<Int, Box>>()   // index in [out], the picture
        val pictures = ArrayList<Box>()
        for (v in surfaces.keys.sorted()) {
            // The innermost one, unless it is only guessed at inside a sure one.
            if (surfaces.keys.any { it != v && (inside(it, v) && (surfaces[it] == true || surfaces[v] == false) || inside(v, it) && surfaces[v] == false && surfaces[it] == true) }) continue
            if (videoAt.any { it.second.iou(box[v]) > .8 }) continue
            val node = nodes[v]
            val host = out.indexOfFirst { t -> t.kind != "scroll" && t.kind != "input" && t.node >= 0 && (t.node == v || inside(v, t.node) || inside(t.node, v)) && t.box.iou(box[v]) > .6 }
            val camera = PREVIEW.containsMatchIn(node.id.orEmpty()) || CAMERA.containsMatchIn(node.cls.substringAfterLast('.')) || CAMERA.containsMatchIn(windows[node.window].pkg) || node.desc?.contains("camera", true) == true
            val over = out.filterIndexed { at, t -> at != host && t.kind != "scroll" && !t.behind && t.box.area < .5 * box[v].area }.map { it.box }
            val parts = visibleParts(v)
            val free = subtract(parts, over).ifEmpty { parts }
            val at = if (free.any { it.has(box[v].cx, box[v].cy) }) box[v] else free.maxByOrNull { it.area }!!
            val said = textOf(v).ifEmpty { if (host >= 0) out[host].text else "" }
            val name = said.ifEmpty { if (camera) "camera preview" else place(box[v], width, height) }
            val old = if (host >= 0) out[host] else null
            val sure = surfaces[v] == true || old != null && old.desc.let { VIDEO_WORDS.containsMatchIn(it) }
            val made = (old ?: Target("video", name, box[v], at.cx, at.cy, node.id, node = v, slot = slots[v], key = node.key, behind = windows[node.window].behind, cls = node.cls, pkg = windows[node.window].pkg))
                .copy(kind = "video", text = name, box = box[v], x = at.cx, y = at.cy, signature = "video|${node.cls}|${node.id.orEmpty()}", shape = "video|${node.cls}|${node.id.orEmpty()}",
                    checked = null, longOnly = false, words = "video", camera = camera, surface = sure)
            if (host >= 0) { out[host] = made; videoAt += host to box[v] } else { videoAt += out.size to box[v]; out += made }
            // With its own buttons over it, a picture has nothing more to read; a bare surface may be a game.
            if (node.role != null || over.count { it.overlap(box[v]) > .6 * it.area } >= 2) pictures += box[v]
        }

        val texts = LinkedHashSet<String>()
        val known = ArrayList<Box>(pictures)
        val said = ArrayList<Words>()
        var busy: String? = null
        for (i in 0 until n) {
            if (!shown(i)) continue
            if (nodes[i].busy && busy == null && visibleParts(i).isNotEmpty() && !windows[nodes[i].window].behind) busy = "a spinner"
            val t = textOf(i)
            // The title or description of a whole part of the screen is not something to read there.
            if (t.isEmpty() || end[i] > i + 1 && box[i].area > screen.area * .3 || visibleParts(i).isEmpty()) continue
            if (LOADING.matches(t) && !windows[nodes[i].window].behind) busy = "\"$t\""
            var o = i
            while (o >= 0 && (o !in kept || nodes[o].scrollable && !nodes[o].clickable)) o = nodes[o].parent
            if (o < 0) o = videoAt.firstOrNull { (at, b) -> b.has(box[i].cx, box[i].cy) && out[at].node != i }?.let { out[it.first].node } ?: -1
            // The words of a tip that are its label.
            if (out.any { it.node == i && it.kind == "text" }) o = i
            said += Words(t, box[i], o, windows[nodes[i].window].behind)
        }
        for (i in 0 until n) {
            if (!shown(i) || box[i].area > screen.area * .3) continue
            val t = if (nodes[i].password) "" else clean(nodes[i].text).ifEmpty { clean(nodes[i].desc) }
            if (t.isEmpty()) continue
            if (visibleParts(i).isEmpty()) continue
            known += box[i]
            if (i !in used && nodes[i].let { it.parent < 0 || clean(nodes[it.parent].text) != t }) texts += t
        }
        // Behind a backdrop: the tree explains what shows there, no need to read it off the picture.
        for (i in covered) if (box[i].area <= screen.area * .3) known += box[i]
        for (t in out) if (t.kind != "scroll" && t.box.area <= screen.area * .3) known += t.box
        return Result(order(out).take(MAX_LABELS), texts.toList(), known, said, busy)
    }

    /** Child numbers from the root down, per node ("0/2/1"). */
    private fun slots(nodes: List<TreeNode>): Array<String> {
        val children = IntArray(nodes.size)
        val out = Array(nodes.size) { "" }
        for ((i, n) in nodes.withIndex()) out[i] = if (n.parent < 0) "0" else "${out[n.parent]}/${children[n.parent]++}"
        return out
    }

    // ------------------------------------------------------------ popups

    /**
     * The parts of the screen between [top] and [bottom] outside [app] (the
     * bounds of the app windows Android tells about) when those are a popup or
     * dialog; empty when they fill the screen. While such a popup is open
     * Android leaves the window behind it out of its list, and a touch there
     * only reaches the popup.
     */
    fun outside(app: List<Box>, width: Int, height: Int, top: Int = 0, bottom: Int = height): List<Box> {
        val whole = Box(0, top, width, bottom)
        if (app.isEmpty() || whole.empty) return emptyList()
        var left = listOf(whole)
        for (w in app) left = left.flatMap { it.minus(w) }
        return if (left.sumOf { it.area } > (1 - POPUP_SHARE) * whole.area) left else emptyList()
    }

    /** Is the screen behind a popup still the one read before it opened? [words] from then, [seen] in the picture there now. */
    fun stillThere(words: Collection<String>, seen: List<Seen>): Boolean {
        fun plain(s: String) = s.lowercase(Locale.ROOT).filter { it.isLetterOrDigit() }
        val lines = seen.filter { plain(it.text).length >= 3 }
        val all = words.map { plain(it) }
        val found = lines.count { s -> val p = plain(s.text); all.any { p in it } || words.any { it.length < 200 && LabelBook.alike(it, s.text) && plain(it).isNotEmpty() && s.text.any { c -> c.isLetter() } } }
        return found >= 1 && found * 2 >= lines.size
    }

    /** The lines of a picture worth telling, top to bottom, each once. */
    fun readable(seen: List<Seen>): List<String> =
        seen.filter { s -> s.text.count { it.isLetterOrDigit() } >= 2 }.sortedWith(compareBy({ it.box.top }, { it.box.left })).map { it.text }.distinct()

    /** Reading order: rows top to bottom, left to right in a row; scroll areas last. */
    fun order(targets: List<Target>): List<Target> {
        val (scrolls, rest) = targets.partition { it.kind == "scroll" }
        val sorted = rest.sortedWith(compareBy({ it.y }, { it.x }))
        val rows = ArrayList<MutableList<Target>>()
        for (t in sorted) {
            val row = rows.lastOrNull()
            if (row != null && abs(row.first().y - t.y) < minOf(row.first().box.height, t.box.height) / 3) row += t else rows += mutableListOf(t)
        }
        return rows.flatMap { row -> row.sortedBy { it.x } } + scrolls.sortedByDescending { it.box.area }
    }

    // -------------------------------------------------------------- gaps

    const val GAP_COLS = 27
    /** An empty rectangle this much of the screen is a gap worth looking at. */
    const val GAP_SHARE = .15
    /** So much of the screen in one plain colour, where a moment ago it wasn't: a page still loading. */
    const val BLANK_SHARE = .35

    /** The biggest silent rectangles, at most [max] (see [gap]). */
    fun gaps(known: List<Box>, width: Int, height: Int, top: Int = 0, bottom: Int = height, max: Int = 3): List<Box> {
        val out = ArrayList<Box>()
        while (out.size < max) out += gap(known + out, width, height, top, bottom) ?: break
        return out
    }

    /**
     * The biggest rectangle of the screen (below [top], above [bottom]) that
     * the tree tells nothing about, when it is at least [GAP_SHARE] of it.
     */
    fun gap(known: List<Box>, width: Int, height: Int, top: Int = 0, bottom: Int = height): Box? {
        if (width <= 0 || height <= 0) return null
        val cell = width.toDouble() / GAP_COLS
        val r0 = (top / cell).toInt()
        val rows = (bottom / cell).toInt()
        if (rows <= r0) return null
        val filled = Array(rows) { BooleanArray(GAP_COLS) }
        for (b in known) {
            val c0 = (b.left / cell).toInt().coerceIn(0, GAP_COLS - 1); val c1 = ((b.right - 1) / cell).toInt().coerceIn(0, GAP_COLS - 1)
            for (r in (b.top / cell).toInt().coerceAtLeast(0)..((b.bottom - 1) / cell).toInt().coerceAtMost(rows - 1)) for (c in c0..c1) filled[r][c] = true
        }
        // Largest empty rectangle (histogram per row).
        val up = IntArray(GAP_COLS)
        var best = 0; var found: Box? = null
        for (r in r0 until rows) {
            for (c in 0 until GAP_COLS) up[c] = if (filled[r][c]) 0 else up[c] + 1
            for (c in 0 until GAP_COLS) {
                var h = up[c]
                var c2 = c
                while (c2 < GAP_COLS && up[c2] > 0) {
                    h = minOf(h, up[c2])
                    val a = h * (c2 - c + 1)
                    if (a > best) {
                        best = a
                        found = Box((c * cell).toInt(), ((r - h + 1) * cell).toInt(), ((c2 + 1) * cell).toInt(), ((r + 1) * cell).toInt())
                    }
                    c2++
                }
            }
        }
        return found?.takeIf { it.area >= GAP_SHARE * width * height }
    }

    /**
     * Rows missing from a list: a space between two of its rows about as tall
     * as a row (Android hides some, like Airplane mode, from accessibility services).
     */
    fun silentRows(targets: List<Target>, width: Int): List<Box> {
        val rows = targets.filter { it.inList && it.source == LabelSource.TREE && it.kind != "scroll" && it.box.width > .7 * width }.sortedBy { it.box.top }
        if (rows.size < 3) return emptyList()
        val usual = rows.map { it.box.height }.sorted()[rows.size / 2]
        return rows.zipWithNext { a, b -> Box(minOf(a.box.left, b.box.left), a.box.bottom, maxOf(a.box.right, b.box.right), b.box.top) }
            .filter { it.height in (usual * .6).toInt()..usual * 3 && it.height > width / 12 }
            .filter { gap -> targets.none { it.kind != "scroll" && it.box.overlap(gap) > 0 } }
    }

    /** What only darkens the screen behind a panel. */
    private val BACKDROP = Regex("scrim|backdrop", RegexOption.IGNORE_CASE)

    /** Pressable things the tree gives no words or id for, or big ones with only an id: a picture may tell. */
    fun unnamed(targets: List<Target>, screenArea: Long = Long.MAX_VALUE) =
        targets.filter { it.kind != "scroll" && it.kind != "video" && it.text.isEmpty() && (it.id == null || it.box.area >= GAP_SHARE * screenArea && !BACKDROP.containsMatchIn(it.id)) }

    /** Did the picture inside [area] (screen pixels) change between two thumbnails? One digit is enough. */
    fun pictureChanged(a: ScreenCacheRules.Thumb, b: ScreenCacheRules.Thumb, area: Box, width: Int, ignore: BooleanArray? = null): Boolean {
        if (a.cols != b.cols || a.rows != b.rows) return true
        val cell = width.toDouble() / a.cols
        var n = 0
        for (r in (area.top / cell).toInt().coerceAtLeast(0)..((area.bottom - 1) / cell).toInt().coerceAtMost(a.rows - 1))
            for (c in (area.left / cell).toInt().coerceAtLeast(0)..((area.right - 1) / cell).toInt().coerceAtMost(a.cols - 1)) {
                if (ignore != null && ignore.getOrElse(r * a.cols + c) { false }) continue
                if (abs(a.grey(c, r) - b.grey(c, r)) > ScreenCacheRules.CELL_DIFF && ++n >= 2) return true
            }
        return false
    }

    // ------------------------------------------------- ocr and shapes

    /** Text found in the picture, in screen pixels. */
    data class Seen(val text: String, val box: Box)

    /**
     * Words of one text line, split where the space between them is much wider
     * than a space ("Yes      No" is two buttons).
     */
    fun splitLine(words: List<Seen>): List<Seen> {
        val out = ArrayList<MutableList<Seen>>()
        for (w in words.sortedBy { it.box.left }) {
            val last = out.lastOrNull()?.last()
            if (last != null && w.box.left - last.box.right <= 1.2 * maxOf(last.box.height, w.box.height)) out.last() += w else out += mutableListOf(w)
        }
        return out.map { g -> Seen(g.joinToString(" ") { it.text }, Box(g.minOf { it.box.left }, g.minOf { it.box.top }, g.maxOf { it.box.right }, g.maxOf { it.box.bottom })) }
    }

    /**
     * Adds what the picture shows to the tree's targets: a text or shape inside
     * an unnamed element names it; text or shapes the tree already covers are
     * dropped; the rest become ocr / shape targets (a text inside a drawn
     * button takes the button's bounds). [ignore]: areas not to look at (our own overlays, bars, behind a
     * popup). [told]: windows above the app that tell about themselves: nothing is added there.
     */
    fun merge(tree: List<Target>, known: List<Box>, texts: List<Seen>, shapes: List<Box>, width: Int, height: Int, ignore: List<Box> = emptyList(), told: List<Box> = emptyList()): List<Target> {
        val screenArea = width.toLong() * height
        fun inBox(inner: Box, outer: Box) = inner.area > 0 && inner.overlap(outer) >= .6 * inner.area
        fun away(b: Box, from: List<Box>) = b.area > 0 && from.sumOf { b.overlap(it) } >= .5 * b.area
        val named = tree.toMutableList()
        val free = ArrayList<Seen>()
        for (s in texts) {
            if (s.text.count { it.isLetterOrDigit() } == 0 || s.box.empty || away(s.box, ignore)) continue
            val host = named.indexOfFirst { it.kind != "scroll" && !it.behind && it.text.isEmpty() && it.box.area < .3 * screenArea && inBox(s.box, it.box) }
            if (host >= 0) { named[host] = named[host].copy(text = s.text); continue }
            if (away(s.box, told)) continue
            // The words beside a check box the tree already names it by.
            if (named.any { it.text.length >= 4 && s.text.contains(it.text, ignoreCase = true) && s.box.cy in it.box.top until it.box.bottom }) continue
            if (known.any { inBox(s.box, it) } || named.any { it.kind != "scroll" && it.box.area < .3 * screenArea && inBox(s.box, it.box) }) continue
            free += s
        }
        val taken = HashSet<Box>()
        val out = ArrayList<Target>()
        for (s in free) {
            // The drawn button around it, when it has no other text in it.
            val around = shapes.filter { inBox(s.box, it) && it.area <= s.box.area * 14 && it.height <= s.box.height * 6 }
                .filter { b -> free.count { inBox(it.box, b) } == 1 }.minByOrNull { it.area }
            if (around != null) taken += around
            val b = around ?: s.box
            val kind = if (around != null) "button" else "text"
            out += Target(kind, s.text, b, b.cx, b.cy, source = LabelSource.OCR, signature = "ocr|${s.text.lowercase()}", shape = "ocr")
        }
        for ((rank, b) in shapes.withIndex()) {
            if (b in taken || away(b, ignore) || away(b, told)) continue
            if (known.any { it.area < .3 * screenArea && (inBox(b, it) || inBox(it, b)) }) continue
            if (out.any { it.box.overlap(b) > .3 * minOf(it.box.area, b.area) }) continue
            out += Target("icon", "", b, b.cx, b.cy, source = LabelSource.SHAPE, signature = "shape", shape = "shape", rank = rank)
        }
        val words = (named + out).filter { it.text.isNotEmpty() && it.box.area < .3 * screenArea }
        val hinted = out.map { t -> if (t.source != LabelSource.SHAPE) t else t.copy(beside = beside(t.box, words)) }
        return order(named + hinted).take(MAX_LABELS)
    }

    /** The words in the same row as [b] (nearest first), else a caption right under it; "" for none. */
    private fun beside(b: Box, words: List<Target>): String {
        val row = words.filter { b.cy in it.box.top until it.box.bottom || it.box.cy in b.top until b.bottom }
            .minByOrNull { maxOf(it.box.left - b.right, b.left - it.box.right, 0) }
        val under = words.filter { it.box.cx in b.left until b.right && it.box.top - b.bottom in -4..b.height }.minByOrNull { it.box.top }
        return (under ?: row)?.text.orEmpty()
    }

    // --------------------------------------------------------- printing

    fun cut(s: String, max: Int = TEXT_CHARS) = if (s.length <= max) s else s.take(max - 1).trimEnd() + "…"

    /** `button "Send"`, with its state: how a label reads in a diff. */
    fun brief(l: Label, full: Boolean = false): String {
        val t = l.target
        return listOfNotNull(t.kind, t.text.takeIf { it.isNotEmpty() }?.let { "\"${if (full || it.length <= WHOLE_CHARS) it else cut(it)}\"" },
            t.context.takeIf { it.isNotEmpty() }?.let { "(${cut(it, 24)})" },
            t.state.takeIf { it.isNotEmpty() }?.let { "[$it]" },
            "(${t.source.word})".takeIf { t.source != LabelSource.TREE },
            t.beside.takeIf { it.isNotEmpty() }?.let { "by \"${cut(it, 24)}\"" }).joinToString(" ")
    }

    fun line(l: Label, width: Int, height: Int, full: Boolean = false): String {
        val t = l.target
        return "${l.name.padEnd(2)}  ${brief(l, full)}${if (t.kind == "video" && !t.camera) " (tap middle pauses/plays)" else ""}  px ${t.x},${t.y}  grid ${gridOf(t.x, width)},${gridOf(t.y, height)}" +
            (t.id?.let { "  id $it" } ?: "")
    }

    private val FILLER = Regex("(^|_)(divider|separator|spacer|space|line|container|layout|wrapper|frame|root|view)\\d*(_id)?$", RegexOption.IGNORE_CASE)

    /** A line or space an app marks as a disabled element: nothing to say, nothing to do. */
    private fun filler(t: Target) = !t.enabled && t.text.isEmpty() && t.checked == null && t.kind != "input" && t.kind != "scroll" && (t.id == null || FILLER.containsMatchIn(t.id))

    /**
     * What is listed without `--all`: not the long passages whose only action
     * is a long press (selectable text), not a menu's dividers, and of the
     * shapes the [MAX_ICONS] most like a button.
     */
    fun compact(labels: List<Label>): List<Label> {
        val icons = labels.filter { it.target.source == LabelSource.SHAPE }.sortedBy { it.target.rank }.take(MAX_ICONS).toSet()
        return labels.filter { l -> val t = l.target
            !(t.longOnly && (t.text.length > 80 || t.kind == "item" && t.id == null)) && !filler(t) && (t.source != LabelSource.SHAPE || l in icons) }
    }

    /** What the app says itself first, then what is behind a popup, then what was read off the picture. */
    private fun part(l: Label) = if (l.target.source != LabelSource.TREE) 2 else if (l.target.behind) 1 else 0
    fun sorted(labels: List<Label>) = labels.sortedBy { part(it) }

    /** The labels as lines, at most [limit] of them, with a line between the parts; [text] goes under its label, or between the labels where it stands. */
    fun listing(labels: List<Label>, width: Int, height: Int, full: Boolean = false, limit: Int = MAX_LINES, text: List<TextLine> = emptyList(), textLimit: Int = MAX_TEXT_LINES): List<String> {
        val out = ArrayList<String>()
        var at = 0
        var room = textLimit
        val under = text.filter { it.label != null }.groupBy { it.label }
        val free = text.filter { it.label == null }.sortedBy { if (it.behind) 1 else 0 }.toMutableList()
        fun say(lines: List<TextLine>, indent: String) { for (t in lines) if (room-- > 0) out += "$indent│ ${if (t.ocr) "(ocr) " else ""}${if (t.right) "(right) " else ""}${t.text}" }
        /** The text above [y] in part [p]; null: all that is left of it. */
        fun flush(p: Int, y: Int?) { val now = free.filter { (if (it.behind) 1 else 0) == p && (y == null || it.y < y) }; say(now, ""); free -= now.toSet() }
        val listed = sorted(labels).take(limit)
        for (l in listed) {
            if (part(l) != at) { flush(at, null); at = part(l); out += if (at == 1) BEHIND_LINE else PICTURE_LINE }
            if (at < 2) flush(at, if (l.target.kind == "scroll") null else l.target.y)
            out += line(l, width, height, full)
            under[l.name]?.let { say(it, "    ") }
        }
        say(free, "")
        if (labels.size > limit) out += "(${labels.size - limit} more: --all)"
        if (room < 0) out += "(${-room} more lines of text: --all)"
        return out
    }

    // ------------------------------------------------------------- text

    /** One line to read. [label]: the name of the label it is in. [right]: at the right edge, as in a chat what the user sent. */
    data class TextLine(val text: String, val label: String?, val y: Int, val ocr: Boolean = false, val behind: Boolean = false, val right: Boolean = false)

    private fun plain(s: String) = s.lowercase(Locale.ROOT).filter { it.isLetterOrDigit() }

    /**
     * The words on screen worth reading beside the labels, in reading order:
     * not what a label's own line already says in full, nothing twice, what
     * stands side by side on one line, a time with what it is under. [labels]:
     * all there are, [shown]: those listed.
     */
    fun reading(words: List<Words>, labels: List<Label>, shown: List<Label>, width: Int, full: Boolean = false): List<TextLine> {
        val byNode = labels.filter { it.target.node >= 0 }.associateBy { it.target.node }
        val listed = shown.mapTo(HashSet()) { it.name }
        class Bit(val w: Words, val label: String?, var text: String, var box: Box)
        val bits = ArrayList<Bit>()
        for (w in words) {
            val l = byNode[w.owner]?.takeIf { it.name in listed }
            val p = plain(w.text)
            if (p.isEmpty() && w.text.none { it.isSurrogate() }) continue
            if (l != null) {
                val name = l.target.text
                val cut = !full && name.length > WHOLE_CHARS
                if (!cut && plain(name).contains(p) || plain(l.target.context) == p) continue
            }
            // A node and what is in it often say the same.
            if (bits.any { b -> b.w.behind == w.behind && plain(b.w.text).contains(p) && b.w.box.overlap(w.box) >= .6 * w.box.area }) continue
            bits += Bit(w, l?.name, w.text, w.box)
        }
        val chat = labels.any { it.target.kind == "input" }
        fun atRight(b: Box) = b.left > .2 * width && width - b.right < .12 * width && b.left > 2 * (width - b.right)
        val sides = chat && bits.any { it.label == null && atRight(it.box) } && bits.any { it.label == null && it.box.left < .12 * width }
        val out = ArrayList<TextLine>()
        for ((label, group) in bits.groupBy { it.label }) {
            val rows = ArrayList<MutableList<Bit>>()
            for (b in group.sortedWith(compareBy({ it.box.cy }, { it.box.left }))) {
                val row = rows.lastOrNull()
                if (row != null && row[0].w.ocr == b.w.ocr && row[0].w.behind == b.w.behind && abs(row[0].box.cy - b.box.cy) <= minOf(row[0].box.height, b.box.height) / 2 &&
                    row.none { it.box.overlap(b.box) > 0 } && row.sumOf { it.text.length + 2 } + b.text.length <= LINE_CHARS) row += b else rows += mutableListOf(b)
            }
            var above: Box? = null
            for (row in rows) {
                val s = row.sortedBy { it.box.left }.joinToString("  ") { it.text }
                val b = Box(row.minOf { it.box.left }, row.minOf { it.box.top }, row.maxOf { it.box.right }, row.maxOf { it.box.bottom })
                val before = out.lastOrNull()
                // "2:14 PM" right under a message.
                if (above != null && before != null && before.label == label && s.length <= 14 && s.any { it.isDigit() } && s.any { it == ':' || it.isLetter() } && before.text.length + s.length + 2 <= LINE_CHARS &&
                    b.top - above.bottom in -4..b.height * 3 / 2 && above.height >= b.height && b.left < above.right && b.right > above.left - b.width) {
                    out[out.size - 1] = before.copy(text = "${before.text}  $s"); above = null; continue
                }
                val parts = wrap(s)
                val most = if (full) parts.size else PASSAGE_LINES
                val right = sides && label == null && atRight(b)
                parts.take(most).forEachIndexed { i, t -> out += TextLine(if (i == most - 1 && parts.size > most) cut("$t…", LINE_CHARS) else t, label, b.cy, row[0].w.ocr, row[0].w.behind, right) }
                above = b
            }
        }
        return out
    }

    /** [s] in lines of at most [LINE_CHARS], broken between words. */
    fun wrap(s: String): List<String> {
        val out = ArrayList<String>()
        var left = s
        while (left.length > LINE_CHARS) {
            val at = left.lastIndexOf(' ', LINE_CHARS).takeIf { it > LINE_CHARS / 2 } ?: LINE_CHARS
            out += left.take(at).trimEnd(); left = left.drop(at).trimStart()
        }
        if (left.isNotEmpty()) out += left
        return out
    }

    /**
     * Text read off a picture that is something to read (a chat, an article)
     * rather than a few words on buttons: enough lines, many of them sentences.
     */
    fun isProse(seen: List<Seen>): Boolean {
        val lines = seen.filter { s -> s.text.any { it.isLetter() } }
        val long = lines.count { it.text.length >= 18 || it.text.split(' ').size >= 4 }
        return lines.size >= 3 && long >= 2 && long * 3 >= lines.size
    }

    /** Lines of one paragraph (close under each other, starting at the same place) as one. */
    fun paragraphs(seen: List<Seen>): List<Seen> {
        val out = ArrayList<Seen>()
        for (s in seen.sortedWith(compareBy({ it.box.top }, { it.box.left }))) {
            val at = out.indexOfLast { p -> abs(p.box.left - s.box.left) < s.box.height && s.box.top - p.box.bottom in -s.box.height / 2..(s.box.height * .7).toInt() && p.text.length >= 12 }
            val p = out.getOrNull(at)
            // A time or a short note under a paragraph has smaller letters.
            if (p != null && s.text.length + 1 + p.text.length < 600 && !(s.text.length <= 9 && s.text.any { it.isDigit() })) out[at] = Seen("${p.text} ${s.text}", Box(minOf(p.box.left, s.box.left), p.box.top, maxOf(p.box.right, s.box.right), s.box.bottom))
            else out += s
        }
        return out
    }

    /** Lines of [after] that [before] didn't have; with [counters] false, a running clock or counter is not news. */
    fun newText(before: List<TextLine>, after: List<TextLine>, counters: Boolean = false): List<TextLine> {
        val old = before.groupingBy { it.text }.eachCount().toMutableMap()
        return after.filter { t ->
            val n = old[t.text] ?: 0
            if (n > 0) { old[t.text] = n - 1; false }
            else counters || before.none { it.label == t.label && LabelBook.alike(it.text, t.text) && it.text.any { c -> c.isDigit() } && t.text.any { c -> c.isDigit() } && t.text.length < 24 && abs(it.y - t.y) < 60 }
        }
    }

    fun json(l: Label, width: Int, height: Int): Map<String, Any?> = l.target.let { t -> linkedMapOf(
        "label" to l.name, "kind" to t.kind, "text" to t.text, "id" to t.id, "source" to t.source.word, "beside" to t.beside.ifEmpty { null },
        "context" to t.context.ifEmpty { null }, "behind" to true.takeIf { t.behind }, "playing" to t.playing,
        "px" to listOf(t.x, t.y), "grid" to listOf(gridOf(t.x, width), gridOf(t.y, height)),
        "bounds" to listOf(t.box.left, t.box.top, t.box.right, t.box.bottom),
        "enabled" to t.enabled, "checked" to t.checked, "focused" to t.focused, "selected" to t.selected,
    ) }

    class Diff(val added: List<Label>, val removed: List<Label>, val changed: List<Pair<Label, Label>>) {
        val empty get() = added.isEmpty() && removed.isEmpty() && changed.isEmpty()
    }

    /**
     * By name; a label whose words or state changed counts as changed (moving
     * doesn't). [all]: every label there is now: one that is only no longer listed (a shape beyond the first few) isn't gone.
     */
    fun diff(before: List<Label>, after: List<Label>, all: List<Label> = after): Diff {
        // A name that now is another element's: a new label.
        val old = before.associateBy { it.name to it.uid }
        val new = after.mapTo(HashSet()) { it.name }
        val still = all.mapTo(HashSet()) { it.name }
        return Diff(sorted(after.filter { it.name to it.uid !in old }), before.filter { it.name !in new && it.name !in still },
            after.mapNotNull { a -> old[a.name to a.uid]?.takeIf { it.target.text != a.target.text || it.target.state != a.target.state }?.let { it to a } })
    }

    /**
     * The diff as lines: `+ XK button "Download"  px ..`, `~ SD switch "Wi-Fi" [off] -> [on]`,
     * `- SD button "Send"`. [collapse]: many removed ones become one line of names.
     */
    fun diffLines(d: Diff, width: Int, height: Int, places: Boolean = true, collapse: Int = 6, text: List<TextLine> = emptyList()): List<String> {
        val out = ArrayList<String>()
        if (places) {
            // New text in a label that was there before stands by itself.
            val names = d.added.mapTo(HashSet()) { it.name }
            listing(d.added, width, height, limit = Int.MAX_VALUE, text = text.map { if (it.label == null || it.label in names) it else it.copy(label = null) }).mapTo(out) { "+ $it" }
        } else for (l in d.added) out += "+ ${l.name} ${brief(l)}"
        for ((a, b) in d.changed) out += "~ ${b.name} ${brief(a)} -> " +
            (if (a.target.text == b.target.text) "[${b.target.state.ifEmpty { "plain" }}]" else brief(b))
        if (d.removed.size > collapse) out += "- ${d.removed.joinToString(" ") { it.name }}  (${d.removed.size} gone)"
        else for (l in d.removed) out += "- ${l.name} ${brief(l)}"
        return out
    }

    /**
     * The label whose words answer [wanted] best: every word in it (or in what
     * tells it from its twins: "make larger font size"), tappable ones only,
     * the fewest extra letters (`tapon`'s own rule for the screen's text).
     */
    fun find(wanted: String, labels: List<Label>): Label? {
        val words = wanted.lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return null
        return labels.filter { it.target.kind != "scroll" && !it.target.longOnly && it.target.enabled }
            .filter { l -> val t = l.target.text.lowercase(); val c = l.target.context.lowercase(); words.any { it in t } && words.all { it in t || it in c } }
            .minWithOrNull(compareBy({ it.target.behind }, { it.target.source.ordinal }, { it.target.text.length }))
    }

    private val KIND = Regex("^(input|switch|radio|check|slider|link|tab|scroll|button|menu|image|item|text|icon|video)\\s+\"?(.+?)\"?$", RegexOption.IGNORE_CASE)

    /**
     * The labels [wanted] names, for [verb]: those that say exactly that, else
     * those that begin with it, else contain it, else have all its words (any
     * case). Labels in front before those behind a popup, a text field first
     * for `type`. More than one: the caller has to ask which.
     */
    fun named(wanted: String, labels: List<Label>, verb: String = "tap"): List<Label> {
        fun norm(s: String) = s.lowercase(Locale.ROOT).replace(BLANKS, " ").replace('’', '\'').trim()
        val cutOff = wanted.trim().endsWith("…")
        val want = norm(wanted.trim().removeSuffix("…").trim('"', '“', '”'))
        if (want.isEmpty()) return emptyList()
        val words = want.split(' ', ',').filter { it.isNotEmpty() }
        fun says(l: Label) = l.target.let { t -> listOf(t.text, t.desc, t.words.orEmpty().takeIf { t.kind == "input" }.orEmpty(), if (t.context.isEmpty()) "" else "${t.text} (${t.context})") }.map { norm(it) }.filter { it.isNotEmpty() }
        val tiers = listOf<(Label) -> Boolean>(
            { l -> !cutOff && says(l).any { it == want } }, { l -> says(l).any { it.startsWith(want) } }, { l -> says(l).any { want in it } },
            { l -> val all = norm("${l.target.text} ${l.target.desc} ${l.target.context}"); words.all { it in all } })
        fun pick(from: List<Label>): List<Label> { for (tier in tiers) from.filter(tier).let { if (it.isNotEmpty()) return it }; return emptyList() }
        fun best(from: List<Label>): List<Label> {
            // Something that can't be used only when nothing else answers to the name.
            val able = from.filter { it.target.enabled && !(verb == "tap" && it.target.longOnly) }
            val told = able.filter { it.target.source == LabelSource.TREE }
            return pick(told).ifEmpty { pick(able) }.ifEmpty { pick(from) }
        }
        val usable = labels.filter { verb == "scroll" || it.target.kind != "scroll" }
        for (group in listOf(usable.filter { !it.target.behind }, usable.filter { it.target.behind })) {
            val first = when (verb) { "type" -> group.filter { it.target.kind == "input" }; "scroll" -> group.filter { it.target.kind == "scroll" }; else -> emptyList() }
            best(first).ifEmpty { best(group) }.let { if (it.isNotEmpty()) return it }
        }
        // As the list writes it: switch "Wi-Fi".
        val kind = KIND.find(wanted.trim()) ?: return emptyList()
        return named(kind.groupValues[2], labels.filter { it.target.kind.equals(kind.groupValues[1], true) }, verb)
    }
}

/**
 * Label names: two letters worked out from what the element is (its app, id,
 * class and lasting words), so the same element has the same name at every
 * visit and after a restart. When two on one screen come out the same, one
 * takes the next free name and that is remembered ([remember]). A name stays
 * with its element while it is on screen, whatever happens to its words.
 */
class LabelBook(private val remember: (Long, Int) -> Unit = { _, _ -> }) {
    private class Held(val name: String, var target: Target, val uid: Long)
    private var live = emptyList<Held>()
    /** Every name's last element, and what an agent was last told it is. */
    private val last = HashMap<String, Label>()
    private val told = HashMap<String, Label>()
    /** Elements whose name isn't the first their identity gives. */
    private val displaced = HashMap<Long, Int>()

    fun recall(names: Map<Long, Int>) { for ((id, at) in names) if (at in CODES.indices) displaced.putIfAbsent(id, at) }

    /** Names for [targets] (one screen of the app [pkg]). */
    fun assign(targets: List<Target>, pkg: String = ""): List<Label> {
        val names = arrayOfNulls<Held>(targets.size)
        val open = live.toMutableSet()
        fun pass(match: (Target, Held) -> Double?) {
            val todo = targets.indices.filter { names[it] == null }
            if (todo.isEmpty() || open.isEmpty()) return
            val pairs = ArrayList<Triple<Double, Int, Held>>()
            for (i in todo) for (h in open) match(targets[i], h)?.let { pairs += Triple(it, i, h) }
            for ((_, i, h) in pairs.sortedBy { it.first }) if (names[i] == null && h in open) { names[i] = h; open -= h }
        }
        fun away(a: Target, b: Target) = hypot((a.x - b.x).toDouble(), (a.y - b.y).toDouble())
        // The same element, wherever it is now.
        pass { t, h -> if (t.source == LabelSource.TREE && t.key != 0L && t.key == h.target.key && t.signature == h.target.signature) away(t, h.target) else null }
        pass { t, h -> if (t.source == LabelSource.TREE && t.signature == h.target.signature && t.pkg == h.target.pkg) away(t, h.target) else null }
        // The same node with the same words, now elsewhere in the tree (a panel opened beside it).
        pass { t, h -> if (t.source == LabelSource.TREE && t.key != 0L && t.key == h.target.key && t.kind == h.target.kind &&
            t.text.isNotEmpty() && t.text == h.target.text) away(t, h.target) else null }
        // The same element with other words (Play -> Pause, a counter); a list row reused for another item is not.
        pass { t, h -> if (t.source == LabelSource.TREE && t.shape == h.target.shape && t.key != 0L && t.key == h.target.key &&
            t.box.iou(h.target.box) > .5 && (!t.inList || alike(t.text, h.target.text))) away(t, h.target) else null }
        // The same place in the tree of the same screen (most of the rest is where it was), or the same id: a status line, a counter.
        val tree = live.filter { it.target.source == LabelSource.TREE }
        val sameScreen = tree.isNotEmpty() && tree.count { it !in open } * 2 >= tree.size
        val ids = targets.filter { it.id != null }.groupingBy { it.id }.eachCount()
        fun sameSpot(t: Target, h: Target) = t.source == LabelSource.TREE && h.source == LabelSource.TREE && t.shape == h.shape && t.box.iou(h.box) > .5 &&
            (t.slot.isNotEmpty() && t.slot == h.slot || t.id != null && ids[t.id] == 1)
        pass { t, h -> if (sameScreen && sameSpot(t, h.target) && (!t.inList || alike(t.text, h.target.text))) away(t, h.target) else null }
        // Made again in place with a detail changed (the screen was redrawn: a theme or language switch).
        pass { t, h -> if (t.source == LabelSource.TREE && t.shape == h.target.shape && t.text.isNotEmpty() && t.box.iou(h.target.box) > .8 &&
            alike(t.text, h.target.text)) away(t, h.target) else null }
        // Read off the picture: the same words nearly, or a shape in the same place.
        pass { t, h -> if (t.source == LabelSource.OCR && h.target.source == LabelSource.OCR && t.signature == h.target.signature) away(t, h.target) else null }
        pass { t, h -> if (t.source != LabelSource.TREE && t.source == h.target.source && (t.box.iou(h.target.box) > .3) &&
            (t.source == LabelSource.SHAPE || alike(t.text, h.target.text))) away(t, h.target) else null }

        for (i in targets.indices) names[i]?.target = targets[i]
        val used = names.filterNotNull().mapTo(HashSet()) { it.name }
        val ids64 = identities(targets, pkg).map { hash(it) }
        // Those with a remembered name first; the order is the same whatever order they were read in.
        for (i in targets.indices.filter { names[it] == null }.sortedWith(compareBy({ ids64[it] !in displaced }, { ids64[it] }))) {
            val home = home(ids64[i])
            var at = displaced[ids64[i]] ?: home
            var tries = 0
            while (CODES[at] in used && tries++ < CODES.size) at = (at + 1) % CODES.size
            if (CODES[at] in used) continue   // more things on screen than names
            if (at != (displaced[ids64[i]] ?: home)) { displaced[ids64[i]] = at; remember(ids64[i], at) }
            used += CODES[at]
            names[i] = Held(CODES[at], targets[i], ids64[i])
        }
        live = names.filterNotNull()
        return targets.indices.mapNotNull { i -> names[i]?.let { Label(it.name, targets[i], it.uid) } }.also { all -> for (l in all) last[l.name] = l }
    }

    /** These were just shown to an agent: what it means by their names from now on. */
    fun tell(labels: Collection<Label>) { for (l in labels) told[l.name] = l }

    /** What the agent was last told [now]'s name is, when that is something else than it is now; null: all is well. */
    fun mistaken(now: Label): Label? = told[now.name]?.takeIf { was ->
        was.uid != now.uid || now.target.kind == "button" && was.target.kind == "button" && now.target.text.isNotEmpty() && was.target.text.isNotEmpty() && !alike(was.target.text, now.target.text)
    }

    /** What a name was given to last (its element may be gone); null: never heard of. */
    fun known(name: String): Target? = (told[name] ?: last[name])?.target

    companion object {
        /** Not used: they read as words (`tap OK` means the button). */
        private val WORDS = ("AD AH AM AN AS AT BE BY DO GO HA HE HI ID IF IN IS IT LA MA ME MR MS MY NO OF OH OK ON OR PA PC PM PS RE SO TO TV UK UP US VS WE").split(' ').toSet()
        val CODES: List<String> = ('A'..'Z').flatMap { a -> ('A'..'Z').map { "$a$it" } }.filter { it !in WORDS }
        private val NAME = Regex("[A-Za-z]{2}")
        fun looksLikeName(s: String) = NAME.matches(s)

        fun hash(s: String): Long {
            var h = -0x340d631b7bdddcdbL   // FNV-1a, then mixed so that every bit counts
            for (c in s) { h = h xor c.code.toLong(); h *= 0x100000001b3L }
            h = (h xor (h ushr 33)) * -0xae502812aa7333L
            return h xor (h ushr 29)
        }
        fun home(identity: Long): Int = ((identity ushr 1) % CODES.size).toInt()

        private val PASSING = setOf("am", "pm", "new", "unread", "read", "message", "messages", "notification", "notifications", "ago", "now", "just", "today", "yesterday",
            "mon", "tue", "wed", "thu", "fri", "sat", "sun", "min", "mins", "sec", "secs", "hr", "hrs", "seen", "delivered", "sent")

        /** The words of a name that last: its first part, without counts and times ("Sam · see you · 2:14 PM": sam). */
        fun lasting(text: String): String {
            fun words(s: String) = s.lowercase(Locale.ROOT).split(Regex("[^\\p{L}\\p{N}]+")).filter { w -> w.isNotEmpty() && w.none { it.isDigit() } }
            val parts = text.split(" · ").flatMap { it.split(", ", ",") }.map { it.trim() }.filter { it.isNotEmpty() }
            for (p in parts) if (p.none { it.isDigit() }) words(p).filter { it !in PASSING }.let { if (it.isNotEmpty()) return it.joinToString(" ") }
            for (p in parts) words(p).filter { it !in PASSING }.let { if (it.isNotEmpty()) return it.joinToString(" ") }
            return words(text).joinToString(" ").ifEmpty { text.trim().lowercase(Locale.ROOT) }
        }

        /**
         * What each element is, as text: with an id, its app, id and class (its
         * words may change), and only when others on screen have the same id also
         * its lasting words; without one its words, or its place in the tree.
         */
        fun identities(targets: List<Target>, pkg: String): List<String> {
            fun words(t: Target) = lasting(t.words ?: t.text)
            val steps = listOf<(Target) -> String>(
                { t -> when (t.source) {
                    LabelSource.OCR -> "ocr|${words(t)}"
                    LabelSource.SHAPE -> "shape|${t.x / 72}|${t.y / 72}"
                    LabelSource.TREE -> if (t.id != null) "${t.id}|${t.cls}" else "|${t.cls}|${t.kind}|" + words(t).ifEmpty { t.slot }
                } },
                { t -> words(t) }, { t -> lasting(t.context) }, { t -> (t.words ?: t.text).lowercase(Locale.ROOT).filter { !it.isDigit() } }, { t -> if (t.inList) "" else t.slot })
            val out = Array(targets.size) { "${targets[it].pkg.ifEmpty { pkg }}|" }
            var todo = targets.indices.toList()
            for (step in steps) {
                for (i in todo) out[i] += "|" + step(targets[i])
                todo = todo.groupBy { out[it] }.values.filter { it.size > 1 }.flatten()
                if (todo.isEmpty()) break
            }
            // Nothing tells them apart but their order.
            for (same in todo.groupBy { out[it] }.values) if (same.size > 1) same.sortedWith(compareBy({ targets[it].y }, { targets[it].x })).forEachIndexed { n, i -> out[i] += "|$n" }
            return out.toList()
        }

        /** The same words apart from numbers, a state or a detail: at least half of them shared. */
        fun alike(a: String, b: String): Boolean {
            fun words(s: String) = s.lowercase().split(Regex("[^\\p{L}]+")).filter { it.isNotEmpty() }.toSet()
            val x = words(a); val y = words(b)
            if (x.isEmpty() && y.isEmpty()) return true
            return (x intersect y).size * 2 >= maxOf(x.size, y.size) && (x intersect y).isNotEmpty()
        }
    }
}

/**
 * When the label cache may work: an agent read the screen within [ACTIVE_MS],
 * or a watch runs. Otherwise events only leave a mark that things changed.
 */
class LabelGate {
    private var lastUse = Long.MIN_VALUE
    private var watches = 0
    @Volatile private var activeUntil = Long.MIN_VALUE

    /** Everything may have changed since the last build. */
    @Volatile var dirty = true
        private set
    /** Events since the last build (diagnosis and the debounce). */
    @Volatile var lastEventAt = 0L
        private set
    @Volatile var dropped = 0L
        private set

    @Synchronized fun use(now: Long) { lastUse = now; activeUntil = now + ACTIVE_MS }
    @Synchronized fun watch(on: Boolean, now: Long) { watches = (watches + if (on) 1 else -1).coerceAtLeast(0); use(now) }
    val watching: Boolean get() = synchronized(this) { watches > 0 }
    fun active(now: Long) = watching || now < activeUntil
    /** Ms until it goes idle if nothing more is asked (null while watching). */
    @Synchronized fun idleIn(now: Long): Long? = if (watches > 0) null else (activeUntil - now).coerceAtLeast(0)

    /** One accessibility event; true when it is worth looking at (someone is reading). */
    fun event(now: Long): Boolean {
        dirty = true
        if (now >= activeUntil && watches == 0) { dropped++; return false }
        lastEventAt = now
        return true
    }
    fun built() { dirty = false }
    fun spoil() { dirty = true }

    companion object {
        const val ACTIVE_MS = 60_000L
        /** A watch rebuilds after this long without an event... */
        const val QUIET_MS = 100L
        /** ...at most this often, and at least this often while events keep coming. */
        const val MIN_BUILD_MS = 150L
        const val MAX_WAIT_MS = 600L

        const val LAUNCH_MS = 4_000L
        /** With no window to read (an app still opening), a read waits this long for one. */
        const val WINDOW_MS = 3_000L
        /** [hidden]: there is a window, but it can't be read: an app that hides its screen, or, just launched, one still opening. */
        fun windowWait(hidden: Boolean, launching: Boolean): Long = if (hidden && !launching) 500 else WINDOW_MS
        /** After `phone launch` [target] with [from] in front: [front] is still the old app, the new one is on its way. */
        fun opening(sinceLaunch: Long, from: String?, target: String?, front: String): Boolean =
            sinceLaunch in 0 until LAUNCH_MS && from != null && target != null && from != target && front == from

        /** Ms until a watch should rebuild (0: now), after a build at [builtAt] and events from [firstEvent] to [lastEvent]. */
        fun buildIn(now: Long, builtAt: Long, firstEvent: Long, lastEvent: Long): Long {
            val quiet = minOf(lastEvent + QUIET_MS, firstEvent + MAX_WAIT_MS)
            return (maxOf(quiet, builtAt + MIN_BUILD_MS) - now).coerceAtLeast(0)
        }
    }
}
