package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which elements get a label, where it says to tap, and how names live. */
class LabelRulesTest {
    private val w = 1080
    private val h = 2400
    private val app = listOf(TreeWindow(listOf(Box(0, 0, w, h))))

    private fun node(parent: Int, l: Int, t: Int, r: Int, b: Int, text: String? = null, desc: String? = null, cls: String = "android.view.View",
                     id: String? = null, click: Boolean = false, key: Long = 0, window: Int = 0, check: Boolean = false, on: Boolean = false,
                     scroll: Boolean = false, edit: Boolean = false, visible: Boolean = true, web: Boolean = false, long: Boolean = false, password: Boolean = false) =
        TreeNode(parent, window, Box(l, t, r, b), cls, id, text, desc, key = key, visible = visible, clickable = click, longClickable = long,
            editable = edit, checkable = check, checked = on, scrollable = scroll, web = web, password = password)

    private val root = node(-1, 0, 0, w, h, cls = "android.widget.FrameLayout")
    private fun targets(vararg n: TreeNode, windows: List<TreeWindow> = app) = LabelRules.targets(n.toList(), windows, w, h).targets

    // ------------------------------------------------------------ what

    @Test fun aRowTakesItsWordsAndItsSwitchState() {
        val t = targets(root,
            node(0, 0, 300, 1080, 500, click = true),
            node(1, 60, 330, 600, 390, text = "Dark theme"),
            node(1, 60, 400, 600, 450, text = "Will never turn on"),
            node(1, 900, 350, 1020, 450, cls = "android.widget.Switch", check = true, on = true))
        assertEquals(1, t.size)
        assertEquals("switch", t[0].kind)
        assertEquals("Dark theme · Will never turn on", t[0].text)
        assertEquals(true, t[0].checked)
        assertEquals("on", t[0].state)
        assertEquals(540 to 400, t[0].x to t[0].y)
    }

    @Test fun wordsMergedTwiceAreSaidOnce() {
        val t = targets(root, node(0, 0, 0, 90, 90, desc = "tab\ntab", click = true), node(0, 100, 0, 190, 90, desc = "Photo\ntake one", click = true))
        assertEquals(listOf("tab", "Photo take one"), t.map { it.text })
    }

    @Test fun aSwitchPressedByItselfIsItsOwnLabelNamedByItsRow() {
        val t = targets(root,
            node(0, 0, 300, 1080, 500, click = true),
            node(1, 60, 330, 600, 390, text = "Wi-Fi"),
            node(1, 900, 350, 1020, 450, cls = "android.widget.Switch", check = true, click = true))
        assertEquals(listOf("item" to "Wi-Fi", "switch" to "Wi-Fi"), t.map { it.kind to it.text })
        assertEquals(960 to 400, t[1].x to t[1].y)
    }

    @Test fun aWrapperAroundOneButtonIsOneLabel() {
        val same = targets(root, node(0, 100, 100, 300, 200, click = true), node(1, 100, 100, 300, 200, text = "Send", cls = "android.widget.Button", click = true))
        assertEquals(listOf("button" to "Send"), same.map { it.kind to it.text })
        // A link and the pressable text in it.
        val link = targets(root, node(0, 0, 100, 400, 160, desc = "More", click = true, web = true).copy(role = "link"),
            node(1, 0, 100, 400, 160, text = "More", click = true, web = true))
        assertEquals(listOf("link" to "More"), link.map { it.kind to it.text })
    }

    @Test fun separateButtonsInAPressableCardStay() {
        val t = targets(root, node(0, 0, 100, 1080, 500, click = true), node(1, 40, 120, 600, 180, text = "Ann"),
            node(1, 40, 380, 300, 480, text = "Reply", cls = "android.widget.Button", click = true),
            node(1, 400, 380, 700, 480, text = "Delete", cls = "android.widget.Button", click = true))
        assertEquals(setOf("Ann", "Reply", "Delete"), t.map { it.text }.toSet())
    }

    @Test fun theTapPointKeepsOffButtonsInside() {
        val t = targets(root, node(0, 0, 100, 1080, 300, click = true), node(1, 40, 120, 300, 180, text = "Song"),
            node(1, 440, 100, 640, 300, desc = "Play", click = true, cls = "android.widget.ImageButton")).first { it.text == "Song" }
        assertFalse(Box(440, 100, 640, 300).has(t.x, t.y))
        assertTrue(Box(0, 100, 1080, 300).has(t.x, t.y))
    }

    @Test fun hiddenTinyAndOffScreenThingsAreLeftOut() {
        val t = targets(root, node(0, 0, 0, 100, 100, text = "Hidden", click = true, visible = false),
            node(0, 0, 0, 4, 4, text = "Tiny", click = true), node(0, 0, 2400, 500, 2600, text = "Below", click = true),
            node(0, 0, 200, 500, 300, text = "Words only"))
        assertEquals(emptyList<String>(), t.map { it.text })
    }

    @Test fun aRowHalfOutsideItsListIsTappedWhereItShows() {
        val t = targets(root, node(0, 0, 400, 1080, 1000, scroll = true, cls = "RecyclerView"), node(1, 0, 900, 1080, 1100, text = "Last", click = true))
            .first { it.kind != "scroll" }
        assertEquals(Box(0, 900, 1080, 1000), t.box)
        assertEquals(950, t.y)
        assertTrue(t.inList)
    }

    @Test fun passwordsAreNeverShown() {
        val r = LabelRules.targets(listOf(root, node(0, 0, 100, 500, 200, text = "hunter2", edit = true, password = true, cls = "EditText")), app, w, h)
        assertEquals("password", r.targets.single().text)
        assertFalse(r.texts.any { "hunter2" in it })
    }

    @Test fun typingDoesNotMakeAFieldAnotherElement() {
        fun field(text: String) = targets(root, node(0, 0, 100, 500, 200, text = text, edit = true, cls = "EditText", id = "name")).single()
        assertEquals(field("").signature, field("Ann").signature)
    }

    @Test fun plainWordsAreListedApart() {
        val r = LabelRules.targets(listOf(root, node(0, 0, 100, 500, 200, text = "408"), node(0, 0, 300, 500, 400, text = "Clear", click = true)), app, w, h)
        assertEquals(listOf("408"), r.texts)
    }

    // -------------------------------------------------------- covering

    @Test fun whatAnotherWindowCoversIsGoneOrTappedBeside() {
        val windows = listOf(TreeWindow(listOf(Box(0, 1200, w, h)), listed = false), app[0])
        val t = targets(node(-1, 0, 0, w, h, window = 1), node(0, 0, 1300, 1080, 1400, text = "Under", click = true, window = 1),
            node(0, 0, 1000, 1080, 1500, text = "Partly", click = true, window = 1), windows = windows)
        assertEquals(listOf("Partly"), t.map { it.text })
        assertEquals(1100, t[0].y)
    }

    @Test fun theLaunchersOwnPillCoversNothing() {
        val windows = listOf(TreeWindow(listOf(Box(0, 1200, w, h)), listed = false, ignored = true), app[0])
        assertEquals(1, targets(node(-1, 0, 0, w, h, window = 1), node(0, 0, 1300, 1080, 1400, text = "Under", click = true, window = 1), windows = windows).size)
    }

    @Test fun aSheetsBackdropHidesWhatIsBehindIt() {
        val t = targets(root, node(0, 0, 300, 1080, 500, text = "Behind", click = true),
            node(0, 0, 0, w, h, id = "touch_outside", click = true), node(0, 0, 1500, 1080, 1700, text = "Share", click = true))
        assertEquals(setOf("", "Share"), t.map { it.text }.toSet())
        // A web page's order says nothing about what is on top.
        val web = targets(root, node(0, 0, 0, 1080, 200, text = "Menu", click = true, web = true), node(0, 0, 0, 1080, 400, text = "Story", click = true, web = true))
        assertEquals(2, web.size)
    }

    // ----------------------------------------------------------- places

    @Test fun gridAndPixelsAgreeWithTapn() {
        assertEquals(907, LabelRules.gridOf(980, 1080))
        assertEquals(921, LabelRules.gridOf(2210, 2400))
        for (size in listOf(720, 1080, 1440, 2340, 3200)) for (px in listOf(0, 1, 333, size / 2, size - 1)) {
            val back = LabelRules.pxOf(LabelRules.gridOf(px, size), size)
            assertTrue("$px of $size came back as $back", kotlin.math.abs(back - px) <= size / 1000 + 1)
        }
        assertEquals(1079, LabelRules.pxOf(1000, 1080))
    }

    @Test fun aLineSaysEverythingOnce() {
        val t = Target("button", "Send", Box(900, 2160, 1060, 2260), 980, 2210, "send_btn")
        assertEquals("SD  button \"Send\"  px 980,2210  grid 907,921  id send_btn", LabelRules.line(Label("SD", t), w, h))
        assertEquals("F   switch \"Wi-Fi\" [on,disabled]  px 1,1  grid 1,0",
            LabelRules.line(Label("F", Target("switch", "Wi-Fi", Box(0, 0, 2, 2), 1, 1, checked = true, enabled = false)), w, h))
        val long = LabelRules.line(Label("F", Target("item", "x".repeat(200), Box(0, 0, 2, 2), 1, 1)), w, h)
        assertTrue(long.length < 90)
    }

    @Test fun readingOrderIsByRow() {
        fun t(name: String, x: Int, y: Int, kind: String = "button") = Target(kind, name, Box(x - 50, y - 50, x + 50, y + 50), x, y)
        assertEquals("a b c d list".split(" "), LabelRules.order(listOf(t("list", 500, 1, "scroll"), t("d", 100, 900), t("b", 900, 95), t("c", 500, 300), t("a", 100, 105))).map { it.text })
    }

    // ------------------------------------------------------------ names

    private fun item(text: String, y: Int, key: Long = 0, list: Boolean = false, kind: String = "item") =
        Target(kind, text, Box(0, y, 1080, y + 100), 540, y + 50, signature = "row|$text", shape = "row", key = key, inList = list)

    @Test fun namesAreTwoLettersAndNoWords() {
        for (n in listOf(1, 40, 400)) {
            val names = LabelBook().assign((0 until n).map { item("e${('a' + it / 26)}${('a' + it % 26)}", it) }).map { it.name }
            assertEquals(n, names.toSet().size)
            assertTrue(names.all { it.length == 2 && it !in setOf("OK", "NO", "GO", "ON", "UP") })
        }
        // More things than names: the rest go without.
        assertEquals(LabelBook.CODES.size, LabelBook().assign((0 until 900).map { item("e", it, key = it + 1L) }).size)
    }

    @Test fun aNameFollowsItsElementWhenItMoves() {
        val book = LabelBook()
        val before = book.assign((0 until 10).map { item("Row $it", it * 100, key = it + 1L, list = true) }).associate { it.target.text to it.name }
        // Scrolled by three rows; the views of the first rows show new items now.
        val after = book.assign((3 until 13).map { item("Row $it", (it - 3) * 100, key = it % 10 + 1L, list = true) }).associate { it.target.text to it.name }
        for (i in 3 until 10) assertEquals(before["Row $i"], after["Row $i"])
        assertTrue((10 until 13).none { after["Row $it"] in before.values })
    }

    @Test fun aRowReusedInPlaceForAnotherItemGetsAnotherName() {
        val book = LabelBook()
        val a = book.assign(listOf(item("Bluetooth", 0, key = 7, list = true))).single().name
        assertNotEquals(a, book.assign(listOf(item("Storage", 0, key = 7, list = true))).single().name)
    }

    @Test fun aButtonWhoseWordsChangeKeepsItsName() {
        val book = LabelBook()
        val a = book.assign(listOf(item("Play", 0, key = 7))).single().name
        assertEquals(a, book.assign(listOf(item("Pause", 0, key = 7))).single().name)
        val timer = book.assign(listOf(item("Timer 4:58 left", 500, key = 9, list = true))).single().name
        assertEquals(timer, book.assign(listOf(item("Timer 4:57 left", 500, key = 9, list = true))).single().name)
    }

    @Test fun aNodeKeepsItsNameWhenThePanelBesideItMovesItInTheTree() {
        fun prompt(path: String, x: Int, key: Long) = Target("input", "Command prompt", Box(x, 2200, x + 400, 2300), x + 200, 2250, key = key,
            signature = "input|$path|Command prompt", shape = "input|$path")
        val book = LabelBook()
        val a = book.assign(listOf(prompt("0/1/4", 300, 7))).single().name
        assertEquals(a, book.assign(listOf(prompt("0/2/0/4", 60, 7))).single().name)
        // Beside it, another with the same words is another element, and doesn't take its name.
        val two = book.assign(listOf(prompt("0/3/1", 900, 8), prompt("0/2/0/4", 60, 7))).map { it.name }
        assertEquals(a, two[1]); assertNotEquals(a, two[0])
    }

    @Test fun identicalRowsKeepTheirOwnNames() {
        val book = LabelBook()
        val a = book.assign(listOf(item("Delete", 0, 1), item("Delete", 100, 2), item("Delete", 200, 3))).associate { it.target.key to it.name }
        val b = book.assign(listOf(item("Delete", 0, 2), item("Delete", 100, 3))).associate { it.target.key to it.name }
        assertEquals(a[2L], b[2L]); assertEquals(a[3L], b[3L])
    }

    @Test fun aNameThatIsSomethingElseNowIsNoticed() {
        val book = LabelBook()
        val old = book.assign(listOf(item("Old", 0))).single()
        assertNull(book.mistaken(old))                       // never told: nothing to be mistaken about
        book.tell(listOf(old))
        assertNull(book.mistaken(old))
        val other = Label(old.name, item("New", 0), uid = old.uid + 1)
        assertEquals("Old", book.mistaken(other)?.target?.text)
        book.tell(listOf(other))
        assertNull(book.mistaken(other))
        assertEquals("New", book.known(old.name)?.text)
        assertNull(LabelBook().known(old.name))
        // The same button of another dialog.
        val cancel = Label("XK", Target("button", "Cancel", Box(0, 0, 9, 9), 5, 5, "button1"), 7)
        book.tell(listOf(cancel))
        assertNotNull(book.mistaken(cancel.copy(target = cancel.target.copy(text = "Delete all"))))
        assertNull(book.mistaken(cancel.copy(target = cancel.target.copy(x = 90))))
    }

    @Test fun aReadAfterALaunchWaitsForTheNewAppButNotForever() {
        assertTrue(LabelGate.opening(500, "home", "settings", "home"))
        assertFalse(LabelGate.opening(500, "home", "settings", "settings"))
        assertFalse(LabelGate.opening(500, "home", "settings", "settings.search"))
        assertFalse(LabelGate.opening(500, "settings", "settings", "settings"))
        assertFalse(LabelGate.opening(500, null, "settings", "home"))
        assertTrue(LabelGate.opening(3500, "home", "settings", "home"))
        assertFalse(LabelGate.opening(LabelGate.LAUNCH_MS, "home", "settings", "home"))
    }

    // ------------------------------------------------------------- diff

    @Test fun theDiffTellsNewGoneAndChanged() {
        val on = Target("switch", "Wi-Fi", Box(0, 0, 10, 10), 5, 5, checked = true)
        val send = Label("SD", Target("button", "Send", Box(0, 0, 10, 10), 5, 5))
        val d = LabelRules.diff(listOf(Label("F", on.copy(checked = false)), send), listOf(Label("F", on.copy(x = 50)), Label("XK", Target("button", "Download", Box(0, 0, 10, 10), 5, 5))))
        assertEquals(listOf("+ XK button \"Download\"", "~ F switch \"Wi-Fi\" [off] -> [on]", "- SD button \"Send\""), LabelRules.diffLines(d, w, h, places = false))
        assertTrue(LabelRules.diff(listOf(send), listOf(send.copy(target = send.target.copy(x = 99)))).empty)
        val many = (0 until 9).map { Label("A${'A' + it}", send.target) }
        assertEquals("- AA AB AC AD AE AF AG AH AI  (9 gone)", LabelRules.diffLines(LabelRules.diff(many, emptyList()), w, h).single())
    }

    @Test fun findingByWords() {
        fun l(name: String, text: String, kind: String = "item") = Label(name, Target(kind, text, Box(0, 0, 10, 10), 5, 5))
        val all = listOf(l("A", "Saved Messages from last week"), l("B", "Saved Messages"), l("C", "Saved", "scroll"))
        assertEquals("B", LabelRules.find("messages saved", all)?.name)
        assertNull(LabelRules.find("drafts", all))
    }

    // ------------------------------------------------------ gaps, picture

    @Test fun aGapIsABigSilentArea() {
        val rows = (0 until 12).map { Box(0, it * 200, 1080, it * 200 + 190) }
        assertNull(LabelRules.gap(rows, w, h))
        val g = LabelRules.gap(rows.take(3), w, h)!!
        assertTrue(g.top in 560..640 && g.bottom >= 2350 && g.width >= 1070)
        // A canvas under a toolbar with a column of buttons beside it.
        assertNotNull(LabelRules.gap(listOf(Box(0, 0, 1080, 200), Box(900, 200, 1080, 2400)), w, h))
        assertNull(LabelRules.gap(emptyList(), 0, 0))
    }

    @Test fun aSingleDigitIsAChangeOnlyWhereItMatters() {
        fun thumb(vararg lit: Int) = ScreenCacheRules.Thumb(135, 300, ByteArray(135 * 300).also { for (i in lit) it[i] = 90 })
        val area = Box(0, 800, 1080, 1600)         // rows 100..199
        assertTrue(LabelRules.pictureChanged(thumb(), thumb(120 * 135 + 60, 121 * 135 + 60), area, w))
        assertFalse(LabelRules.pictureChanged(thumb(), thumb(5, 6, 7), area, w))
        assertFalse(LabelRules.pictureChanged(thumb(), thumb(), area, w))
    }

    @Test fun aRowMissingFromAListIsNoticed() {
        fun row(top: Int, height: Int = 200) = item("Row $top", top, list = true).copy(box = Box(0, top, 1080, top + height))
        assertEquals(listOf(Box(0, 1010, 1080, 1165)), LabelRules.silentRows(listOf(row(600), row(810), row(1165), row(1370)), w))
        assertEquals(emptyList<Box>(), LabelRules.silentRows(listOf(row(600), row(810), row(1020), row(1230)), w))
        // Another label is there: nothing is missing.
        assertEquals(emptyList<Box>(), LabelRules.silentRows(listOf(row(600), row(810), row(1165), item("Ad", 1050)), w))
    }

    @Test fun textFarApartOnALineIsTwoThings() {
        fun s(t: String, l: Int, r: Int) = LabelRules.Seen(t, Box(l, 0, r, 40))
        assertEquals(listOf("New game", "Quit"), LabelRules.splitLine(listOf(s("New", 0, 80), s("game", 95, 200), s("Quit", 600, 700))).map { it.text })
    }

    @Test fun thePictureFillsOnlyWhatTheTreeLeavesOut() {
        val send = Target("button", "Send", Box(900, 2200, 1080, 2300), 990, 2250)
        val bare = Target("image", "", Box(0, 0, 120, 120), 60, 60)
        val merged = LabelRules.merge(listOf(send, bare), listOf(send.box, bare.box),
            texts = listOf(LabelRules.Seen("Send", Box(920, 2220, 1060, 2280)), LabelRules.Seen("Edit", Box(20, 40, 100, 80)),
                LabelRules.Seen("Start", Box(450, 1010, 630, 1070)), LabelRules.Seen("--", Box(0, 1500, 100, 1520)), LabelRules.Seen("Score 12", Box(40, 600, 300, 650))),
            shapes = listOf(Box(300, 980, 780, 1100), Box(910, 2210, 960, 2260), Box(100, 1300, 220, 1420)), width = w, height = h)
        assertEquals(1, merged.count { it.text == "Send" })
        assertEquals("Edit", merged.first { it.box == bare.box }.text)
        assertEquals(LabelSource.TREE, merged.first { it.box == bare.box }.source)
        val start = merged.first { it.text == "Start" }
        assertEquals(Triple("button", LabelSource.OCR, Box(300, 980, 780, 1100)), Triple(start.kind, start.source, start.box))
        assertEquals("text", merged.first { it.text == "Score 12" }.kind)
        assertEquals(listOf(Box(100, 1300, 220, 1420)), merged.filter { it.source == LabelSource.SHAPE }.map { it.box })
        assertEquals(5, merged.size)
        // Under the launcher's own pill: not looked at.
        assertEquals(0, LabelRules.merge(emptyList(), emptyList(), listOf(LabelRules.Seen("Ask", Box(10, 10, 90, 40))), listOf(Box(0, 0, 100, 50)), w, h, listOf(Box(0, 0, 200, 60))).size)
    }

    @Test fun aShapeSaysWhatWordsAreBesideOrUnderIt() {
        val t = LabelRules.merge(emptyList(), emptyList(), listOf(LabelRules.Seen("Wi-Fi", Box(60, 860, 180, 920)), LabelRules.Seen("Camera", Box(420, 1630, 620, 1680))),
            listOf(Box(900, 850, 1030, 930), Box(460, 1500, 580, 1620), Box(100, 2000, 200, 2100)), w, h).filter { it.source == LabelSource.SHAPE }
        assertEquals(listOf("Wi-Fi", "Camera", ""), t.map { it.beside })
        assertEquals("icon (shape) by \"Wi-Fi\"", LabelRules.brief(Label("SD", t[0])))
    }

    @Test fun textReadAgainSlightlyDifferentlyKeepsItsName() {
        fun ocr(t: String, x: Int) = Target("text", t, Box(x, 0, x + 200, 60), x + 100, 30, source = LabelSource.OCR, signature = "ocr|${t.lowercase()}", shape = "ocr")
        fun icon(x: Int) = Target("icon", "", Box(x, 500, x + 100, 600), x + 50, 550, source = LabelSource.SHAPE, signature = "shape", shape = "shape")
        val book = LabelBook()
        val a = book.assign(listOf(ocr("Score 12", 0), icon(0), icon(300))).map { it.name }
        assertEquals(a, book.assign(listOf(ocr("Score 13", 4), icon(5), icon(310))).map { it.name })
    }

    @Test fun shapesAreFoundOnAPlainCanvas() {
        val pw = 360; val ph = 640
        val px = IntArray(pw * ph) { 0xff101820.toInt() }
        fun fill(b: Box, c: Int) { for (y in b.top until b.bottom) for (x in b.left until b.right) px[y * pw + x] = c }
        val icon = Box(40, 60, 80, 100); val button = Box(60, 300, 300, 350)
        fill(icon, 0xffe04040.toInt()); fill(button, 0xff3060c0.toInt()); fill(Box(170, 315, 190, 335), 0xffffffff.toInt())
        fill(Box(0, 500, 360, 503), 0xffffffff.toInt())   // a divider
        val found = ShapeFinder.find(px, pw, ph)
        assertEquals(2, found.size)
        for (b in listOf(icon, button)) assertTrue("$b in $found", found.any { it.iou(b) > .8 })
        assertEquals(1, ShapeFinder.find(px, pw, ph, skip = listOf(Box(30, 50, 90, 110))).size)
        assertEquals(emptyList<Box>(), ShapeFinder.find(IntArray(pw * ph) { -1 }, pw, ph))
    }

    // ------------------------------------------------------------- gate

    @Test fun eventsAreDroppedUnlessAnAgentReads() {
        val gate = LabelGate()
        gate.built()
        assertFalse(gate.event(1000))
        assertTrue(gate.dirty)
        assertEquals(1, gate.dropped)
        gate.use(2000)
        assertTrue(gate.event(2001))
        assertEquals(60_000L, gate.idleIn(2000))
        assertTrue(gate.active(61_999))
        assertFalse(gate.active(62_000))
        assertFalse(gate.event(62_000))
        assertEquals(0L, gate.idleIn(70_000))
    }

    @Test fun aWatchKeepsItAwakeAndAMinuteMore() {
        val gate = LabelGate()
        gate.watch(true, 0)
        assertTrue(gate.active(500_000))
        assertNull(gate.idleIn(500_000))
        gate.watch(false, 500_000)
        assertTrue(gate.active(559_000))
        assertFalse(gate.active(560_001))
    }

    @Test fun aWatchBuildsAfterAQuietMomentButNotForever() {
        assertEquals(100L, LabelGate.buildIn(1000, 0, 1000, 1000))
        assertEquals(0L, LabelGate.buildIn(1100, 0, 1000, 1000))
        assertEquals(140L, LabelGate.buildIn(1010, 1000, 900, 905))           // just built
        assertEquals(0L, LabelGate.buildIn(1600, 0, 1000, 1599))              // events without a pause
    }

    // ------------------------------------------------------------- args

    @Test fun olderFormsStayAsTheyWere() {
        val known = { n: String -> n == "SD" }
        for (old in listOf("tap 10 20", "tap 10.5 20", "scroll down", "scroll up", "key back", "type hello", "type OK then go", "type sd x", "type ZZ hello"))
            assertNull(old, LabelArgs.action(old.split(" "), known))
        assertEquals(LabelArgs.Action("tap", "sd"), LabelArgs.action(listOf("tap", "sd"), known))
        assertEquals("SD", LabelArgs.action(listOf("tap", "sd"), known)!!.code)
        assertEquals(LabelArgs.Action("type", "SD", "a b", enter = true), LabelArgs.action(listOf("type", "SD", "a b", "--enter"), known))
        assertEquals(LabelArgs.Action("scroll", "XK", "up", quiet = true), LabelArgs.action(listOf("scroll", "XK", "up", "--quiet"), known))
        for (bad in listOf("long-press", "long-press 10 20", "scroll XK left", "tap SD now", "tap Send --until-text", "tap Send --timeout 0", "tap 1 2 3"))
            assertThrows(bad) { LabelArgs.action(bad.split(" "), known) }
        assertEquals(LabelsRequest(all = true, image = true), LabelArgs.labels(listOf("--image", "--all")))
        assertEquals("/tmp/a.png", LabelArgs.labels(listOf("--image", "/tmp/a.png")).path)
        assertThrows("--nope") { LabelArgs.labels(listOf("--nope")) }
    }

    private fun assertThrows(what: String, run: () -> Unit) {
        try { run() } catch (_: com.zouriel.asl.phone.PhoneError) { return }
        throw AssertionError("$what was taken")
    }

    @Test fun aFeedHandsOverItsLinesAndEnds() {
        val feed = PhoneWatchRules.Feed("k")
        assertEquals(emptyList<String>() to true, feed.take(60))
        feed.add(listOf("+ A", "- B"))
        assertEquals(listOf("+ A", "- B") to true, feed.take(60))
        feed.add(listOf("~ C")); feed.end()
        assertEquals(listOf("~ C") to true, feed.take(60))
        assertEquals(emptyList<String>() to false, feed.take(60))
        val r = PhoneWatchRules.parse(listOf("--labels"))
        assertTrue(r.labels && !r.untilChange && !r.needsFrames)
        assertTrue(PhoneWatchRules.parse(listOf("--labels", "--until-change")).let { it.untilChange && !it.needsFrames })
        assertTrue(PhoneWatchRules.parse(emptyList()).let { it.untilChange && it.needsFrames && !it.labels })
    }

    // ---------------------------------------------------- popups, order, twins

    private fun label(name: String, kind: String = "item", text: String = "", id: String? = null, source: LabelSource = LabelSource.TREE, enabled: Boolean = true,
                      rank: Int = 0, behind: Boolean = false, context: String = "") =
        Label(name, Target(kind, text, Box(0, 0, 10, 10), 5, 5, id, source, enabled, rank = rank, behind = behind, context = context))

    @Test fun aSmallWindowLeavesTheRestOfTheScreenOutside() {
        val tip = Box(53, 128, 1027, 674)
        val out = LabelRules.outside(listOf(tip), w, h, 128, 2337)
        assertEquals(1080L * (2337 - 128) - tip.area, out.sumOf { it.area })
        assertTrue(out.none { it.overlap(tip) > 0 })
        assertEquals(emptyList<Box>(), LabelRules.outside(listOf(Box(0, 0, w, h)), w, h, 128, 2337))
        assertEquals(emptyList<Box>(), LabelRules.outside(listOf(tip, Box(0, 0, w, h)), w, h, 128, 2337))
        assertEquals(emptyList<Box>(), LabelRules.outside(listOf(Box(0, 0, w, 1190), Box(0, 1210, w, h)), w, h, 128, 2337))   // split screen
        assertEquals(emptyList<Box>(), LabelRules.outside(emptyList(), w, h))
    }

    @Test fun aTipHidesOnlyWhatItCoversAndIsLabelledItself() {
        val windows = listOf(TreeWindow(listOf(Box(53, 128, 1027, 674)), popup = true), TreeWindow(listOf(Box(0, 0, w, h)), behind = true))
        val nodes = listOf(node(-1, 53, 128, 1027, 674), node(0, 100, 500, 980, 620, text = "Font size added", id = "qs_content"),
            node(-1, 0, 0, w, h, window = 1), node(2, 200, 200, 600, 300, text = "Covered", click = true, window = 1),
            node(2, 0, 150, 147, 280, desc = "Navigate up", click = true, window = 1), node(2, 0, 1700, 1080, 1800, text = "Bold text", click = true, window = 1))
        val t = LabelRules.targets(nodes, windows, w, h).targets
        assertEquals(listOf("Navigate up" to true, "Font size added" to false, "Bold text" to true), t.map { it.text to it.behind })
        assertEquals("text", t[1].kind)
        assertTrue(t[0].x < 53)
        // Something to press in it: its words stay words.
        val asks = LabelRules.targets(nodes.take(2) + node(0, 100, 560, 300, 640, text = "OK", click = true), windows, w, h)
        assertEquals(listOf("OK"), asks.targets.map { it.text })
        assertEquals(listOf("Font size added"), asks.texts)
    }

    @Test fun thePictureAddsNothingBesideAPopupOrInAMenu() {
        val url = LabelRules.Seen("chrome://dino", Box(100, 180, 340, 220)); val inside = LabelRules.Seen("Level 3", Box(500, 900, 700, 950))
        val outside = LabelRules.outside(listOf(Box(373, 128, 1080, 2164)), w, h)
        fun merged(ignore: List<Box>, told: List<Box>) = LabelRules.merge(emptyList(), emptyList(), listOf(url, inside), listOf(Box(100, 1500, 200, 1600)), w, h, ignore, told).map { it.text }
        assertEquals(listOf("Level 3"), merged(outside, emptyList()))
        assertEquals(listOf("chrome://dino", ""), merged(emptyList(), listOf(Box(373, 128, 1080, 2164))))
    }

    @Test fun whatWasBehindIsBelievedOnlyWhenThePictureAgrees() {
        fun seen(vararg s: String) = s.map { LabelRules.Seen(it, Box(0, 0, 100, 40)) }
        val words = listOf("Display size and text", "Font size · Make text bigger or smaller", "Bold text")
        assertTrue(LabelRules.stillThere(words, seen("Font size", "Make text biqger or smaller", "Bold text", "Camera")))
        assertFalse(LabelRules.stillThere(words, seen("Network & internet", "Connected devices", "Apps")))
        assertFalse(LabelRules.stillThere(words, emptyList()))
    }

    @Test fun aMenusDividersAreOnlyInAll() {
        val all = listOf(label("A", id = "divider_line_id", enabled = false), label("B", id = "quick_delete_divider_line_id", enabled = false), label("C", enabled = false),
            label("D", "button", id = "send_btn", enabled = false), label("E", "button", "Forward", "button_one", enabled = false), label("F", id = "divider_line_id"), label("G", "input", enabled = false))
        assertEquals(listOf("D", "E", "F", "G"), LabelRules.compact(all).map { it.name })
    }

    @Test fun treeLabelsComeFirstAndOnlySoManyShapes() {
        val icons = (0 until 20).map { label("S${'A' + it}", "icon", source = LabelSource.SHAPE, rank = 19 - it) }
        val all = icons + label("X", "text", "Male", source = LabelSource.OCR) + label("B", text = "Navigate up", behind = true) + label("T", "button", "Search")
        val few = LabelRules.compact(all)
        assertEquals(LabelRules.MAX_ICONS, few.count { it.target.source == LabelSource.SHAPE })
        assertTrue(few.none { it.name == "SA" } && few.any { it.name == "ST" })
        val lines = LabelRules.listing(few, w, h).map { it.substringBefore("  px").replace(Regex(" +"), " ") }
        assertEquals(listOf("T button \"Search\"", LabelRules.BEHIND_LINE, "B item \"Navigate up\"", LabelRules.PICTURE_LINE), lines.take(4))
        assertEquals(4 + 16, lines.size)
        assertEquals(23 + 2, LabelRules.listing(all, w, h, true, Int.MAX_VALUE).size)
        // One that only dropped off the short list is not gone.
        assertTrue(LabelRules.diff(few + icons[0], few, all).removed.isEmpty())
    }

    @Test fun twinsAreToldApartByTheirHeading() {
        fun row(parent: Int, top: Int, title: String, summary: String, at: Int) = listOf(node(parent, 0, top, w, top + 300),
            node(at, 60, top, 500, top + 50, text = title), node(at, 60, top + 60, 800, top + 110, text = summary),
            node(at, 60, top + 150, 190, top + 280, desc = "Make smaller", click = true), node(at, 900, top + 150, 1040, top + 280, desc = "Make larger", click = true))
        val t = targets(*(listOf(root) + row(0, 1500, "Font size", "Make text bigger or smaller", 1) + row(0, 1850, "Display size", "Make everything bigger", 6)).toTypedArray())
        assertEquals(listOf("Make smaller (Font size)", "Make larger (Font size)", "Make smaller (Display size)", "Make larger (Display size)"), t.map { "${it.text} (${it.context})" })
        assertEquals("item \"Make smaller\" (Font size)", LabelRules.brief(Label("A", t[0])))
        assertEquals("Make larger" to "Display size", LabelRules.find("make larger display size", t.mapIndexed { i, x -> Label("L$i", x) })!!.target.let { it.text to it.context })
        // A flat page: the nearest words above. Alone, or with nothing to tell them apart: no addition.
        val flat = targets(root, node(0, 0, 100, 500, 150, text = "Shoes"), node(0, 0, 200, 300, 300, text = "Buy", click = true),
            node(0, 0, 500, 500, 550, text = "Hats"), node(0, 0, 600, 300, 700, text = "Buy", click = true), node(0, 0, 900, 300, 1000, text = "Cart", click = true))
        assertEquals(listOf("Shoes", "Hats", ""), flat.map { it.context })
        assertEquals(listOf("", ""), targets(root, node(0, 0, 200, 300, 300, text = "Buy", click = true), node(0, 0, 600, 300, 700, text = "Buy", click = true)).map { it.context })
    }

    // The launcher's status line, seen on the emulator: DH became FH after another app was in front.
    private fun status(text: String, key: Long, slot: String = "0/0/3", y: Int = 2066) = Target("item", text, Box(0, y, 1080, y + 100), 540, y + 50, signature = "s|$text", shape = "item|View|", key = key, slot = slot)
    private val ram = "ram 52% cpu 50% home, 1 terminal tab storage 40%"

    @Test fun aStatusLineKeepsItsNameWhenItsWordsChange() {
        val book = LabelBook()
        val others = (0 until 4).map { item("Button $it", it * 100) }
        val a = book.assign(others + status(ram, 7)).last().name
        // Other numbers, another node id (the screen's tree was rebuilt).
        val b = book.assign(others + status(ram.replace("52", "53"), 8))
        assertEquals(a, b.last().name)
        // Quite other words in the same spot of the same screen.
        val c = book.assign(others + status("agent working, 3 tabs", 9))
        assertEquals(a, c.last().name)
        assertEquals("~ $a item \"ram 53% cpu 50% home, 1 terminal tab storage 40%\" -> item \"agent working, 3 tabs\"", LabelRules.diffLines(LabelRules.diff(b, c), w, h).single())
    }

    @Test fun aStatusLineGetsItsNameBackAfterAnotherApp() {
        val book = LabelBook()
        val a = book.assign(listOf(status(ram, 7))).single().name
        book.assign(listOf(item("Clock", 0, 99)))
        assertEquals(a, book.assign(listOf(status(ram.replace("52", "53"), 8))).single().name)
    }

    @Test fun theSameSpotOfAnotherScreenIsAnotherElement() {
        val book = LabelBook()
        val before = book.assign((0 until 4).map { status("Old thing $it", it + 1L, "0/$it", it * 200) }).map { it.name }
        val after = book.assign(listOf("Save", "Delete account", "Close", "Rename").mapIndexed { i, s -> status(s, i + 50L, "0/$i", i * 200) }).map { it.name }
        assertTrue(after.none { it in before })
    }

    @Test fun buttonsThenBiggerIconsComeFirst() {
        val pw = 360; val ph = 640
        val px = IntArray(pw * ph) { 0xff101820.toInt() }
        fun fill(b: Box) { for (y in b.top until b.bottom) for (x in b.left until b.right) px[y * pw + x] = 0xff3060c0.toInt() }
        val small = Box(20, 40, 40, 60); val big = Box(200, 40, 280, 120); val button = Box(60, 300, 300, 330)
        for (b in listOf(small, big, button)) fill(b)
        val found = ShapeFinder.find(px, pw, ph)
        assertEquals(3, found.size)
        for ((i, b) in listOf(button, big, small).withIndex()) assertTrue("$found", found[i].iou(b) > .7)
    }

    @Test fun aWindowStillOpeningIsWaitedForLongerThanOneThatHides() {
        assertEquals(500L, LabelGate.windowWait(hidden = true, launching = false))
        assertEquals(3000L, LabelGate.windowWait(hidden = true, launching = true))
        assertEquals(3000L, LabelGate.windowWait(hidden = false, launching = false))
    }

    @Test fun wordsBesideAPopupAreToldTopToBottom() {
        fun s(t: String, x: Int, y: Int) = LabelRules.Seen(t, Box(x, y, x + 90, y + 40))
        assertEquals(listOf("Test Label", "Call", "Text"), LabelRules.readable(listOf(s("Text", 300, 900), s("Call", 100, 900), s("Test Label", 200, 500), s("-", 0, 0), s("Call", 100, 1200))))
    }
}
