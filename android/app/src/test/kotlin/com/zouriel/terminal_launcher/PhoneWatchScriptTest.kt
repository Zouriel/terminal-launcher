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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** `phone screen watch`: the real script and bridge server, with a fake watch on the Android side. */
class PhoneWatchScriptTest {
    private lateinit var root: File
    private lateinit var home: File
    private lateinit var server: PhoneBridgeServer

    private val calls = CopyOnWriteArrayList<String>()
    /** The reason the fake watch ends with. */
    @Volatile private var reason = PhoneWatchRules.Reason.CHANGED
    /** Set: the watch blocks until `watch stop` (as a real one would). */
    @Volatile private var block = false
    private val stopped = CountDownLatch(1)
    private val started = CountDownLatch(1)

    private inner class Screen : PhoneCommandHandler {
        override val names = setOf("screen")
        override fun handle(args: List<String>): PhoneReply {
            calls += args.joinToString(" ")
            if (args.getOrNull(1) != "watch") return PhoneReply.fail("not here")
            if (args.getOrNull(2) == "stop") { stopped.countDown(); return PhoneReply.done("watch stopped") }
            started.countDown()
            val why = if (block) { stopped.await(20, TimeUnit.SECONDS); PhoneWatchRules.Reason.STOPPED } else reason
            val line = PhoneWatchRules.line(why, 1400, "/tmp/phone-watch/frame-002.jpg", "com.android.settings", "Settings | Search")
            return PhoneReply("$line\nsheet  /tmp/phone-watch/sheet.jpg  6 frames +0.0s..+1.4s",
                mapOf("reason" to why.word, "frame" to "/tmp/phone-watch/frame-002.jpg"))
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
        root = Files.createTempDirectory("watch-rootfs").toFile()
        home = Files.createTempDirectory("watch-home").toFile()
        server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(Screen())), PhoneBridgeConfig("etc/tl-test")).also { it.start() }
    }

    @After fun tearDown() {
        server.close()
        root.deleteRecursively()
        home.deleteRecursively()
    }

    private data class Run(val code: Int, val out: String, val err: String)

    private fun script(): File {
        var here = File(System.getProperty("user.dir")).absoluteFile
        while (here.parentFile != null) {
            for (p in listOf("src/main/assets/rootfs-overlay/usr/local/bin/phone", "android/app/src/main/assets/rootfs-overlay/usr/local/bin/phone")) {
                if (File(here, p).isFile) return File(here, p)
            }
            here = here.parentFile
        }
        error("no phone script")
    }

    private fun start(vararg args: String): Process =
        ProcessBuilder(listOf("bash", script().path) + args).directory(home).apply {
            environment()["PHONE_BRIDGE_FILE"] = File(root, "etc/tl-test/bridge").path
            environment()["HOME"] = home.path
            environment()["TMPDIR"] = home.path
            environment()["TAPON_CACHE"] = "0"
        }.start().also { it.outputStream.close() }

    private fun finish(p: Process): Run {
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(20, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    private fun phone(vararg args: String) = finish(start(*args))

    @Test fun aChangePrintsTheLinesAndSucceeds() {
        val r = phone("screen", "watch", "--until-change", "--sheet", "6")
        assertEquals(r.err, 0, r.code)
        assertEquals("changed  1.4s  /tmp/phone-watch/frame-002.jpg  com.android.settings  Settings | Search\n" +
            "sheet  /tmp/phone-watch/sheet.jpg  6 frames +0.0s..+1.4s", r.out)
        assertEquals(listOf("screen watch --until-change --sheet 6"), calls)
        // No temporary files are left behind.
        assertEquals(emptyList<String>(), home.listFiles()!!.filter { it.name.startsWith("phone-watch") }.map { it.name })
    }

    @Test fun exitCodesTellTimeoutStoppedAndScreenOff() {
        for ((why, code) in listOf(PhoneWatchRules.Reason.TEXT to 0, PhoneWatchRules.Reason.STILL to 0, PhoneWatchRules.Reason.GONE to 0,
            PhoneWatchRules.Reason.TIMEOUT to 3, PhoneWatchRules.Reason.STOPPED to 4, PhoneWatchRules.Reason.SCREEN_OFF to 5)) {
            reason = why
            val r = phone("screen", "watch", "--until-text", "Skip", "--timeout", "5")
            assertEquals(why.word, code, r.code)
            assertTrue(r.out, r.out.startsWith("${why.word}  1.4s  /tmp/phone-watch/frame-002.jpg"))
            // --json: the same codes from the reason field.
            val j = phone("--json", "screen", "watch", "--until-text", "Skip")
            assertEquals("json ${why.word}", code, j.code)
            assertTrue(j.out, j.out.contains("\"reason\":\"${why.word}\""))
        }
    }

    @Test fun theShellLoopTapsOnlyWhenTheTextAppeared() {
        val sh = { r: PhoneWatchRules.Reason ->
            reason = r
            val p = ProcessBuilder("bash", "-c",
                "bash '${script().path}' screen watch --until-text Skip --timeout 120 >/dev/null && echo TAP || echo NO").apply {
                environment()["PHONE_BRIDGE_FILE"] = File(root, "etc/tl-test/bridge").path
                environment()["HOME"] = home.path; environment()["TMPDIR"] = home.path
            }.start()
            p.outputStream.close()
            p.inputStream.bufferedReader().readText().trim().also { assertTrue(p.waitFor(20, TimeUnit.SECONDS)) }
        }
        assertEquals("TAP", sh(PhoneWatchRules.Reason.TEXT))
        assertEquals("NO", sh(PhoneWatchRules.Reason.TIMEOUT))
    }

    @Test fun outIsMadeAbsoluteFromHere() {
        val r = phone("screen", "watch", "--out", "frames", "--fps", "1")
        assertEquals(r.err, 0, r.code)
        assertEquals(listOf("screen watch --out ${home.canonicalPath}/frames --fps 1"), calls)
    }

    @Test fun killingTheCommandStopsTheWatchOnThePhone() {
        block = true
        val p = start("screen", "watch", "--timeout", "600")
        assertTrue("the watch started", started.await(10, TimeUnit.SECONDS))
        Thread.sleep(200)
        // The agent's tool timeout (SIGTERM).
        p.destroy()
        assertTrue("watch stop was sent", stopped.await(10, TimeUnit.SECONDS))
        assertTrue(p.waitFor(10, TimeUnit.SECONDS))
        assertEquals(130, p.exitValue())
        assertTrue(calls.toString(), calls.contains("screen watch stop"))
    }

    @Test fun stopIsAPlainCommand() {
        val r = phone("screen", "watch", "stop")
        assertEquals(Run(0, "watch stopped", ""), r)
    }

    @Test fun helpListsIt() {
        val r = phone("help")
        assertTrue(r.out.contains("screen watch [--until-change|--until-text X|--until-gone X|--until-still s]"))
        assertTrue(r.out.contains("screen watch stop"))
    }
}
