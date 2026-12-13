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

/** `phone show`: grammar, sniffing, caps, routing, the canvas blocks, the over-app card's geometry, and the CLI. */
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


    @Test fun showCachePrunesOnlyOldFiles() {
        val now = 1_000_000_000_000L
        fun name(agoMs: Long, n: Int, ext: String = "") = "show-${now - agoMs}-$n$ext"
        val fresh = (1..5).map { name(it * 1000L, it, ".img") }
        // Fresh files stay, however many came lately (up to the burst cap).
        assertEquals(emptyList<String>(), ShowCache.stale(fresh, now))
        // Older than the canvas keeps them: gone, unless among the newest three.
        val old = listOf(name(ShowCache.MAX_AGE_MS + 1, 7), name(ShowCache.MAX_AGE_MS * 3, 8, "-p2.jpg"))
        assertEquals(old, ShowCache.stale(fresh + old, now))
        assertEquals(emptyList<String>(), ShowCache.stale(old, now))
        assertEquals(listOf(old[1]), ShowCache.stale(listOf(old[1], old[0], fresh[0], fresh[1]).shuffled(), now))
        // A burst: past the cap the oldest go even if young.
        val burst = (1..ShowCache.MAX_FILES + 2).map { name(it.toLong(), it) }
        assertEquals(burst.takeLast(2), ShowCache.stale(burst.shuffled(), now))
        // Too many bytes: the oldest go (never the newest three).
        val videos = (1..8).map { name(it * 1000L, it, ".mp4") }
        val stale = ShowCache.stale(videos, now) { 100L * 1024 * 1024 }
        assertEquals(videos.drop(6), stale)
        assertEquals(emptyList<String>(), ShowCache.stale(videos.take(3), now) { Long.MAX_VALUE / 4 })
        // Names it doesn't know count as old.
        assertEquals(listOf("stray"), ShowCache.stale(fresh.take(3) + "stray", now))
    }

    @Test fun grammar() {
        assertEquals(ShowArgs(listOf(ShowItem.Path("/root/a.png"))), PhoneShowText.parse(listOf("show", "/root/a.png")))
        assertEquals(
            ShowArgs(listOf(ShowItem.Text("hi there")), title = "Note"),
            PhoneShowText.parse(listOf("show", "--text", "hi there", "--title", "Note")),
        )
        // Many items in order, each caption on the item before it, --new anywhere.
        val many = PhoneShowText.parse(listOf("show", "--text", "## Peridot", "/r/a.jpg", "/r/b.jpg", "--caption", "raw", "--new", "https://youtu.be/x", "--caption", "clip"))
        assertEquals(
            listOf(ShowItem.Text("## Peridot"), ShowItem.Path("/r/a.jpg"), ShowItem.Path("/r/b.jpg", "raw"), ShowItem.Url("https://youtu.be/x", "clip")),
            many.items,
        )
        assertTrue(many.fresh)
        // What the script resolved (or couldn't).
        val resolved = PhoneShowText.parse(listOf("show", "--resolved", "https://youtu.be/x\nA title\n{\"User-Agent\":\"UA\"}\nhttps://v.example/1", "--unresolved", "https://vimeo.com/2\nWARNING: x\nERROR: [vimeo] 2: Private video", "https://youtu.be/x"))
        assertEquals(StreamInfo(listOf("https://v.example/1"), "A title", mapOf("User-Agent" to "UA")), resolved.streams["https://youtu.be/x"])
        assertEquals("[vimeo] 2: Private video", resolved.failures["https://vimeo.com/2"])
        for (bad in listOf(
            listOf("show"),
            listOf("show", "--caption", "first"),
            listOf("show", "--text"),
            listOf("show", "--title"),
            listOf("show", "--bogus"),
            listOf("show", "--title", "only a title"),
            listOf("show", "a.png", "--caption"),
        )) assertTrue(bad.toString(), refused { PhoneShowText.parse(bad) }.contains("usage: phone show"))
        assertEquals("a\nb\tc", PhoneShowText.unescape("a\\nb\\tc"))
        assertEquals("real\nline \\n kept", PhoneShowText.unescape("real\nline \\n kept"))
    }

    @Test fun snapshotOnlyCapturesTheExistingCanvas() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        assertTrue(refused { show.handle(listOf("show", "--snapshot", "/root/out.png")) }.contains("no canvas open"))
        host.snapshotCurrent = true
        show.handle(listOf("show", "--snapshot", "/root/out.png"))
        assertEquals(File(root, "root/out.png"), host.snapshotFile)
        assertEquals(ShowArgs(emptyList(), snapshot = "/root/out.png"), PhoneShowText.parse(listOf("show", "--snapshot", "/root/out.png")))
    }

    private class Host(var front: Boolean, var listening: Boolean = true, var overlays: Boolean = true) : PhoneShowHost {
        val flutter = mutableListOf<String>()
        val over = mutableListOf<CanvasUpdate>()
        val launcher = mutableListOf<String>()
        val types = mutableMapOf<String, String>()
        var snapshotCurrent = false
        var snapshotFile: File? = null
        var pdfCount = 3
        override fun launcherInFront() = front
        override fun flutterListening() = listening
        override fun canDrawOverlays() = overlays
        override fun toFlutter(event: String) { flutter += event }
        override fun overApp(update: CanvasUpdate) { over += update }
        override fun bringLauncher(event: String) { launcher += event }
        override fun pdfPages(pdf: File, max: Int, page: (Int) -> File): Int {
            if (!String(pdf.readBytes()).startsWith("%PDF-")) throw IllegalStateException("broken")
            for (i in 1..minOf(max, pdfCount)) page(i).writeBytes(byteArrayOf(1))
            return pdfCount
        }
        override fun contentType(url: String) = types[url]
        override fun download(url: String, target: File, maxBytes: Long): Boolean {
            target.writeBytes("%PDF-1.4 fetched".toByteArray())
            return true
        }
        override fun snapshotCurrent(output: File): Boolean {
            snapshotFile = output
            return snapshotCurrent
        }

        fun lastJson(): JSONObject = JSONObject(flutter.last().removePrefix("agentShow:"))
        fun lastBlocks(): List<JSONObject> = lastJson().getJSONArray("blocks").let { a -> (0 until a.length()).map { a.getJSONObject(it) } }
    }

    private val mp4 = byteArrayOf(0, 0, 0, 0x18) + "ftypmp42".toByteArray() + ByteArray(8)
    private val pdf = "%PDF-1.7\n%stuff".toByteArray()

    @Test fun filesAreKnownByTheirBytesNeverTheirName() {
        for (image in listOf(png, jpeg, webp, gif)) assertTrue(PhoneShowText.sniff(image))
        assertFalse(PhoneShowText.sniff("hello\n".toByteArray()))
        assertFalse(PhoneShowText.sniff("RIFF....WAVE".toByteArray()))
        assertFalse(PhoneShowText.sniff(byteArrayOf(0x89.toByte(), 0x50)))
        assertEquals(ShowKind.VIDEO, PhoneShowText.kind(mp4, "x"))
        assertEquals(ShowKind.VIDEO, PhoneShowText.kind(byteArrayOf(0x1a, 0x45, 0xdf.toByte(), 0xa3.toByte(), 1), "x"))
        assertEquals(ShowKind.PDF, PhoneShowText.kind(pdf, "x.txt"))
        // HEIC is an ftyp file but a picture, not a video.
        assertEquals(ShowKind.TEXT, PhoneShowText.kind(byteArrayOf(0, 0, 0, 0x18) + "ftypheic".toByteArray(), "x"))

        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        guestFile("/root/notes.txt", png)
        guestFile("/root/shot.png", "just words".toByteArray())
        guestFile("/root/clip.bin", mp4)
        guestFile("/root/doc", pdf)
        show.handle(listOf("show", "/root/notes.txt", "/root/shot.png", "/root/clip.bin", "/root/doc"))
        val blocks = host.lastBlocks()
        assertEquals(listOf("gallery", "mono", "video", "pdf"), blocks.map { it.getString("type") })
        assertEquals("just words", blocks[1].getString("text"))
        assertTrue(File(blocks[2].getString("path")).readBytes().contentEquals(mp4))
        assertEquals(3, blocks[3].getJSONArray("pages").length())
        assertEquals(3, blocks[3].getInt("pageCount"))
    }

    @Test fun capsAndClearErrors() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        fun one(vararg args: String) = show.handle(listOf("show") + args).let { host.lastBlocks().single() }
        // Images over 20 MB are refused (sparse: nothing that big is written).
        val big = guestFile("/root/big.png", png)
        RandomAccessFile(big, "rw").use { it.setLength(PhoneShowText.MAX_IMAGE_BYTES + 1) }
        assertTrue(refused { show.handle(listOf("show", "/root/big.png")) }.contains("too large"))
        val atCap = guestFile("/root/ok.png", png)
        RandomAccessFile(atCap, "rw").use { it.setLength(PhoneShowText.MAX_IMAGE_BYTES) }
        assertEquals("gallery", one("/root/ok.png").getString("type"))
        // Videos up to 100 MB.
        val video = guestFile("/root/v.mp4", mp4)
        RandomAccessFile(video, "rw").use { it.setLength(PhoneShowText.MAX_VIDEO_BYTES) }
        assertEquals("video", one("/root/v.mp4").getString("type"))
        RandomAccessFile(video, "rw").use { it.setLength(PhoneShowText.MAX_VIDEO_BYTES + 1) }
        assertTrue(refused { show.handle(listOf("show", "/root/v.mp4")) }.contains("video is too large"))
        File(cache, "phone-show").listFiles()!!.forEach { it.delete() }

        // Text over 200 KB is cut, on a character, with a note.
        val euro = "€" // 3 bytes in UTF-8
        guestFile("/root/long.txt", euro.repeat(100_000).toByteArray())
        val cut = one("/root/long.txt")
        assertTrue(cut.getBoolean("truncated"))
        val body = cut.getString("text").substringBefore("\n\n[cut:")
        assertTrue(body.all { it == '€' })
        assertTrue(body.toByteArray().size <= PhoneShowText.MAX_TEXT_BYTES)
        assertTrue(cut.getString("text").endsWith("[cut: showing the first 200 KB of 293 KB]"))
        guestFile("/root/short.txt", "ok".toByteArray())
        assertFalse(one("/root/short.txt").getBoolean("truncated"))
        assertTrue(one("--text", "x".repeat(300_000)).getBoolean("truncated"))

        assertTrue(refused { show.handle(listOf("show", "/root/empty".also { guestFile(it, ByteArray(0)) })) }.contains("empty"))
        assertTrue(refused { show.handle(listOf("show", "/root/bin".also { guestFile(it, byteArrayOf(1, 2, 0, 3)) })) }.contains("not a picture, video, PDF or text"))
        assertTrue(refused { show.handle(listOf("show", "/root/missing")) }.contains("no such file"))
        assertTrue(refused { show.handle(listOf("show", "--text", "  \n")) }.contains("nothing to show"))
        // A PDF that can't be read: a notice in the canvas, not a failed command.
        guestFile("/root/bad.pdf", "%PDF-".toByteArray())
        host.pdfCount = 0
        assertEquals("notice", one("/root/bad.pdf").getString("type"))
    }

    @Test fun routing() {
        assertEquals(ShowRoute.FLUTTER, PhoneShowText.route(launcherInFront = true, flutterListening = true, canDrawOverlays = true))
        assertEquals(ShowRoute.FLUTTER, PhoneShowText.route(launcherInFront = true, flutterListening = true, canDrawOverlays = false))
        assertEquals(ShowRoute.OVERLAY, PhoneShowText.route(launcherInFront = false, flutterListening = true, canDrawOverlays = true))
        assertEquals(ShowRoute.OVERLAY, PhoneShowText.route(launcherInFront = false, flutterListening = false, canDrawOverlays = true))
        assertEquals(ShowRoute.LAUNCHER, PhoneShowText.route(launcherInFront = false, flutterListening = true, canDrawOverlays = false))
        assertEquals(ShowRoute.LAUNCHER, PhoneShowText.route(launcherInFront = true, flutterListening = false, canDrawOverlays = true))
    }

    @Test fun theCommandStoresThenRoutesAndAnswersAtOnce() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        guestFile("/root/shot.png", png)

        val reply = show.handle(listOf("show", "/root/shot.png", "--title", "PC screen"))
        assertTrue(reply.text, reply.text.startsWith("shown 1 item:"))
        val event = host.flutter.single()
        assertTrue(event.startsWith("agentShow:"))
        val json = host.lastJson()
        assertEquals("PC screen", json.getString("title"))
        assertFalse(json.getBoolean("new"))
        val image = host.lastBlocks().single().getJSONArray("images").getJSONObject(0)
        // A copy in the app's cache: the agent may delete its own file now.
        val stored = File(image.getString("path"))
        assertTrue(stored.path.startsWith(File(cache, "phone-show").path))
        assertTrue(stored.readBytes().contentEquals(png))
        File(root, "root/shot.png").delete()
        assertTrue(stored.isFile)

        // Several items carry a status for every canvas entry.
        guestFile("/root/a.png", png)
        assertTrue(show.handle(listOf("show", "--text", "hi", "/root/a.png", "/root/a.png", "--new")).text.startsWith("shown 3 items:"))
        assertTrue(host.lastJson().getBoolean("new"))

        // Another app in front: over it.
        host.front = false
        show.handle(listOf("show", "--text", "hello"))
        val over = host.over.single().blocks.single() as CanvasBlock.Text
        assertEquals("hello", (over.nodes.single() as MdNode.Paragraph).runs.single().text)
        // No overlay permission: the launcher comes forward with it.
        host.overlays = false
        show.handle(listOf("show", "--text", "again"))
        assertEquals("text", JSONObject(host.launcher.single().removePrefix("agentShow:")).getJSONArray("blocks").getJSONObject(0).getString("type"))

        // Recent files stay (a viewer may still be reading one); old ones go.
        val dir = File(cache, "phone-show")
        val old = (1..4).map { File(dir, "show-${System.currentTimeMillis() - ShowCache.MAX_AGE_MS - it * 1000L}-$it.img").apply { writeBytes(png) } }
        val before = dir.listFiles()!!.size - old.size
        host.front = true
        host.overlays = true
        repeat(5) { show.handle(listOf("show", "/root/notes.txt".also { guestFile(it, png) })) }
        assertEquals(before + 5, dir.listFiles()!!.size)
        assertTrue(stored.isFile)
        assertTrue(old.none { it.exists() })

        // Errors come back as the command's error.
        assertTrue(PhoneCommandRegistry(listOf(show)).dispatch(listOf("show", "/root/none"))!!.text.contains("no such file"))
    }

    @Test fun argsBuildBlocksInOrderWithGalleriesAndCaptions() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        guestFile("/root/a.jpg", jpeg)
        guestFile("/root/b.jpg", jpeg)
        guestFile("/root/c.png", png)
        guestFile("/root/clip.mp4", mp4)
        show.handle(listOf(
            "show", "--text", "## Peridot\\nAugust birthstone",
            "/root/a.jpg", "--caption", "raw", "/root/b.jpg", "https://img.example/c.webp?w=2", "--caption", "cut",
            "--text", "More text",
            "/root/clip.mp4", "--caption", "a clip",
            "/root/c.png",
            "--resolved", "https://youtu.be/abc\nSong\n{\"Referer\":\"https://www.youtube.com/\"}\nhttps://rr.example/videoplayback?a=1",
            "https://youtu.be/abc",
        ))
        val blocks = host.lastBlocks()
        assertEquals(listOf("text", "gallery", "text", "video", "gallery", "video"), blocks.map { it.getString("type") })
        // "\n" typed in a shell's quotes is a line break; Markdown headings render.
        val nodes = blocks[0].getJSONArray("nodes")
        assertEquals("h", nodes.getJSONObject(0).getString("t"))
        assertEquals(2, nodes.getJSONObject(0).getInt("level"))
        assertEquals("August birthstone", nodes.getJSONObject(1).getJSONArray("runs").getJSONObject(0).getString("text"))
        // Three pictures given together: one gallery, captions on each.
        val images = blocks[1].getJSONArray("images")
        assertEquals(3, images.length())
        assertEquals("raw", images.getJSONObject(0).getString("caption"))
        assertEquals("", images.getJSONObject(1).getString("caption"))
        assertEquals("https://img.example/c.webp?w=2", images.getJSONObject(2).getString("url"))
        assertTrue(images.getJSONObject(2).isNull("path") || !images.getJSONObject(2).has("path"))
        assertEquals("cut", images.getJSONObject(2).getString("caption"))
        assertEquals("a clip", blocks[3].getString("caption"))
        assertEquals("clip.mp4", blocks[3].getString("title"))
        // The YouTube link plays the stream yt-dlp found, with its headers; the page is what Share sends.
        val yt = blocks[5]
        assertEquals("https://rr.example/videoplayback?a=1", yt.getJSONArray("urls").getString(0))
        assertEquals("https://www.youtube.com/", yt.getJSONObject("headers").getString("Referer"))
        assertEquals("Song", yt.getString("title"))
        assertEquals("https://youtu.be/abc", yt.getString("page"))
        // Ids are unique, so the viewers keep each block's state across appends.
        assertEquals(blocks.size, blocks.map { it.getString("id") }.toSet().size)
    }

    @Test fun linksAreStreamedOrExplained() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        fun one(vararg args: String) = show.handle(listOf("show") + args).let { host.lastBlocks().single() }
        // A direct stream is never resolved or downloaded.
        assertEquals("https://cdn.example/live.m3u8", one("https://cdn.example/live.m3u8").getJSONArray("urls").getString(0))
        // Separate video and audio streams: both, merged while playing.
        val merged = one("--resolved", "https://vimeo.com/5\nT\nNA\nhttps://v.example/v\nhttps://v.example/a", "https://vimeo.com/5")
        assertEquals(2, merged.getJSONArray("urls").length())
        // yt-dlp failed: a notice with its reason.
        val failed = one("--unresolved", "https://youtu.be/gone\nERROR: [youtube] gone: Video unavailable", "https://youtu.be/gone")
        assertEquals("notice", failed.getString("type"))
        assertTrue(failed.getString("text"), failed.getString("text").contains("Video unavailable"))
        // A link without a telling name: its content type decides.
        host.types["https://x.example/pic"] = "image/jpeg"
        assertEquals("gallery", one("https://x.example/pic").getString("type"))
        host.types["https://x.example/v"] = "video/mp4"
        assertEquals("video", one("https://x.example/v").getString("type"))
        host.types["https://x.example/page"] = "text/html; charset=utf-8"
        val page = one("--unresolved", "https://x.example/page\nERROR: Unsupported URL", "https://x.example/page")
        assertEquals("text", page.getString("type"))
        assertTrue(page.toString().contains("Unsupported URL"))
        // A PDF link is fetched by the app (not the agent) and its pages shown.
        assertEquals("pdf", one("https://x.example/doc.pdf").getString("type"))
    }

    @Test fun markdownFilesEmbedPicturesVideosAndRelativePaths() {
        val host = Host(front = true)
        val show = PhoneShowCommands(root, cache, host)
        guestFile("/root/answer/img/a.jpg", jpeg)
        guestFile("/root/answer/b.png", png)
        guestFile("/root/shared.png", png)
        guestFile("/root/answer/clip.mp4", mp4)
        guestFile("/root/answer/answer.md", """
            # Peridot

            The **August** birthstone, see [Wikipedia](https://en.wikipedia.org/wiki/Peridot).

            ![Raw crystal](img/a.jpg)
            ![Cut gem](b.png "Faceted")
            ![](../shared.png)

            More text with an inline link to https://youtu.be/inline in it.

            [How it's cut](https://youtu.be/vid)

            ![local clip](clip.mp4)

            ![missing](nope.jpg)

            | Mohs | Colour |
            |---:|:---:|
            | 6.5 | green |
        """.trimIndent().toByteArray())
        val reply = show.handle(listOf("show", "--resolved", "https://youtu.be/vid\nCut\nNA\nhttps://s.example/v.mp4", "/root/answer/answer.md"))
        // A Markdown file reports each rendered part, not merely its source
        // file.  The three local images are decoded after they are copied.
        assertTrue(reply.text, reply.text.startsWith("shown 9 items:"))
        assertTrue(reply.text, reply.text.contains("2 image FAILED: not a decodable image"))
        val blocks = host.lastBlocks()
        assertEquals(listOf("text", "gallery", "text", "video", "video", "notice", "text"), blocks.map { it.getString("type") })
        val images = blocks[1].getJSONArray("images")
        assertEquals(3, images.length())
        assertEquals(listOf("Raw crystal", "Faceted", ""), (0 until 3).map { images.getJSONObject(it).getString("caption") })
        assertTrue(File(images.getJSONObject(2).getString("path")).readBytes().contentEquals(png))
        // The inline YouTube link stays a link in its sentence; the one alone on its line plays.
        assertTrue(blocks[2].toString().contains("\"link\":\"https://youtu.be/inline\""))
        assertEquals("How it's cut", blocks[3].getString("caption"))
        assertEquals("https://s.example/v.mp4", blocks[3].getJSONArray("urls").getString(0))
        assertTrue(blocks[4].has("path"))
        assertTrue(blocks[5].getString("text").contains("nope.jpg"))
        val table = blocks[6].getJSONArray("nodes").getJSONObject(0)
        assertEquals("table", table.getString("t"))
        assertEquals("r", table.getJSONArray("align").getString(0))
        assertEquals("c", table.getJSONArray("align").getString(1))
        // An unresolvable video page linked alone: a notice.
        guestFile("/root/v.md", "[clip](https://vimeo.com/1)\n".toByteArray())
        show.handle(listOf("show", "/root/v.md"))
        assertEquals("notice", host.lastBlocks().single().getString("type"))
    }

    @Test fun overTheAppTheCanvasAppendsUntilClosedOrNew() {
        val doc = CanvasDoc()
        fun text(id: String) = CanvasBlock.Notice(id, id)
        assertEquals(0, doc.apply(CanvasUpdate(listOf(text("a"), text("b")), "T"), open = false))
        assertEquals("T", doc.title)
        // Open: appends, and the viewer scrolls to the first new block.
        assertEquals(2, doc.apply(CanvasUpdate(listOf(text("c"))), open = true))
        assertEquals(listOf("a", "b", "c"), doc.blocks.map { it.id })
        assertEquals("T", doc.title)
        // --new: a fresh canvas.
        assertEquals(0, doc.apply(CanvasUpdate(listOf(text("d")), fresh = true), open = true))
        assertEquals(listOf("d"), doc.blocks.map { it.id })
        assertEquals("", doc.title)
        // Closed meanwhile: fresh too.
        doc.apply(CanvasUpdate(listOf(text("e"))), open = false)
        assertEquals(listOf("e"), doc.blocks.map { it.id })
        // Bounded: the oldest go.
        val first = doc.apply(CanvasUpdate((1..CanvasDoc.MAX_BLOCKS + 5).map { text("n$it") }), open = true)
        assertEquals(CanvasDoc.MAX_BLOCKS, doc.blocks.size)
        assertEquals("n6", doc.blocks.first().id)
        assertEquals(0, first)
    }

    @Test fun saveTargets() {
        assertEquals("Pictures/Terminal Launcher", CanvasSaveTarget.folder("image"))
        assertEquals("Movies/Terminal Launcher", CanvasSaveTarget.folder("video"))
        assertEquals("Download/Terminal Launcher", CanvasSaveTarget.folder("pdf"))
        assertEquals("image/png", CanvasSaveTarget.mime("image", png))
        assertEquals("image/jpeg", CanvasSaveTarget.mime("image", jpeg))
        assertEquals("video/mp4", CanvasSaveTarget.mime("video", mp4))
        assertEquals("application/pdf", CanvasSaveTarget.mime("pdf", pdf))
        assertEquals("image/webp", CanvasSaveTarget.mime("image", ByteArray(0), "image/webp; q=1"))
        // Cache names mean nothing: kind and time instead.
        assertEquals("image-7.png", CanvasSaveTarget.name("image", "/data/cache/phone-show/show-1-2.img", "image/png", 7))
        assertEquals("peridot.jpg", CanvasSaveTarget.name("image", "https://x.example/peridot.jpeg?w=1", "image/jpeg", 7))
        assertEquals("video-7.mp4", CanvasSaveTarget.name("video", "https://rr.example/videoplayback?id=1", "video/mp4", 7))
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


    /** A fake yt-dlp on PATH: prints [out] (or fails with [err]) and logs its arguments. */
    private fun fakeYtDlp(home: File, out: String?, err: String = "ERROR: Unsupported URL: nope"): File {
        val bin = File(home, "bin").apply { mkdirs() }
        File(bin, "yt-dlp").apply {
            writeText(
                if (out != null) "#!/usr/bin/env bash\necho \"\$*\" >> \"${home.path}/yt.log\"\ncat <<'EOF'\n$out\nEOF\n"
                else "#!/usr/bin/env bash\necho \"\$*\" >> \"${home.path}/yt.log\"\necho 'WARNING: x' >&2\necho '$err' >&2\nexit 1\n",
            )
            setExecutable(true)
        }
        return bin
    }

    @Test fun theCliSendsItemsTextOrStdinAndCleansUp() {
        val recorder = Recorder()
        val server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(recorder)), PhoneBridgeConfig("etc/tl-test"))
        server.start()
        val home = Files.createTempDirectory("show-home").toFile()
        try {
            val bridge = File(root, "etc/tl-test/bridge")
            File(home, "shot.png").writeBytes(png)
            File(home, "b.png").writeBytes(png)

            // A file named from this folder goes as its full path.
            val file = run(home, bridge, "show", "shot.png", "--title", "My PC")
            assertEquals(file.err, 0, file.code)
            assertEquals("shown", file.out)
            assertEquals(listOf("show", "${home.canonicalPath}/shot.png", "--title", "My PC"), recorder.calls.last())

            // --text goes as text.
            assertEquals(0, run(home, bridge, "show", "--text", "multi\nline ✓").code)
            assertEquals(listOf("show", "--text", "multi\nline ✓"), recorder.calls.last())

            // Many items, captions and --new go in order.
            assertEquals(0, run(home, bridge, "show", "--text", "# Hi", "shot.png", "--caption", "one", "b.png", "--new").code)
            assertEquals(listOf("show", "--text", "# Hi", "${home.canonicalPath}/shot.png", "--caption", "one", "${home.canonicalPath}/b.png", "--new"), recorder.calls.last())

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
            for (bad in listOf(arrayOf("show", "shot.png", "--bogus"), arrayOf("show", "--caption", "x", "shot.png"), arrayOf("show", "--text"), arrayOf("show", "--title"))) {
                val r = run(home, bridge, *bad)
                assertEquals(bad.toList().toString(), 1, r.code)
                assertTrue(r.err, r.err.contains("usage: phone show"))
            }
            val tooMany = run(home, bridge, "show", *Array(70) { "shot.png" })
            assertEquals(1, tooMany.code)
            assertTrue(tooMany.err, tooMany.err.contains("too many items"))
            assertEquals(before, recorder.calls.size)
            assertFalse(File(home, ".cache/phone-show").listFiles()!!.any())

            assertTrue(run(home, bridge, "help").out.contains("show <file|url|--text md>"))
        } finally {
            server.close()
            home.deleteRecursively()
        }
    }

    @Test fun theCliResolvesPageLinksWithYtDlpAndNeverDirectMedia() {
        val recorder = Recorder()
        val server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(recorder)), PhoneBridgeConfig("etc/tl-test"))
        server.start()
        val home = Files.createTempDirectory("show-home").toFile()
        try {
            val bridge = File(root, "etc/tl-test/bridge")
            val log = File(home, "yt.log")
            val path = System.getenv("PATH")
            fun runWith(bin: File?, vararg args: String) = runEnv(home, bridge, mapOf("PATH" to listOfNotNull(bin?.path, path).joinToString(":")), *args)

            val ok = fakeYtDlp(home, "A song\n{\"User-Agent\": \"UA/1\"}\nhttps://rr.example/videoplayback?x=1")
            val r = runWith(ok, "show", "https://youtu.be/abc", "--caption", "listen")
            assertEquals(r.err, 0, r.code)
            val call = recorder.calls.last()
            assertEquals(listOf("show", "--resolved"), call.take(2))
            assertEquals("https://youtu.be/abc\nA song\n{\"User-Agent\": \"UA/1\"}\nhttps://rr.example/videoplayback?x=1", call[2])
            assertEquals(listOf("https://youtu.be/abc", "--caption", "listen"), call.drop(3))
            // Stream URLs and headers only: yt-dlp is asked to print, never to download.
            val used = log.readText()
            assertTrue(used, used.contains("--print urls") && used.contains("--no-playlist") && used.contains("-f "))
            // And it parses into the stream the viewer plays.
            assertEquals(StreamInfo(listOf("https://rr.example/videoplayback?x=1"), "A song", mapOf("User-Agent" to "UA/1")), PhoneShowText.parse(call).streams["https://youtu.be/abc"])

            // Direct media links are never resolved.
            log.delete()
            assertEquals(0, runWith(ok, "show", "https://cdn.example/a.mp4", "https://cdn.example/b.jpg?x=1").code)
            assertEquals(listOf("show", "https://cdn.example/a.mp4", "https://cdn.example/b.jpg?x=1"), recorder.calls.last())
            assertFalse(log.exists())

            // yt-dlp fails: its last error line goes along.
            val bad = fakeYtDlp(home, null)
            assertEquals(0, runWith(bad, "show", "https://example.com/page").code)
            assertEquals(listOf("show", "--unresolved", "https://example.com/page\nERROR: Unsupported URL: nope", "https://example.com/page"), recorder.calls.last())

            // A Markdown file: its picture targets and video pages are resolved in one go (in parallel).
            log.delete()
            fakeYtDlp(home, "A song\nNA\nhttps://rr.example/v")
            File(home, "a.md").writeText("# T\n![p](https://img.example/pic)\nSee https://youtu.be/one and [two](https://vimeo.com/2)\n![x](https://cdn.example/c.png)\n")
            assertEquals(0, runWith(ok, "show", "a.md").code)
            val md = recorder.calls.last()
            assertEquals("${home.canonicalPath}/a.md", md.last())
            val resolved = md.withIndex().filter { it.value == "--resolved" }.map { md[it.index + 1].substringBefore('\n') }
            assertEquals(setOf("https://img.example/pic", "https://youtu.be/one", "https://vimeo.com/2"), resolved.toSet())
            assertEquals(3, log.readLines().size)

            // No yt-dlp: video pages say so; other links go as they are.
            val bare = File(home, "bare").apply { mkdirs() }
            for (tool in listOf("bash", "grep", "sed", "base64", "realpath", "head", "tail", "mktemp", "cat", "rm", "mkdir", "timeout", "env", "stat", "date", "awk")) {
                val real = listOf("/usr/bin/$tool", "/bin/$tool").map(::File).firstOrNull { it.exists() } ?: continue
                Files.createSymbolicLink(File(bare, tool).toPath(), real.toPath())
            }
            assertEquals(0, runEnv(home, bridge, mapOf("PATH" to bare.path), "show", "https://youtu.be/x", "https://example.com/p").code)
            val none = recorder.calls.last()
            assertEquals(listOf("show", "--unresolved", "https://youtu.be/x\nyt-dlp isn't installed (pacman -S yt-dlp)", "https://youtu.be/x", "https://example.com/p"), none)
        } finally {
            server.close()
            home.deleteRecursively()
        }
    }

    private fun runEnv(home: File, bridge: File, env: Map<String, String>, vararg args: String): Run {
        val p = ProcessBuilder(listOf("bash", script().path) + args).directory(home).apply {
            environment()["PHONE_BRIDGE_FILE"] = bridge.path
            environment()["HOME"] = home.path
            environment().putAll(env)
        }.start()
        p.outputStream.close()
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(60, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    @Test fun theScriptKnowsTheSameVideoSitesAsTheApp() {
        val text = script().readText()
        for (host in MediaTargets.videoHosts) assertTrue(host, text.contains(host.replace(".", "\\.")))
    }

    @Test fun theAgentsAreToldAboutIt() {
        val docs = File(script().parentFile.parentFile.parentFile.parentFile, "usr/share/terminal-launcher")
        for (name in listOf("rules.md", "AGENTS.md", "skills/phone/SKILL.md")) {
            assertTrue(name, File(docs, name).readText().contains("phone show"))
        }
    }
}
