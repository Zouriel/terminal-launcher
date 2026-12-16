package com.zouriel.terminal_launcher

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * `web images` from the rootfs overlay, run with bash against a fake `curl` on PATH:
 * Commons filtering and ranking, Bing fill, one source down, the too-busy retry and
 * the safe search mapping. No network is used.
 */
class WebImagesTest {
    private lateinit var home: File
    private lateinit var fake: File
    private lateinit var bin: File

    @Before fun setUp() {
        home = Files.createTempDirectory("web-images").toFile()
        fake = File(home, "fake").apply { mkdirs() }
        bin = File(home, "bin").apply { mkdirs() }
        File(bin, "curl").apply { writeText(FAKE_CURL); setExecutable(true) }
        // A host Chromium must never be used as the Bing fallback here.
        File(bin, "chromium").apply { writeText("#!/usr/bin/env bash\nexit 1\n"); setExecutable(true) }
    }

    @After fun tearDown() {
        home.deleteRecursively()
    }

    private data class Run(val code: Int, val out: List<String>, val err: String)

    private fun script(): File {
        val rel = "src/main/assets/rootfs-overlay/usr/local/bin/web"
        var here = File(System.getProperty("user.dir")).absoluteFile
        while (here.parentFile != null) {
            if (File(here, rel).isFile) return File(here, rel)
            if (File(here, "android/app/$rel").isFile) return File(here, "android/app/$rel")
            here = here.parentFile
        }
        return File(rel)
    }

    private fun web(vararg args: String, env: Map<String, String> = emptyMap()): Run {
        val p = ProcessBuilder(listOf("bash", script().path) + args).directory(home).apply {
            val e = environment()
            e["HOME"] = home.path
            e["PATH"] = bin.path + ":" + (e["PATH"] ?: "/usr/bin:/bin")
            e["FAKE_DIR"] = fake.path
            e["WEB_COMMONS_RETRY_DELAY"] = "0"
            e["WEB_TIMEOUT"] = "10"
            e.remove("WEB_SAFESEARCH")
            e.remove("XDG_CONFIG_HOME")
            e.remove("WEB_CONFIG")
            e.putAll(env)
        }.start()
        p.outputStream.close()
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue("web timed out", p.waitFor(60, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.lines().filter { it.isNotBlank() }, err)
    }

    private fun log(): List<String> = File(fake, "curl.log").takeIf { it.isFile }?.readLines() ?: emptyList()
    private fun downloads(): List<String> = log().map { it.substringBefore('|') }.filter { "/w/api.php" !in it && "bing.com" !in it }
    private fun commonsCalls() = log().count { "commons.wikimedia.org/w/api.php" in it }
    private fun bingCalls() = log().filter { "bing.com/images/search" in it }

    /** Sources printed per saved image, in order: "image-1.jpg (commons)" -> "commons". */
    private fun sources(run: Run): List<String> =
        Regex("""web: image-(\d+)\.\w+ \((\w+)\)""").findAll(run.err).map { it.groupValues[2] }.toList()

    private fun page(index: Int, title: String, mime: String = "image/jpeg", thumb: Boolean = true): String {
        val name = title.removePrefix("File:").replace(' ', '_').replace("\"", "\\\"")
        val original = "https://upload.wikimedia.org/wikipedia/commons/a/ab/$name"
        val thumbUrl = if (thumb) "https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ab/$name/960px-$name?utm_source=commons.wikimedia.org" else "$original?utm_source=x"
        return """{"pageid":${1000 + index},"ns":6,"title":"${title.replace("\"", "\\\"")}","index":$index,"imageinfo":[{"thumburl":"$thumbUrl","thumbwidth":960,"url":"$original?utm_source=commons.wikimedia.org","descriptionurl":"https://commons.wikimedia.org/wiki/x","mime":"$mime"}]}"""
    }

    private fun commons(vararg pages: String) = """{"batchcomplete":true,"query":{"pages":[${pages.joinToString(",")}]}}"""

    private fun bing(vararg urls: String) =
        "<html>" + urls.joinToString("") { """<a class="iusc" m="{&quot;murl&quot;:&quot;${it.replace("/", "\\/")}&quot;,&quot;t&quot;:&quot;x&quot;}">""" } + "</html>"

    private fun fixture(name: String, body: String) = File(fake, name).writeText(body)

    private val puppyCommons = commons(
        page(1, "File:Callie the golden retriever puppy.jpg"),
        page(2, "File:Dog park.jpg"),
        page(3, "File:Golden Retriever puppy.jpg"),
        page(4, "File:Golden retriever puppy (IA goldenbook00).jpg"),
        page(5, "File:Golden retriever puppy book.pdf", mime = "application/pdf"),
        page(6, "File:Golden retriever puppy.svg", mime = "image/svg+xml"),
        page(7, "File:Image from page 12 of golden retriever puppy.jpg"),
        page(8, "File:Dog breeds (1905) (20346079885).jpg"),
        page(9, "File:Golden retriever puppy Biodiversity Heritage Library.jpg"),
        page(10, "File:Golden retriever puppy scan.tif", mime = "image/tiff"),
        page(11, "File:Small golden retriever puppy.png", mime = "image/png", thumb = false),
    )

    @Test fun commonsPhotosAreFilteredRankedAndLeadThenBingFills() {
        fixture("commons", puppyCommons)
        fixture("bing.html", bing("https://shop.example/a.jpg", "https://shop.example/b.jpg", "https://shop.example/c.jpg"))
        val dir = File(home, "out")
        val run = web("images", "golden retriever puppy", "5", dir.path)
        assertEquals(run.err, 0, run.code)
        assertEquals((1..5).map { File(dir, "image-$it.jpg").path }, run.out)
        assertEquals(listOf("commons", "commons", "commons", "bing", "bing"), sources(run))
        val got = downloads()
        // Full matches in search order, as 960px thumbnails without tracking parameters.
        // The fake JPEG ends with the URL it was fetched from.
        fun origin(n: Int) = File(dir, "image-$n.jpg").readText(Charsets.ISO_8859_1).substringAfterLast('\u0000')
        assertTrue(origin(1), origin(1).endsWith("/960px-Callie_the_golden_retriever_puppy.jpg"))
        assertTrue(origin(2), origin(2).endsWith("/960px-Golden_Retriever_puppy.jpg"))
        assertEquals("https://shop.example/a.jpg", origin(4))
        assertTrue(got.toString(), got.any { it.endsWith("/960px-Golden_Retriever_puppy.jpg") })
        assertTrue(got.toString(), got.any { it == "https://upload.wikimedia.org/wikipedia/commons/a/ab/Small_golden_retriever_puppy.png" })
        // Scans, documents and non-photos never downloaded; the irrelevant photo comes after Bing.
        for (bad in listOf("(IA", ".pdf", ".svg", ".tif", "page_12", "(1905)", "Biodiversity")) {
            assertFalse("$bad in $got", got.any { bad in it })
        }
        assertFalse(got.toString(), got.any { "Dog_park" in it })
        assertTrue(File(home, "fake/curl.log").readText().contains("filetype%3Abitmap"))
        // Wikimedia hosts get the Wikimedia user agent.
        assertTrue(log().filter { "wikimedia.org" in it }.all { it.endsWith("|TerminalLauncher-web/1.0") })
    }

    @Test fun bingLeadsWhenCommonsHasTooFewRelevantPhotosAndDuplicatesAreSkipped() {
        fixture("commons", commons(page(1, "File:Mas riha Maldives.jpg"), page(2, "File:Maldives fish curry.jpg")))
        fixture(
            "bing.html",
            bing(
                "https://food.example/curry1.jpg",
                // Same Commons file as the Commons result: fetched only once.
                "https://upload.wikimedia.org/wikipedia/commons/a/ab/Maldives_fish_curry.jpg",
                "https://food.example/curry1.jpg",
                "https://food.example/broken.jpg",
                "https://food.example/curry2.jpg",
            ),
        )
        val run = web("images", "Maldives fish curry", "4", File(home, "out").path)
        assertEquals(run.err, 0, run.code)
        assertEquals(listOf("bing", "bing", "bing", "commons"), sources(run))
        assertEquals(1, downloads().count { "Maldives_fish_curry" in it })
        assertEquals(1, downloads().count { "curry1" in it })
        assertTrue(downloads().any { "Mas_riha" in it })
    }

    @Test fun oneSourceDownNeverFailsTheCommand() {
        // Commons down twice (503): Bing alone.
        fixture("bing.html", bing("https://shop.example/plush1.jpg", "https://shop.example/plush2.jpg"))
        File(fake, "commons.status").writeText("503")
        val bingOnly = web("images", "yellow dinosaur plush", "2", File(home, "a").path)
        assertEquals(bingOnly.err, 0, bingOnly.code)
        assertEquals(listOf("bing", "bing"), sources(bingOnly))
        assertTrue(bingOnly.err, bingOnly.err.contains("Commons search failed (HTTP 503)"))
        assertEquals(2, commonsCalls())

        // Bing unreachable: Commons alone.
        File(fake, "curl.log").delete(); File(fake, "commons.count").delete(); File(fake, "commons.status").delete()
        File(fake, "bing.html").delete()
        fixture("commons", puppyCommons)
        val commonsOnly = web("images", "golden retriever puppy", "3", File(home, "b").path)
        assertEquals(commonsOnly.err, 0, commonsOnly.code)
        assertEquals(listOf("commons", "commons", "commons"), sources(commonsOnly))

        // Both down: a clear message and a failure code.
        File(fake, "commons").delete(); File(fake, "commons.count").delete()
        val none = web("images", "anything", "2", File(home, "c").path)
        assertEquals(1, none.code)
        assertTrue(none.err, none.err.contains("no image results"))
    }

    @Test fun commonsIsRetriedOnceWhenTooBusyOr5xx() {
        fixture("commons.1", """{"error":{"code":"cirrussearch-too-busy-error","info":"Search is currently too busy."}}""")
        fixture("commons.2", puppyCommons)
        val run = web("images", "golden retriever puppy", "2", File(home, "a").path, "--source", "commons")
        assertEquals(run.err, 0, run.code)
        assertEquals(2, commonsCalls())
        assertEquals(listOf("commons", "commons"), sources(run))
        assertTrue(bingCalls().isEmpty())

        File(fake, "curl.log").delete(); File(fake, "commons.count").delete()
        File(fake, "commons.1").writeText("<html>Bad gateway</html>")
        File(fake, "commons.1.status").writeText("502")
        val after5xx = web("images", "golden retriever puppy", "1", File(home, "b").path, "--source=commons")
        assertEquals(after5xx.err, 0, after5xx.code)
        assertEquals(2, commonsCalls())

        // Not retried for a plain client error, and nothing else to fall back to.
        File(fake, "curl.log").delete(); File(fake, "commons.count").delete()
        File(fake, "commons.1.status").writeText("400"); File(fake, "commons.2.status").writeText("400")
        val badRequest = web("images", "golden retriever puppy", "1", File(home, "c").path, "--source", "commons")
        assertEquals(1, badRequest.code)
        assertEquals(1, commonsCalls())
    }

    @Test fun safeSearchSettingMapsToBingParameterAndCookie() {
        fixture("bing.html", bing("https://shop.example/a.jpg"))
        fun bingRequest(env: Map<String, String> = emptyMap()): String {
            File(fake, "curl.log").delete()
            val run = web("images", "beach", "1", File(home, "o").path, "--source", "bing", env = env)
            assertEquals(run.err, 0, run.code)
            return bingCalls().single()
        }
        fun assertLevel(request: String, param: String, cookie: String) {
            assertTrue(request, request.contains("&adlt=$param|"))
            assertTrue(request, request.contains("|SRCHHPGUSR=ADLT=$cookie|"))
        }
        assertLevel(bingRequest(), "moderate", "DEMOTE")
        assertLevel(bingRequest(mapOf("WEB_SAFESEARCH" to "strict")), "strict", "STRICT")
        assertLevel(bingRequest(mapOf("WEB_SAFESEARCH" to "OFF")), "off", "OFF")

        val conf = File(home, ".config/terminal-launcher/web.conf").apply { parentFile.mkdirs() }
        conf.writeText("# web settings\nWEB_SAFESEARCH = \"off\"  # for research\n")
        assertLevel(bingRequest(), "off", "OFF")
        // The environment wins over the file.
        assertLevel(bingRequest(mapOf("WEB_SAFESEARCH" to "strict")), "strict", "STRICT")
        conf.writeText("WEB_SAFESEARCH=whatever\n")
        assertLevel(bingRequest(), "moderate", "DEMOTE")
        // Commons requests carry no safe search setting.
        assertFalse(log().any { "commons.wikimedia.org" in it })
    }

    @Test fun theSamePictureAtAnotherSizeIsSavedOnce() {
        assumeTrue(listOf("magick", "md5sum").all { tool -> ProcessBuilder("bash", "-c", "command -v $tool").start().waitFor() == 0 })
        val files = File(fake, "files").apply { mkdirs() }
        fun magick(vararg args: String) = assertEquals(0, ProcessBuilder(listOf("magick") + args).inheritIO().start().waitFor())
        magick("-seed", "1", "-size", "640x480", "plasma:yellow-green", "-blur", "0x8", File(files, "big.jpg").path)
        magick(File(files, "big.jpg").path, "-resize", "320x240", "-quality", "70", File(files, "small.jpg").path)
        magick("-size", "640x480", "gradient:blue-white", "-rotate", "90", "-resize", "640x480!", "-attenuate", "0.3", "+noise", "Gaussian", File(files, "other.jpg").path)
        fixture("bing.html", bing("https://shop.example/big.jpg", "https://cdn.example/small.jpg", "https://shop.example/other.jpg"))
        val run = web("images", "plush", "2", File(home, "out").path, "--source", "bing")
        assertEquals(run.err, 0, run.code)
        assertEquals(2, run.out.size)
        assertTrue(downloads().any { it.endsWith("/other.jpg") })
        assertEquals(File(files, "other.jpg").readBytes().toList(), File(home, "out/image-2.jpg").readBytes().toList())
    }

    @Test fun badOptionsAreRejected() {
        assertEquals(2, web("images", "x", "--source", "google").code)
        assertEquals(2, web("images", "x", "0").code)
        assertTrue(web("help").out.joinToString("\n").contains("WEB_SAFESEARCH=strict|moderate|off"))
        assertTrue(log().isEmpty())
    }

    private companion object {
        /**
         * Logs "url|cookie|user-agent" and answers from $FAKE_DIR: Commons API -> commons.N (N-th call)
         * or commons, with optional commons[.N].status; Bing -> bing.html, else connection refused;
         * any other URL -> files/<basename> when present, else a small unique JPEG, or 404 for URLs
         * containing "broken".
         */
        val FAKE_CURL = """
            #!/usr/bin/env bash
            out=''; write=''; url=''; cookie=''; agent=''
            while (($#)); do
                case "$1" in
                    -o) out="$2"; shift ;;
                    -w) write="$2"; shift ;;
                    -b) cookie="$2"; shift ;;
                    -A) agent="$2"; shift ;;
                    --max-time|--retry) shift ;;
                    http://*|https://*) url="$1" ;;
                esac
                shift
            done
            echo "${'$'}url|${'$'}cookie|${'$'}agent" >> "${'$'}FAKE_DIR/curl.log"
            status=200; body=''
            case "${'$'}url" in
                *commons.wikimedia.org/w/api.php*)
                    n=$(( $(cat "${'$'}FAKE_DIR/commons.count" 2>/dev/null || echo 0) + 1 ))
                    echo "${'$'}n" > "${'$'}FAKE_DIR/commons.count"
                    body="${'$'}FAKE_DIR/commons.${'$'}n"; [[ -f "${'$'}body" ]] || body="${'$'}FAKE_DIR/commons"
                    if [[ -f "${'$'}FAKE_DIR/commons.${'$'}n.status" ]]; then status=$(cat "${'$'}FAKE_DIR/commons.${'$'}n.status")
                    elif [[ -f "${'$'}FAKE_DIR/commons.status" ]]; then status=$(cat "${'$'}FAKE_DIR/commons.status")
                    elif [[ ! -f "${'$'}body" ]]; then status=503; fi ;;
                *bing.com/images/search*)
                    [[ -f "${'$'}FAKE_DIR/bing.html" ]] || { [[ -n "${'$'}write" ]] && printf 000; exit 7; }
                    body="${'$'}FAKE_DIR/bing.html" ;;
                *broken*) status=404 ;;
                *) [[ -f "${'$'}FAKE_DIR/files/${'$'}{url##*/}" ]] && body="${'$'}FAKE_DIR/files/${'$'}{url##*/}" ;;
            esac
            {
                if [[ -n "${'$'}body" && -f "${'$'}body" ]]; then cat "${'$'}body"
                elif [[ "${'$'}status" == 200 ]]; then printf '\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01'; head -c 9000 /dev/zero; printf '%s' "${'$'}url"
                else printf 'error'; fi
            } > "${'$'}{out:-/dev/stdout}"
            [[ -n "${'$'}write" ]] && printf '%s' "${'$'}status"
            exit 0
        """.trimIndent() + "\n"
    }
}
