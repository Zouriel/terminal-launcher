package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneBridgeActions
import com.zouriel.asl.phone.PhoneBridgeConfig
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneCommandRegistry
import com.zouriel.asl.phone.PhoneError
import com.zouriel.asl.phone.PhoneReply
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

/** `phone show`: grammar, sniffing, caps, routing, the over-app card's geometry, and the CLI. */
class PhoneShowTest {
    private lateinit var root: File
    private lateinit var cache: File

    @Before fun setUp() {
        root = Files.createTempDirectory("show-rootfs").toFile()
        cache = Files.createTempDirectory("show-cache").toFile()
    }

    @After fun tearDown() {
        root.deleteRecursively()
        cache.deleteRecursively()
    }

    private fun refused(block: () -> Unit): String = try {
        block()
        throw AssertionError("expected a refusal")
    } catch (e: PhoneError) {
        e.message.orEmpty()
    }

    private val png = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13)
    private val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xe0.toByte(), 0, 16)
    private val webp = "RIFF\u0000\u0000\u0000\u0000WEBPVP8 ".toByteArray(Charsets.ISO_8859_1)
    private val gif = "GIF89a\u0001\u0000".toByteArray(Charsets.ISO_8859_1)

    /** A file in Arch ([guest] like "/root/x") and its real place. */
    private fun guestFile(guest: String, bytes: ByteArray): File =
        File(root, guest.removePrefix("/")).apply { parentFile.mkdirs(); writeBytes(bytes) }

    @Test fun viewerTakesKeysOnlyWhileItsTextIsUsed() {
        val notFocusable = android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        val outside = android.view.WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
        val notModal = android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        // Opened: not focusable, so the app below keeps its keyboard; outside touches still go there.
        val idle = ViewerFocus.flags(false)
        assertTrue(idle and notFocusable != 0)
        assertTrue(idle and outside != 0 && idle and notModal != 0)
        // Using the text: focusable (selection, copy, Back), still not modal.
        val using = ViewerFocus.flags(true)
        assertEquals(0, using and notFocusable)
        assertTrue(using and outside != 0 && using and notModal != 0)
        assertTrue(ViewerFocus.takesFocus(hasText = true, inText = true))
        assertFalse(ViewerFocus.takesFocus(hasText = true, inText = false)) // the header, the copy button
        assertFalse(ViewerFocus.takesFocus(hasText = false, inText = false)) // a picture: pinch needs no keys
    }

    @Test fun showCachePrunesOnlyOldPictures() {
        val now = 1_000_000_000L
        fun name(agoMs: Long, n: Int) = "show-${now - agoMs}-$n"
        val fresh = (1..5).map { name(it * 1000L, it) }
        // Fresh pictures stay, however many came in the last ten minutes (up to the burst cap).
        assertEquals(emptyList<String>(), ShowCache.stale(fresh, now))
        // Older than ten minutes: gone, unless among the newest three.
        val old = listOf(name(ShowCache.MAX_AGE_MS + 1, 7), name(ShowCache.MAX_AGE_MS * 3, 8))
        assertEquals(old, ShowCache.stale(fresh + old, now))
        assertEquals(emptyList<String>(), ShowCache.stale(old, now))
        assertEquals(listOf(old[1]), ShowCache.stale(listOf(old[1], old[0], fresh[0], fresh[1]).shuffled(), now))
        // Exactly ten minutes old still stays.
        assertEquals(emptyList<String>(), ShowCache.stale(listOf(name(0, 1), name(0, 2), name(0, 3), name(ShowCache.MAX_AGE_MS, 4)), now))
        // A burst: past the cap the oldest go even if young.
        val burst = (1..ShowCache.MAX_FILES + 2).map { name(it.toLong(), it) }
        assertEquals(burst.takeLast(2), ShowCache.stale(burst.shuffled(), now))
        // Same millisecond: the counter orders them.
        val sameMs = (1..4).map { "show-${now - ShowCache.MAX_AGE_MS - 5}-$it" }
        assertEquals(listOf(sameMs[0]), ShowCache.stale(sameMs, now))
        // Names it doesn't know count as old.
        assertEquals(listOf("stray"), ShowCache.stale(fresh.take(3) + "stray", now))
    }

    @Test fun grammar() {
        assertEquals(ShowRequest(path = "/root/a.png"), PhoneShowText.parse(listOf("show", "/root/a.png")))
        assertEquals(ShowRequest(text = "hi there", title = "Note"), PhoneShowText.parse(listOf("show", "--text", "hi there", "--title", "Note")))
        for (bad in listOf(
            listOf("show"),
            listOf("show", "a", "b"),
            listOf("show", "a", "--text", "b"),
            listOf("show", "--text"),
            listOf("show", "--title"),
            listOf("show", "--bogus"),
            listOf("show", "--title", "only a title"),
        )) assertTrue(bad.toString(), refused { PhoneShowText.parse(bad) }.contains("usage: phone show"))
    }

    @Test fun imagesAreKnownByTheirBytesNeverTheirName() {
        for (image in listOf(png, jpeg, webp, gif)) assertTrue(PhoneShowText.sniff(image))
        assertFalse(PhoneShowText.sniff("hello\n".toByteArray()))
        assertFalse(PhoneShowText.sniff("RIFF....WAVE".toByteArray()))
        assertFalse(PhoneShowText.sniff(byteArrayOf(0x89.toByte(), 0x50)))
        val store = { f: File -> File(cache, "copy").also { f.copyTo(it, true) } }
        // A picture called .txt is a picture; text called .png is text.
        val picture = PhoneShowText.load(guestFile("/root/notes.txt", png), "", store)
        assertEquals(ShowKind.IMAGE, picture.kind)
        val text = PhoneShowText.load(guestFile("/root/shot.png", "just words".toByteArray()), "", store)
        assertEquals(ShowKind.TEXT, text.kind)
        assertEquals("just words", text.text)
        // Forced text reads even image bytes as text.
        assertEquals(ShowKind.TEXT, PhoneShowText.load(guestFile("/root/forced", png), "", store, asText = true).kind)
    }

    @Test fun capsAndClearErrors() {
        val store = { f: File -> f }
        // Images over 20 MB are refused (sparse: no 20 MB written).
        val big = guestFile("/root/big.png", png)
        RandomAccessFile(big, "rw").use { it.setLength(PhoneShowText.MAX_IMAGE_BYTES + 1) }
        assertTrue(refused { PhoneShowText.load(big, "", store) }.contains("too large"))
        val atCap = guestFile("/root/ok.png", png)
        RandomAccessFile(atCap, "rw").use { it.setLength(PhoneShowText.MAX_IMAGE_BYTES) }
        assertEquals(ShowKind.IMAGE, PhoneShowText.load(atCap, "", store).kind)

        // Text over 200 KB is cut, on a character, with a note.
        val euro = "€" // 3 bytes in UTF-8
        val long = guestFile("/root/long.txt", euro.repeat(100_000).toByteArray())
        val cut = PhoneShowText.load(long, "", store)
        assertTrue(cut.truncated)
        val body = cut.text!!.substringBefore("\n\n[cut:")
        assertTrue(body.all { it == '€' })
        assertTrue(body.toByteArray().size <= PhoneShowText.MAX_TEXT_BYTES)
        assertTrue(cut.text!!, cut.text!!.endsWith("[cut: showing the first 200 KB of 293 KB]"))
        assertFalse(PhoneShowText.load(guestFile("/root/short.txt", "ok".toByteArray()), "", store).truncated)
        assertTrue(PhoneShowText.fromText("x".repeat(300_000), "").truncated)

        assertTrue(refused { PhoneShowText.load(guestFile("/root/empty", ByteArray(0)), "", store) }.contains("empty"))
        assertTrue(refused { PhoneShowText.load(guestFile("/root/bin", byteArrayOf(1, 2, 0, 3)), "", store) }.contains("not an image"))
        assertTrue(refused { PhoneShowText.load(File(root, "root/missing"), "", store) }.contains("no such file"))
        assertTrue(refused { PhoneShowText.fromText("  \n", "") }.contains("nothing to show"))
    }

    @Test fun routing() {
        assertEquals(ShowRoute.FLUTTER, PhoneShowText.route(launcherInFront = true, flutterListening = true, canDrawOverlays = true))
        assertEquals(ShowRoute.FLUTTER, PhoneShowText.route(launcherInFront = true, flutterListening = true, canDrawOverlays = false))
        assertEquals(ShowRoute.OVERLAY, PhoneShowText.route(launcherInFront = false, flutterListening = true, canDrawOverlays = true))
        assertEquals(ShowRoute.OVERLAY, PhoneShowText.route(launcherInFront = false, flutterListening = false, canDrawOverlays = true))
        assertEquals(ShowRoute.LAUNCHER, PhoneShowText.route(launcherInFront = false, flutterListening = true, canDrawOverlays = false))
        assertEquals(ShowRoute.LAUNCHER, PhoneShowText.route(launcherInFront = true, flutterListening = false, canDrawOverlays = true))
    }

    private class Host(var front: Boolean, var listening: Boolean = true, var overlays: Boolean = true) : PhoneShowHost {
        val flutter = mutableListOf<String>()
        val over = mutableListOf<ShowContent>()
        val launcher = mutableListOf<String>()
        override fun launcherInFront() = front
        override fun flutterListening() = listening
        override fun canDrawOverlays() = overlays
        override fun toFlutter(event: String) { flutter += event }
        override fun overApp(content: ShowContent) { over += content }
        override fun bringLauncher(event: String) { launcher += event }
    }

    @Test fun theCommandStoresThenRoutesAndAnswersAtOnce() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        guestFile("/root/shot.png", png)

        val reply = show.handle(listOf("show", "/root/shot.png", "--title", "PC screen"))
        assertEquals("shown", reply.text)
        val event = host.flutter.single()
        assertTrue(event.startsWith("agentShow:"))
        val json = JSONObject(event.removePrefix("agentShow:"))
        assertEquals("image", json.getString("kind"))
        assertEquals("PC screen", json.getString("title"))
        // A copy in the app's cache: the agent may delete its own file now.
        val stored = File(json.getString("path"))
        assertTrue(stored.path.startsWith(File(cache, "phone-show").path))
        assertTrue(stored.readBytes().contentEquals(png))
        File(root, "root/shot.png").delete()
        assertTrue(stored.isFile)

        // Another app in front: over it.
        host.front = false
        show.handle(listOf("show", "--text", "hello"))
        assertEquals("hello", host.over.single().text)
        // No overlay permission: the launcher comes forward with it.
        host.overlays = false
        show.handle(listOf("show", "--text", "again"))
        assertEquals("again", JSONObject(host.launcher.single().removePrefix("agentShow:")).getString("text"))

        // Recent pictures stay (the launcher may still be reading one); old ones go.
        val dir = File(cache, "phone-show")
        val old = (1..4).map { File(dir, "show-${System.currentTimeMillis() - ShowCache.MAX_AGE_MS - it * 1000L}-$it").apply { writeBytes(png) } }
        repeat(5) { show.handle(listOf("show", "/root/notes.txt".also { guestFile(it, png) })) }
        assertEquals(6, dir.listFiles()!!.size)
        assertTrue(stored.isFile)
        assertTrue(old.none { it.exists() })

        // Errors come back as the command's error.
        assertTrue(PhoneCommandRegistry(listOf(show)).dispatch(listOf("show", "/root/none"))!!.text.contains("no such file"))
    }

    @Test fun overAppCardGrowsFromThePillAndStaysOnScreen() {
        val s = PillSizes.of(3f)
        val (sw, sh) = 1080 to 2200
        val (px, py) = PillLayout.defaultPill(s, sw, sh)
        val pill = PillRect(px, py, s.pillW, s.pillH)
        val big = PillViewerLayout.layout(pill, s, sw, sh, Int.MAX_VALUE)
        val cardW = big.card.right - big.card.left
        val cardH = big.card.bottom - big.card.top
        assertEquals(sw - 2 * 24f, cardW, 0.5f) // 420dp is wider than 1080 - 16dp
        assertEquals(sh * 0.7f, cardH, 1f)
        // Its top at the pill's top, centred on it; grows from the pill's centre.
        assertEquals(pill.y.toFloat(), big.window.y + big.card.top, 0.5f)
        assertEquals(pill.x + pill.w / 2f, big.window.x + big.card.left + cardW / 2, 1f)
        assertEquals(pill.w / 2f + (pill.x - (big.window.x + big.card.left)), big.pivotX, 1f)
        assertEquals(s.pillW / cardW, big.startScaleX, 0.01f)
        assertEquals(1f, PillViewerLayout.scale(big.startScaleX, 1.0), 1e-6f)
        assertEquals(big.startScaleY, PillViewerLayout.scale(big.startScaleY, 0.0), 1e-6f)
        // The window has room for the overshoot and stays on screen.
        assertTrue(big.window.x >= 0 && big.window.right <= sw && big.window.y >= 0 && big.window.bottom <= sh)
        assertTrue(big.window.bottom >= big.window.y + big.card.bottom + 1)

        // Short text: a short card (but not tiny).
        val small = PillViewerLayout.layout(pill, s, sw, sh, 100)
        assertEquals(96 * 3f, small.card.bottom - small.card.top, 0.5f)
        // A pill low on the screen: the card grows up from its bottom.
        val low = PillRect(40, sh - 200, s.pillW, s.pillH)
        val up = PillViewerLayout.layout(low, s, sw, sh, Int.MAX_VALUE)
        assertEquals(low.bottom.toFloat(), up.window.y + up.card.bottom, 0.5f)
        assertTrue(up.window.x + up.card.left >= 24f - 0.5f)
    }

    @Test fun pictureZoomStaysBetweenFitAndFiveAndCantBePushedOff() {
        val z = ZoomState(1000f, 1000f, 2000f, 1000f) // a wide picture: fit 0.5, letterboxed
        assertEquals(0.5f, z.scale, 1e-6f)
        assertEquals(250f, z.ty, 1e-3f)
        z.zoomBy(0.5f, 500f, 500f)
        assertEquals(1f, z.zoom, 1e-6f) // never smaller than fit
        z.zoomBy(100f, 500f, 500f)
        assertEquals(ZoomState.MAX, z.zoom, 1e-6f)
        z.panBy(1e6f, 1e6f)
        assertEquals(0f, z.tx, 1e-3f)
        assertEquals(0f, z.ty, 1e-3f)
        z.panBy(-1e7f, -1e7f)
        assertEquals(1000f - 2000f * 0.5f * 5f, z.tx, 1e-2f)
        z.toggle(500f, 500f)
        assertEquals(1f, z.zoom, 1e-6f)
        z.toggle(500f, 500f)
        assertEquals(ZoomState.DOUBLE_TAP, z.zoom, 1e-6f)
    }

    // ------------------------------------------------------------ the shell script

    private class NoActions : PhoneBridgeActions {
        private fun no(): PhoneReply = PhoneReply.fail("not here")
        override fun open(target: String) = no()
        override fun share(text: String?, path: String?) = no()
        override fun clipboardGet() = no()
        override fun clipboardSet(text: String) = no()
        override fun battery() = no()
        override fun vibrate(ms: Long) = no()
        override fun torch(on: Boolean) = no()
        override fun info() = no()
        override fun wifi(args: List<String>) = no()
        override fun bluetooth(args: List<String>) = no()
    }

    /** Records what `show` was sent, reading a file argument while it still exists. */
    private class Recorder : PhoneCommandHandler {
        override val names = setOf("show")
        val calls = CopyOnWriteArrayList<List<String>>()
        val fileContents = CopyOnWriteArrayList<ByteArray?>()
        override fun handle(args: List<String>): PhoneReply {
            calls += args
            val file = args.drop(1).firstOrNull { it.startsWith("/") }?.let(::File)
            fileContents += file?.takeIf { it.isFile }?.readBytes()
            return PhoneReply.done("shown")
        }
    }

    private data class Run(val code: Int, val out: String, val err: String)

    private fun script(): File {
        var here = File(System.getProperty("user.dir")).absoluteFile
        while (!File(here, "src/main/assets/rootfs-overlay/usr/local/bin/phone").isFile && here.parentFile != null) {
            if (File(here, "android/app/src/main/assets/rootfs-overlay/usr/local/bin/phone").isFile) return File(here, "android/app/src/main/assets/rootfs-overlay/usr/local/bin/phone")
            here = here.parentFile
        }
        return File(here, "src/main/assets/rootfs-overlay/usr/local/bin/phone")
    }

    private fun run(home: File, bridge: File, vararg args: String, stdin: ByteArray? = null, cwd: File = home): Run {
        val p = ProcessBuilder(listOf("bash", script().path) + args).directory(cwd).apply {
            environment()["PHONE_BRIDGE_FILE"] = bridge.path
            environment()["HOME"] = home.path
        }.start()
        p.outputStream.use { if (stdin != null) it.write(stdin) }
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(20, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    @Test fun theCliSendsAFileTextOrStdinAndCleansUp() {
        val recorder = Recorder()
        val server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(recorder)), PhoneBridgeConfig("etc/tl-test"))
        server.start()
        val home = Files.createTempDirectory("show-home").toFile()
        try {
            val bridge = File(root, "etc/tl-test/bridge")
            File(home, "shot.png").writeBytes(png)

            // A file named from this folder goes as its full path.
            val file = run(home, bridge, "show", "shot.png", "--title", "My PC")
            assertEquals(file.err, 0, file.code)
            assertEquals("shown", file.out)
            assertEquals(listOf("show", "${home.canonicalPath}/shot.png", "--title", "My PC"), recorder.calls.last())

            // --text goes as text.
            assertEquals(0, run(home, bridge, "show", "--text", "multi\nline ✓").code)
            assertEquals(listOf("show", "--text", "multi\nline ✓"), recorder.calls.last())

            // --json still works with it.
            assertEquals(0, run(home, bridge, "--json", "show", "--text", "j").code)
            assertEquals(listOf("show", "--text", "j"), recorder.calls.last())

            // No source and stdin isn't a terminal: stdin, through a temporary file that is removed after.
            val piped = run(home, bridge, "show", "--title", "log", stdin = "from a pipe\n".toByteArray())
            assertEquals(piped.err, 0, piped.code)
            val call = recorder.calls.last()
            assertEquals(listOf("show", "--title", "log"), call.take(3))
            assertTrue(call[3], call[3].startsWith("${home.path}/.cache/phone-show/"))
            assertEquals("from a pipe\n", String(recorder.fileContents.last()!!))
            assertFalse(File(call[3]).exists())
            // Binary on stdin (a picture) arrives byte for byte.
            assertEquals(0, run(home, bridge, "show", stdin = png).code)
            assertTrue(recorder.fileContents.last()!!.contentEquals(png))

            // As long as one argument may be (Linux allows 128 KB).
            val long = "y".repeat(120_000)
            assertEquals(0, run(home, bridge, "show", "--text", long).code)
            assertEquals(long, recorder.calls.last()[2])

            val before = recorder.calls.size
            val empty = run(home, bridge, "show", stdin = ByteArray(0))
            assertEquals(1, empty.code)
            assertTrue(empty.err, empty.err.contains("nothing to show"))
            val missing = run(home, bridge, "show", "nope.png")
            assertEquals(1, missing.code)
            assertTrue(missing.err, missing.err.contains("no such file: nope.png"))
            for (bad in listOf(arrayOf("show", "shot.png", "--bogus"), arrayOf("show", "shot.png", "--text", "x"), arrayOf("show", "--text"), arrayOf("show", "--title"))) {
                val r = run(home, bridge, *bad)
                assertEquals(bad.toList().toString(), 1, r.code)
                assertTrue(r.err, r.err.contains("usage: phone show"))
            }
            assertEquals(before, recorder.calls.size)
            assertFalse(File(home, ".cache/phone-show").listFiles()!!.any())

            assertTrue(run(home, bridge, "help").out.contains("show <image-or-text-file>"))
        } finally {
            server.close()
            home.deleteRecursively()
        }
    }

    @Test fun theAgentsAreToldAboutIt() {
        val docs = File(script().parentFile.parentFile.parentFile.parentFile, "usr/share/terminal-launcher")
        for (name in listOf("rules.md", "AGENTS.md", "skills/phone/SKILL.md")) {
            assertTrue(name, File(docs, name).readText().contains("phone show"))
        }
    }

    @Test fun eventCarriesTextOrPath() {
        val text = JSONObject(PhoneShowText.event(ShowContent(ShowKind.TEXT, "t", text = "a\"b\n")).removePrefix("agentShow:"))
        assertEquals("text", text.getString("kind"))
        assertEquals("a\"b\n", text.getString("text"))
        assertTrue(text.isNull("path"))
    }
}
