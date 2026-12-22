package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Screens built like those of real apps where labels went wrong on a phone (1080 x 2340). */
class LabelRealAppsTest {
    private val w = 1080
    private val h = 2340
    private val app = listOf(TreeWindow(listOf(Box(0, 0, w, h)), pkg = "app"))

    /** A tree written as nested calls; nodes come out in pre-order. */
    private class Tree { val all = ArrayList<TreeNode>()
        fun add(parent: Int, l: Int, t: Int, r: Int, b: Int, text: String? = null, desc: String? = null, cls: String = "android.view.ViewGroup", id: String? = null, click: Boolean = false,
                scroll: Boolean = false, edit: Boolean = false, check: Boolean = false, on: Boolean = false, busy: Boolean = false, web: Boolean = false, visible: Boolean = true): Int {
            all += TreeNode(parent, 0, Box(l, t, r, b), cls, id, text, desc, key = 1000L + all.size, clickable = click, scrollable = scroll, editable = edit, checkable = check, checked = on, busy = busy, web = web, visible = visible)
            return all.size - 1 }
        fun text(parent: Int, l: Int, t: Int, r: Int, b: Int, s: String, id: String? = null) = add(parent, l, t, r, b, text = s, cls = "android.widget.TextView", id = id)
    }
    private fun tree(make: Tree.(Int) -> Unit) = Tree().also { it.make(it.add(-1, 0, 0, w, h, cls = "android.widget.FrameLayout")) }.all
    private fun result(nodes: List<TreeNode>, hidden: Set<Int> = emptySet(), doubtful: Set<Int> = emptySet(), pkg: String = "app") = LabelRules.targets(nodes, listOf(app[0].copy(pkg = pkg)), w, h, hidden, doubtful)
    private fun labels(r: LabelRules.Result) = LabelBook().assign(r.targets, "app")
    private fun lines(r: LabelRules.Result, extra: List<Words> = emptyList()): List<String> = labels(r).let { l -> LabelRules.listing(LabelRules.compact(l), w, h, text = LabelRules.reading(r.words + extra, l, LabelRules.compact(l), w)) }
    private fun names(l: List<Label>) = l.map { it.target.kind to it.target.text }

    // ------------------------------------- 1. a thread over the inbox

    private val who = listOf("Nora Field", "Sam Lee", "Harbour Cafe", "Ivy Stone", "Oscar Bright", "Mia Woods")
    private fun Tree.inbox(root: Int, visible: Boolean = true) {
        val a = add(root, 0, 80, w, 2280, id = "inbox_fragment", visible = visible)
        val list = add(a, 0, 220, w, 2280, scroll = true, id = "inbox_list", cls = "RecyclerView")
        for ((i, n) in who.withIndex()) { val r = add(list, 0, 220 + i * 210, w, 430 + i * 210, click = true, id = "row_inbox_container"); text(r, 200, 250 + i * 210, 600, 310 + i * 210, n); text(r, 200, 320 + i * 210, 700, 370 + i * 210, "message number ${i + 1}") }
    }
    private fun Tree.thread(root: Int) {
        val b = add(root, 0, 80, w, 2280, id = "thread_fragment")
        add(b, 0, 90, 140, 210, desc = "Back", cls = "android.widget.ImageView", click = true); text(b, 180, 100, 600, 160, "Garden Shop")
        text(b, 400, 260, 1040, 320, "do you have tomato seeds?"); text(b, 40, 480, 700, 540, "yes, three kinds"); text(b, 400, 700, 1040, 760, "keep a bag for me please")
        add(b, 40, 2160, 900, 2270, text = "", cls = "EditText", edit = true)
    }
    private fun seen(nodes: List<TreeNode>, which: (TreeNode) -> Boolean) = nodes.filter { !it.text.isNullOrEmpty() && which(it) }.map { LabelRules.Seen(it.text!!, it.box) }
    private fun under(nodes: List<TreeNode>, c: Covered.Cover, n: TreeNode) = nodes.indexOf(n) in c.told

    @Test fun theInboxUnderAThreadIsGoneFromLabelsAndText() {
        val nodes = tree { inbox(it); thread(it) }
        val c = Covered.find(nodes, app, w, h).single()
        assertEquals("inbox_fragment" to "thread_fragment", nodes[c.under].id to nodes[c.over].id)
        val picture = seen(nodes) { !under(nodes, c, it) }
        for (read in listOf(picture, picture.take(2))) assertEquals(Covered.Verdict.HIDDEN, Covered.judge(c, nodes, read).verdict)
        val all = lines(result(nodes, hidden = c.nodes.toSet())).joinToString("\n")
        for (gone in who + "message number") assertFalse("$gone in\n$all", gone in all)
        assertFalse("its list can't be scrolled either", "scroll" in all)
        for (there in listOf("Garden Shop", "tomato seeds", "three kinds", "Back", "input")) assertTrue("$there in\n$all", there in all)
    }

    @Test fun withoutAPictureOnlyTextInTheSamePlaceTells() {
        val nodes = tree { inbox(it); thread(it) }
        val c = Covered.find(nodes, app, w, h).single()
        assertTrue("clashes ${c.clashes}", c.clashes >= 2)
        // Few words over it: not sure, so it stays and says so.
        val few = tree { inbox(it); val b = add(it, 0, 80, w, 2280, id = "panel"); text(b, 40, 1700, 400, 1760, "One"); text(b, 40, 1900, 400, 1960, "Two") }
        val f = Covered.find(few, app, w, h).single()
        assertEquals(Covered.Verdict.UNSURE, Covered.judge(f, few, null).verdict)
        val said = lines(result(few, doubtful = f.nodes.toSet()))
        assertTrue(said.joinToString("\n"), said.any { "Nora Field" in it && "(maybe behind)" in it })
        assertFalse(said.any { "One" in it && "(maybe behind)" in it })
    }

    @Test fun aSeeThroughLayerHidesNothing() {
        val nodes = tree { inbox(it); val g = add(it, 0, 80, w, 2280, id = "overlay"); text(g, 700, 100, 1040, 150, "Swipe for more"); add(g, 720, 2050, 1040, 2190, text = "Compose", cls = "Button", click = true) }
        val c = Covered.find(nodes, app, w, h).single()
        val j = Covered.judge(c, nodes, seen(nodes) { true })
        assertEquals(Covered.Verdict.THROUGH, j.verdict)
        // A layer that only takes touches has nothing of its own: never asked about.
        assertEquals(0, Covered.find(tree { inbox(it); add(it, 0, 0, w, h, click = true, id = "touch_layer") }, app, w, h).size)
        // The badge on a picture, a caption on a card: too small to hide things.
        assertEquals(0, Covered.find(tree { val r = add(it, 0, 300, w, 500, click = true); text(r, 40, 320, 300, 480, "Nora"); val o = add(r, 40, 320, 300, 480); text(o, 40, 320, 100, 360, "12"); text(o, 40, 400, 100, 440, "new") }, app, w, h).size)
    }

    @Test fun theSameWordInADrawerIsNoSignOfWhatIsUnderIt() {
        val nodes = tree { root -> val a = add(root, 0, 80, w, 2280, id = "files"); text(a, 40, 420, 240, 470, "Images"); text(a, 300, 790, 460, 840, "Audio"); text(a, 40, 900, 600, 950, "Files in Downloads"); text(a, 40, 1200, 600, 1250, "No items")
            val b = add(root, 0, 80, 800, 2280, id = "drawer"); text(b, 200, 470, 400, 520, "Recent"); text(b, 290, 780, 470, 850, "Audio"); text(b, 200, 920, 500, 970, "Documents") }
        val c = Covered.find(nodes, app, w, h).single()
        assertEquals(Covered.Verdict.HIDDEN, Covered.judge(c, nodes, seen(nodes) { nodes.indexOf(it) in c.said }).verdict)
    }

    @Test fun aRowPartlyUnderANotificationIsNotReadByPicture() {
        val nodes = tree { add(it, 0, 300, w, 540, desc = "tue 22 dec", click = true) }
        assertEquals(1, result(nodes).sparse.size)
        val over = listOf(TreeWindow(listOf(Box(40, 140, 1040, 600)), listed = false)) + app
        assertEquals(0, LabelRules.targets(nodes.map { it.copy(window = 1) }, over, w, h).sparse.size)
    }

    @Test fun aMixedPictureLeavesOnlyWhatWasReadSure() {
        val nodes = tree { inbox(it); val g = add(it, 0, 80, w, 2280, id = "panel"); text(g, 700, 100, 1040, 150, "Swipe for more"); text(g, 700, 2050, 1040, 2190, "Compose") }
        val c = Covered.find(nodes, app, w, h).single()
        val j = Covered.judge(c, nodes, seen(nodes) { it.text in setOf("Nora Field", "Sam Lee", "message number 1", "message number 2", "Compose") })
        assertEquals(Covered.Verdict.UNSURE, j.verdict)
        assertEquals(setOf("Nora Field", "Sam Lee", "message number 1", "message number 2"), j.seen.map { nodes[it].text }.toSet())
    }

    // ---------------------------------------- 2. the row, not the picture

    private fun mails() = labels(result(tree { root -> for ((i, m) in listOf("Epic Games" to "Update to our terms", "City Library" to "Two books are due", "City Library" to "Opening hours").withIndex()) {
        val r = add(root, 0, 200 + i * 230, w, 430 + i * 230, desc = "Unread, ${m.first}, ${m.second}", click = true, id = "conversation_row"); add(r, 30, 250 + i * 230, 160, 380 + i * 230, desc = m.first, cls = "android.widget.ImageView", click = true, id = "contact_image") } }))

    @Test fun aNameMeansTheMailNotItsPicture() {
        val l = mails()
        assertEquals("item" to "Unread, Epic Games, Update to our terms", LabelRules.named("Epic Games", l).single().target.let { it.kind to it.text })
        assertEquals("avatar" to "Epic Games", LabelRules.named("Epic Games avatar", l).single().target.let { it.kind to it.text })
        assertEquals("avatar", LabelRules.named("avatar \"Epic Games\"", l).single().target.kind)
        assertEquals("both mails, no pictures", listOf("item", "item"), LabelRules.named("City Library", l).map { it.target.kind })
        assertEquals("item", LabelRules.find("Epic Games", l)!!.target.kind)
        assertEquals("avatar", LabelRules.find("epic games picture", l)!!.target.kind)
    }

    @Test fun aPictureKeepsItsOwnFullNameAndWinsWhenNothingElseHasTheName() {
        val l = labels(result(tree { root -> val r = add(root, 0, 200, w, 420, click = true); add(r, 30, 240, 160, 370, desc = "Nora Field picture", cls = "android.widget.ImageButton", click = true, id = "contact_photo"); text(r, 200, 240, 600, 300, "Nora Field"); text(r, 200, 320, 700, 370, "see you at noon")
            add(root, 30, 600, 230, 800, desc = "Profile picture of Sam Lee", cls = "android.widget.ImageView", click = true) }))
        assertEquals(setOf("item" to "Nora Field · see you at noon", "avatar" to "Nora Field picture", "avatar" to "Profile picture of Sam Lee"), names(l).toSet())
        for (say in listOf("Nora Field picture", "Nora Field avatar", "Nora's profile picture")) assertEquals(say, "Nora Field picture", LabelRules.named(say, l).single().target.text)
        assertEquals("item", LabelRules.named("Nora Field", l).single().target.kind)
        assertEquals("Profile picture of Sam Lee", LabelRules.named("Sam Lee", l).single().target.text)
        assertEquals("avatar", LabelRules.named("Sam Lee avatar", l).single().target.kind)
    }

    @Test fun aLikeButtonIsNotARowAndTakingAPictureIsNoPicture() {
        val l = labels(result(tree { root -> add(root, 30, 1500, 130, 1600, desc = "Like", cls = "android.widget.ImageView", click = true); add(root, 0, 1620, w, 1700, text = "Liked by nora and others", click = true)
            add(root, 400, 2000, 600, 2200, desc = "Take picture", cls = "android.widget.ImageView", click = true) }))
        assertEquals("image" to "Like", LabelRules.named("Like", l).single().target.let { it.kind to it.text })
        assertEquals("image" to "Take picture", LabelRules.named("Take picture", l).single().target.let { it.kind to it.text })
    }

    // --------------------------------------- 3 and 7. Snapchat's chats

    private fun chats() = result(tree { root -> val list = add(root, 0, 200, w, 2200, scroll = true)
        for ((i, s) in listOf("Received · 2h", "Delivered · 1d", "Opened · 3d", "New Snap · 5m").withIndex()) { val y = 200 + i * 220
            val r = add(list, 0, y, w, y + 220); add(r, 30, y + 40, 170, y + 180, desc = "avatar_container", id = "avatar_container"); text(r, 210, y + 50, 600, y + 110, who[i]); add(r, 210, y + 120, 240, y + 160, desc = "2131232941"); text(r, 250, y + 120, 600, y + 160, s) } }, pkg = "com.snapchat.android")

    @Test fun rowsNobodyCallsPressableAreLabelsWithTheirPictures() {
        val r = chats(); val l = labels(r)
        assertEquals(listOf("Nora Field · Received · 2h", "Sam Lee · Delivered · 1d", "Harbour Cafe · Opened · 3d", "Ivy Stone · New Snap · 5m"), l.filter { it.target.kind == "item" }.map { it.target.text })
        assertTrue(l.filter { it.target.kind == "item" }.all { it.target.plain && LabelRules.brief(it).endsWith("(text)") })
        assertEquals(who.take(4), l.filter { it.target.kind == "avatar" }.map { it.target.context })
        val a = LabelRules.named("Sam Lee avatar", l).single()
        assertEquals("avatar (Sam Lee)", LabelRules.brief(a)); assertEquals(100 to 530, a.target.x to a.target.y)
        assertEquals("avatar (Sam Lee)" , LabelRules.brief(LabelRules.named("avatar (Sam Lee)", l).single()))
        assertEquals(540 to 530, LabelRules.named("Sam Lee", l).single().target.let { it.x to it.y })
        val all = lines(r).joinToString("\n")
        assertFalse(all, "avatar_container\"" in all || "│ avatar" in all || "2131232941" in all)
    }

    @Test fun aReceivedSnapIsNotOpenedByAccident() {
        for (s in listOf("Nora · Received · 2h", "Sam · New Snap", "Ivy · 3 New Snaps · 1m", "Leo · Tap to view", "Mia · Snap · 2h")) assertTrue(s, NodeWords.opensSnap("com.snapchat.android", s))
        for (s in listOf("Nora · Delivered · 2h", "Sam · Opened", "Ivy · New Chat · 1m", "Snapper · Opened")) assertFalse(s, NodeWords.opensSnap("com.snapchat.android", s))
        assertFalse("only Snapchat's rows", NodeWords.opensSnap("com.whatsapp", "Nora · Received"))
        assertFalse("a button that makes one", NodeWords.opensSnap("com.snapchat.android", "Send Snap", marked = true))
    }

    @Test fun aChatOrAnArticleIsNotAListOfRows() {
        val chat = result(tree { root -> for (i in 0 until 5) { val r = add(root, 0, 200 + i * 200, w, 400 + i * 200); text(r, 40, 210 + i * 200, 600, 300 + i * 200, "message $i"); text(r, 40, 310 + i * 200, 200, 350 + i * 200, "2:1$i PM") }; add(root, 0, 2200, w, 2300, cls = "EditText", edit = true) })
        assertEquals(listOf("input"), chat.targets.map { it.kind })
        assertEquals(0, result(tree { root -> for (i in 0 until 5) text(root, 0, 200 + i * 200, w, 380 + i * 200, "A paragraph of an article, number $i") }).targets.size)
    }

    @Test fun textIsTouchedInItsRowOrWhereItStandsAmongTabs() {
        val r = result(tree { root -> val tabs = add(root, 0, 200, w, 340); text(tabs, 0, 210, 260, 330, "All"); text(tabs, 260, 210, 520, 330, "Music"); text(tabs, 520, 210, 780, 330, "Podcasts")
            val liked = add(root, 0, 340, w, 520); text(liked, 200, 400, 500, 460, "Liked Songs"); text(root, 40, 900, 500, 960, "Liked by you") })
        fun at(s: String) = LabelRules.textNamed(s, r.words).map { LabelRules.touchAt(it, emptyList()) }
        assertEquals(listOf(390 to 270), at("Music"))
        assertEquals(listOf(540 to 430), at("liked songs"))
        assertEquals("two begin with it", 2, at("Liked").size)
        assertEquals(emptyList<Pair<Int, Int>>(), at("Radio"))
        // A button stands in the middle of the row: the words themselves.
        val w0 = LabelRules.textNamed("Liked Songs", r.words).single()
        assertEquals(350 to 430, LabelRules.touchAt(w0, listOf(Label("AB", Target("button", "Play", Box(500, 400, 600, 480), 550, 440)))))
    }

    // --------------------------------------------- 4 and 8. Outlook

    private fun outlook() = result(tree { root -> for ((i, n) in listOf("MI", "Sam Lee", "Ivy Stone", "Sam Lee").withIndex()) add(root, 0, 400 + i * 230, w, 630 + i * 230, desc = n, click = true, cls = "android.view.View")
        val s = add(root, 0, 1400, w, 1600, click = true); text(s, 200, 1430, 700, 1490, "Display"); text(s, 200, 1500, 900, 1550, "Dark theme, font size") })
    private fun read(top: Int, vararg lines: String) = lines.mapIndexed { i, s -> LabelRules.Seen(s, Box(190, top + 30 + i * 60, 190 + s.length * 20, top + 75 + i * 60)) } + LabelRules.Seen("MI", Box(62, top + 90, 120, top + 130)) + LabelRules.Seen("10:42", Box(950, top + 32, 1040, top + 70))

    @Test fun aMailRowTellsItsSubjectFromThePicture() {
        val r = outlook()
        assertEquals("the settings row has room for two lines and has them", listOf("MI", "Sam Lee", "Ivy Stone", "Sam Lee"), r.sparse.map { r.targets.first { t -> t.node == it.node }.text })
        val seen = read(400, "Mia Irving", "Budget for the spring fair", "Here are the numbers") + read(630, "Sam Lee", "Keys for the boat house", "They are with him") + read(1090, "Sam Lee", "Lost umbrella", "Is it yours?")
        val rows = r.sparse.associate { it.node to LabelRules.rowLines(it, seen) }
        val now = LabelRules.rowsRead(r, rows)
        assertEquals("the letters in the picture are not its name", listOf("Mia Irving", "Sam Lee", "Ivy Stone", "Sam Lee", "Display · Dark theme, font size"), now.targets.map { it.text })
        assertEquals(listOf("Budget for the spring fair", "Keys for the boat house", "", "Lost umbrella", ""), now.targets.map { it.context })
        val l = LabelBook().assign(now.targets, "app")
        val said = LabelRules.listing(l, w, h, text = LabelRules.reading(now.words + rows.flatMap { (n, s) -> s.map { Words(it.text, it.box, n, ocr = true) } }, l, l, w))
        assertTrue(said.joinToString("\n"), said.any { it == "    │ (ocr) Budget for the spring fair" })
        assertTrue(said.joinToString("\n"), said.any { it.startsWith("    │ (ocr) 10:42") })
        assertFalse(said.any { "│ (ocr) Sam Lee" in it || "MI" in it && "Mia" !in it })
    }

    @Test fun onlyARowWithMoreInItIsRead() {
        fun thumb(vararg lit: Box) = ScreenCacheRules.Thumb(135, 292, ByteArray(135 * 292).also { for (b in lit) for (y in b.top / 8 until b.bottom / 8) for (c in b.left / 8 until b.right / 8) it[y * 135 + c] = 90 })
        val row = SparseRow(1, Box(0, 400, w, 630), "Sam Lee", emptyList())
        assertTrue(LabelRules.inky(thumb(Box(192, 440, 600, 480), Box(192, 500, 700, 540)), row, w))
        assertFalse("empty", LabelRules.inky(thumb(), row, w))
        assertFalse("only the round picture", LabelRules.inky(thumb(Box(40, 450, 150, 560)), row, w))
        assertFalse("only the words it told", LabelRules.inky(thumb(Box(240, 440, 640, 480)), row.copy(holes = listOf(Box(240, 440, 640, 480))), w))
        assertFalse("another row's words", LabelRules.inky(thumb(Box(192, 700, 700, 760)), row, w))
    }

    @Test fun aRowIsKnownAgainAfterScrolling() {
        val a = ByteArray(LabelRules.ROW_COLS * LabelRules.ROW_ROWS) { if (it % 7 == 0) 60 else -20 }
        assertTrue(LabelRules.sameRow(a, a.copyOf().also { for (i in a.indices) it[i] = (it[i] + 9).toByte() }))
        assertFalse(LabelRules.sameRow(a, a.copyOf().also { for (i in 0 until 40) it[i * 5] = 0 }))
        assertTrue("a scroll bar", LabelRules.sameRow(a, a.copyOf().also { for (r in 0 until LabelRules.ROW_ROWS) it[r * LabelRules.ROW_COLS + LabelRules.ROW_COLS - 1] = 100 }))
    }

    @Test fun aToggleIsNotNamedByTheButtonBesideIt() {
        val nodes = tree { root -> val bar = add(root, 0, 200, w, 340); add(bar, 0, 210, 520, 330, cls = "android.widget.CompoundButton", check = true, click = true, id = "focused_toggle"); add(bar, 940, 210, w, 330, desc = "Filter", cls = "android.widget.ImageButton", click = true, id = "filter_button") }
        val r = result(nodes)
        assertEquals(listOf("check" to "", "button" to "Filter"), r.targets.map { it.kind to it.text })
        val drawn = LabelRules.merge(r.targets, r.known, listOf(LabelRules.Seen("Focused", Box(60, 240, 220, 290)), LabelRules.Seen("Other", Box(330, 240, 450, 290))), emptyList(), w, h)
        assertTrue("the picture is asked", LabelRules.unnamed(r.targets, w.toLong() * h).any { it.id == "focused_toggle" })
        assertEquals("Focused / Other", drawn.first { it.id == "focused_toggle" }.text)
        // Its own words, though Android calls them hidden.
        val own = nodes.toMutableList().also { it.add(3, TreeNode(2, 0, Box(60, 220, 220, 320), "TextView", text = "Focused", visible = false)); it[4] = it[4].copy(parent = 1) }
        assertEquals("Focused", result(own).targets.first { it.kind == "check" }.text)
        // The words beside a switch still name it.
        val row = result(tree { root -> val b = add(root, 0, 200, w, 400); val m = add(b, 0, 200, 850, 400, click = true); text(m, 60, 260, 300, 320, "Wi-Fi"); add(b, 900, 250, 1040, 350, cls = "android.widget.Switch", check = true, click = true) })
        assertEquals(listOf("item" to "Wi-Fi", "switch" to "Wi-Fi"), row.targets.map { it.kind to it.text })
    }

    @Test fun lettersInARowsPictureAreNotItsName() {
        val r = result(tree { root -> val m = add(root, 0, 400, w, 630, click = true); text(m, 40, 450, 150, 560, "MI"); text(m, 190, 430, 600, 480, "Mia Irving"); text(m, 190, 500, 800, 550, "Budget"); add(root, 0, 700, 150, 800, text = "OK", cls = "Button", click = true) })
        assertEquals(listOf("Mia Irving · Budget", "OK"), r.targets.map { it.text })
    }

    @Test fun aScrollAreaIsItsMiddle() {
        val r = result(tree { root -> val s = add(root, 0, 300, w, 2100, scroll = true); for (i in 0 until 6) { val p = add(s, 0, 300 + i * 300, w, 600 + i * 300, click = true); text(p, 40, 350 + i * 300, 400, 400 + i * 300, "Post $i"); add(p, 560, 500 + i * 300, 720, 590 + i * 300, desc = "Like", cls = "Button", click = true) } })
        assertEquals(540 to 1200, r.targets.first { it.kind == "scroll" }.let { it.x to it.y })
    }

    // -------------------------------------------------------- 7. noise

    @Test fun namesOfPartsAndNumbersOfPicturesAreNotText() {
        for (s in listOf("avatar_container", "feed_item_header", "feed_x1", "story_thumbnail_container", "primary_button")) assertTrue(s, NodeWords.idLike(s))
        for (s in listOf("nora_field", "Nora_Container", "see you", "container", "sam_lee_92")) assertFalse(s, NodeWords.idLike(s))
        assertFalse("a user's name, shown", NodeWords.idLike("the_photo", seen = true)); assertTrue(NodeWords.idLike("row_container", seen = true))
        assertNull(NodeWords.readable("2131232941", null, seen = true)); assertNull(NodeWords.readable("5550100", null, seen = false))
        assertEquals("a code or a phone number on screen stays", "5550100", NodeWords.readable("5550100", null, seen = true))
        assertEquals("Nora posted a photo", NodeWords.readable("2131232941 Nora posted a photo", null, seen = true))
        for (s in listOf("primaryCta", "openCameraButton")) assertTrue(s, NodeWords.internal(s))
        for (s in listOf("iPhone", "eBay", "macOS", "Play", "iCloud", "play")) assertFalse(s, NodeWords.internal(s))
    }

    @Test fun anInternalWordIsAnIdNotAName() {
        val r = result(tree { root -> add(root, 0, 500, 300, 640, desc = "primaryCta", cls = "android.widget.Button", click = true) })
        assertEquals(Triple("button", "", "primaryCta"), r.targets.single().let { Triple(it.kind, it.text, it.id) })
        assertFalse('"' in LabelRules.brief(labels(r).single()))
        assertEquals("nor as text under it", 1, lines(r).size)
    }

    @Test fun theSameLineTwiceIsSaidOnce() {
        val r = result(tree { root -> val m = add(root, 0, 500, w, 700, desc = "End", click = true); text(m, 60, 620, 500, 670, "Sent at 23:30, Seen"); text(m, 520, 620, 960, 670, "Sent at 23:30, Seen")
            val two = add(root, 0, 800, w, 1000, desc = "End 2", click = true); text(two, 60, 820, 500, 870, "Sent at 23:31"); text(two, 60, 900, 500, 950, "Sent at 23:31")
            text(root, 40, 1200, 200, 1250, "ok"); text(root, 40, 1400, 200, 1450, "ok"); text(root, 40, 1600, 500, 1690, "sent"); text(root, 40, 1690, 500, 1780, "sent") })
        val all = lines(r)
        assertEquals(all.joinToString("\n"), 1, all.count { "23:30" in it }); assertFalse(all.any { "Seen  Sent" in it })
        assertEquals(1, all.count { "23:31" in it })
        assertEquals("two messages", 2, all.count { it == "│ ok" })
        assertEquals("two messages, one right under the other", 2, all.count { it == "│ sent" })
    }

    @Test fun aLongNameThatIsAlsoItsOnlyLineIsSaidOnceInFull() {
        val s = "A message that is somewhat longer than sixty letters but still fits a line"
        val all = lines(result(tree { root -> val m = add(root, 0, 500, w, 700, click = true); text(m, 40, 520, 1000, 680, s) }))
        assertEquals(all.joinToString("\n"), 1, all.size); assertTrue("\"$s\"" in all[0])
    }

    @Test fun theEdgeHandleIsLeftOut() {
        assertTrue(LabelRules.edgeHandle("com.samsung.android.app.cocktailbarservice", Box(1050, 500, 1080, 900), w))
        assertFalse("the panel itself, opened", LabelRules.edgeHandle("com.samsung.android.app.cocktailbarservice", Box(400, 0, 1080, h), w))
        val l = labels(result(tree { root -> add(root, 1050, 500, 1080, 900, desc = "Edge panels", id = "trigger_container", click = true); add(root, 0, 500, 300, 640, text = "Send", click = true) }))
        assertEquals(listOf("Send"), LabelRules.compact(l).map { it.target.text }); assertEquals(2, l.size)
        val words = listOf(Words("Edge panels", l.first { it.target.id != null }.target.box, l.first { it.target.id != null }.target.node))
        assertEquals(0, LabelRules.reading(words, l, LabelRules.compact(l), w).size)
    }

    @Test fun forceIsForTapsOnly() {
        assertEquals("Nora" to true, LabelArgs.action(listOf("tap", "Nora", "--force"), { false })!!.let { it.label to it.force })
        assertNull("a bare position stays that", LabelArgs.action(listOf("tap", "10", "20", "--force"), { false }))
        assertNotNull(LabelArgs.action(listOf("tap", "XD"), { true }))
    }
}
