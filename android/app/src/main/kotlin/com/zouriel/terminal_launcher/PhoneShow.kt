package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneJson
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

// `phone show`: an agent shows the user an image or some text in the agent
// blob (launcher in front) or in a card over the app in front.

/** What the agent asked to show: a file (sniffed) or text. */
data class ShowRequest(val path: String? = null, val text: String? = null, val title: String = "")

enum class ShowKind { TEXT, IMAGE }

/** Ready to show: text in memory, or an image copied into the app's cache. */
data class ShowContent(val kind: ShowKind, val title: String, val text: String? = null, val image: File? = null, val truncated: Boolean = false)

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
    const val USAGE = "usage: phone show <image-or-text-file> | --text <text> [--title <title>]  (or pipe text: cmd | phone show)"
    const val MAX_IMAGE_BYTES = 20L * 1024 * 1024
    const val MAX_TEXT_BYTES = 200 * 1024
    const val EVENT_PREFIX = "agentShow:"

    fun parse(args: List<String>): ShowRequest {
        var path: String? = null
        var text: String? = null
        var title = ""
        var i = 1
        while (i < args.size) {
            when (val arg = args[i]) {
                "--title" -> title = args.getOrNull(++i) ?: phoneFail("--title needs a title; $USAGE")
                "--text" -> {
                    if (text != null) phoneFail(USAGE)
                    text = args.getOrNull(++i) ?: phoneFail("--text needs the text to show; $USAGE")
                }
                else -> {
                    if (path != null || arg.startsWith("--")) phoneFail(USAGE)
                    path = arg.takeIf { it.isNotBlank() } ?: phoneFail(USAGE)
                }
            }
            i++
        }
        if ((path == null) == (text == null)) phoneFail(USAGE)
        return ShowRequest(path, text, title.trim().take(120))
    }

    /** Image or not, from the first bytes only (never the name). */
    fun sniff(head: ByteArray): Boolean {
        fun at(i: Int, vararg bytes: Int) = head.size >= i + bytes.size && bytes.indices.all { head[i + it].toInt() and 0xff == bytes[it] }
        fun ascii(i: Int, s: String) = at(i, *s.map { it.code }.toIntArray())
        return at(0, 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a) ||
            at(0, 0xff, 0xd8, 0xff) ||
            ascii(0, "GIF87a") || ascii(0, "GIF89a") ||
            (ascii(0, "RIFF") && ascii(8, "WEBP"))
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

    /** Text given on the command line, capped as a file would be. */
    fun fromText(text: String, title: String): ShowContent {
        if (text.isBlank()) phoneFail("nothing to show: the text is empty")
        val bytes = text.toByteArray(StandardCharsets.UTF_8)
        val (clipped, cut) = clip(bytes)
        return ShowContent(ShowKind.TEXT, title, text = clipped, truncated = cut)
    }

    /**
     * Reads [file]: an image (by its bytes) is copied to [store] (the
     * agent may delete its own file right after), anything else is text.
     * [asText] reads it as text whatever it starts with.
     */
    fun load(file: File, title: String, store: (File) -> File, asText: Boolean = false): ShowContent {
        if (!file.exists()) phoneFail("no such file: ${file.name}")
        if (!file.isFile) phoneFail("not a file: ${file.name}")
        if (!file.canRead()) phoneFail("can't read ${file.name}")
        val size = file.length()
        if (size == 0L) phoneFail("nothing to show: ${file.name} is empty")
        val head = readUpTo(file, 8192)
        if (!asText && sniff(head)) {
            if (size > MAX_IMAGE_BYTES) phoneFail("image is too large (${size / (1024 * 1024)} MB; at most ${MAX_IMAGE_BYTES / (1024 * 1024)} MB)")
            return ShowContent(ShowKind.IMAGE, title, image = store(file))
        }
        if (!asText && looksBinary(head)) phoneFail("${file.name} is not an image (PNG, JPEG, WebP, GIF) or text")
        val bytes = readUpTo(file, MAX_TEXT_BYTES + 4)
        val (text, cut) = clip(bytes, size)
        if (text.isBlank()) phoneFail("nothing to show: ${file.name} is blank")
        return ShowContent(ShowKind.TEXT, title, text = text, truncated = cut)
    }

    /** The first [max] bytes of [file] (InputStream.readNBytes is API 33+). */
    private fun readUpTo(file: File, max: Int): ByteArray = file.inputStream().use { input ->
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

    /** The Flutter event: `agentShow:` and a JSON object. */
    fun event(content: ShowContent): String = EVENT_PREFIX + PhoneJson.encode(
        linkedMapOf(
            "kind" to if (content.kind == ShowKind.IMAGE) "image" else "text",
            "title" to content.title,
            "text" to content.text,
            "path" to content.image?.absolutePath,
            "truncated" to content.truncated,
        ),
    )
}

/**
 * Which stored pictures (`show-<ms>-<n>`) may go. The launcher's viewer reads
 * its file by path, maybe a while after the event (the launcher was brought
 * forward first, or the image cache re-reads it), so a picture is kept while
 * it is one of the newest [KEEP] or younger than [MAX_AGE_MS]; [MAX_FILES]
 * bounds a burst. The over-app card decodes before it opens and never re-reads.
 */
object ShowCache {
    const val KEEP = 3
    const val MAX_AGE_MS = 10 * 60_000L
    const val MAX_FILES = 24

    fun stale(names: List<String>, nowMs: Long): List<String> {
        fun ms(name: String) = name.split('-').getOrNull(1)?.toLongOrNull() ?: 0L
        fun n(name: String) = name.split('-').getOrNull(2)?.toIntOrNull() ?: 0
        val newestFirst = names.sortedWith(compareByDescending<String> { ms(it) }.thenByDescending { n(it) })
        return newestFirst.filterIndexed { i, name ->
            i >= KEEP && (i >= MAX_FILES || nowMs - ms(name) > MAX_AGE_MS)
        }
    }
}

/** What `phone show` needs from the app; [PlatformBridge] is the real one. */
interface PhoneShowHost {
    fun launcherInFront(): Boolean
    fun flutterListening(): Boolean
    fun canDrawOverlays(): Boolean

    /** To the launcher's agent blob (an `agentShow:` event). */
    fun toFlutter(event: String)

    /** A card over the app in front. Called on a bridge thread. */
    fun overApp(content: ShowContent)

    /** Brings the launcher forward, then [event] opens there. */
    fun bringLauncher(event: String)
}

/** `phone show`: stores the content, then hands it on; never waits for the user. */
class PhoneShowCommands(private val rootfs: File, private val cacheDir: File, private val host: PhoneShowHost) : PhoneCommandHandler {
    override val names = setOf("show")

    override fun handle(args: List<String>): PhoneReply {
        val request = PhoneShowText.parse(args)
        val content = when {
            request.text != null -> PhoneShowText.fromText(request.text, request.title)
            else -> PhoneShowText.load(local(request.path!!), request.title, ::store)
        }
        val route = PhoneShowText.route(host.launcherInFront(), host.flutterListening(), host.canDrawOverlays())
        when (route) {
            ShowRoute.FLUTTER -> host.toFlutter(PhoneShowText.event(content))
            ShowRoute.OVERLAY -> host.overApp(content)
            ShowRoute.LAUNCHER -> host.bringLauncher(PhoneShowText.event(content))
        }
        val where = when (route) {
            ShowRoute.FLUTTER -> "launcher"
            ShowRoute.OVERLAY -> "over-app"
            ShowRoute.LAUNCHER -> "launcher-opened"
        }
        return PhoneReply.done("shown", mapOf("kind" to content.kind.name.lowercase(), "where" to where, "truncated" to content.truncated))
    }

    /** A path in Arch (the CLI made it absolute) as the real file. */
    private fun local(guest: String): File = try {
        File(PhoneBridgeServer.mapPath(rootfs, guest))
    } catch (e: IllegalArgumentException) {
        phoneFail("can't use that path: ${e.message}")
    }

    /** Copies an image into the cache; old shows go ([ShowCache.stale]). */
    private fun store(source: File): File {
        val dir = File(cacheDir, "phone-show")
        if (!dir.isDirectory && !dir.mkdirs()) phoneFail("couldn't store the image")
        val now = System.currentTimeMillis()
        val target = File(dir, "show-$now-${counter.incrementAndGet()}")
        source.copyTo(target, overwrite = true)
        val names = dir.list()?.toList().orEmpty()
        ShowCache.stale(names, now).forEach { File(dir, it).delete() }
        return target
    }

    companion object {
        private val counter = java.util.concurrent.atomic.AtomicInteger()
    }
}
