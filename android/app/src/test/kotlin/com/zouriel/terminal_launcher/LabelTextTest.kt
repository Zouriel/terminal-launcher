package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The text among the labels, labels by name, the same code at every visit, videos. */
class LabelTextTest {
    @Test fun whatDarkensTheScreenIsNotReadOffThePicture() {
        val screen = 1080L * 2400
        fun big(id: String?) = Target("item", "", Box(0, 0, 1080, 2400), 540, 1200, id)
        assertEquals(listOf("board"), LabelRules.unnamed(listOf(big("scrim_behind"), big("board")), screen).map { it.id })
        assertEquals("no id: it may be anything", 1, LabelRules.unnamed(listOf(big(null)), screen).size)
    }

    private val w = 1080
    private val h = 2400
    private val app = listOf(TreeWindow(listOf(Box(0, 0, w, h)), pkg = "chat.app"))
    private fun node(parent: Int, l: Int, t: Int, r: Int, b: Int, text: String? = null, desc: String? = null, cls: String = "android.view.View", id: String? = null,
                     click: Boolean = false, scroll: Boolean = false, edit: Boolean = false, role: String? = null, busy: Boolean = false, password: Boolean = false, long: Boolean = false) =
        TreeNode(parent, 0, Box(l, t, r, b), cls, id, text, desc, role = role, clickable = click, scrollable = scroll, editable = edit, busy = busy, password = password, longClickable = long)
    private val root = node(-1, 0, 0, w, h, cls = "android.widget.FrameLayout")

    private class Read(val result: LabelRules.Result, val labels: List<Label>)
    private fun read(vararg n: TreeNode, windows: List<TreeWindow> = app, book: LabelBook = LabelBook()) =
        LabelRules.targets(n.toList(), windows, w, h).let { Read(it, book.assign(it.targets, "chat.app")) }
    private fun Read.lines(full: Boolean = false, limit: Int = LabelRules.MAX_TEXT_LINES): List<String> {
        val shown = if (full) labels else LabelRules.compact(labels)
        return LabelRules.listing(shown, w, h, full, text = LabelRules.reading(result.words, labels, shown, w, full), textLimit = limit)
            .map { it.replace(Regex("^[A-Z]{2}  "), "").substringBefore("  px") }
    }

    // ------------------------------------------------------------ text

    @Test fun aConversationIsReadInOrderBetweenItsLabels() {
        val lines = read(root, node(0, 0, 100, 900, 200, text = "Sam"),
            node(0, 30, 300, 600, 380, text = "are you coming tonight?"), node(0, 30, 385, 160, 420, text = "2:14 PM"),
            node(0, 500, 500, 1050, 580, text = "yes, leaving at six"), node(0, 900, 585, 1050, 620, text = "2:15 PM"),
            node(0, 0, 2200, 900, 2300, desc = "Send a chat", edit = true), node(0, 900, 2200, 1080, 2300, text = "Send", click = true, cls = "Button")).lines()
        assertEquals(listOf("│ Sam", "│ are you coming tonight?  2:14 PM", "│ (right) yes, leaving at six  2:15 PM", "input \"Send a chat\"", "button \"Send\""), lines)
    }

    @Test fun textStandsUnderTheLabelItIsInOnlyWhenThatDoesNotSayIt() {
        val long = "bring the blue folder and the spare keys, Nora needs both of them before the meeting"
        val lines = read(root, node(0, 0, 300, 1080, 500, click = true), node(1, 60, 310, 600, 360, text = "Sam"), node(1, 60, 370, 1000, 420, text = long), node(1, 800, 310, 1000, 360, text = "2:14 PM"),
            node(0, 0, 600, 1080, 700, click = true), node(5, 60, 610, 600, 660, text = "Nora")).lines()
        assertEquals(4, lines.size)
        assertTrue(lines[0].startsWith("item \"Sam · bring the blue"))
        assertEquals(listOf("    │ Sam  2:14 PM", "    │ $long", "item \"Nora\""), lines.drop(1))
    }

    @Test fun aNodeAndItsParentSayItOnce() {
        val lines = read(root, node(0, 0, 100, 1000, 300, desc = "Sam, are you coming?"), node(1, 10, 110, 900, 200, text = "are you coming?"),
            node(0, 0, 400, 900, 480, text = "ok"), node(0, 0, 600, 900, 680, text = "ok"), node(0, 0, 700, 900, 780, text = "hunter2", password = true)).lines()
        assertEquals(listOf("│ Sam, are you coming?", "│ ok", "│ ok"), lines)
    }

    @Test fun aLongPassageHiddenFromTheLabelsIsStillRead() {
        val s = (1..40).joinToString(" ") { "word$it" }
        val r = read(root, node(0, 0, 100, 1000, 400, text = s, long = true))
        assertTrue(r.lines().all { it.startsWith("│ ") && it.length <= LabelRules.LINE_CHARS + 2 })
        assertEquals(s, r.lines().joinToString(" ") { it.removePrefix("│ ") })
        val longer = read(root, node(0, 0, 100, 1000, 400, text = "$s $s $s", long = true)).lines()
        assertEquals(LabelRules.PASSAGE_LINES, longer.size)
        assertTrue(longer.last().endsWith("…"))
    }

    @Test fun textIsCappedAndSaysSo() {
        val r = read(root, *(0 until 70).map { node(0, 0, it * 30, 900, it * 30 + 20, text = "line number ${('a' + it / 26)}${('a' + it % 26)}") }.toTypedArray())
        val lines = r.lines()
        assertEquals(LabelRules.MAX_TEXT_LINES + 1, lines.size)
        assertEquals("(10 more lines of text: --all)", lines.last())
        assertEquals(70, r.lines(limit = Int.MAX_VALUE).size)
    }

    @Test fun textReadOffADrawnChatIsTextNotButtons() {
        fun s(t: String, y: Int, x: Int = 60) = LabelRules.Seen(t, Box(x, y, x + 18 * t.length, y + 40))
        assertTrue(LabelRules.isProse(listOf(s("are you coming tonight?", 0), s("2:14 PM", 50), s("yes, leaving work at six", 200), s("ok", 300))))
        assertFalse(LabelRules.isProse(listOf(s("Start game", 0), s("Add ten", 100), s("Score 20", 200))))
        assertFalse(LabelRules.isProse(listOf(s("a rather long line of words", 0))))
        assertEquals(listOf("great. bring the blue folder and the spare keys", "2:16 PM", "ok"),
            LabelRules.paragraphs(listOf(s("great. bring the blue folder and", 0), s("the spare keys", 60), s("2:16 PM", 110), s("ok", 300))).map { it.text })
        val line = LabelRules.reading(listOf(Words("are you coming?", Box(60, 0, 400, 40), ocr = true)), emptyList(), emptyList(), w)
        assertEquals(listOf("│ (ocr) are you coming?"), LabelRules.listing(emptyList(), w, h, text = line))
    }

    @Test fun onlyNewTextIsNewsAndAClockIsNot() {
        fun t(s: String, y: Int = 0) = LabelRules.TextLine(s, null, y)
        assertEquals(listOf("see you"), LabelRules.newText(listOf(t("hi"), t("0:41 left")), listOf(t("hi"), t("0:42 left"), t("see you"))).map { it.text })
        assertEquals("after a tap a counter is", listOf("1,205 likes"), LabelRules.newText(listOf(t("1,204 likes")), listOf(t("1,205 likes")), counters = true).map { it.text })
        assertEquals(listOf("ok"), LabelRules.newText(listOf(t("ok")), listOf(t("ok"), t("ok", 90))).map { it.text })
        val d = LabelRules.Diff(emptyList(), emptyList(), emptyList())
        assertEquals(listOf("+ │ see you"), LabelRules.diffLines(d, w, h, text = listOf(t("see you").copy(label = "XK"))))
    }

    // ------------------------------------------------------------ names

    private fun l(name: String, text: String, kind: String = "item", context: String = "", desc: String = "", behind: Boolean = false, source: LabelSource = LabelSource.TREE, enabled: Boolean = true) =
        Label(name, Target(kind, text, Box(0, 0, 10, 10), 5, 5, context = context, desc = desc, behind = behind, source = source, enabled = enabled))
    private fun List<Label>.by(wanted: String, verb: String = "tap") = LabelRules.named(wanted, this, verb).map { it.name }

    @Test fun aNameIsMatchedExactlyThenByItsStartThenAnywhereThenByWords() {
        val all = listOf(l("XA", "Message, 5 unread messages", "tab"), l("XB", "Messages"), l("XC", "New message", "button"), l("XD", "Chats", "scroll"))
        assertEquals(listOf("XA"), all.by("Message, 5 unread messages"))
        assertEquals(listOf("XB"), all.by("messages"))
        assertEquals(listOf("XA", "XB"), all.by("mess"))
        assertEquals(listOf("XC"), all.by("w mess"))
        assertEquals(listOf("XA"), all.by("unread message"))
        assertEquals(listOf("XA"), all.by("unread 5"))
        assertEquals(emptyList<String>(), all.by("chats"))
        assertEquals(listOf("XD"), all.by("chats", "scroll"))
        assertEquals(emptyList<String>(), all.by(" "))
        // As the list prints it, cut off or with its kind.
        assertEquals(listOf("XA"), all.by("Message, 5 unr…"))
        assertEquals(listOf("XC"), all.by("button \"New message\""))
    }

    @Test fun twinsAreAmbiguousUnlessTheirHeadingIsNamed() {
        val all = listOf(l("XA", "Make larger", context = "Font size"), l("XB", "Make larger", context = "Display size"), l("XC", "Font size"))
        assertEquals(listOf("XA", "XB"), all.by("Make larger"))
        assertEquals(listOf("XA"), all.by("make larger (font size)"))
        assertEquals(listOf("XB"), all.by("display larger"))
    }

    @Test fun whatIsInFrontAndUsableAnswersFirst() {
        val all = listOf(l("XA", "OK", behind = true), l("XB", "OK, got it", "button"), l("XC", "Search", "button"), l("XD", "Search", "input"), l("XE", "Next", enabled = false), l("XF", "Next", source = LabelSource.OCR), l("XG", "Play", desc = "Play the video"))
        assertEquals(listOf("XB"), all.by("ok"))
        assertEquals(listOf("XD"), all.by("search", "type"))
        assertEquals(listOf("XC", "XD"), all.by("search"))
        assertEquals(listOf("XF"), all.by("next"))
        assertEquals(listOf("XE"), all.filter { it.name != "XF" }.by("next"))
        assertEquals(listOf("XG"), all.by("play the video"))
    }

    @Test fun argumentsAreACodeANameOrTheOldForm() {
        val known = { n: String -> n == "XD" }
        fun a(vararg s: String, field: Boolean = false) = LabelArgs.action(s.toList(), known) { field }
        assertEquals("Message, 5 unread messages", a("tap", "Message, 5 unread messages")!!.label)
        assertEquals("Go back", a("tap", "Go", "back")!!.label)
        assertNull(a("tap", "Message, 5 unread")!!.code)
        assertEquals("5", a("tap", "5")!!.label)
        assertNull(a("tap", "10", "20"))
        assertEquals(10 to 20, a("tap", "10", "20", "--until-text", "Done")!!.point)
        assertEquals("Chat list" to "down", a("scroll", "Chat", "list", "down")!!.let { it.label to it.text })
        val t = a("type", "Send a chat", "hi", "--enter", "--until-gone", "Sending", "--timeout", "4")!!
        assertEquals(LabelArgs.Action("type", "Send a chat", "hi", enter = true, untilGone = "Sending", timeoutMs = 4000), t)
        assertEquals("Message", a("type", "Message", "hi there")!!.label)
        // Two plain words: only when a field is called that.
        assertNull(a("type", "hello", "world"))
        assertEquals("Message", a("type", "Message", "hi", field = true)!!.label)
        assertNull(a("type", "one", "two", "three"))
    }

    // ------------------------------------------------------------ codes

    private fun el(text: String, id: String? = null, y: Int = 0, cls: String = "Button", slot: String = "0/$y", kind: String = "button", pkg: String = "chat.app") =
        Target(kind, text, Box(0, y, 100, y + 90), 50, y + 45, id, signature = "$cls|$id|$text", shape = "$cls|$id", cls = cls, slot = slot, pkg = pkg)

    @Test fun anElementHasTheSameCodeInAnyBookAndAnyCompany() {
        val send = el("Send", "send_btn"); val back = el("Back", y = 100)
        val a = LabelBook().assign(listOf(send, back))
        val b = LabelBook().assign(listOf(el("Search", "search", 300), back.copy(slot = "0/7"), send.copy(x = 900)))
        assertEquals(a.map { it.name }, listOf(b[2].name, b[1].name))
        // Another app's is another element.
        assertNotEquals(a[0].name, LabelBook().assign(listOf(send.copy(pkg = "other.app")))[0].name)
    }

    @Test fun countsAndTimesDoNotChangeIt() {
        fun code(vararg t: Target) = LabelBook().assign(t.toList())[0].name
        assertEquals(code(el("Message, 5 unread messages", "tab")), code(el("Message", "tab")))
        assertEquals(code(el("Anything", "status")), code(el("Something else", "status")))
        assertEquals(code(el("Message, 5 unread messages")), code(el("Message, 12 unread messages")))
        // Rows share an id: who it is about tells them apart, not the last message or its time.
        val row = { name: String, last: String, y: Int -> el("$name · $last", "row", y) }
        assertEquals(code(row("Sam", "see you · 2:14 PM", 0), row("Nora", "ok · 1:00 PM", 100)), code(row("Sam", "bring the keys · now · 3 new", 200), row("Nora", "ok · 1:00 PM", 0)))
        assertNotEquals(code(el("Save")), code(el("Delete")))
        // Without words or id: its place in the tree.
        assertEquals(code(el("", y = 5)), code(el("", y = 5)))
        assertNotEquals(code(el("", y = 5)), code(el("", y = 6)))
    }

    @Test fun twoThatComeOutTheSameTakeTheNextFreeOneAndKeepIt() {
        // Find two ids with the same first choice.
        val byHome = HashMap<Int, MutableList<Target>>()
        var i = 0
        while (byHome.values.none { it.size > 1 }) { val t = el("x", "id${i++}"); byHome.getOrPut(LabelBook.home(LabelBook.hash(LabelBook.identities(listOf(t), "")[0]))) { mutableListOf() } += t }
        val (a, b) = byHome.values.first { it.size > 1 }
        val kept = HashMap<Long, Int>()
        val book = LabelBook { id, at -> kept[id] = at }
        val both = book.assign(listOf(a, b)).map { it.name }
        assertEquals(2, both.toSet().size)
        assertEquals(both.reversed(), LabelBook().assign(listOf(b, a)).map { it.name })      // whatever the order
        assertEquals(1, kept.size)
        assertEquals((LabelBook.CODES.indexOf(LabelBook.CODES[LabelBook.home(LabelBook.hash(LabelBook.identities(listOf(a), "")[0]))]) + 1) % LabelBook.CODES.size, kept.values.single())
        // Alone on another visit, also after a restart, each still has its own.
        book.assign(listOf(el("Other", "other")))
        for (books in listOf(book, LabelBook().apply { recall(kept) })) {
            assertEquals(both[1], books.assign(listOf(b))[0].name); books.assign(listOf(el("Other", "other")))
            assertEquals(both[0], books.assign(listOf(a))[0].name); books.assign(listOf(el("Other", "other")))
        }
    }

    // ------------------------------------------------------------ video

    @Test fun aVideoIsALabelWithItsCaptionUnderIt() {
        val r = read(root, node(0, 0, 0, w, h, desc = "Reel by coastwalker", cls = "android.view.View", role = "video", click = true),
            node(0, 900, 1500, 1040, 1640, desc = "Like", click = true, cls = "Button"), node(0, 900, 1700, 1040, 1840, desc = "Share", click = true, cls = "Button"),
            node(0, 40, 2000, 800, 2060, text = "Low tide at the pier"), node(0, 900, 1650, 1040, 1690, text = "1,204 likes"))
        val v = r.labels.single { it.target.kind == "video" }.target
        assertEquals("Reel by coastwalker" to true, v.text to v.surface)
        assertEquals(540 to 1200, v.x to v.y)
        assertTrue(LabelRules.line(Label("VD", v.copy(playing = true)), w, h).startsWith("VD  video \"Reel by coastwalker\" [playing] (tap middle pauses/plays)  px 540,1200"))
        assertEquals(listOf("video \"Reel by coastwalker\" (tap middle pauses/plays)", "    │ 1,204 likes", "    │ Low tide at the pier"), r.lines().take(3))
        // Nothing to read off a video that has its own buttons.
        assertTrue(LabelRules.gaps(r.result.known, w, h).isEmpty())
    }

    @Test fun surfacesAreVideosUnlessAWholeAppIsDrawnOnThem() {
        fun kinds(vararg n: TreeNode, pkg: String = "chat.app") = LabelRules.targets(n.toList(), listOf(app[0].copy(pkg = pkg)), w, h).targets.map { it.kind to it.text }
        assertEquals(listOf("video" to "camera preview"), kinds(root, node(0, 0, 200, w, 1900, cls = "android.view.TextureView", id = "preview_content"), pkg = "com.android.camera2"))
        assertEquals(listOf("video" to "top of the screen"), kinds(root, node(0, 0, 100, w, 700, cls = "android.view.SurfaceView")))
        // The surface a browser draws its page on.
        assertEquals(emptyList<Any>(), kinds(root, node(0, 0, 0, w, h, cls = "android.view.SurfaceView"), node(0, 0, 200, w, h, cls = "android.webkit.WebView")))
        assertEquals(emptyList<Any>(), kinds(root, node(0, 0, 0, w, h, cls = "android.view.SurfaceView", id = "map_surface")))
        assertEquals(emptyList<Any>(), kinds(root, node(0, 0, 0, 100, 100, cls = "android.view.SurfaceView")))
        assertEquals(listOf("button" to "Video call"), kinds(root, node(0, 0, 0, 200, 200, desc = "Video call", cls = "Button", click = true)))
        // Only its id sounds like one: a label, but not sure enough to be ignored when settling.
        assertEquals(false, LabelRules.videoSurface(node(-1, 0, 0, w, h, id = "clips_viewer"), 1.0))
        assertEquals(true, LabelRules.videoSurface(node(-1, 0, 0, w, h, id = "clips_video"), 1.0, leaf = true))
        assertNull(LabelRules.videoSurface(node(-1, 0, 0, w, h, id = "preview_background"), 1.0, leaf = true, pkg = "com.android.settings"))
        assertEquals(true, LabelRules.videoSurface(node(-1, 0, 0, w, h, id = "preview_content"), 1.0, leaf = true, pkg = "com.android.camera2"))
        assertEquals(true, LabelRules.videoSurface(node(-1, 0, 0, w, h, desc = "Reel by someone"), 1.0))
        assertNull(LabelRules.videoSurface(node(-1, 0, 0, w, h, id = "chat_list"), 1.0))
    }

    @Test fun whatSaysItIsLoadingIsNoticed() {
        assertEquals("\"Loading comments…\"", LabelRules.targets(listOf(root, node(0, 0, 0, 500, 60, text = "Loading comments…")), app, w, h).busy)
        assertEquals("a spinner", LabelRules.targets(listOf(root, node(0, 0, 0, 90, 90, cls = "android.widget.ProgressBar", busy = true)), app, w, h).busy)
        assertNull(LabelRules.targets(listOf(root, node(0, 0, 0, 900, 60, text = "Loading docks are closed on Sunday this week")), app, w, h).busy)
    }
}
