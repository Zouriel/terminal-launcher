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

/** `phone voice off|status` and `phone call` turning voice off first: the real script, the real bridge server. */
class PhoneVoiceTest {
    private lateinit var root: File
    private lateinit var home: File
    private lateinit var server: PhoneBridgeServer

    /** Everything the bridge was asked, in order: Dart's voice actions and calls. */
    private val events = CopyOnWriteArrayList<String>()

    /** Voice mode as the fake Dart side sees it; null: Dart doesn't answer. */
    @Volatile private var voice: String? = "off"
    @Volatile private var lastState = false

    private val dart: (String) -> String? = { action ->
        events += "dart $action"
        when (val v = voice) {
            null -> null
            else -> when (action) {
                "status" -> v
                else -> if (v == "on") { voice = "off"; "voice off" } else "voice is off"
            }
        }
    }

    private class Calls(val events: MutableList<String>) : PhoneCommandHandler {
        override val names = setOf("call")
        override fun handle(args: List<String>): PhoneReply {
            events += args.joinToString(" ")
            return PhoneReply.done("calling ${args[1]}")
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
        root = Files.createTempDirectory("voice-rootfs").toFile()
        home = Files.createTempDirectory("voice-home").toFile()
        val registry = PhoneCommandRegistry(listOf(PhoneVoiceCommands(dart) { lastState }, Calls(events)))
        server = PhoneBridgeServer(root, NoActions(), registry, PhoneBridgeConfig("etc/tl-test")).also { it.start() }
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

    private fun phone(vararg args: String): Run {
        val p = ProcessBuilder(listOf("bash", script().path) + args).directory(home).apply {
            environment()["PHONE_BRIDGE_FILE"] = File(root, "etc/tl-test/bridge").path
            environment()["HOME"] = home.path
            environment()["TAPON_CACHE"] = "0"
        }.start()
        p.outputStream.close()
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(20, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    @Test fun voiceOffAndStatus() {
        assertEquals(Run(0, "off", ""), phone("voice", "status"))
        assertEquals(Run(0, "voice is off", ""), phone("voice", "off"))
        voice = "on"
        assertEquals(Run(0, "on", ""), phone("voice", "status"))
        assertEquals(Run(0, "voice off", ""), phone("voice", "off"))
        assertEquals(Run(0, "off", ""), phone("voice", "status"))
        assertEquals(Run(0, "voice is off", ""), phone("voice", "off"))
        val json = phone("--json", "voice", "status")
        assertEquals(0, json.code)
        assertTrue(json.out, json.out.contains("\"voice\":\"off\""))
        assertEquals(listOf("dart status", "dart off", "dart status", "dart off", "dart status", "dart off", "dart status"), events)
    }

    @Test fun badArgumentsGiveTheUsage() {
        for (args in listOf(arrayOf("voice"), arrayOf("voice", "on"), arrayOf("voice", "off", "now"))) {
            val r = phone(*args)
            assertEquals(args.joinToString(" "), 1, r.code)
            assertEquals("phone: usage: phone voice off|status", r.err)
        }
        assertTrue("Dart isn't asked", events.isEmpty())
    }

    @Test fun whenTheLauncherDoesNotAnswerItGoesByTheLastStateItHeard() {
        voice = null
        lastState = false
        assertEquals(Run(0, "voice is off", ""), phone("voice", "off"))
        assertEquals(Run(0, "off", ""), phone("voice", "status"))
        lastState = true
        assertEquals(Run(0, "on", ""), phone("voice", "status"))
        val r = phone("voice", "off")
        assertEquals(1, r.code)
        assertTrue(r.err, r.err.contains("couldn't reach the launcher"))
    }

    @Test fun aCallTurnsVoiceOffFirst() {
        voice = "on"
        val r = phone("call", "5551234")
        assertEquals(r.err, 0, r.code)
        assertEquals("calling 5551234", r.out)
        assertEquals(listOf("dart off", "call 5551234"), events)
        assertEquals("off", voice)
        // Voice already off: the call still goes, without a word about voice.
        events.clear()
        val again = phone("call", "5551234")
        assertEquals(Run(0, "calling 5551234", ""), again)
        assertEquals(listOf("dart off", "call 5551234"), events)
    }

    @Test fun theAgentsAreToldToTurnVoiceOffBeforeACall() {
        val docs = File(script().parentFile.parentFile.parentFile.parentFile, "usr/share/terminal-launcher")
        for (name in listOf("rules.md", "skills/phone/SKILL.md")) {
            val text = File(docs, name).readText()
            assertTrue(name, text.contains("`phone voice off`") && text.contains("phone call"))
        }
        assertTrue(script().readText().contains("voice off | voice status"))
    }
}
