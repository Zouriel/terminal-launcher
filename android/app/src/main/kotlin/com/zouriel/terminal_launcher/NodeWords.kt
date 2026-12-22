package com.zouriel.terminal_launcher

import java.util.Locale

/**
 * What an app's accessibility words are worth (no Android types, unit-tested):
 * internal names that aren't for reading, pictures of people, a mail row's
 * initials, and the rows whose tap uses something up.
 */
object NodeWords {
    private val SNAKE = Regex("[a-z][a-z0-9]*(_[a-z0-9]+)+")
    /** Last parts no visible text has: an id. People's names on social apps look like `nora_field`, so the rest must say it is a part of a layout. */
    private val LAYOUT = setOf("container", "layout", "wrapper", "recycler", "fragment", "viewgroup", "viewholder")
    private val PARTS = LAYOUT + setOf("view", "icon", "button", "btn", "text", "image", "img", "row", "item", "list", "header", "footer", "root", "title", "subtitle", "bar", "toolbar",
        "tab", "card", "cell", "badge", "thumbnail", "thumb", "frame", "holder", "group", "section", "overlay", "avatar", "photo", "picture", "pic", "background", "divider", "spacer", "label", "content", "widget")
    /** Android's numbers for an app's own resources (0x7f......), said by mistake. */
    private val RESOURCE = Regex("^213[0-3]\\d{6}(?!\\d)[\\s:,·|-]*")
    private val NUMBER = Regex("\\d{7,}")
    private val CAMEL = Regex("[a-z]{3,}([A-Z][a-z]+)+\\d*")
    private val INITIALS = Regex("\\p{Lu}{1,2}")

    /** `feed_item_container`: the name of a part of the app, not words. [seen]: it is shown as text (then only what can't be a user's name). */
    fun idLike(s: String, id: String? = null, seen: Boolean = false): Boolean = SNAKE.matches(s) &&
        (s == id || s.startsWith("feed_") && !seen || s.substringAfterLast('_') in if (seen) LAYOUT else PARTS)

    /** `primaryCta`: what the app calls a button inside. "iPhone" and "macOS" are words. */
    fun internal(s: String) = CAMEL.matches(s)

    /** The letters in a round picture ("MI" for Mia Irving). */
    fun initials(s: String) = INITIALS.matches(s)

    /** [s] without what isn't meant to be read; null: nothing is left. Long numbers shown as text (a code, a phone number) stay. */
    fun readable(s: String?, id: String?, seen: Boolean): String? {
        val t = s?.trim() ?: return null
        if (idLike(t, id, seen) || !seen && NUMBER.matches(t)) return null
        return if (RESOURCE.containsMatchIn(t)) t.replaceFirst(RESOURCE, "").ifBlank { null } else s
    }

    fun readable(n: TreeNode): TreeNode {
        if (n.editable || n.password || n.text == null && n.desc == null) return n
        val text = readable(n.text, n.id, true); val desc = readable(n.desc, n.id, false)
        return if (text == n.text && desc == n.desc) n else n.copy(text = text, desc = desc)
    }

    // ------------------------------------------------- pictures of people

    private val AVATAR_ID = Regex("avatar|(^|_)(contact_(image|photo|picture)|(profile|user|sender)_(image|photo|picture|pic)|facepile)(_|$)", RegexOption.IGNORE_CASE)
    private val AVATAR_WORDS = Regex("(^|\\s)(picture|avatar|profile (photo|pic|image))$|^(profile (picture|photo)|avatar|picture) of\\s", RegexOption.IGNORE_CASE)
    private val DOING = Regex("^(take|add|change|edit|choose|remove|select|open|set|upload|new|send|share|delete|view|save|pick|your|no)\\b", RegexOption.IGNORE_CASE)
    private val ASKED = Regex("^(?:the )?(?:profile )?(?:picture|photo|avatar) of (.+)$|^avatar [(\"]+(.+?)[)\"]+$|^(.+?)(?:['’]s)?(?: profile)? (?:picture|photo|avatar)$", RegexOption.IGNORE_CASE)

    fun avatarId(s: String?) = s != null && AVATAR_ID.containsMatchIn(s)
    /** Is [n] somebody's picture? By its id, by an id said as its words, or by its description. */
    fun avatar(n: TreeNode): Boolean = !n.editable && !n.scrollable && !n.checkable && !(n.cls.endsWith("Button") && !n.cls.endsWith("ImageButton")) && (avatarId(n.id) || namedAsAvatar(n) ||
        n.desc?.trim()?.let { AVATAR_WORDS.containsMatchIn(it) && !DOING.containsMatchIn(it) } == true)
    /** Snapchat says `avatar_container` aloud. */
    fun namedAsAvatar(n: TreeNode) = listOf(n.text, n.desc).any { s -> s != null && idLike(s.trim(), n.id) && avatarId(s) }

    /** Whose picture is asked for ("Nora's profile picture", "avatar (Nora)"): nora; null: no picture is. */
    fun personAsked(wanted: String): String? = ASKED.find(wanted.trim())?.groupValues?.drop(1)?.firstOrNull { it.isNotEmpty() }?.lowercase(Locale.ROOT)?.trim()

    // -------------------------------------------------------------- snaps

    private val SNAP = Regex("\\b(received|new snaps?|snaps?|tap to view)\\b", RegexOption.IGNORE_CASE)
    private val SNAP_SURE = Regex("\\b(received|new snaps?|tap to view)\\b", RegexOption.IGNORE_CASE)
    const val SNAP_REFUSED = "this row opens a received snap; use --force or open the chat via its name in the chat search"

    /**
     * Would a tap on a row saying [says] open a received snap (which can be seen
     * once)? [marked]: the app says it is a button, so "Snap" alone may be one that makes a new one.
     */
    fun opensSnap(pkg: String, says: String, marked: Boolean = false) = pkg == "com.snapchat.android" && (if (marked) SNAP_SURE else SNAP).containsMatchIn(says)
}

/**
 * Parts of a window hidden by a part drawn over them (a chat opened over the
 * inbox): Android calls both visible. The tree can't tell a panel from a
 * see-through layer, so the picture decides: is what should be under it to be
 * read there? Unit-tested.
 */
object Covered {
    /** What covers something is at least this much of the screen; smaller ones are badges and buttons. */
    const val MIN_SHARE = .2
    const val COVERS = .9

    /**
     * [over] is drawn after its sibling [under] and lies over [nodes] of it.
     * [told]: those of them with text one would see. [clashes]: how many of
     * these have words or buttons of [over] in the same place.
     */
    class Cover(val under: Int, val over: Int, val nodes: List<Int>, val told: List<Int>, val said: List<Int>, val clashes: Int)

    enum class Verdict { HIDDEN, THROUGH, UNSURE }
    /** [seen]: the nodes of [Cover.told] that can be read in the picture. */
    class Judged(val verdict: Verdict, val seen: Set<Int> = emptySet())

    private fun plain(s: String) = s.lowercase(Locale.ROOT).filter { it.isLetterOrDigit() }

    fun find(nodes: List<TreeNode>, windows: List<TreeWindow>, width: Int, height: Int): List<Cover> {
        val n = nodes.size
        val screen = width.toLong() * height
        val box = LabelRules.clipped(nodes, width, height)
        val end = LabelRules.ends(nodes)
        fun shown(i: Int) = nodes[i].visible && box[i].width >= LabelRules.MIN_SIDE && box[i].height >= LabelRules.MIN_SIDE && windows[nodes[i].window].let { it.listed && !it.ignored }
        fun words(i: Int) = !(nodes[i].text ?: nodes[i].desc).isNullOrBlank()
        fun press(i: Int) = nodes[i].let { it.clickable || it.longClickable || it.editable || it.checkable }
        val out = ArrayList<Cover>()
        val children = HashMap<Int, MutableList<Int>>()
        for (i in 0 until n) if (nodes[i].parent >= 0 && !nodes[i].web) children.getOrPut(nodes[i].parent) { ArrayList() } += i
        for (all in children.values) for (at in 1 until all.size) {
            val b = all[at]
            if (!nodes[b].visible || box[b].area < MIN_SHARE * screen) continue
            val own = (b until end[b]).filter { shown(it) && (words(it) || press(it)) && box[it].area < .5 * box[b].area }
            if (own.size < 2) continue
            for (a in all.subList(0, at)) {
                if (box[a].overlap(box[b]) == 0L) continue
                val nodesUnder = (a until end[a]).filter { shown(it) && (words(it) || press(it) || nodes[it].scrollable) && box[it].overlap(box[b]) >= COVERS * box[it].area }
                val told = nodesUnder.filter { !nodes[it].text.isNullOrBlank() && !nodes[it].password && box[it].area < .3 * screen }
                if (told.isEmpty()) continue
                out += Cover(a, b, nodesUnder, told, own.filter { !nodes[it].text.isNullOrBlank() }, told.count { x -> own.any { box[it].overlap(box[x]) >= .25 * box[x].area } })
            }
        }
        return out
    }

    /** Is the text of a node at [at] among what was read there? */
    private fun readThere(text: String, at: Box, seen: List<LabelRules.Seen>): Boolean {
        val want = plain(text)
        val room = Box(at.left - at.height / 2, at.top - at.height / 3, at.right + at.height / 2, at.bottom + at.height / 3)
        return seen.any { s -> room.has(s.box.cx, s.box.cy) && plain(s.text).let { p -> p.length >= 3 && (p in want || want in p) || LabelBook.alike(s.text, text) && s.text.any { it.isLetter() } } }
    }

    /** [read]: the text in the picture; null: there is none, only the tree can tell. */
    fun judge(c: Cover, nodes: List<TreeNode>, read: List<LabelRules.Seen>?): Judged {
        // Two texts in one place can't both be seen: the later drawn one is.
        val byTree = if (c.clashes >= 2 && c.clashes * 3 >= c.told.size) Verdict.HIDDEN else Verdict.UNSURE
        if (read == null) return Judged(byTree)
        // The recognizer reads Latin letters.
        val tested = c.told.filter { i -> nodes[i].text!!.count { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' } >= 3 }
        if (tested.isEmpty() || read.isEmpty()) return Judged(byTree)
        // What the upper part says itself there ("Audio" in a drawer over a chip "Audio") tells nothing about the lower one.
        val left = read.filter { s -> c.said.none { readThere(nodes[it].text!!, nodes[it].box, listOf(s)) } }
        val seen = tested.filterTo(HashSet()) { readThere(nodes[it].text!!, nodes[it].box, left) }
        val over = c.said.any { readThere(nodes[it].text!!, nodes[it].box, read) }
        return when {
            seen.size * 2 >= tested.size -> Judged(Verdict.THROUGH, seen)
            seen.size * 5 <= tested.size && (over || c.clashes >= 2) && (tested.size >= 2 || c.clashes >= 1) -> Judged(Verdict.HIDDEN)
            else -> Judged(Verdict.UNSURE, seen)
        }
    }
}
