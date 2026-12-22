package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneBridgeActions
import com.zouriel.asl.phone.PhoneBridgeConfig
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneCommandRegistry
import com.zouriel.asl.phone.PhoneReply
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

/** The label commands through the real `phone` and `tapon` scripts and bridge server, with a fake screen. */
class ScreenLabelsScriptTest {
    private lateinit var root: File
    private lateinit var home: File
    private lateinit var server: PhoneBridgeServer
    private val calls = CopyOnWriteArrayList<List<String>>()
    @Volatile private var feed: PhoneWatchRules.Feed? = null

    private inner class Screen : PhoneCommandHandler {
        override val names = setOf("screen")
        override fun handle(args: List<String>): PhoneReply {
            if (args.getOrNull(1) == "watch" && args.getOrNull(2) == "feed") {
                val f = feed?.takeIf { it.key == args[3] } ?: return PhoneReply.done("wait")
                val (lines, more) = f.take(300)
                return PhoneReply.done((listOf(if (more) "more" else "end") + lines).joinToString("\n"))
            }
            calls += args.drop(1)
            return when (args.getOrNull(1)) {
                "watch" -> {
                    if (args.contains("--bad")) return PhoneReply.fail("unknown option --bad")
                    val f = PhoneWatchRules.Feed(args[args.indexOf("--feed") + 1]).also { feed = it }
                    f.add(listOf("app x  labels 1", "SD  button \"Send\"")); Thread.sleep(400)
                    f.add(listOf("+0.4s", "+ XK button \"Download\"", "- SD button \"Send\"")); f.end()
                    PhoneReply.done("timeout  0.5s  -  x  Download")
                }
                "labels" -> if ("--find" in args) {
                    if (args.last() == "Send it") PhoneReply("SD", linkedMapOf("label" to "SD", "text" to "Send \"it\" now", "package" to "com.x", "x" to 12, "y" to 34))
                    else PhoneReply.fail("no label says that")
                } else PhoneReply.done("app x  labels 1")
                "tap" -> if (args[2] == "Make larger") PhoneReply.exit(2, "\"Make larger\" fits 2 labels; nothing was done\u001fXA  item 1\u001fXB  item 2")
                    else if ("--until-text" in args) PhoneReply.exit(3, "tapped XD\u001ftimed out") else if (args[2] == "ZZ") PhoneReply.fail("ZZ is no longer on screen (screen changed); run phone screen labels") else PhoneReply("tapped", mapOf("gen" to 5))
                "app" -> PhoneReply("com.x", mapOf("package" to "com.x", "label" to "X"))
                else -> PhoneReply.done("ok")
            }
        }
    }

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

    @Before fun setUp() {
        root = Files.createTempDirectory("labels-rootfs").toFile()
        home = Files.createTempDirectory("labels-home").toFile()
        server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(Screen())), PhoneBridgeConfig("etc/tl-test")).also { it.start() }
    }

    @After fun tearDown() { server.close(); root.deleteRecursively(); home.deleteRecursively() }

    private data class Run(val code: Int, val out: String, val err: String)

    private fun run(script: String, vararg args: String): Run {
        val bin = File("src/main/assets/rootfs-overlay/usr/local/bin").absoluteFile
        val path = File(home, "bin").apply { mkdirs() }
        for (n in listOf("phone", "tapon")) File(path, n).apply { writeText("#!/bin/bash\nexec bash '${File(bin, n).path}' \"$@\"\n"); setExecutable(true) }
        val p = ProcessBuilder(listOf(File(path, script).path) + args).directory(home).apply {
            environment()["PHONE_BRIDGE_FILE"] = File(root, "etc/tl-test/bridge").path
            environment()["HOME"] = home.path
            environment()["TMPDIR"] = home.path
            environment()["PATH"] = path.path + ":" + System.getenv("PATH")
            environment()["TAPON_CACHE"] = "0"
            environment().remove("XDG_CONFIG_HOME")
        }.start().also { it.outputStream.close() }
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(20, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    private val acts get() = calls.filter { it.first() != "app" }

    @Test fun commandsPassThrough() {
        assertEquals("app x  labels 1", run("phone", "screen", "labels").out)
        run("phone", "screen", "tap", "SD")
        run("phone", "screen", "type", "SD", "two words", "--enter")
        run("phone", "screen", "long-press", "SD", "--quiet")
        run("phone", "screen", "scroll", "SD", "down")
        assertEquals(listOf(listOf("labels"), listOf("tap", "SD"), listOf("type", "SD", "two words", "--enter"),
            listOf("long-press", "SD", "--quiet"), listOf("scroll", "SD", "down")), acts)
    }

    @Test fun aGoneLabelFailsClearly() {
        val r = run("phone", "screen", "tap", "ZZ")
        assertEquals(1, r.code)
        assertEquals("phone: ZZ is no longer on screen (screen changed); run phone screen labels", r.err)
    }

    @Test fun namesAndConditionsPassThroughAndEndWithTheirOwnExitCodes() {
        run("phone", "screen", "tap", "Message, 5 unread messages")
        run("phone", "screen", "scroll", "Chat list", "down")
        assertEquals(listOf(listOf("tap", "Message, 5 unread messages"), listOf("scroll", "Chat list", "down")), acts)
        val two = run("phone", "screen", "tap", "Make larger")
        assertEquals(2, two.code)
        assertEquals("phone: \"Make larger\" fits 2 labels; nothing was done\nXA  item 1\nXB  item 2", two.err)
        val late = run("phone", "screen", "tap", "XD", "--until-text", "Done now", "--timeout", "2")
        assertEquals(3, late.code)
        assertEquals("phone: tapped XD\ntimed out", late.err)
        assertEquals(listOf("tap", "XD", "--until-text", "Done now", "--timeout", "2"), acts.last())
    }

    @Test fun theImagePathIsMadeAbsolute() {
        run("phone", "screen", "labels", "--image", "shot.png")
        run("phone", "screen", "labels", "--image", "--all")
        assertEquals(listOf("labels", "--image", File(home.canonicalFile, "shot.png").path), acts[0])
        assertEquals(listOf("labels", "--image", "--all"), acts[1])
    }

    @Test fun jsonMayComeLast() {
        assertTrue(run("phone", "screen", "labels", "--json", "--all").out.startsWith("{"))
        assertEquals(listOf("labels", "--all"), acts.single())
    }

    @Test fun aLabelWatchPrintsItsLinesAndEndsAsTheWatchDoes() {
        val r = run("phone", "screen", "watch", "--labels", "--timeout", "1")
        assertEquals(r.err, 3, r.code)
        assertEquals("app x  labels 1\nSD  button \"Send\"\n+0.4s\n+ XK button \"Download\"\n- SD button \"Send\"\ntimeout  0.5s  -  x  Download", r.out)
        val bad = run("phone", "screen", "watch", "--labels", "--bad")
        assertEquals(1, bad.code)
        assertEquals("phone: unknown option --bad", bad.err)
    }

    @Test fun taponTapsAMatchingLabelFirst() {
        val r = run("tapon", "Send it", "--wait", "0")
        assertEquals(r.err, 0, r.code)
        assertTrue(r.out, r.out.startsWith("tapped (label SD): Send"))
        assertTrue("$calls", calls.contains(listOf("tap", "SD", "--quiet")))
        assertTrue(run("tapon", "Send it", "--dry").out.startsWith("found (label SD): Send"))
        // Nothing says it: on to the older ways.
        calls.clear()
        assertEquals(1, run("tapon", "Nothing", "--dry").code)
        assertTrue("$calls", calls.contains(emptyList()))
    }
}
