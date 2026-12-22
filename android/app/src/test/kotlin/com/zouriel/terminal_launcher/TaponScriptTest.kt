package com.zouriel.terminal_launcher

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.BufferedInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * `tapon` and `tapn` in the rootfs overlay, run with a fake `phone`, a stub vision endpoint
 * (the API kinds) and a fake vision command (the cli kind).
 */
class TaponScriptTest {
    private lateinit var home: File
    private lateinit var server: ServerSocket
    private val requests = mutableListOf<Pair<Map<String, String>, JSONObject>>()
    /** Replies the stub gives, in turn: (HTTP status, body). */
    private val replies = ArrayDeque<Pair<Int, String>>()

    @Before fun setUp() {
        home = Files.createTempDirectory("tapon").toFile()
        server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val socket = try { server.accept() } catch (_: Exception) { break }
                socket.use { serve(it) }
            }
        }
    }

    /** One HTTP/1.1 request: headers, a Content-Length body; answered from [replies]. */
    private fun serve(socket: Socket) {
        val input = BufferedInputStream(socket.getInputStream())
        fun line(): String {
            val out = StringBuilder()
            while (true) {
                val c = input.read()
                if (c < 0 || c == '\n'.code) break
                if (c != '\r'.code) out.append(c.toChar())
            }
            return out.toString()
        }
        val path = line().split(" ").getOrElse(1) { "" }
        val headers = mutableMapOf("path" to path)
        while (true) {
            val h = line()
            if (h.isEmpty()) break
            headers[h.substringBefore(':').trim().lowercase()] = h.substringAfter(':').trim()
        }
        val body = ByteArray(headers["content-length"]?.toInt() ?: 0)
        var read = 0
        while (read < body.size) { val n = input.read(body, read, body.size - read); if (n < 0) break; read += n }
        synchronized(requests) { requests.add(headers to JSONObject(body.decodeToString())) }
        val (code, reply) = synchronized(replies) { replies.removeFirstOrNull() } ?: (500 to "{}")
        val bytes = reply.toByteArray()
        socket.getOutputStream().apply {
            write("HTTP/1.1 $code X\r\nContent-Type: application/json\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n".toByteArray())
            write(bytes)
            flush()
        }
    }

    @After fun tearDown() {
        server.close()
        home.deleteRecursively()
    }

    private val url get() = "http://127.0.0.1:${server.localPort}"

    private fun overlay(name: String): File {
        var here = File(System.getProperty("user.dir")).absoluteFile
        while (here.parentFile != null) {
            for (p in listOf("src/main/assets/rootfs-overlay/usr/local/bin/$name", "android/app/src/main/assets/rootfs-overlay/usr/local/bin/$name")) {
                if (File(here, p).isFile) return File(here, p)
            }
            here = here.parentFile
        }
        error("no $name")
    }

    private val cache get() = File(home, "cache")

    /**
     * A fake `phone`: the screen JSON given, size [w]x[h], screenshots a JPEG header of
     * [iw]x[ih]; `screen check` answers [check]; `screen snap` writes [snap] (and a picture) to the cache.
     */
    private fun fakePhone(screen: String, w: Int = 720, h: Int = 1600, iw: Int = 180, ih: Int = 400,
                          check: String = """{"fresh":false,"reason":"no snapshot","id":0}""", snap: String? = null) {
        File(home, "screen.json").writeText(screen)
        File(home, "check.json").writeText(check)
        File(home, "snap.json").writeText(snap ?: screen)
        val jpeg = "\\xff\\xd8\\xff\\xc0\\x00\\x11\\x08\\x%02x\\x%02x\\x%02x\\x%02x".format(ih shr 8, ih and 0xff, iw shr 8, iw and 0xff)
        val bin = File(home, "bin").apply { mkdirs() }
        File(bin, "phone").apply {
            writeText(
                """
                #!/usr/bin/env bash
                echo "$*" >> "${home.path}/phone.log"
                case "$*" in
                  "--json screen") cat "${home.path}/screen.json" ;;
                  "--json screen size") echo '{"width":$w,"height":$h}' ;;
                  "--json screen check") cat "${home.path}/check.json" ;;
                  "--json screen snap"*) mkdir -p "${cache.path}"; printf '$jpeg' > "${cache.path}/shot.jpg"; cat "${home.path}/snap.json" ;;
                  "screen gen") cat "${home.path}/gen" 2>/dev/null || echo "9 org.telegram" ;;
                  "--json screen settle"*) echo '{"waited":0,"settled":true,"gen":1}' ;;
                  "screen app") echo com.example.chat ;;
                  "screen clear") echo cleared ;;
                  screenshot*) printf '$jpeg' > "$2" ;;
                  "screen tap"*) echo tapped ;;
                  "--json screen tap"*) echo '{"ok":true,"message":"tapped","gen":5}' ;;
                  *) exit 1 ;;
                esac
                """.trimIndent() + "\n",
            )
            setExecutable(true)
        }
    }

    private data class Run(val code: Int, val out: String, val err: String)

    private fun run(script: String, vararg args: String, env: Map<String, String> = emptyMap()): Run {
        val p = ProcessBuilder(listOf("bash", overlay(script).path) + args).directory(home).apply {
            environment()["HOME"] = home.path
            environment()["PATH"] = "${home.path}/bin:" + System.getenv("PATH")
            environment().keys.removeAll { it.startsWith("TAPON_") || it.startsWith("TAPN_") || it == "XDG_CONFIG_HOME" }
            environment()["TAPON_CACHE_DIR"] = cache.path
            environment()["TAPON_READAHEAD"] = "off"
            environment()["TAPON_BG"] = "0"
            environment().putAll(env)
        }.start()
        p.outputStream.close()
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(30, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    private fun phoneLog() = File(home, "phone.log").takeIf { it.isFile }?.readLines().orEmpty()

    private fun openAi(text: String) = 200 to JSONObject().put("choices", listOf(mapOf("message" to mapOf("content" to text)))).toString()

    private val vision = mapOf("TAPON_URL" to "", "TAPON_MODEL" to "qwen4", "TAPON_KEY" to "sk-secret-123")
    private fun env() = vision + ("TAPON_URL" to url)

    // A Telegram-like list: the rows have no text, only the title above and the tabs do.
    private val chatList = """
        {"package":"org.telegram","width":720,"height":1600,"nodes":[
          {"text":null,"description":null,"left":0,"top":0,"right":720,"bottom":1600,"clickable":true},
          {"text":"Telegram","description":null,"left":20,"top":60,"right":200,"bottom":110,"clickable":false},
          {"text":null,"description":"Search","left":620,"top":60,"right":700,"bottom":110,"clickable":true}
        ]}
    """.trimIndent()

    private fun messages(body: JSONObject) = body.getJSONArray("messages")

    @Test fun textPathTapsThePressableShortestLabelAndSkipsTheWholeScreen() {
        fakePhone("""
            {"package":"com.android.settings","width":720,"height":1600,"nodes":[
              {"text":"Display settings and more","description":null,"left":0,"top":0,"right":720,"bottom":1600,"clickable":true},
              {"text":"Display","description":null,"left":40,"top":500,"right":300,"bottom":560,"clickable":false},
              {"text":"Display & brightness","description":"Display","left":0,"top":480,"right":720,"bottom":580,"clickable":true},
              {"text":"Clock","description":null,"left":100,"top":900,"right":300,"bottom":960,"clickable":false}
            ]}
        """.trimIndent())
        val r = run("tapon", "display", "--wait", "0")
        assertEquals(r.err, 0, r.code)
        val lines = r.out.lines()
        assertEquals("tapped (text): Display & brightness Display at 360,530", lines[0])
        assertEquals("now: com.example.chat", lines[1])
        assertTrue(r.out, Regex("""^timing: labels \d+ ms · text \d+ ms · found \d+ ms · tap \d+ ms · total \d+ ms$""").matches(lines[2]))
        assertEquals(listOf("--json screen labels --find display", "--json screen", "--json screen tap 360 530", "screen app"), phoneLog())
        // Not pressable is fine when nothing else matches; --dry only finds.
        val dry = run("tapon", "clock", "--dry")
        assertTrue(dry.out, dry.out.startsWith("found (text): Clock at 200,930"))
        assertFalse(phoneLog().any { it.contains("screen tap 200") })
    }

    @Test fun qwenGetsTheTunedGridPromptAndItsAnswersAreParsed() {
        fakePhone(chatList)
        replies += openAi("<think>hmm</think>{\"x\": 500, \"y\": 250, \"text\": \"Saved Messages\"}")
        val r = run("tapon", "Saved Messages row", "--wait", "0", env = env())
        assertEquals(r.out + r.err, 0, r.code)
        // 0-1000 grid on a 720x1600 screen (from the device).
        assertTrue(r.out, r.out.startsWith("tapped (vision try 1): Saved Messages row (grid 500,250 in 180x400: Saved Messages) at 360,400"))
        assertTrue(phoneLog().contains("--json screen tap 360 400"))
        val (headers, body) = requests.single()
        assertEquals("/v1/chat/completions", headers["path"])
        assertEquals("Bearer sk-secret-123", headers["authorization"])
        assertEquals("qwen4", body.getString("model"))
        assertEquals("none", body.getString("reasoning_effort"))
        assertEquals(0, body.getInt("temperature"))
        assertFalse(body.has("response_format"))
        // A fixed system message, then the image first and the short request.
        val system = messages(body).getJSONObject(0)
        assertEquals("system", system.getString("role"))
        assertTrue(system.getString("content").contains("using a 0-1000 grid of the image"))
        assertTrue(system.getString("content").contains("{\"none\":true}"))
        val content = messages(body).getJSONObject(1).getJSONArray("content")
        assertTrue(content.getJSONObject(0).getJSONObject("image_url").getString("url").startsWith("data:image/jpeg;base64,/9j/"))
        assertEquals("Tap target: Saved Messages row", content.getJSONObject(1).getString("text"))
        // Quarter size for Qwen.
        assertTrue(phoneLog().any { it.matches(Regex("""screenshot \S+\.jpg --scale 0\.25 --quality 70""")) })
        assertFalse(r.out.contains("sk-secret") || r.err.contains("sk-secret"))
    }

    @Test fun qwenStyleRepliesFencedNoneAndIcons() {
        fakePhone(chatList)
        replies += openAi("```json\n{\"x\": 375, \"y\": 500, \"text\": \"Weekend Plans Chat\"}\n```")
        val fenced = run("tapon", "Weekend Plans chat", "--wait", "0", env = env())
        assertEquals(fenced.out, 0, fenced.code)
        assertTrue(fenced.out, fenced.out.contains("(grid 375,500 in 180x400: Weekend Plans Chat) at 270,800"))
        // An icon is taken even when its words aren't the request's (emoji / smiley).
        replies += openAi("{\"x\": 900, \"y\": 950, \"text\": \"icon: smiley face\"}")
        val icon = run("tapon", "emoji button", "--wait", "0", env = env())
        assertEquals(icon.out, 0, icon.code)
        assertTrue(icon.out, icon.out.contains("at 648,1520"))
        replies += openAi("{\"x\": 50, \"y\": 40, \"text\": \"icon: back arrow\"}")
        assertEquals(0, run("tapon", "back", "--wait", "0", env = env()).code)
        replies += openAi("{\"none\":true}")
        val none = run("tapon", "Saved Messages", "--wait", "0", env = env())
        assertEquals(1, none.code)
        assertTrue(none.out, none.out.startsWith("not found (") && none.out.contains("vision: {\"none\":true}"))
        assertEquals(4, requests.size)
    }

    @Test fun aWrongLabelIsAskedAgainWithAHint() {
        fakePhone(chatList)
        replies += openAi("{\"x\":500,\"y\":250,\"text\":\"Archived chats\"}")
        replies += openAi("{\"x\":500,\"y\":400,\"text\":\"Saved Messages\"}")
        val r = run("tapon", "Saved Messages", "--wait", "0", env = env())
        assertEquals(0, r.code)
        assertTrue(r.out, r.out.contains("vision try 2") && r.out.contains("at 360,640"))
        assertEquals("Tap target: Saved Messages (an earlier answer pointed at the wrong element: Archived chats; look again)",
            messages(requests[1].second).getJSONObject(1).getJSONArray("content").getJSONObject(1).getString("text"))
        // The older "x,y | text" form still parses.
        replies += openAi("500,400 | Saved Messages")
        assertTrue(run("tapon", "Saved Messages", "--wait", "0", env = env()).out.contains("at 360,640"))
        // A bare number is a badge on an icon (the tab switcher shows the tab count): taken for a request in words...
        replies += openAi("{\"x\":900,\"y\":50,\"text\":\"40\"}")
        val badge = run("tapon", "tab switcher", "--wait", "0", env = env())
        assertTrue(badge.out, badge.out.contains("vision try 1") && badge.out.contains("at 648,80"))
        // ...but a number request still checks the number.
        replies += openAi("{\"x\":500,\"y\":500,\"text\":\"41\"}")
        replies += openAi("{\"x\":300,\"y\":500,\"text\":\"42\"}")
        assertTrue(run("tapon", "42", "--wait", "0", env = env()).out.contains("vision try 2"))
    }

    @Test fun claudeAndGptGetPixelsOfTheImageAsSent() {
        fakePhone(chatList, iw = 252, ih = 560)
        val conf = File(home, ".config/terminal-launcher").apply { mkdirs() }
        File(conf, "vision.json").writeText(JSONObject(mapOf("kind" to "anthropic", "url" to "$url/v1/messages", "model" to "claude-haiku-4-5", "key" to "sk-ant-1")).toString())
        replies += 200 to """{"content":[{"type":"text","text":"{\"x\":126,\"y\":140,\"text\":\"Saved Messages\"}"}]}"""
        val a = run("tapon", "Saved Messages", "--wait", "0")
        assertEquals(a.out, 0, a.code)
        // 126,140 of 252x560 -> half width, a quarter down of 720x1600.
        assertTrue(a.out, a.out.contains("(pixels 126,140 in 252x560: Saved Messages) at 360,400"))
        val (ah, ab) = requests.last()
        assertEquals("/v1/messages", ah["path"])
        assertEquals("sk-ant-1", ah["x-api-key"])
        assertEquals("2023-06-01", ah["anthropic-version"])
        assertTrue(ab.getString("system"), ab.getString("system").contains("using pixels of this image (it is 252x560 pixels; 0,0 top-left)"))
        val blocks = messages(ab).getJSONObject(0).getJSONArray("content")
        assertEquals("image/jpeg", blocks.getJSONObject(0).getJSONObject("source").getString("media_type"))
        assertEquals("Tap target: Saved Messages", blocks.getJSONObject(1).getString("text"))
        assertFalse(ab.has("reasoning_effort"))
        assertTrue(phoneLog().any { it.matches(Regex("""screenshot \S+\.jpg --scale 0\.25 --quality 70""")) })

        // GPT: pixels too, and a point outside the picture is no answer (asked again).
        replies += openAi("{\"x\":900,\"y\":140,\"text\":\"Saved Messages\"}")
        replies += openAi("{\"x\":63,\"y\":280,\"text\":\"Saved Messages\"}")
        val g = run("tapon", "Saved Messages", "--wait", "0", env = mapOf("TAPON_URL" to url, "TAPON_MODEL" to "gpt-5-mini"))
        assertEquals(g.out, 0, g.code)
        assertTrue(g.out, g.out.contains("vision try 2") && g.out.contains("at 180,800"))
        assertTrue(phoneLog().any { it.matches(Regex("""screenshot \S+\.jpg --scale 0\.5 --quality 70""")) })
        // The vision file's "coords" wins over the model's name.
        File(conf, "vision.json").writeText(JSONObject(mapOf("kind" to "openai", "url" to url, "model" to "gpt-5-mini", "coords" to "grid", "scale" to "0.3")).toString())
        replies += openAi("{\"x\":500,\"y\":500,\"text\":\"Saved Messages\"}")
        val o = run("tapon", "Saved Messages", "--wait", "0")
        assertTrue(o.out, o.out.contains("(grid 500,500 in 252x560: Saved Messages) at 360,800"))
        assertTrue(phoneLog().any { it.matches(Regex("""screenshot \S+\.jpg --scale 0\.3 --quality 70""")) })
    }

    @Test fun geminiIsAskedOnTheGridInItsOwnFormat() {
        fakePhone(chatList)
        replies += 200 to """{"candidates":[{"content":{"parts":[{"text":"{\"x\": 750, \"y\": 500, \"text\": \"Saved Messages\"}"}]}}]}"""
        val g = run("tapon", "Saved Messages", "--wait", "0", env = mapOf("TAPON_URL" to url, "TAPON_KIND" to "gemini", "TAPON_MODEL" to "gemini-flash", "TAPON_KEY" to "g-1"))
        assertEquals(g.out, 0, g.code)
        // x is across, y down (not Gemini's own [y, x] box order).
        assertTrue(g.out, g.out.contains("(grid 750,500 in 180x400: Saved Messages) at 540,800"))
        val (gh, gb) = requests.last()
        assertEquals("/v1beta/models/gemini-flash:generateContent", gh["path"])
        assertEquals("g-1", gh["x-goog-api-key"])
        assertTrue(gb.getJSONObject("systemInstruction").getJSONArray("parts").getJSONObject(0).getString("text").contains("0-1000 grid"))
        val parts = gb.getJSONArray("contents").getJSONObject(0).getJSONArray("parts")
        assertEquals("image/jpeg", parts.getJSONObject(0).getJSONObject("inline_data").getString("mime_type"))
        assertEquals("Tap target: Saved Messages", parts.getJSONObject(1).getString("text"))
        assertEquals(0, gb.getJSONObject("generationConfig").getJSONObject("thinkingConfig").getInt("thinkingBudget"))
    }

    @Test fun aCliBackendGetsThePromptAndTheFileName() {
        fakePhone(chatList, iw = 360, ih = 800)
        val cli = File(home, "bin/fakevision").apply {
            writeText("#!/usr/bin/env bash\nprintf '%s\\n' \"\$PWD\" \"\$1\" \"\${@: -1}\" > \"${home.path}/cli.log\"\nls >> \"${home.path}/cli.log\"\necho 'Sure: {\"x\":180,\"y\":200,\"text\":\"Saved Messages\"}'\n")
            setExecutable(true)
        }
        val r = run("tapon", "Saved Messages", "--wait", "0", env = mapOf("TAPON_CMD" to "${cli.path} --model x -p"))
        assertEquals(r.out + r.err, 0, r.code)
        assertTrue(r.out, r.out.contains("(pixels 180,200 in 360x800: Saved Messages) at 360,400"))
        val log = File(home, "cli.log").readText()
        assertTrue(log, log.contains("The screenshot is the image file screen.jpg in the current folder (360 x 800 pixels)"))
        assertTrue(log, log.contains("pixels of this image (it is 360x800 pixels") && log.contains("Tap target: Saved Messages"))
        assertTrue(log, log.lines().contains("screen.jpg"))
        // A gemini command gets the grid.
        File(home, "bin/agy-gemini").apply { writeText("#!/usr/bin/env bash\necho '{\"x\":250,\"y\":250,\"text\":\"Saved Messages\"}'\n"); setExecutable(true) }
        val g = run("tapon", "Saved Messages", "--wait", "0", env = mapOf("TAPON_CMD" to "agy-gemini --model gemini-4-neon-low -p"))
        assertTrue(g.out, g.out.contains("(grid 250,250 in 360x800: Saved Messages) at 180,400"))
        assertTrue(phoneLog().any { it.matches(Regex("""screenshot \S+\.jpg --scale 0\.25 --quality 70""")) })
    }

    @Test fun optionalFieldsTheProviderRefusesAreDropped() {
        fakePhone(chatList)
        replies += 400 to """{"error":{"message":"Unsupported value: 'reasoning_effort' does not support 'none' with this model."}}"""
        replies += 400 to """{"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."}}"""
        replies += 400 to """{"error":{"message":"Unsupported value: 'temperature' does not support 0 with this model."}}"""
        replies += openAi("{\"x\":100,\"y\":100,\"text\":\"Saved Messages\"}")
        val r = run("tapon", "Saved Messages", "--vision", "--wait", "0", env = env())
        assertEquals(r.out, 0, r.code)
        assertEquals("minimal", requests[1].second.getString("reasoning_effort"))
        assertTrue(requests[2].second.has("max_completion_tokens") && !requests[2].second.has("max_tokens"))
        assertFalse(requests[3].second.has("temperature"))
        // --vision skips the text tree; the size still comes from the device.
        assertEquals("--json screen size", phoneLog().first())
    }

    @Test fun errorsSayWhatFailedWithoutTheKey() {
        fakePhone(chatList)
        replies += 401 to """{"error":{"message":"Incorrect API key provided: sk-secret-123"}}"""
        val r = run("tapon", "Saved Messages", env = env())
        assertEquals(1, r.code)
        assertTrue(r.out, r.out.contains("vision failed: HTTP 401: Incorrect API key provided: ***"))
        assertFalse(r.out.contains("sk-secret"))
    }

    @Test fun withoutVisionTheTextPathStillWorksAndSaysSo() {
        fakePhone(chatList)
        val r = run("tapon", "Saved Messages")
        assertEquals(1, r.code)
        assertTrue(r.out, r.out.contains("is not in the screen's text, and vision isn't configured"))
        assertTrue(requests.isEmpty())
        assertEquals(0, run("tapon", "search", "--wait", "0").code)
    }

    /** A snapshot as tapon leaves it: screen.json, its index, a picture, and optionally a read-ahead map. */
    private fun writeCache(id: Int, screen: String, map: String? = null) {
        cache.mkdirs()
        val json = JSONObject(screen)
        File(cache, "screen.json").writeText("{\"id\":$id,\"gen\":9," + json.toString().removePrefix("{"))
        val nodes = json.getJSONArray("nodes")
        val idx = StringBuilder("id $id\n")
        for (i in 0 until nodes.length()) {
            val n = nodes.getJSONObject(i)
            val label = listOf(n.optString("text").takeIf { !n.isNull("text") && it.isNotEmpty() }, n.optString("description").takeIf { !n.isNull("description") && it.isNotEmpty() })
                .filterNotNull().joinToString(" ")
            val area = (n.getInt("right") - n.getInt("left")) * (n.getInt("bottom") - n.getInt("top"))
            if (label.isEmpty() || area > 0.6 * 720 * 1600) continue
            idx.append("${if (n.optBoolean("clickable")) 1 else 0}\t${(n.getInt("left") + n.getInt("right")) / 2}\t${(n.getInt("top") + n.getInt("bottom")) / 2}\t$label\n")
        }
        File(cache, "screen.idx").writeText(idx.toString())
        File(cache, "shot.jpg").writeBytes(byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xc0.toByte(), 0, 0x11, 8, 1, 0x90.toByte(), 0, 0xb4.toByte()))
        if (map != null) {
            val m = JSONObject(map)
            val items = m.getJSONArray("items")
            File(cache, "map.idx").writeText("id ${m.getInt("id")}\n" + (0 until items.length()).joinToString("") {
                val it2 = items.getJSONObject(it); "${it2.getInt("x")}\t${it2.getInt("y")}\t${it2.getString("label")}\n" })
        }
    }

    @Test fun anUnchangedScreenIsTappedFromTheSnapshotTextOrMap() {
        fakePhone(chatList, check = """{"fresh":true,"reason":"unchanged","id":7,"gen":9,"package":"org.telegram"}""")
        writeCache(7, chatList, """{"id":7,"gen":9,"items":[{"label":"Saved Messages","x":360,"y":420},{"label":"icon: pencil (new message)","x":650,"y":1500}]}""")
        val t = run("tapon", "search", "--wait", "0", env = env())
        assertEquals(t.out, 0, t.code)
        assertTrue(t.out, t.out.startsWith("tapped (cache text): Search at 660,85"))
        assertTrue(t.out, t.out.contains("timing: cache hit (text) · check ") && t.out.contains(" · match "))
        // No fresh screen read, no screenshot, no model.
        assertEquals(listOf("--json screen check", "--json screen tap 660 85", "screen app"), phoneLog())
        assertTrue(requests.isEmpty())
        val m = run("tapon", "saved message", "--wait", "0", env = env())
        assertTrue(m.out, m.out.startsWith("tapped (cache map): Saved Messages at 360,420"))
        val icon = run("tapon", "new message pencil icon", "--wait", "0", env = env())
        assertTrue(icon.out, icon.out.startsWith("tapped (cache map): icon: pencil (new message) at 650,1500"))
        // A map from another snapshot isn't used; the cached screenshot goes to the model.
        File(cache, "map.idx").writeText("id 6\n1\t1\tSaved Messages\n")
        replies += openAi("{\"x\":500,\"y\":250,\"text\":\"Saved Messages\"}")
        val v = run("tapon", "Saved Messages", "--wait", "0", env = env())
        assertTrue(v.out, v.out.contains("tapped (vision try 1)") && v.out.contains("at 360,400"))
        assertTrue(v.out, v.out.contains("cache hit, not in its text") && v.out.contains("cached screenshot"))
        assertFalse(phoneLog().any { it.startsWith("screenshot") })
    }

    @Test fun aChangedScreenMissesTheCacheAndReadsAgain() {
        fakePhone(chatList, check = """{"fresh":false,"reason":"the screen looks different (14 cells)","id":7}""")
        writeCache(7, chatList.replace("Search", "Old search"))
        val r = run("tapon", "search", "--wait", "0")
        assertEquals(r.out, 0, r.code)
        assertTrue(r.out, r.out.startsWith("tapped (text): Search at 660,85"))
        assertTrue(r.out, r.out.contains("timing: cache miss: the screen looks different (14 cells) · check "))
        assertEquals(listOf("--json screen check", "--json screen labels --find search", "--json screen", "--json screen tap 660 85", "screen app"), phoneLog())
        // Snapshot files from another snapshot: a miss too.
        fakePhone(chatList, check = """{"fresh":true,"reason":"unchanged","id":8}""")
        assertTrue(run("tapon", "search", "--wait", "0").out.contains("cache miss: the snapshot files are from another snapshot"))
        // --fresh skips it.
        File(home, "phone.log").delete()
        run("tapon", "search", "--fresh", "--wait", "0")
        assertEquals(listOf("--json screen labels --find search", "--json screen"), phoneLog().take(2))
    }

    @Test fun afterTheTapASnapshotIsSavedAndTheNewScreenChecked() {
        val settings = """{"id":12,"gen":40,"package":"com.android.settings","settle_ms":180,"changed_vs_last":30,"width":720,"height":1600,
            "nodes":[{"text":"Battery","left":0,"top":100,"right":720,"bottom":200,"clickable":false},{"text":"Battery usage","left":0,"top":300,"right":720,"bottom":400,"clickable":true}]}"""
        fakePhone(chatList.replace("\"Search\"", "\"Battery\"").replace("org.telegram", "com.android.settings"), snap = settings)
        val r = run("tapon", "battery")
        assertEquals(r.out, 0, r.code)
        val lines = r.out.lines()
        assertEquals("tapped (text): Battery at 660,85", lines[0])
        assertEquals("now: com.android.settings | Battery · Battery usage", lines[1])
        assertTrue(r.out, lines[2].contains("settle 180 ms · snapshot "))
        assertTrue(phoneLog().any { it.matches(Regex("""--json screen snap --scale 0\.5 --quality 70 --max 1500""")) })
        assertEquals(12, JSONObject(File(cache, "screen.json").readText()).getInt("id"))

        // Another app that doesn't mention it: probably the wrong thing (exit 3).
        fakePhone(chatList.replace("\"Search\"", "\"Battery\""), snap = settings.replace("com.android.settings", "com.android.camera").replace("Battery", "Shutter"))
        val wrong = run("tapon", "battery", "--wait", "1")
        assertEquals(wrong.out, 3, wrong.code)
        assertTrue(wrong.out, wrong.out.contains("warning: this opened com.android.camera, and its screen doesn't mention \"battery\""))
        assertTrue(phoneLog().any { it.endsWith("--max 1000") })

        // Nothing moved: the counter at the tap (5) is the snapshot's and the thumbnail matches the last one.
        fakePhone(chatList.replace("\"Search\"", "\"Battery\""), snap = settings.replace("\"gen\":40", "\"gen\":5").replace("\"changed_vs_last\":30", "\"changed_vs_last\":0"))
        assertTrue(run("tapon", "battery").out.contains("note: nothing on the screen changed after the tap"))
    }

    @Test fun readAheadMapsTheSnapshotOnceAndDropsItIfTheScreenMoved() {
        fakePhone(chatList)
        writeCache(3, chatList)
        replies += openAi("```json\n[{\"label\":\"Saved Messages\",\"x\":500,\"y\":250},{\"label\":\"icon: menu\",\"x\":40,\"y\":50},{\"x\":1,\"y\":2}]\n```")
        val r = run("tapon", "--read-ahead", env = env())
        assertEquals(r.out + r.err, 0, r.code)
        assertEquals("id 3\n360\t400\tSaved Messages\n29\t80\ticon: menu\n", File(cache, "map.idx").readText())
        val map = JSONObject(File(cache, "map.json").readText())
        assertEquals(3, map.getInt("id"))
        val items = map.getJSONArray("items")
        assertEquals(2, items.length())
        assertEquals("Saved Messages", items.getJSONObject(0).getString("label"))
        assertEquals(360, items.getJSONObject(0).getInt("x"))
        assertEquals(400, items.getJSONObject(0).getInt("y"))
        val sys = messages(requests.single().second).getJSONObject(0).getString("content")
        assertTrue(sys, sys.contains("You list the things that can be tapped") && sys.contains("0-1000 grid"))
        // Already mapped: no second question.
        run("tapon", "--read-ahead", env = env())
        assertEquals(1, requests.size)
        // The counter moved while the model was thinking: dropped.
        writeCache(4, chatList)
        File(home, "gen").writeText("12 org.telegram\n")
        replies += openAi("[{\"label\":\"Saved Messages\",\"x\":500,\"y\":250}]")
        run("tapon", "--read-ahead", env = env())
        assertEquals(3, JSONObject(File(cache, "map.json").readText()).getInt("id"))
        assertTrue(File(cache, "read-ahead.log").readText().contains("dropped, the screen changed"))
    }

    @Test fun readAheadRunsOnlyForScreensWithUnlabeledThingsAndOnlyWithVision() {
        // --after: snapshot, then (auto) a read-ahead only when pressable things have no text.
        val labeled = """{"id":1,"gen":2,"package":"p","width":720,"height":1600,"nodes":[
            {"text":"One","left":0,"top":0,"right":720,"bottom":500,"clickable":true},{"text":"Two","left":0,"top":500,"right":720,"bottom":900,"clickable":true},
            {"text":"Three","left":0,"top":900,"right":720,"bottom":1300,"clickable":true}]}"""
        fakePhone(chatList, snap = labeled)
        replies += openAi("[]")
        assertEquals(0, run("tapon", "--after", env = env() + ("TAPON_READAHEAD" to "auto")).code)
        assertTrue(requests.isEmpty())
        val rows = """{"id":2,"gen":3,"package":"p","width":720,"height":1600,"nodes":[
            {"text":"Chats","left":0,"top":0,"right":720,"bottom":100,"clickable":false},
            {"left":0,"top":200,"right":720,"bottom":300,"clickable":true},{"left":0,"top":300,"right":720,"bottom":400,"clickable":true},
            {"text":"A","left":0,"top":1500,"right":100,"bottom":1600,"clickable":false},{"text":"B","left":100,"top":1500,"right":200,"bottom":1600,"clickable":false}]}"""
        fakePhone(chatList, snap = rows)
        File(home, "gen").writeText("3 p\n")
        replies += openAi("[{\"label\":\"Mum\",\"x\":500,\"y\":156}]")
        assertEquals(0, run("tapon", "--after", env = env() + ("TAPON_READAHEAD" to "auto")).code)
        assertEquals(1, requests.size)
        assertEquals(2, JSONObject(File(cache, "map.json").readText()).getInt("id"))
        // A page or canvas with no accessibility nodes over most of the screen: mapped too.
        val canvas = """{"id":5,"gen":4,"package":"com.android.chrome","width":720,"height":1600,"nodes":[
            {"text":"Inbox","left":0,"top":180,"right":720,"bottom":1600,"clickable":false},
            {"description":"Home","left":0,"top":80,"right":90,"bottom":180,"clickable":true},{"text":"example.com","left":90,"top":80,"right":500,"bottom":180,"clickable":true},
            {"description":"Tabs","left":500,"top":80,"right":600,"bottom":180,"clickable":true},{"description":"Menu","left":600,"top":80,"right":720,"bottom":180,"clickable":true}]}"""
        fakePhone(chatList, snap = canvas)
        File(home, "gen").writeText("4 com.android.chrome\n")
        replies += openAi("[{\"label\":\"Mum\",\"x\":500,\"y\":300}]")
        assertEquals(0, run("tapon", "--after", env = env() + ("TAPON_READAHEAD" to "auto")).code)
        assertEquals(2, requests.size)
        assertEquals(5, JSONObject(File(cache, "map.json").readText()).getInt("id"))
        // No vision configured: snapshot only.
        assertEquals(0, run("tapon", "--after", env = mapOf("TAPON_READAHEAD" to "always")).code)
        assertEquals(2, requests.size)
        assertTrue(phoneLog().count { it.startsWith("--json screen snap") } == 4)
        // TAPON_CACHE=0: nothing at all.
        File(home, "phone.log").delete()
        run("tapon", "--after", env = mapOf("TAPON_CACHE" to "0"))
        assertTrue(phoneLog().isEmpty())
    }

    @Test fun tapnConvertsTheGridWithTheDeviceSize() {
        fakePhone(chatList, 720, 1600)
        val r = run("tapn", "500", "1000")
        assertEquals(r.err, 0, r.code)
        assertEquals("tapped 360,1599 (grid 500,1000 of a 720x1600 screen)", r.out)
        assertTrue(phoneLog().contains("screen tap 360 1599"))
        assertEquals("tapped 540,1170 (grid 500,500 of a 1080x2340 screen)", run("tapn", "500", "500", env = mapOf("TAPN_W" to "1080", "TAPN_H" to "2340")).out)
        assertEquals(2, run("tapn", "1200", "5").code)
        assertEquals(2, run("tapn", "x").code)
    }
}
