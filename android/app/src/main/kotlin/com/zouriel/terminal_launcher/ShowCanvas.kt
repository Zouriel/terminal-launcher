package com.zouriel.terminal_launcher

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI

// `phone show`'s canvas: one scrolling document the agent writes into. Every
// show appends blocks (text, a gallery of pictures, a video, a PDF) to the
// open canvas. Everything here is free of Android so it is unit tested; the
// launcher's viewer (Flutter) and the card over other apps (PillViewer) only
// draw the blocks built here.

/** A piece of inline text in one style. */
data class MdRun(
    val text: String,
    val bold: Boolean = false,
    val italic: Boolean = false,
    val code: Boolean = false,
    val strike: Boolean = false,
    val link: String? = null,
)

/** One Markdown block. */
sealed class MdNode {
    data class Heading(val level: Int, val runs: List<MdRun>) : MdNode()
    data class Paragraph(val runs: List<MdRun>) : MdNode()

    /** A list item: [marker] is "•", "1." or a check box ("☐"/"☑"); [depth] 0 is the outermost. */
    data class Item(val marker: String, val depth: Int, val runs: List<MdRun>) : MdNode()
    data class Quote(val runs: List<MdRun>) : MdNode()
    data class Code(val lang: String, val text: String) : MdNode()
    object Rule : MdNode()

    /** The first row is the header; [align] is "l", "c" or "r" per column. */
    data class Table(val rows: List<List<List<MdRun>>>, val align: List<String>) : MdNode()
}

/** What a Markdown document is made of: text, or something to embed (a picture, a video). */
sealed class MdPart {
    data class Text(val nodes: List<MdNode>) : MdPart()

    /** `![caption](target)` ([image] syntax) or a link alone on its line whose target is a video. */
    data class Embed(val target: String, val caption: String, val image: Boolean) : MdPart()
}

/** Inline Markdown: **bold**, *italic*, `code`, ~~strike~~, [links](url), <autolinks> and bare URLs. */
object MdInline {
    private data class Style(val bold: Boolean = false, val italic: Boolean = false, val strike: Boolean = false, val link: String? = null)

    fun parse(text: String): List<MdRun> {
        val out = mutableListOf<MdRun>()
        parse(text, Style(), out)
        return merge(out)
    }

    private fun parse(s: String, style: Style, out: MutableList<MdRun>) {
        val buf = StringBuilder()
        fun flush() {
            if (buf.isNotEmpty()) out += MdRun(buf.toString(), style.bold, style.italic, false, style.strike, style.link)
            buf.setLength(0)
        }
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '\\' && i + 1 < s.length && s[i + 1] in ESCAPABLE) {
                buf.append(s[i + 1]); i += 2; continue
            }
            if (c == '`') {
                var ticks = 0
                while (i + ticks < s.length && s[i + ticks] == '`') ticks++
                val fence = "`".repeat(ticks)
                val end = s.indexOf(fence, i + ticks)
                if (end > 0) {
                    flush()
                    out += MdRun(s.substring(i + ticks, end).trim(), style.bold, style.italic, true, style.strike, style.link)
                    i = end + ticks
                    continue
                }
                buf.append(fence); i += ticks; continue
            }
            if (c == '!' && i + 1 < s.length && s[i + 1] == '[') {
                // An image left inline (not embedded): its caption as a link.
                val link = linkAt(s, i + 1)
                if (link != null) {
                    flush()
                    parse(link.first.ifBlank { "image" }, style.copy(link = link.second), out)
                    i = link.third
                    continue
                }
            }
            if (c == '[' && style.link == null) {
                val link = linkAt(s, i)
                if (link != null) {
                    flush()
                    parse(link.first.ifBlank { link.second }, style.copy(link = link.second), out)
                    i = link.third
                    continue
                }
            }
            if (c == '<' && style.link == null) {
                val end = s.indexOf('>', i + 1)
                val inner = if (end > 0) s.substring(i + 1, end) else ""
                if (inner.startsWith("http://") || inner.startsWith("https://") || inner.startsWith("mailto:")) {
                    flush()
                    out += MdRun(inner, style.bold, style.italic, false, style.strike, inner)
                    i = end + 1
                    continue
                }
            }
            if (style.link == null && (s.startsWith("https://", i) || s.startsWith("http://", i)) && (i == 0 || !s[i - 1].isLetterOrDigit())) {
                var end = i
                while (end < s.length && !s[end].isWhitespace() && s[end] != '<') end++
                while (end > i && s[end - 1] in ".,;:!?)'\"") {
                    // Keep a closing parenthesis that has its opening one in the URL.
                    if (s[end - 1] == ')' && s.substring(i, end).count { it == '(' } >= s.substring(i, end).count { it == ')' }) break
                    end--
                }
                flush()
                val url = s.substring(i, end)
                out += MdRun(url, style.bold, style.italic, false, style.strike, url)
                i = end
                continue
            }
            if (c == '*' || c == '_' || c == '~') {
                val double = i + 1 < s.length && s[i + 1] == c
                if (c == '~' && !double) { buf.append(c); i++; continue }
                val delim = if (double) "$c$c" else "$c"
                // `_` only at a word's edge (snake_case stays as it is).
                val leftOk = c != '_' || i == 0 || !s[i - 1].isLetterOrDigit()
                val opens = i + delim.length < s.length && !s[i + delim.length].isWhitespace()
                val end = if (leftOk && opens) closing(s, i + delim.length, delim) else -1
                if (end > 0) {
                    flush()
                    val inner = s.substring(i + delim.length, end)
                    val next = when {
                        c == '~' -> style.copy(strike = true)
                        double -> style.copy(bold = true)
                        else -> style.copy(italic = true)
                    }
                    parse(inner, next, out)
                    i = end + delim.length
                    continue
                }
            }
            buf.append(c)
            i++
        }
        flush()
    }

    /** Where [delim] closes, searching from [from]: not after a space, and (single) not part of a double. */
    private fun closing(s: String, from: Int, delim: String): Int {
        var j = from
        while (j < s.length) {
            if (s[j] == '\\') { j += 2; continue }
            if (s[j] == '`') {
                val end = s.indexOf('`', j + 1)
                if (end > 0) { j = end + 1; continue }
            }
            if (s.startsWith(delim, j) && j > from && !s[j - 1].isWhitespace()) {
                // "***" closing "**": the last two close it (the first closes an inner "*").
                if (delim.length == 2 && j + 2 < s.length && s[j + 2] == delim[0]) { j++; continue }
                val c = delim[0]
                val single = delim.length == 1
                val doubled = single && ((j + 1 < s.length && s[j + 1] == c) || s[j - 1] == c)
                val rightOk = c != '_' || j + delim.length >= s.length || !s[j + delim.length].isLetterOrDigit()
                if (!doubled && rightOk) return j
                if (doubled) { j += 2; continue }
            }
            j++
        }
        return -1
    }

    /** `[text](target "title")` at [at]: (text, target, index after it), or null. */
    fun linkAt(s: String, at: Int): Triple<String, String, Int>? {
        if (at >= s.length || s[at] != '[') return null
        var depth = 0
        var j = at
        while (j < s.length) {
            when (s[j]) {
                '\\' -> j++
                '[' -> depth++
                ']' -> { depth--; if (depth == 0) break }
            }
            j++
        }
        if (j >= s.length || j + 1 >= s.length || s[j + 1] != '(') return null
        val text = s.substring(at + 1, j)
        val target = target(s, j + 1) ?: return null
        return Triple(text, target.first, target.second)
    }

    /** `(target "title")` starting at the "(": the target and the index after ")". */
    private fun target(s: String, open: Int): Pair<String, Int>? {
        var j = open + 1
        while (j < s.length && s[j] == ' ') j++
        val target: String
        if (j < s.length && s[j] == '<') {
            val end = s.indexOf('>', j + 1)
            if (end < 0) return null
            target = s.substring(j + 1, end)
            j = end + 1
        } else {
            var depth = 0
            val start = j
            while (j < s.length && !s[j].isWhitespace()) {
                if (s[j] == '(') depth++
                if (s[j] == ')') { if (depth == 0) break; depth-- }
                j++
            }
            target = s.substring(start, j)
        }
        while (j < s.length && s[j] == ' ') j++
        if (j < s.length && (s[j] == '"' || s[j] == '\'')) {
            val end = s.indexOf(s[j], j + 1)
            if (end < 0) return null
            j = end + 1
            while (j < s.length && s[j] == ' ') j++
        }
        if (j >= s.length || s[j] != ')' || target.isBlank()) return null
        return target to j + 1
    }

    /** The title of `(target "title")`, if there is one. */
    fun titleOf(s: String, open: Int): String? {
        val m = Regex("""\(\s*(?:<[^>]*>|[^)\s]+)\s+["']([^"']*)["']\s*\)""").matchAt(s, open) ?: return null
        return m.groupValues[1]
    }

    private fun merge(runs: List<MdRun>): List<MdRun> {
        val out = mutableListOf<MdRun>()
        for (r in runs) {
            if (r.text.isEmpty()) continue
            val last = out.lastOrNull()
            if (last != null && last.copy(text = "") == r.copy(text = "") && !r.code) out[out.size - 1] = last.copy(text = last.text + r.text)
            else out += r
        }
        return out
    }

    private const val ESCAPABLE = "\\`*_{}[]()#+-.!|~<>\""
}

/** Block Markdown, split where pictures and videos are embedded. */
object MdBlocks {
    private val heading = Regex("""^ {0,3}(#{1,6})(?:\s+(.*?))?\s*#*\s*$""")
    private val rule = Regex("""^ {0,3}([-*_])(\s*\1){2,}\s*$""")
    private val item = Regex("""^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$""")
    private val task = Regex("""^\[([ xX])]\s+(.*)$""")
    private val fence = Regex("""^ {0,3}(```+|~~~+)\s*([^`\s]*).*$""")
    private val tableSep = Regex("""^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)*\|?\s*$""")
    private val imageSyntax = Regex("""!\[""")

    /**
     * [embedLink] says whether a link alone on its line embeds (a video); a
     * picture's `![..](..)` always does when [embeds] is on.
     */
    fun parse(markdown: String, embeds: Boolean = true, embedLink: (String) -> Boolean = { false }): List<MdPart> {
        val parts = mutableListOf<MdPart>()
        val nodes = mutableListOf<MdNode>()
        val para = mutableListOf<String>()
        fun flushPara() {
            if (para.isNotEmpty()) {
                val text = para.joinToString("\n").trim()
                if (text.isNotEmpty()) nodes += MdNode.Paragraph(MdInline.parse(text))
            }
            para.clear()
        }
        fun flushNodes() {
            flushPara()
            if (nodes.isNotEmpty()) parts += MdPart.Text(nodes.toList())
            nodes.clear()
        }
        val lines = markdown.replace("\r\n", "\n").replace('\r', '\n').split('\n')
        var i = 0
        while (i < lines.size) {
            val line = lines[i]
            val f = fence.matchEntire(line)
            if (f != null) {
                flushPara()
                val marker = f.groupValues[1]
                val body = mutableListOf<String>()
                i++
                while (i < lines.size && !lines[i].trimStart().startsWith(marker.take(3))) body += lines[i++]
                nodes += MdNode.Code(f.groupValues[2], body.joinToString("\n"))
                i++
                continue
            }
            if (line.isBlank()) { flushPara(); i++; continue }
            val h = heading.matchEntire(line)
            if (h != null) {
                flushPara()
                nodes += MdNode.Heading(h.groupValues[1].length, MdInline.parse(h.groupValues[2]))
                i++
                continue
            }
            // "Title\n===" or "Title\n---": a heading of the paragraph above.
            if (para.isNotEmpty() && (line.trim().matches(Regex("=+")) || line.trim().matches(Regex("-{2,}")))) {
                val text = para.joinToString("\n").trim()
                para.clear()
                nodes += MdNode.Heading(if (line.trim().startsWith("=")) 1 else 2, MdInline.parse(text))
                i++
                continue
            }
            if (rule.matches(line)) { flushPara(); nodes += MdNode.Rule; i++; continue }
            if (line.trimStart().startsWith(">")) {
                flushPara()
                val quoted = mutableListOf<String>()
                while (i < lines.size && lines[i].trimStart().startsWith(">")) {
                    quoted += lines[i].trimStart().removePrefix(">").removePrefix(" ")
                    i++
                }
                nodes += MdNode.Quote(MdInline.parse(quoted.joinToString("\n").trim()))
                continue
            }
            if (line.contains('|') && i + 1 < lines.size && tableSep.matches(lines[i + 1]) && lines[i + 1].contains('-')) {
                flushPara()
                val header = cells(line)
                val align = cells(lines[i + 1]).map { c ->
                    val t = c.trim()
                    when {
                        t.startsWith(":") && t.endsWith(":") -> "c"
                        t.endsWith(":") -> "r"
                        else -> "l"
                    }
                }
                val rows = mutableListOf(header.map { MdInline.parse(it) })
                i += 2
                while (i < lines.size && lines[i].contains('|') && lines[i].isNotBlank()) {
                    rows += cells(lines[i]).map { MdInline.parse(it) }
                    i++
                }
                nodes += MdNode.Table(rows, List(header.size) { align.getOrElse(it) { "l" } })
                continue
            }
            val li = item.matchEntire(line)
            if (li != null) {
                flushPara()
                val indent = li.groupValues[1].replace("\t", "    ").length
                val bullet = li.groupValues[2]
                var text = li.groupValues[3]
                var marker = if (bullet[0].isDigit()) bullet.dropLast(1) + "." else "•"
                task.matchEntire(text)?.let { t ->
                    marker = if (t.groupValues[1] == " ") "☐" else "☑"
                    text = t.groupValues[2]
                }
                i++
                // Lazy continuation lines belong to the item.
                while (i < lines.size && lines[i].isNotBlank() && item.matchEntire(lines[i]) == null &&
                    fence.matchEntire(lines[i]) == null && heading.matchEntire(lines[i]) == null &&
                    (lines[i].startsWith(" ") || lines[i].startsWith("\t"))) {
                    text += "\n" + lines[i].trim()
                    i++
                }
                nodes += MdNode.Item(marker, (indent / 2).coerceAtMost(4), MdInline.parse(text.trim()))
                continue
            }
            if (embeds) {
                // A link (or bare URL) alone on its line that is a video: a player.
                val alone = loneLink(line)
                if (alone != null && embedLink(alone.second)) {
                    flushNodes()
                    parts += MdPart.Embed(alone.second, alone.first, image = false)
                    i++
                    continue
                }
                if (imageSyntax.containsMatchIn(line)) {
                    var rest = line
                    var found = false
                    while (true) {
                        val at = imageAt(rest) ?: break
                        val (start, end, image) = at
                        val before = rest.substring(0, start)
                        if (before.isNotBlank()) para += before.trimEnd()
                        flushNodes()
                        parts += image
                        found = true
                        rest = rest.substring(end)
                    }
                    if (found) {
                        if (rest.isNotBlank()) para += rest.trim()
                        i++
                        continue
                    }
                }
            }
            para += line
            i++
        }
        flushNodes()
        return parts
    }

    /** The next `![caption](target)` in [s]: start, end and the embed. */
    private fun imageAt(s: String): Triple<Int, Int, MdPart.Embed>? {
        var from = 0
        while (true) {
            val at = s.indexOf("![", from)
            if (at < 0) return null
            if (at > 0 && s[at - 1] == '\\') { from = at + 2; continue }
            val link = MdInline.linkAt(s, at + 1)
            if (link == null) { from = at + 2; continue }
            val open = s.indexOf("](", at + 1) + 1
            val caption = MdInline.titleOf(s, open)?.takeIf { it.isNotBlank() } ?: link.first
            return Triple(at, link.third, MdPart.Embed(link.second, caption.trim(), image = true))
        }
    }

    /** `[text](url)`, `<url>` or a bare URL that is the whole line: (text, url). */
    fun loneLink(line: String): Pair<String, String>? {
        val t = line.trim()
        if (t.startsWith("[")) {
            val link = MdInline.linkAt(t, 0) ?: return null
            return if (link.third == t.length) link.first.trim() to link.second else null
        }
        val bare = t.removePrefix("<").removeSuffix(">")
        if ((bare.startsWith("https://") || bare.startsWith("http://")) && bare.none { it.isWhitespace() }) return "" to bare
        return null
    }

    private fun cells(line: String): List<String> {
        var t = line.trim()
        if (t.startsWith("|")) t = t.drop(1)
        if (t.endsWith("|") && !t.endsWith("\\|")) t = t.dropLast(1)
        val out = mutableListOf<String>()
        val cell = StringBuilder()
        var k = 0
        while (k < t.length) {
            if (t[k] == '\\' && k + 1 < t.length && t[k + 1] == '|') { cell.append('|'); k += 2; continue }
            if (t[k] == '|') { out += cell.toString().trim(); cell.setLength(0) } else cell.append(t[k])
            k++
        }
        out += cell.toString().trim()
        return out
    }

    /** Text that reads as Markdown (piped text and plain files only render as Markdown when it does). */
    fun looksLikeMarkdown(text: String): Boolean {
        val lines = text.lineSequence().take(400).toList()
        var score = 0
        for (l in lines) {
            when {
                heading.matches(l) && l.trimStart().startsWith("#") && l.contains(' ') -> score += 2
                fence.matches(l) -> score += 2
                l.trimStart().startsWith("> ") -> score++
                Regex("""^\s*([-*+]|\d+\.)\s+\S""").containsMatchIn(l) -> score++
                tableSep.matches(l) && l.contains('-') && l.contains('|') -> score += 2
            }
            if (Regex("""\*\*[^*\s][^*]*\*\*""").containsMatchIn(l)) score++
            if (Regex("""!?\[[^\]]+]\([^)\s]+\)""").containsMatchIn(l)) score += 2
            if (score >= 2) return true
        }
        return false
    }
}

/** What yt-dlp printed for a page URL: the stream URL(s) to play, the page's title and the HTTP headers they need. */
data class StreamInfo(val urls: List<String>, val title: String = "", val headers: Map<String, String> = emptyMap()) {
    companion object {
        /**
         * The `phone` script runs `yt-dlp --print title --print '%(http_headers)j' --print urls`:
         * a title line, a JSON object of headers (or "NA"), then one URL (a
         * muxed format) or two (video, then audio). Null when there is no
         * URL. Headers are kept only when they are plain strings.
         */
        fun parse(output: String): StreamInfo? {
            val lines = output.lines().map { it.trim() }.filter { it.isNotEmpty() }
            val urls = lines.filter { it.startsWith("https://") || it.startsWith("http://") }.filter { u -> u.none { it.isWhitespace() } }
            if (urls.isEmpty()) return null
            var headers = emptyMap<String, String>()
            var title = ""
            for (l in lines) {
                if (l in urls) continue
                if (l.startsWith("{")) {
                    headers = try {
                        val o = JSONObject(l)
                        o.keys().asSequence().mapNotNull { k -> (o.opt(k) as? String)?.let { k to it } }
                            .filter { (k, v) -> k.isNotBlank() && '\n' !in v && '\r' !in v }
                            .toMap()
                    } catch (_: Exception) {
                        emptyMap()
                    }
                } else if (title.isEmpty() && l != "NA" && !l.startsWith("ERROR") && !l.startsWith("WARNING")) {
                    title = l.take(200)
                }
            }
            return StreamInfo(urls.take(2), title, headers)
        }
    }
}

/** How a link or path is shown: by its name only (the bytes decide for local files). */
object MediaTargets {
    private val videoExt = setOf("mp4", "m4v", "webm", "mkv", "mov", "3gp", "m3u8", "mpd", "ts")
    private val imageExt = setOf("png", "jpg", "jpeg", "webp", "gif", "bmp")

    /** Sites whose pages are videos (yt-dlp turns them into streams). */
    val videoHosts = listOf(
        "youtube.com", "youtu.be", "youtube-nocookie.com", "vimeo.com", "dailymotion.com", "dai.ly",
        "twitch.tv", "tiktok.com", "streamable.com", "rumble.com", "bilibili.com", "odysee.com",
        "facebook.com/watch", "fb.watch", "instagram.com/reel", "x.com/i/status", "twitter.com/i/status",
    )

    fun isUrl(s: String) = s.startsWith("https://") || s.startsWith("http://")

    private fun ext(s: String): String {
        val path = if (isUrl(s)) (try { URI(s).rawPath } catch (_: Exception) { null } ?: s.substringBefore('?')) else s
        return path.substringBefore('#').substringBefore('?').substringAfterLast('/').substringAfterLast('.', "").lowercase()
    }

    fun isVideoFile(s: String) = ext(s) in videoExt

    /** [name]'s extension (for a stored copy's name), or [fallback]. */
    fun extOr(name: String, fallback: String) = ext(name).takeIf { it.isNotEmpty() && it.length <= 5 && it.all { c -> c.isLetterOrDigit() } } ?: fallback
    fun isImageFile(s: String) = ext(s) in imageExt
    fun isPdf(s: String) = ext(s) == "pdf"
    fun isMarkdownFile(s: String) = ext(s) in setOf("md", "markdown", "mdown")

    /** A direct media link: streamed or loaded as it is, never resolved. */
    fun isDirectMedia(url: String) = isVideoFile(url) || isImageFile(url)

    fun isVideoPage(url: String): Boolean {
        if (!isUrl(url)) return false
        val host = try { URI(url).host?.lowercase()?.removePrefix("www.")?.removePrefix("m.") } catch (_: Exception) { null } ?: return false
        val path = try { URI(url).rawPath.orEmpty() } catch (_: Exception) { "" }
        return videoHosts.any { h ->
            val (hh, hp) = h.split('/', limit = 2).let { it[0] to it.getOrNull(1) }
            (host == hh || host.endsWith(".$hh")) && (hp == null || path.startsWith("/$hp"))
        }
    }

    /** What a content type says a link is: image, video, pdf, or null (a page). */
    fun kindOfContentType(type: String?): String? {
        val t = type?.substringBefore(';')?.trim()?.lowercase() ?: return null
        return when {
            t.startsWith("image/") -> "image"
            t.startsWith("video/") || t.startsWith("audio/") -> "video"
            t in setOf("application/vnd.apple.mpegurl", "application/x-mpegurl", "application/dash+xml", "application/mp4") -> "video"
            t == "application/pdf" -> "pdf"
            else -> null
        }
    }
}

/** One picture in a gallery: a stored file or a link (loaded, never saved until the user taps Save). */
data class CanvasImage(val path: String? = null, val url: String? = null, val caption: String = "")

/** A video: a stored local file, or stream URL(s) (two: video and audio, merged while playing). */
data class CanvasVideo(
    val path: String? = null,
    val urls: List<String> = emptyList(),
    val headers: Map<String, String> = emptyMap(),
    val title: String = "",
    val caption: String = "",
    /** The page it came from (a YouTube link): shared instead of the stream. */
    val page: String? = null,
)

/** One block of the canvas. [id] stays with it while it is open (the viewer keys its state by it). */
sealed class CanvasBlock {
    abstract val id: String

    data class Text(override val id: String, val nodes: List<MdNode>, val truncated: Boolean = false) : CanvasBlock()

    /** Plain text in monospace (command output). */
    data class Mono(override val id: String, val text: String, val truncated: Boolean = false) : CanvasBlock()
    data class Gallery(override val id: String, val images: List<CanvasImage>) : CanvasBlock()
    data class Video(override val id: String, val video: CanvasVideo) : CanvasBlock()

    /** A PDF's pages as pictures; [path] is the stored PDF (saved and shared whole). */
    data class Pdf(override val id: String, val path: String, val name: String, val pages: List<String>, val pageCount: Int, val caption: String = "") : CanvasBlock()

    /** Something that couldn't be shown (a path that's gone, a link yt-dlp couldn't play). */
    data class Notice(override val id: String, val text: String) : CanvasBlock()
}

/** What one `phone show` adds: blocks, a title, and whether it starts a fresh canvas. */
data class CanvasUpdate(val blocks: List<CanvasBlock>, val title: String = "", val fresh: Boolean = false)

/** A piece of a show before pictures are grouped into galleries. */
sealed class CanvasPiece {
    data class Text(val nodes: List<MdNode>, val truncated: Boolean = false) : CanvasPiece()
    data class Mono(val text: String, val truncated: Boolean = false) : CanvasPiece()
    data class Image(val image: CanvasImage) : CanvasPiece()
    data class Video(val video: CanvasVideo) : CanvasPiece()
    data class Pdf(val path: String, val name: String, val pages: List<String>, val pageCount: Int, val caption: String = "") : CanvasPiece()
    data class Notice(val text: String) : CanvasPiece()
}

object CanvasBuild {
    /** Consecutive pictures become one gallery; every other piece is its own block. [newId] names each block. */
    fun blocks(pieces: List<CanvasPiece>, newId: () -> String): List<CanvasBlock> {
        val out = mutableListOf<CanvasBlock>()
        val run = mutableListOf<CanvasImage>()
        fun flush() {
            if (run.isNotEmpty()) out += CanvasBlock.Gallery(newId(), run.toList())
            run.clear()
        }
        for (p in pieces) {
            if (p is CanvasPiece.Image) { run += p.image; continue }
            flush()
            out += when (p) {
                is CanvasPiece.Text -> CanvasBlock.Text(newId(), p.nodes, p.truncated)
                is CanvasPiece.Mono -> CanvasBlock.Mono(newId(), p.text, p.truncated)
                is CanvasPiece.Video -> CanvasBlock.Video(newId(), p.video)
                is CanvasPiece.Pdf -> CanvasBlock.Pdf(newId(), p.path, p.name, p.pages, p.pageCount, p.caption)
                is CanvasPiece.Notice -> CanvasBlock.Notice(newId(), p.text)
                is CanvasPiece.Image -> error("grouped above")
            }
        }
        flush()
        return out
    }

    /** A caption under a text piece: its own small paragraph in italics. */
    fun withCaption(piece: CanvasPiece, caption: String): CanvasPiece {
        if (caption.isBlank()) return piece
        return when (piece) {
            is CanvasPiece.Image -> piece.copy(image = piece.image.copy(caption = caption))
            is CanvasPiece.Video -> piece.copy(video = piece.video.copy(caption = caption))
            is CanvasPiece.Pdf -> piece.copy(caption = caption)
            is CanvasPiece.Text -> piece.copy(nodes = piece.nodes + MdNode.Paragraph(listOf(MdRun(caption, italic = true))))
            is CanvasPiece.Mono -> CanvasPiece.Text(listOf(MdNode.Code("", piece.text), MdNode.Paragraph(listOf(MdRun(caption, italic = true)))), piece.truncated)
            is CanvasPiece.Notice -> piece
        }
    }
}

/**
 * The canvas the card over other apps keeps: blocks in order. A fresh update
 * (or one while nothing is open) replaces it; any other appends.
 */
class CanvasDoc {
    var title: String = ""
        private set
    val blocks = mutableListOf<CanvasBlock>()

    /** Applies [update]; returns the index of its first block (where the viewer scrolls to). */
    fun apply(update: CanvasUpdate, open: Boolean): Int {
        if (update.fresh || !open) {
            blocks.clear()
            title = ""
        }
        if (update.title.isNotBlank()) title = update.title
        val first = blocks.size
        blocks += update.blocks
        // A long session can't grow without bound: the oldest blocks go first.
        while (blocks.size > MAX_BLOCKS) blocks.removeAt(0)
        return (first - (first + update.blocks.size - blocks.size).coerceAtLeast(0)).coerceAtLeast(0)
    }

    companion object {
        const val MAX_BLOCKS = 200
    }
}

/** The canvas as JSON for Flutter. */
object CanvasJson {
    fun runs(runs: List<MdRun>): JSONArray = JSONArray().apply {
        for (r in runs) {
            put(JSONObject().apply {
                put("text", r.text)
                if (r.bold) put("bold", true)
                if (r.italic) put("italic", true)
                if (r.code) put("code", true)
                if (r.strike) put("strike", true)
                if (r.link != null) put("link", r.link)
            })
        }
    }

    fun node(n: MdNode): JSONObject = JSONObject().apply {
        when (n) {
            is MdNode.Heading -> { put("t", "h"); put("level", n.level); put("runs", runs(n.runs)) }
            is MdNode.Paragraph -> { put("t", "p"); put("runs", runs(n.runs)) }
            is MdNode.Item -> { put("t", "li"); put("marker", n.marker); put("depth", n.depth); put("runs", runs(n.runs)) }
            is MdNode.Quote -> { put("t", "quote"); put("runs", runs(n.runs)) }
            is MdNode.Code -> { put("t", "code"); put("lang", n.lang); put("text", n.text) }
            MdNode.Rule -> put("t", "hr")
            is MdNode.Table -> {
                put("t", "table")
                put("align", JSONArray(n.align))
                put("rows", JSONArray().apply { n.rows.forEach { row -> put(JSONArray().apply { row.forEach { put(runs(it)) } }) } })
            }
        }
    }

    fun block(b: CanvasBlock): JSONObject = JSONObject().apply {
        put("id", b.id)
        when (b) {
            is CanvasBlock.Text -> { put("type", "text"); put("nodes", JSONArray().apply { b.nodes.forEach { put(node(it)) } }); put("truncated", b.truncated) }
            is CanvasBlock.Mono -> { put("type", "mono"); put("text", b.text); put("truncated", b.truncated) }
            is CanvasBlock.Gallery -> {
                put("type", "gallery")
                put("images", JSONArray().apply {
                    b.images.forEach { im -> put(JSONObject().apply { im.path?.let { put("path", it) }; im.url?.let { put("url", it) }; put("caption", im.caption) }) }
                })
            }
            is CanvasBlock.Video -> {
                put("type", "video")
                val v = b.video
                v.path?.let { put("path", it) }
                put("urls", JSONArray(v.urls))
                put("headers", JSONObject(v.headers))
                put("title", v.title)
                put("caption", v.caption)
                v.page?.let { put("page", it) }
            }
            is CanvasBlock.Pdf -> {
                put("type", "pdf"); put("path", b.path); put("name", b.name); put("pages", JSONArray(b.pages))
                put("pageCount", b.pageCount); put("caption", b.caption)
            }
            is CanvasBlock.Notice -> { put("type", "notice"); put("text", b.text) }
        }
    }

    /** `agentShow:` and the update. */
    fun event(update: CanvasUpdate): String = PhoneShowText.EVENT_PREFIX + JSONObject().apply {
        put("v", 2)
        put("title", update.title)
        put("new", update.fresh)
        put("blocks", JSONArray().apply { update.blocks.forEach { put(block(it)) } })
    }.toString()

    /**
     * The inverse of [event]: an `agentShow:` event (as Flutter keeps it in
     * canvas history) back into an update, so a canvas from history reopens
     * over other apps. Null when it isn't one; unknown blocks are skipped.
     */
    fun parseEvent(event: String): CanvasUpdate? {
        if (!event.startsWith(PhoneShowText.EVENT_PREFIX)) return null
        val o = try {
            JSONObject(event.removePrefix(PhoneShowText.EVENT_PREFIX))
        } catch (_: Exception) {
            return null
        }
        val arr = o.optJSONArray("blocks") ?: return null
        val blocks = (0 until arr.length()).mapNotNull { i -> arr.optJSONObject(i)?.let(::parseBlock) }
        return CanvasUpdate(blocks, o.optString("title"), o.optBoolean("new"))
    }

    private fun strings(a: JSONArray?): List<String> = if (a == null) emptyList() else (0 until a.length()).map { a.optString(it) }

    private fun parseRuns(a: JSONArray?): List<MdRun> = if (a == null) emptyList() else (0 until a.length()).mapNotNull { i ->
        val r = a.optJSONObject(i) ?: return@mapNotNull null
        MdRun(
            r.optString("text"),
            bold = r.optBoolean("bold"),
            italic = r.optBoolean("italic"),
            code = r.optBoolean("code"),
            strike = r.optBoolean("strike"),
            link = if (r.has("link")) r.optString("link") else null,
        )
    }

    private fun parseNode(n: JSONObject): MdNode? = when (n.optString("t")) {
        "h" -> MdNode.Heading(n.optInt("level", 1), parseRuns(n.optJSONArray("runs")))
        "p" -> MdNode.Paragraph(parseRuns(n.optJSONArray("runs")))
        "li" -> MdNode.Item(n.optString("marker", "•"), n.optInt("depth"), parseRuns(n.optJSONArray("runs")))
        "quote" -> MdNode.Quote(parseRuns(n.optJSONArray("runs")))
        "code" -> MdNode.Code(n.optString("lang"), n.optString("text"))
        "hr" -> MdNode.Rule
        "table" -> {
            val rows = n.optJSONArray("rows")
            MdNode.Table(
                if (rows == null) emptyList() else (0 until rows.length()).map { r ->
                    val row = rows.optJSONArray(r)
                    if (row == null) emptyList() else (0 until row.length()).map { c -> parseRuns(row.optJSONArray(c)) }
                },
                strings(n.optJSONArray("align")),
            )
        }
        else -> null
    }

    private fun parseBlock(b: JSONObject): CanvasBlock? {
        val id = b.optString("id").ifEmpty { return null }
        return when (b.optString("type")) {
            "text" -> {
                val nodes = b.optJSONArray("nodes")
                CanvasBlock.Text(id, if (nodes == null) emptyList() else (0 until nodes.length()).mapNotNull { nodes.optJSONObject(it)?.let(::parseNode) }, b.optBoolean("truncated"))
            }
            "mono" -> CanvasBlock.Mono(id, b.optString("text"), b.optBoolean("truncated"))
            "gallery" -> {
                val images = b.optJSONArray("images")
                CanvasBlock.Gallery(id, if (images == null) emptyList() else (0 until images.length()).mapNotNull { i ->
                    val im = images.optJSONObject(i) ?: return@mapNotNull null
                    CanvasImage(if (im.has("path")) im.optString("path") else null, if (im.has("url")) im.optString("url") else null, im.optString("caption"))
                })
            }
            "video" -> {
                val h = b.optJSONObject("headers")
                CanvasBlock.Video(id, CanvasVideo(
                    path = if (b.has("path")) b.optString("path") else null,
                    urls = strings(b.optJSONArray("urls")),
                    headers = if (h == null) emptyMap() else h.keys().asSequence().associateWith { h.optString(it) },
                    title = b.optString("title"),
                    caption = b.optString("caption"),
                    page = if (b.has("page")) b.optString("page") else null,
                ))
            }
            "pdf" -> CanvasBlock.Pdf(id, b.optString("path"), b.optString("name"), strings(b.optJSONArray("pages")), b.optInt("pageCount"), b.optString("caption"))
            "notice" -> CanvasBlock.Notice(id, b.optString("text"))
            else -> null
        }
    }

    /** The stored files (`show-…` in the phone-show folder) an event refers to. */
    fun storedFiles(event: String): Set<String> = storedName.findAll(event).map { it.value }.toSet()

    private val storedName = Regex("""show-\d+-\d+[A-Za-z0-9._-]*""")
}

/**
 * What the card over other apps shows besides `phone show`: a canvas from
 * the launcher's history, or a message (the agent's reply, a command's
 * output) as text, as the home blob shows them.
 */
object PillCards {
    /** Only over another app, with the permission to draw there (home shows its own blob). */
    fun canShow(launcherInFront: Boolean, canDraw: Boolean): Boolean = !launcherInFront && canDraw

    /** The canvas a history entry's [events] build (each show in turn, as Flutter reopens it); null when empty. */
    fun canvas(events: List<String>, title: String): CanvasUpdate? {
        val doc = CanvasDoc()
        for (e in events) {
            val update = CanvasJson.parseEvent(e) ?: continue
            doc.apply(update, open = doc.blocks.isNotEmpty())
        }
        if (doc.blocks.isEmpty()) return null
        return CanvasUpdate(doc.blocks.toList(), title.ifBlank { doc.title }, fresh = true)
    }

    /** [text] as Markdown (or [mono]: plain monospace, a command's output) under [title]. */
    fun text(title: String, text: String, mono: Boolean = false): CanvasUpdate {
        var n = 0
        val shown = text.ifBlank { "(no output)" }
        val pieces: List<CanvasPiece> = if (mono) {
            listOf(CanvasPiece.Mono(shown))
        } else {
            MdBlocks.parse(shown, embeds = false).mapNotNull { (it as? MdPart.Text)?.let { t -> CanvasPiece.Text(t.nodes) } }
                .ifEmpty { listOf(CanvasPiece.Mono(shown)) }
        }
        return CanvasUpdate(CanvasBuild.blocks(pieces) { "m${++n}" }, title, fresh = true)
    }
}
