package com.zouriel.terminal_launcher

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The canvas's Markdown, embeds, galleries, yt-dlp's output and the JSON the launcher reads. */
class ShowCanvasTest {
    private fun text(runs: List<MdRun>) = runs.joinToString("") { it.text }

    @Test fun inlineStyles() {
        val runs = MdInline.parse("a **bold** and *it* and `co*de*` ~~gone~~ [link](https://x.example/a_(b)) <https://y.example> snake_case_name")
        assertEquals("a bold and it and co*de* gone link https://y.example snake_case_name", text(runs))
        assertTrue(runs.single { it.text == "bold" }.bold)
        assertTrue(runs.single { it.text == "it" }.italic)
        assertTrue(runs.single { it.text == "co*de*" }.code)
        assertTrue(runs.single { it.text == "gone" }.strike)
        assertEquals("https://x.example/a_(b)", runs.single { it.text == "link" }.link)
        assertEquals("https://y.example", runs.single { it.text == "https://y.example" }.link)
        assertFalse(runs.any { it.italic && it.text.contains("case") })
        // Nested and bare URLs (a trailing full stop isn't part of it).
        val nested = MdInline.parse("**bold *both*** see https://z.example/p.")
        assertTrue(nested.single { it.text == "both" }.let { it.bold && it.italic })
        assertEquals("https://z.example/p", nested.single { it.link != null }.link)
        assertTrue(text(nested).endsWith("."))
        // Unclosed markers stay as they are; escapes are literal.
        assertEquals("2 * 3 = 6 and **open", text(MdInline.parse("2 * 3 = 6 and **open")))
        assertEquals("*not italic*", text(MdInline.parse("\\*not italic\\*")))
    }

    @Test fun blocks() {
        val md = """
            # Title
            Sub
            ---
            Line one
            line two

            - a
              continued
            - [x] done
                1. nested
            > quoted **text**

            ```kotlin
            val x = 1
            ```
            ***
            | a | b |
            |---|---|
            | 1 | 2 |
        """.trimIndent()
        val nodes = (MdBlocks.parse(md).single() as MdPart.Text).nodes
        assertEquals(MdNode.Heading(1, listOf(MdRun("Title"))), nodes[0])
        assertEquals(MdNode.Heading(2, listOf(MdRun("Sub"))), nodes[1])
        // Line breaks inside a paragraph are kept (agents write lines, not prose).
        assertEquals("Line one\nline two", text((nodes[2] as MdNode.Paragraph).runs))
        assertEquals(MdNode.Item("•", 0, listOf(MdRun("a\ncontinued"))), nodes[3])
        assertEquals("☑", (nodes[4] as MdNode.Item).marker)
        assertEquals(MdNode.Item("1.", 2, listOf(MdRun("nested"))), nodes[5])
        assertTrue((nodes[6] as MdNode.Quote).runs.any { it.bold && it.text == "text" })
        assertEquals(MdNode.Code("kotlin", "val x = 1"), nodes[7])
        assertEquals(MdNode.Rule, nodes[8])
        val table = nodes[9] as MdNode.Table
        assertEquals(2, table.rows.size)
        assertEquals("2", text(table.rows[1][1]))
        assertEquals(10, nodes.size)
    }

    @Test fun embedsSplitTheTextInOrder() {
        val parts = MdBlocks.parse("Intro\n![a](x.png) ![b](<my pic.jpg> \"B\")\ntail text\n\n[video](https://youtu.be/v)\n[doc](https://example.com)\n") { it.contains("youtu") }
        assertEquals(MdPart.Text(listOf(MdNode.Paragraph(listOf(MdRun("Intro"))))), parts[0])
        assertEquals(MdPart.Embed("x.png", "a", image = true), parts[1])
        assertEquals(MdPart.Embed("my pic.jpg", "B", image = true), parts[2])
        assertEquals("tail text", text(((parts[3] as MdPart.Text).nodes.single() as MdNode.Paragraph).runs))
        assertEquals(MdPart.Embed("https://youtu.be/v", "video", image = false), parts[4])
        // A link that isn't a video stays a link.
        assertEquals("https://example.com", ((parts[5] as MdPart.Text).nodes.single() as MdNode.Paragraph).runs.single().link)
        // Inside code, nothing embeds; with embeds off, a picture is a link.
        assertTrue(MdBlocks.parse("```\n![a](x.png)\n```").single() is MdPart.Text)
        val off = MdBlocks.parse("![pic](x.png)", embeds = false).single() as MdPart.Text
        assertEquals("x.png", (off.nodes.single() as MdNode.Paragraph).runs.single().link)
    }

    @Test fun consecutivePicturesMakeOneGallery() {
        var n = 0
        val pieces = listOf(
            CanvasPiece.Text(listOf(MdNode.Heading(2, listOf(MdRun("H"))))),
            CanvasPiece.Image(CanvasImage(path = "/a")),
            CanvasPiece.Image(CanvasImage(url = "https://b")),
            CanvasPiece.Video(CanvasVideo(urls = listOf("https://v"))),
            CanvasPiece.Image(CanvasImage(path = "/c")),
            CanvasPiece.Notice("x"),
            CanvasPiece.Image(CanvasImage(path = "/d")),
        )
        val blocks = CanvasBuild.blocks(pieces) { "b${n++}" }
        assertEquals(listOf("Text", "Gallery", "Video", "Gallery", "Notice", "Gallery"), blocks.map { it.javaClass.simpleName })
        assertEquals(2, (blocks[1] as CanvasBlock.Gallery).images.size)
        assertEquals(listOf("b0", "b1", "b2", "b3", "b4", "b5"), blocks.map { it.id })
        // Captions go on the piece they describe.
        assertEquals("c", (CanvasBuild.withCaption(CanvasPiece.Image(CanvasImage(path = "/a")), "c") as CanvasPiece.Image).image.caption)
        val captioned = CanvasBuild.withCaption(CanvasPiece.Mono("out"), "c") as CanvasPiece.Text
        assertEquals(MdNode.Code("", "out"), captioned.nodes[0])
    }

    @Test fun videoTargets() {
        for (v in listOf("https://cdn.example/a.mp4?sig=1", "https://x.example/live/index.m3u8", "/root/clip.webm", "https://x.example/d.mpd#t=1", "clip.MOV")) assertTrue(v, MediaTargets.isVideoFile(v))
        assertFalse(MediaTargets.isVideoFile("https://x.example/mp4/page"))
        for (p in listOf("https://www.youtube.com/watch?v=1", "https://youtu.be/1", "https://m.youtube.com/shorts/1", "https://vimeo.com/1", "https://www.instagram.com/reel/1", "https://x.com/i/status/1")) assertTrue(p, MediaTargets.isVideoPage(p))
        for (p in listOf("https://example.com/youtube.com", "https://notyoutube.com/x", "https://www.instagram.com/p/1", "/root/youtube.com")) assertFalse(p, MediaTargets.isVideoPage(p))
        assertEquals("image", MediaTargets.kindOfContentType("image/webp"))
        assertEquals("video", MediaTargets.kindOfContentType("application/vnd.apple.mpegurl"))
        assertEquals("pdf", MediaTargets.kindOfContentType("application/pdf"))
        assertNull(MediaTargets.kindOfContentType("text/html; charset=utf-8"))
        assertTrue(MdBlocks.looksLikeMarkdown("# Title\n\nbody"))
        assertTrue(MdBlocks.looksLikeMarkdown("see ![x](y.png)"))
        assertFalse(MdBlocks.looksLikeMarkdown("total 8\n-rw-r--r-- 1 root root 0 a\ndrwxr-xr-x 2 root root b"))
        assertFalse(MdBlocks.looksLikeMarkdown("#include <stdio.h>\nint main() {}"))
    }

    @Test fun ytDlpOutput() {
        // One muxed stream.
        assertEquals(
            StreamInfo(listOf("https://rr1.example/videoplayback?a=1&b=2"), "Peridot — how it's cut", mapOf("User-Agent" to "Mozilla/5.0", "Accept" to "*/*")),
            StreamInfo.parse("Peridot — how it's cut\n{\"User-Agent\": \"Mozilla/5.0\", \"Accept\": \"*/*\", \"Sec-Fetch-Mode\": null}\nhttps://rr1.example/videoplayback?a=1&b=2\n"),
        )
        // Video and audio apart: both, in order; no headers ("NA").
        assertEquals(StreamInfo(listOf("https://v.example/v", "https://v.example/a"), "T"), StreamInfo.parse("T\nNA\nhttps://v.example/v\nhttps://v.example/a"))
        // Warnings and broken JSON are skipped; a title that is NA is none.
        assertEquals(StreamInfo(listOf("https://v.example/x")), StreamInfo.parse("WARNING: slow\nNA\n{broken\nhttps://v.example/x"))
        assertNull(StreamInfo.parse("T\nNA\n"))
        assertNull(StreamInfo.parse("ERROR: Unsupported URL"))
        // A header value can't carry a line break into a request.
        assertEquals(emptyMap<String, String>(), StreamInfo.parse("T\n{\"X\": \"a\\nb\"}\nhttps://v.example/x")!!.headers)
    }

    @Test fun jsonForTheLauncher() {
        val update = CanvasUpdate(
            listOf(
                CanvasBlock.Text("t", listOf(MdNode.Heading(2, listOf(MdRun("H", bold = true))), MdNode.Rule, MdNode.Item("1.", 1, listOf(MdRun("i", link = "https://l"))))),
                CanvasBlock.Mono("m", "a\"b\n"),
                CanvasBlock.Gallery("g", listOf(CanvasImage(path = "/p", caption = "c"), CanvasImage(url = "https://u"))),
                CanvasBlock.Video("v", CanvasVideo(urls = listOf("https://s"), headers = mapOf("Referer" to "r"), title = "T", page = "https://youtu.be/x")),
                CanvasBlock.Pdf("p", "/d.pdf", "d.pdf", listOf("/d-p1.jpg"), 9, "cap"),
                CanvasBlock.Notice("n", "oops"),
            ),
            title = "Peridot",
            fresh = true,
        )
        val event = CanvasJson.event(update)
        assertTrue(event.startsWith("agentShow:"))
        val o = JSONObject(event.removePrefix("agentShow:"))
        assertEquals(2, o.getInt("v"))
        assertEquals("Peridot", o.getString("title"))
        assertTrue(o.getBoolean("new"))
        val b = o.getJSONArray("blocks")
        assertEquals(listOf("text", "mono", "gallery", "video", "pdf", "notice"), (0 until b.length()).map { b.getJSONObject(it).getString("type") })
        val nodes = b.getJSONObject(0).getJSONArray("nodes")
        assertEquals("h", nodes.getJSONObject(0).getString("t"))
        assertTrue(nodes.getJSONObject(0).getJSONArray("runs").getJSONObject(0).getBoolean("bold"))
        assertEquals("hr", nodes.getJSONObject(1).getString("t"))
        assertEquals("https://l", nodes.getJSONObject(2).getJSONArray("runs").getJSONObject(0).getString("link"))
        assertEquals(1, nodes.getJSONObject(2).getInt("depth"))
        assertEquals("a\"b\n", b.getJSONObject(1).getString("text"))
        assertEquals("c", b.getJSONObject(2).getJSONArray("images").getJSONObject(0).getString("caption"))
        assertEquals("r", b.getJSONObject(3).getJSONObject("headers").getString("Referer"))
        assertEquals(9, b.getJSONObject(4).getInt("pageCount"))
        assertEquals("oops", b.getJSONObject(5).getString("text"))
    }
}
