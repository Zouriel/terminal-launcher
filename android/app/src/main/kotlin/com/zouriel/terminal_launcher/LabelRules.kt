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
) {
    val state: String get() = listOfNotNull(
        checked?.let { if (kind == "switch") (if (it) "on" else "off") else if (it) "checked" else "unchecked" },
        "selected".takeIf { selected }, "focused".takeIf { focused }, "disabled".takeIf { !enabled },
    ).joinToString(",")
}

data class Label(val name: String, val target: Target)

/** Android-free rules for `phone screen labels`: which elements get a label, where to tap them, how they read. Unit-tested. */
object LabelRules {
    /** Smaller than this (px) on either side after clipping: not worth a label. */
    const val MIN_SIDE = 8
    /** A container this much of the screen (with things of its own inside) is not a target. */
    const val CONTAINER_SHARE = .6
    const val MAX_LABELS = 400
    const val TEXT_CHARS = 40
    const val MAX_LINES = 100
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
                 /** Boxes of everything the tree tells about (labels and words), for the gap finder. */ val known: List<Box>)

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
                context = contextOf[i].orEmpty(), slot = slots[i], behind = windows[node.window].behind)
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
                    shape = "text|${node.cls}|${node.id.orEmpty()}", key = node.key, node = i, slot = slots[i])
                for (j in i until end[i]) used += j
            }
        }

        val texts = LinkedHashSet<String>()
        val known = ArrayList<Box>()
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
        return Result(order(out).take(MAX_LABELS), texts.toList(), known)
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
    const val GAP_SHARE = .22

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

    /** Pressable things the tree gives no words or id for: a picture may tell. */
    fun unnamed(targets: List<Target>) = targets.filter { it.kind != "scroll" && it.text.isEmpty() && it.id == null }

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
        return listOfNotNull(t.kind, t.text.takeIf { it.isNotEmpty() }?.let { "\"${if (full) it else cut(it)}\"" },
            t.context.takeIf { it.isNotEmpty() }?.let { "(${cut(it, 24)})" },
            t.state.takeIf { it.isNotEmpty() }?.let { "[$it]" },
            "(${t.source.word})".takeIf { t.source != LabelSource.TREE },
            t.beside.takeIf { it.isNotEmpty() }?.let { "by \"${cut(it, 24)}\"" }).joinToString(" ")
    }

    fun line(l: Label, width: Int, height: Int, full: Boolean = false): String {
        val t = l.target
        return "${l.name.padEnd(2)}  ${brief(l, full)}  px ${t.x},${t.y}  grid ${gridOf(t.x, width)},${gridOf(t.y, height)}" +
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

    /** The labels as lines, at most [limit] of them, with a line between the parts. */
    fun listing(labels: List<Label>, width: Int, height: Int, full: Boolean = false, limit: Int = MAX_LINES): List<String> {
        val out = ArrayList<String>()
        var at = 0
        for (l in sorted(labels).take(limit)) {
            if (part(l) != at) { at = part(l); out += if (at == 1) BEHIND_LINE else PICTURE_LINE }
            out += line(l, width, height, full)
        }
        if (labels.size > limit) out += "(${labels.size - limit} more: --all)"
        return out
    }

    fun json(l: Label, width: Int, height: Int): Map<String, Any?> = l.target.let { t -> linkedMapOf(
        "label" to l.name, "kind" to t.kind, "text" to t.text, "id" to t.id, "source" to t.source.word, "beside" to t.beside.ifEmpty { null },
        "context" to t.context.ifEmpty { null }, "behind" to true.takeIf { t.behind },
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
        val old = before.associateBy { it.name }
        val new = after.associateBy { it.name }
        val still = all.mapTo(HashSet()) { it.name }
        return Diff(sorted(after.filter { it.name !in old }), before.filter { it.name !in new && it.name !in still },
            after.mapNotNull { a -> old[a.name]?.takeIf { it.target.text != a.target.text || it.target.state != a.target.state }?.let { it to a } })
    }

    /**
     * The diff as lines: `+ XK button "Download"  px ..`, `~ SD switch "Wi-Fi" [off] -> [on]`,
     * `- SD button "Send"`. [collapse]: many removed ones become one line of names.
     */
    fun diffLines(d: Diff, width: Int, height: Int, places: Boolean = true, collapse: Int = 6): List<String> {
        val out = ArrayList<String>()
        for (l in d.added) out += "+ " + if (places) line(l, width, height) else "${l.name} ${brief(l)}"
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
}

/**
 * Label names: Vimium-style home-row letters. A handful of elements get one
 * letter, more get two; no name begins with another. A name stays with its
 * element while it exists, and rests for [REST_MS] after it is gone (coming back
 * in time, the element gets it back) before anything else may have it.
 */
class LabelBook {
    private class Held(val name: String, var target: Target, var seenAt: Long, var live: Boolean)
    private val held = LinkedHashMap<String, Held>()

    /** Names for [targets] (one screen), at time [now]. */
    fun assign(targets: List<Target>, now: Long): List<Label> {
        val names = arrayOfNulls<Held>(targets.size)
        val open = held.values.toMutableSet()
        fun pass(match: (Target, Held) -> Double?) {
            val todo = targets.indices.filter { names[it] == null }
            if (todo.isEmpty() || open.isEmpty()) return
            val pairs = ArrayList<Triple<Double, Int, Held>>()
            for (i in todo) for (h in open) match(targets[i], h)?.let { pairs += Triple(it + if (h.live) 0.0 else 1e6, i, h) }
            for ((_, i, h) in pairs.sortedBy { it.first }) if (names[i] == null && h in open) { names[i] = h; open -= h }
        }
        fun away(a: Target, b: Target) = hypot((a.x - b.x).toDouble(), (a.y - b.y).toDouble())
        // The same element, wherever it is now.
        pass { t, h -> if (t.source == LabelSource.TREE && t.key != 0L && t.key == h.target.key && t.signature == h.target.signature) away(t, h.target) else null }
        pass { t, h -> if (t.source == LabelSource.TREE && t.signature == h.target.signature) away(t, h.target) else null }
        // The same node with the same words, now elsewhere in the tree (a panel opened beside it).
        pass { t, h -> if (h.live && t.source == LabelSource.TREE && t.key != 0L && t.key == h.target.key && t.kind == h.target.kind &&
            t.text.isNotEmpty() && t.text == h.target.text) away(t, h.target) else null }
        // The same element with other words (Play -> Pause, a counter); a list row reused for another item is not.
        pass { t, h -> if (h.live && t.source == LabelSource.TREE && t.shape == h.target.shape && t.key != 0L && t.key == h.target.key &&
            t.box.iou(h.target.box) > .5 && (!t.inList || alike(t.text, h.target.text))) away(t, h.target) else null }
        // The same place in the tree of the same screen (most of the rest is where it was), or the same id: a status line, a counter.
        val live = held.values.filter { it.live && it.target.source == LabelSource.TREE }
        val sameScreen = live.isNotEmpty() && live.count { it !in open } * 2 >= live.size
        val ids = targets.filter { it.id != null }.groupingBy { it.id }.eachCount()
        fun sameSpot(t: Target, h: Target) = t.source == LabelSource.TREE && h.source == LabelSource.TREE && t.shape == h.shape && t.box.iou(h.box) > .5 &&
            (t.slot.isNotEmpty() && t.slot == h.slot || t.id != null && ids[t.id] == 1)
        pass { t, h -> if (h.live && sameScreen && sameSpot(t, h.target) && (!t.inList || alike(t.text, h.target.text))) away(t, h.target) else null }
        // The same after another app was in front: also nearly the same words, as nothing else tells the screens apart.
        pass { t, h -> if (!h.live && t.text.isNotEmpty() && sameSpot(t, h.target) && alike(t.text, h.target.text)) away(t, h.target) else null }
        // Made again in place with a detail changed (the screen was redrawn: a theme or language switch).
        pass { t, h -> if (h.live && t.source == LabelSource.TREE && t.shape == h.target.shape && t.text.isNotEmpty() && t.box.iou(h.target.box) > .8 &&
            alike(t.text, h.target.text)) away(t, h.target) else null }
        // Read off the picture: the same words nearly, or a shape in the same place.
        pass { t, h -> if (t.source == LabelSource.OCR && h.target.source == LabelSource.OCR && t.signature == h.target.signature) away(t, h.target) else null }
        pass { t, h -> if (t.source != LabelSource.TREE && t.source == h.target.source && (t.box.iou(h.target.box) > .3) &&
            (t.source == LabelSource.SHAPE || alike(t.text, h.target.text))) away(t, h.target) else null }

        for (h in held.values) h.live = false
        for (i in targets.indices) names[i]?.let { it.target = targets[i]; it.seenAt = now; it.live = true }
        held.values.removeAll { !it.live && now - it.seenAt >= REST_MS }
        val fresh = targets.indices.filter { names[it] == null }
        if (fresh.isNotEmpty()) {
            val few = held.size + fresh.size <= FEW
            for (i in fresh) {
                val name = free(few) ?: continue
                names[i] = Held(name, targets[i], now, true).also { held[name] = it }
            }
        }
        return targets.indices.mapNotNull { i -> names[i]?.let { Label(it.name, targets[i]) } }
    }

    private fun free(few: Boolean): String? {
        fun taken(first: Char) = held.keys.any { it[0] == first }
        if (few) for (c in SINGLES) if (!taken(c)) return c.toString()
        for (a in LETTERS) {
            if (a.toString() in held) continue
            for (b in LETTERS) "$a$b".let { if (it !in held) return it }
        }
        // Everything is taken: the name that has rested longest.
        val rested = held.values.filter { !it.live && it.name.length == 2 }.minByOrNull { it.seenAt } ?: return null
        held -= rested.name
        return rested.name
    }

    /** A name given out before (its element may be gone); null: never heard of, or forgotten. */
    fun known(name: String): Target? = held[name]?.target

    fun clear() = held.clear()

    companion object {
        const val LETTERS = "ASDFJKLGHQWERTYUIOPZXCVBNM"
        /** One-letter names: the home row without A (a word). */
        const val SINGLES = "SDFJKLGH"
        const val FEW = SINGLES.length
        const val REST_MS = 45_000L
        private val NAME = Regex("[A-Za-z]{1,2}")
        fun looksLikeName(s: String) = NAME.matches(s)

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
