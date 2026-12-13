package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

// `phone show`: an agent writes into a canvas the user scrolls through, in
// the agent blob (launcher in front) or in a card over the app in front.
// Each show appends text, pictures (a gallery), videos and PDFs to the open
// canvas; --new starts a fresh one. The blocks are built in ShowCanvas.kt.

/** One thing to show, in the order given; [caption] goes under it. */
sealed class ShowItem {
    abstract val caption: String

    data class Text(val text: String, override val caption: String = "") : ShowItem()
    data class Path(val path: String, override val caption: String = "") : ShowItem()
    data class Url(val url: String, override val caption: String = "") : ShowItem()
}

/**
 * A parsed `phone show`. [streams] are the page links the `phone` script
 * resolved with yt-dlp; [failures] the ones it couldn't (with yt-dlp's error).
 */
data class ShowArgs(
    val items: List<ShowItem>,
    val title: String = "",
    val fresh: Boolean = false,
    val streams: Map<String, StreamInfo> = emptyMap(),
    val failures: Map<String, String> = emptyMap(),
    /** Optional guest destination for a canvas-only PNG. */
    val snapshot: String? = null,
)

enum class ShowKind { TEXT, IMAGE, VIDEO, PDF }

/** Where a show goes. */
enum class ShowRoute {
    /** The launcher is in front: the agent blob opens with it. */
    FLUTTER,

    /** Another app is in front: a card over it, out of the voice pill's place. */
    OVERLAY,

    /** No overlay permission (or no engine listening): the launcher comes to the front and shows it. */
    LAUNCHER,
}

/** The Android-free half of `phone show`: grammar, sniffing, caps, routing. */
object PhoneShowText {
    const val USAGE = "usage: phone show <file|url|--text text> [--caption text] [--snapshot out.png] [--title title] [--new]  (or pipe text: cmd | phone show)"
    const val MAX_IMAGE_BYTES = 20L * 1024 * 1024
    const val MAX_VIDEO_BYTES = 100L * 1024 * 1024
    const val MAX_PDF_BYTES = 50L * 1024 * 1024
    const val MAX_PDF_PAGES = 40
    const val MAX_TEXT_BYTES = 200 * 1024
    const val EVENT_PREFIX = "agentShow:"

    /**
     * A streamed video's status: it loads in the canvas after the reply,
     * which shows an error there if it can't. Plain http to a public
     * address is refused at once (only private addresses may use it).
     */
    fun streamStatus(urls: List<String>, allowed: (String) -> Boolean = PlainHttp::allowed): String {
        val refused = urls.firstOrNull { !allowed(it) }
        return if (refused != null) "video FAILED: ${PlainHttp.REFUSED}"
        else "video streaming (loads in the canvas; an error shows there if it can't within ${CanvasPlayback.LOAD_TIMEOUT_MS / 1000} s)"
    }

    fun parse(args: List<String>): ShowArgs {
        val items = mutableListOf<ShowItem>()
        val streams = linkedMapOf<String, StreamInfo>()
        val failures = linkedMapOf<String, String>()
        var title = ""
        var fresh = false
        var snapshot: String? = null
        var i = 1
        fun value(flag: String): String = args.getOrNull(++i) ?: phoneFail("$flag needs a value; $USAGE")
        while (i < args.size) {
            when (val arg = args[i]) {
                "--title" -> title = value(arg)
                "--new" -> fresh = true
                "--snapshot" -> snapshot = value(arg)
                "--text" -> items += ShowItem.Text(value(arg))
                "--caption" -> {
                    val caption = value(arg)
                    val last = items.removeLastOrNull() ?: phoneFail("--caption goes after the item it describes; $USAGE")
                    items += when (last) {
                        is ShowItem.Text -> last.copy(caption = caption)
                        is ShowItem.Path -> last.copy(caption = caption)
                        is ShowItem.Url -> last.copy(caption = caption)
                    }
                }
                // From the phone script: "<page url>\n<yt-dlp's output>" (or its error).
                "--resolved", "--unresolved" -> {
                    val (url, rest) = value(arg).let { it.substringBefore('\n') to it.substringAfter('\n', "") }
                    if (arg == "--resolved") StreamInfo.parse(rest)?.let { streams[url] = it } ?: run { failures[url] = "no stream found" }
                    else failures[url] = rest.lines().lastOrNull { it.isNotBlank() }?.trim()?.removePrefix("ERROR: ")?.take(300) ?: "yt-dlp failed"
                }
                else -> {
                    if (arg.startsWith("--") || arg.isBlank()) phoneFail(USAGE)
                    items += if (MediaTargets.isUrl(arg)) ShowItem.Url(arg) else ShowItem.Path(arg)
                }
            }
            i++
        }
        if (items.isEmpty() && snapshot == null) phoneFail(USAGE)
        return ShowArgs(items, title.trim().take(120), fresh, streams, failures, snapshot)
    }

    /** `--text "a\nb"` from a shell gives a literal backslash-n: lines, when there are no real ones. */
    fun unescape(text: String): String = if ('\n' in text || "\\n" !in text) text else text.replace("\\n", "\n").replace("\\t", "\t")

    /** Image or not, from the first bytes only (never the name). */
    fun sniff(head: ByteArray): Boolean = kind(head, "") == ShowKind.IMAGE

    private fun at(head: ByteArray, i: Int, vararg bytes: Int) = head.size >= i + bytes.size && bytes.indices.all { head[i + it].toInt() and 0xff == bytes[it] }
    private fun ascii(head: ByteArray, i: Int, s: String) = at(head, i, *s.map { it.code }.toIntArray())

    /** What a file is, from its first bytes; a video container without a known signature by its [name]. */
    fun kind(head: ByteArray, name: String): ShowKind = when {
        at(head, 0, 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a) || at(head, 0, 0xff, 0xd8, 0xff) ||
            ascii(head, 0, "GIF87a") || ascii(head, 0, "GIF89a") || (ascii(head, 0, "RIFF") && ascii(head, 8, "WEBP")) -> ShowKind.IMAGE
        ascii(head, 4, "ftyp") && !ascii(head, 8, "heic") && !ascii(head, 8, "mif1") && !ascii(head, 8, "avif") -> ShowKind.VIDEO
        at(head, 0, 0x1a, 0x45, 0xdf, 0xa3) -> ShowKind.VIDEO
        ascii(head, 0, "%PDF-") -> ShowKind.PDF
        looksBinary(head) && MediaTargets.isVideoFile(name) -> ShowKind.VIDEO
        else -> ShowKind.TEXT
    }

    /** A NUL byte in the start of a file: not text (and not an image we know). */
    fun looksBinary(head: ByteArray): Boolean = head.any { it == 0.toByte() }

    /**
     * At most [MAX_TEXT_BYTES] of UTF-8 (cut on a character, bad bytes
     * replaced), with a note when there was more.
     */
    fun clip(bytes: ByteArray, totalBytes: Long = bytes.size.toLong()): Pair<String, Boolean> {
        val more = totalBytes > MAX_TEXT_BYTES || bytes.size > MAX_TEXT_BYTES
        var end = minOf(bytes.size, MAX_TEXT_BYTES)
        // Back off continuation bytes so a character isn't cut in half.
        if (end < bytes.size) while (end > 0 && (bytes[end].toInt() and 0xc0) == 0x80) end--
        val text = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPLACE)
            .onUnmappableCharacter(CodingErrorAction.REPLACE)
            .decode(ByteBuffer.wrap(bytes, 0, end)).toString()
        return if (more) "$text\n\n[cut: showing the first ${MAX_TEXT_BYTES / 1024} KB of ${kb(totalBytes)} KB]" to true else text to false
    }

    private fun kb(bytes: Long) = (bytes + 1023) / 1024

    private fun mb(bytes: Long) = bytes / (1024 * 1024)

    /** Refuses a file over its kind's cap. */
    fun checkSize(kind: ShowKind, size: Long, name: String) {
        val cap = when (kind) {
            ShowKind.IMAGE -> MAX_IMAGE_BYTES
            ShowKind.VIDEO -> MAX_VIDEO_BYTES
            ShowKind.PDF -> MAX_PDF_BYTES
            ShowKind.TEXT -> return
        }
        val what = kind.name.lowercase()
        if (size > cap) phoneFail("$what is too large: $name is ${mb(size)} MB (at most ${mb(cap)} MB)")
    }

    /** The first [max] bytes of [file] (InputStream.readNBytes is API 33+). */
    fun readUpTo(file: File, max: Int): ByteArray = file.inputStream().use { input ->
        val out = ByteArray(max)
        var n = 0
        while (n < max) {
            val r = input.read(out, n, max - n)
            if (r < 0) break
            n += r
        }
        out.copyOf(n)
    }

    /**
     * Launcher in front with Flutter listening: the agent blob. Another app
     * in front: over it when overlays are allowed, else the launcher is
     * brought forward (it also waits there for an engine that isn't listening).
     */
    fun route(launcherInFront: Boolean, flutterListening: Boolean, canDrawOverlays: Boolean): ShowRoute = when {
        launcherInFront && flutterListening -> ShowRoute.FLUTTER
        !launcherInFront && canDrawOverlays -> ShowRoute.OVERLAY
        else -> ShowRoute.LAUNCHER
    }
}

/**
 * Which stored files (`show-<ms>-<n>…`) may go. Both viewers read pictures,
 * videos and PDF pages by path while the canvas is open (it stays open until
 * the user closes it), so a file is kept while it is one of the newest [KEEP]
 * or younger than [MAX_AGE_MS]; [MAX_FILES] and [MAX_BYTES] bound a burst.
 * Files a canvas in history still shows ([inHistory]) stay too, so it reopens
 * whole, up to [MAX_HISTORY_BYTES] of them (newest first).
 */
object ShowCache {
    const val KEEP = 3
    const val MAX_AGE_MS = 6 * 60 * 60_000L
    const val MAX_FILES = 400
    const val MAX_BYTES = 600L * 1024 * 1024
    const val MAX_HISTORY_BYTES = 1024L * 1024 * 1024

    private val name = Regex("""^show-(\d+)-(\d+)""")

    fun stale(names: List<String>, nowMs: Long, inHistory: Set<String> = emptySet(), size: (String) -> Long = { 0L }): List<String> {
        fun ms(n: String) = name.find(n)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
        fun n(n: String) = name.find(n)?.groupValues?.get(2)?.toIntOrNull() ?: 0
        val newestFirst = names.sortedWith(compareByDescending<String> { ms(it) }.thenByDescending { n(it) }.thenBy { it })
        var bytes = 0L
        var kept = 0L
        var i = 0
        return newestFirst.filter { file ->
            if (file in inHistory) {
                kept += size(file)
                return@filter kept > MAX_HISTORY_BYTES
            }
            bytes += size(file)
            val index = i++
            index >= KEEP && (index >= MAX_FILES || nowMs - ms(file) > MAX_AGE_MS || bytes > MAX_BYTES)
        }
    }

    /** The stored files the launcher's canvas history ([historyJson], Flutter's file) refers to. */
    fun inHistory(historyJson: String?): Set<String> = if (historyJson == null) emptySet() else CanvasJson.storedFiles(historyJson)
}

/** What `phone show` needs from the app; [PlatformBridge] is the real one. */
interface PhoneShowHost {
    fun launcherInFront(): Boolean
    fun flutterListening(): Boolean
    fun canDrawOverlays(): Boolean

    /** To the launcher's agent blob (an `agentShow:` event). */
    fun toFlutter(event: String)

    /** Into the card over the app in front. Called on a bridge thread. */
    fun overApp(update: CanvasUpdate)

    /** Brings the launcher forward, then [event] opens there. */
    fun bringLauncher(event: String)

    /** Renders up to [max] pages of [pdf] as pictures, [page] naming each file; returns the page count. */
    fun pdfPages(pdf: File, max: Int, page: (Int) -> File): Int = phoneFail("can't render PDFs here")

    /** A link's content type (a HEAD request), or null when it can't be told. */
    fun contentType(url: String): String? = null

    /** Downloads [url] into [target], at most [maxBytes]; false when it couldn't. */
    fun download(url: String, target: File, maxBytes: Long): Boolean = false

    /** Captures only the open canvas, returning false when that surface is not ready. */
    fun snapshot(route: ShowRoute, update: CanvasUpdate, output: File): Boolean = false

    /** Captures the existing canvas without replacing its document. */
    fun snapshotCurrent(output: File): Boolean = false
}

/** `phone show`: stores what it shows, builds the blocks, then hands them on; never waits for the user. */
class PhoneShowCommands(
    private val rootfs: File,
    private val cacheDir: File,
    private val host: PhoneShowHost,
    /** The launcher's canvas history (its files are kept while it lists them). */
    private val historyFile: File? = null,
) : PhoneCommandHandler {
    override val names = setOf("show")

    override fun handle(args: List<String>): PhoneReply {
        val request = PhoneShowText.parse(args)
        if (request.items.isEmpty()) {
            val guest = request.snapshot!!
            val output = local(guest)
            output.parentFile?.mkdirs()
            if (!host.snapshotCurrent(output)) phoneFail("no canvas open")
            return PhoneReply.done(guest, mapOf("snapshot" to guest))
        }
        val pieces = mutableListOf<CanvasPiece>()
        for (item in request.items) {
            val made = when (item) {
                is ShowItem.Text -> text(PhoneShowText.unescape(item.text), request, base = null)
                is ShowItem.Path -> file(local(item.path), item.path, request, embedsAllowed = true)
                is ShowItem.Url -> listOf(url(item.url, request, image = true))
            }
            if (made.isEmpty()) continue
            pieces += made.dropLast(1)
            pieces += CanvasBuild.withCaption(made.last(), item.caption)
        }
        val update = CanvasUpdate(CanvasBuild.blocks(pieces, ::newId), request.title, request.fresh)
        val route = PhoneShowText.route(host.launcherInFront(), host.flutterListening(), host.canDrawOverlays())
        when (route) {
            ShowRoute.FLUTTER -> host.toFlutter(CanvasJson.event(update))
            ShowRoute.OVERLAY -> host.overApp(update)
            ShowRoute.LAUNCHER -> host.bringLauncher(CanvasJson.event(update))
        }
        val where = when (route) {
            ShowRoute.FLUTTER -> "launcher"
            ShowRoute.OVERLAY -> "over-app"
            ShowRoute.LAUNCHER -> "launcher-opened"
        }
        request.snapshot?.let { guest ->
            val output = local(guest)
            output.parentFile?.mkdirs()
            if (!host.snapshot(route, update, output)) phoneFail("canvas snapshot is pending; retry phone show --snapshot $guest")
        }
        // A Markdown file is not one visual item: its prose and every
        // embedded image/video/PDF are independently rendered and reported.
        // This is also the only reliable place to report decode results for
        // Markdown images, because `file()` has already resolved and copied
        // their relative paths.
        val statuses = pieces.mapIndexed { index, piece -> showPieceStatus(index + 1, piece) }
        val n = pieces.size
        return PhoneReply.done(
            "shown $n item${if (n == 1) "" else "s"}: ${statuses.joinToString("; ")}",
            mapOf("where" to where, "items" to n, "blocks" to update.blocks.size, "status" to statuses),
        )
    }

    private fun showPieceStatus(number: Int, piece: CanvasPiece): String = when (piece) {
        is CanvasPiece.Text, is CanvasPiece.Mono -> "$number text ok"
        is CanvasPiece.Notice -> "$number FAILED: ${piece.text}"
        is CanvasPiece.Image -> imageStatus(number, piece.image.path)
        is CanvasPiece.Video -> if (piece.video.path != null) "$number video ok" else "$number ${PhoneShowText.streamStatus(piece.video.urls)}"
        is CanvasPiece.Pdf -> "$number PDF ok ${piece.pageCount} page${if (piece.pageCount == 1) "" else "s"}"
    }

    private fun imageStatus(number: Int, path: String?): String {
        if (path == null) return "$number image pending"
        return try {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, o)
            if (o.outWidth > 0 && o.outHeight > 0) "$number image ok ${o.outWidth}x${o.outHeight}"
            else "$number image FAILED: not a decodable image"
        } catch (_: Throwable) { "$number image FAILED: not a decodable image" }
    }

    /** Fast, useful verification before the UI's asynchronous image/video views settle. */
    private fun showStatus(number: Int, item: ShowItem): String = when (item) {
        is ShowItem.Text -> "$number text ok"
        is ShowItem.Url -> "$number ${if (MediaTargets.isVideoFile(item.url)) "video pending" else "image pending"}"
        is ShowItem.Path -> {
            val file = try { local(item.path) } catch (_: Throwable) { return "$number FAILED: unreadable file" }
            when (PhoneShowText.kind(PhoneShowText.readUpTo(file, 8192), item.path)) {
                ShowKind.IMAGE -> try {
                    val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.path, o)
                    if (o.outWidth > 0 && o.outHeight > 0) "$number image ok ${o.outWidth}x${o.outHeight}"
                    else "$number image FAILED: not a decodable image"
                } catch (_: Throwable) { "$number image FAILED: not a decodable image" }
                ShowKind.VIDEO -> try {
                    val r = MediaMetadataRetriever(); r.setDataSource(file.path)
                    val duration = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                    r.release()
                    "$number video ok ${duration / 60000}:${"%02d".format((duration / 1000) % 60)}"
                } catch (_: Throwable) { "$number video pending" }
                else -> "$number text ok"
            }
        }
    }

    /** Markdown text; pictures and videos in it are embedded ([base]: the guest folder relative paths start from). */
    private fun text(text: String, request: ShowArgs, base: String?, truncated: Boolean = false, embeds: Boolean = true): List<CanvasPiece> {
        if (text.isBlank()) phoneFail("nothing to show: the text is empty")
        val (clipped, cut) = PhoneShowText.clip(text.toByteArray())
        val parts = MdBlocks.parse(clipped, embeds) { target -> embedsAsVideo(target, request, base) }
        return parts.map { part ->
            when (part) {
                is MdPart.Text -> CanvasPiece.Text(part.nodes, truncated || cut)
                is MdPart.Embed -> embed(part, request, base)
            }
        }
    }

    /** A link alone on its line plays inline when it is a video. */
    private fun embedsAsVideo(target: String, request: ShowArgs, base: String?): Boolean = when {
        MediaTargets.isUrl(target) -> MediaTargets.isVideoFile(target) || target in request.streams || MediaTargets.isVideoPage(target)
        else -> base != null && MediaTargets.isVideoFile(target)
    }

    /** A picture or video named in Markdown; one that can't be shown becomes a notice, never an error. */
    private fun embed(part: MdPart.Embed, request: ShowArgs, base: String?): CanvasPiece {
        val piece = if (MediaTargets.isUrl(part.target)) {
            url(part.target, request, image = part.image)
        } else {
            try {
                val guest = guestPath(part.target, base) ?: return CanvasPiece.Notice("couldn't show ${part.target}: give a full path (or show a .md file)")
                file(local(guest), guest, request, embedsAllowed = false).singleOrNull()
                    ?: CanvasPiece.Notice("couldn't show ${part.target}")
            } catch (e: com.zouriel.asl.phone.PhoneError) {
                CanvasPiece.Notice("couldn't show ${part.target}: ${e.message}")
            }
        }
        return CanvasBuild.withCaption(piece, part.caption)
    }

    /** [target] as an absolute guest path: as it is, or from [base]. */
    private fun guestPath(target: String, base: String?): String? {
        val t = target.removePrefix("file://")
        if (t.startsWith("/")) return t
        if (base == null) return null
        return java.io.File(base, t).normalize().path
    }

    /** A link: a stream yt-dlp found, a direct video or picture, or (asked) whatever its content type says. */
    private fun url(url: String, request: ShowArgs, image: Boolean): CanvasPiece {
        request.streams[url]?.let { s ->
            return CanvasPiece.Video(CanvasVideo(urls = s.urls, headers = s.headers, title = s.title, page = url))
        }
        if (MediaTargets.isVideoFile(url)) return CanvasPiece.Video(CanvasVideo(urls = listOf(url), page = url))
        if (MediaTargets.isImageFile(url)) return CanvasPiece.Image(CanvasImage(url = url))
        val failure = request.failures[url]
        if (MediaTargets.isVideoPage(url)) return CanvasPiece.Notice("couldn't play $url: ${failure ?: "yt-dlp isn't installed (pacman -S yt-dlp)"}")
        val type = if (MediaTargets.isPdf(url)) null else host.contentType(url)
        val kind = if (MediaTargets.isPdf(url)) "pdf" else MediaTargets.kindOfContentType(type)
        return when (kind) {
            "image" -> CanvasPiece.Image(CanvasImage(url = url))
            "video" -> CanvasPiece.Video(CanvasVideo(urls = listOf(url), page = url))
            "pdf" -> {
                val target = newFile("pdf")
                if (host.download(url, target, PhoneShowText.MAX_PDF_BYTES)) pdf(target, url.substringBefore('?').substringAfterLast('/').ifBlank { "document.pdf" })
                else CanvasPiece.Notice("couldn't load the PDF at $url")
            }
            // Its type couldn't be told (no HEAD): a picture's place tries it as one.
            else -> if (image && type == null && failure == null) CanvasPiece.Image(CanvasImage(url = url))
            else CanvasPiece.Text(listOf(MdNode.Paragraph(MdInline.parse(if (failure != null) "couldn't play <$url>: $failure" else "<$url>"))))
        }
    }

    /**
     * A file the agent named: a picture, video or PDF is copied into the
     * cache (the agent may delete its own file at once); text is read, as
     * Markdown when it is a .md file or reads like one.
     */
    private fun file(file: File, guest: String, request: ShowArgs, embedsAllowed: Boolean): List<CanvasPiece> {
        val name = guest.substringAfterLast('/')
        if (!file.exists()) phoneFail("no such file: $name")
        if (!file.isFile) phoneFail("not a file: $name")
        if (!file.canRead()) phoneFail("can't read $name")
        val size = file.length()
        if (size == 0L) phoneFail("nothing to show: $name is empty")
        val head = PhoneShowText.readUpTo(file, 8192)
        val kind = PhoneShowText.kind(head, name)
        PhoneShowText.checkSize(kind, size, name)
        return when (kind) {
            ShowKind.IMAGE -> listOf(CanvasPiece.Image(CanvasImage(path = store(file, "img").path)))
            ShowKind.VIDEO -> listOf(CanvasPiece.Video(CanvasVideo(path = store(file, MediaTargets.extOr(name, "mp4")).path, title = name)))
            ShowKind.PDF -> listOf(pdf(store(file, "pdf"), name))
            ShowKind.TEXT -> {
                if (PhoneShowText.looksBinary(head)) phoneFail("$name is not a picture, video, PDF or text")
                val (text, cut) = PhoneShowText.clip(PhoneShowText.readUpTo(file, PhoneShowText.MAX_TEXT_BYTES + 4), size)
                if (text.isBlank()) phoneFail("nothing to show: $name is blank")
                val markdown = MediaTargets.isMarkdownFile(name) || MdBlocks.looksLikeMarkdown(text)
                if (!markdown) listOf(CanvasPiece.Mono(text, cut))
                else text(text, request, base = guest.substringBeforeLast('/', "/").ifEmpty { "/" }, truncated = cut, embeds = embedsAllowed)
            }
        }
    }

    /** A stored PDF's pages, rendered next to it. */
    private fun pdf(stored: File, name: String): CanvasPiece {
        val pages = mutableListOf<String>()
        val count = try {
            host.pdfPages(stored, PhoneShowText.MAX_PDF_PAGES) { i -> File(stored.parentFile, "${stored.name.substringBeforeLast('.')}-p$i.jpg").also { pages += it.path } }
        } catch (e: com.zouriel.asl.phone.PhoneError) {
            return CanvasPiece.Notice("couldn't open $name: ${e.message}")
        } catch (e: Exception) {
            return CanvasPiece.Notice("couldn't open $name: it isn't a PDF that can be read")
        }
        val made = pages.filter { File(it).isFile }
        if (made.isEmpty()) return CanvasPiece.Notice("couldn't open $name: no pages")
        return CanvasPiece.Pdf(stored.path, name, made, count)
    }

    /** A path in Arch (the CLI made it absolute) as the real file. */
    private fun local(guest: String): File = try {
        File(PhoneBridgeServer.mapPath(rootfs, guest))
    } catch (e: IllegalArgumentException) {
        phoneFail("can't use that path: ${e.message}")
    }

    private fun dir(): File = File(cacheDir, "phone-show").also { if (!it.isDirectory && !it.mkdirs()) phoneFail("couldn't store the file") }

    /** A new file in the cache (`show-<ms>-<n>.<ext>`); old shows go ([ShowCache.stale]). */
    private fun newFile(ext: String): File {
        val dir = dir()
        val now = System.currentTimeMillis()
        val names = dir.list()?.toList().orEmpty()
        val history = try {
            historyFile?.takeIf { it.isFile }?.readText()
        } catch (_: Exception) {
            null
        }
        ShowCache.stale(names, now, ShowCache.inHistory(history)) { File(dir, it).length() }.forEach { File(dir, it).delete() }
        return File(dir, "show-$now-${counter.incrementAndGet()}.$ext")
    }

    private fun store(source: File, ext: String): File = newFile(ext).also { source.copyTo(it, overwrite = true) }

    private fun newId(): String = "b${blockIds.incrementAndGet()}"

    companion object {
        private val counter = java.util.concurrent.atomic.AtomicInteger()
        private val blockIds = java.util.concurrent.atomic.AtomicLong(System.currentTimeMillis() % 1_000_000)
    }
}
