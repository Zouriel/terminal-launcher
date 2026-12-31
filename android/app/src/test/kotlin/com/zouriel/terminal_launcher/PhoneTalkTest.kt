package com.zouriel.terminal_launcher

import android.media.AudioDeviceInfo
import android.media.AudioManager
import com.zouriel.asl.phone.PhoneBridgeActions
import com.zouriel.asl.phone.PhoneBridgeConfig
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandRegistry
import com.zouriel.asl.phone.PhoneReply
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.TimeUnit

/** `phone talk`: the real script on the real bridge server, and the call with a fake phone. */
class PhoneTalkTest {
    private lateinit var root: File
    private lateinit var home: File
    private lateinit var server: PhoneBridgeServer
    private val phone = FakePhone()
    private val call = AgentCall(phone)

    private class FakePhone : CallHost {
        val did: MutableList<String> = Collections.synchronizedList(mutableListOf())
        var busy = false
        override fun onThePhone() = busy
        override fun ring(from: String) { did += "ring $from" }
        override fun talk(from: String) { did += "talk" }
        override fun over(from: String, opening: String, missed: Boolean) { did += if (missed) "missed $from: $opening" else "over" }
        override fun dart(event: String, text: String) { did += "dart $event $text".trim() }
        override fun ringFor(id: Int, ms: Long) { did += "for $id $ms" }
        override fun changed() = Unit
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
        root = Files.createTempDirectory("talk-rootfs").toFile()
        home = Files.createTempDirectory("talk-home").toFile()
        server = PhoneBridgeServer(root, NoActions(), PhoneCommandRegistry(listOf(PhoneTalkCommands(call))), PhoneBridgeConfig("etc/tl-test")).also { it.start() }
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

    private fun start(vararg args: String): Process = ProcessBuilder(listOf("bash", script().path) + args).directory(home).apply {
        environment()["PHONE_BRIDGE_FILE"] = File(root, "etc/tl-test/bridge").path
        environment()["HOME"] = home.path
        environment()["TAPON_CACHE"] = "0"
        environment().remove("SSH_CONNECTION")
    }.start().also { it.outputStream.close() }

    private fun end(p: Process): Run {
        val out = p.inputStream.bufferedReader().readText()
        val err = p.errorStream.bufferedReader().readText()
        assertTrue(p.waitFor(20, TimeUnit.SECONDS))
        return Run(p.exitValue(), out.trim(), err.trim())
    }

    private fun until(what: String, test: () -> Boolean) {
        repeat(200) { if (test()) return; Thread.sleep(50) }
        throw AssertionError("never: $what")
    }

    private fun ringing(vararg args: String): Process {
        val p = start("talk", *args)
        until("ringing") { call.state == AgentCall.State.RINGING }
        return p
    }

    @Test fun aWholeCall() {
        val first = ringing("The build is done.\nShip it?", "--from", "workhost", "--ring", "30")
        assertEquals(listOf("dart ringing workhost", "ring workhost", "for 1 30000"), phone.did.toList())
        call.answer()
        call.voiceUp("")
        call.userSaid("yes, \"ship\" it")
        val r = end(first)
        assertEquals(0, r.code)
        assertEquals("yes, \"ship\" it", r.out)
        assertTrue(phone.did.containsAll(listOf("talk", "dart answered", "dart say The build is done. Ship it?")))

        val second = start("--json", "talk", "say", "Shipping. Tell the team?")
        until("said") { "dart say Shipping. Tell the team?" in phone.did }
        call.userSaid("say \"hi\" to them")
        call.userSaid("and thanks")
        val json = JSONObject(end(second).out).getString("heard")
        assertTrue(json, json.startsWith("say \"hi\" to them"))

        call.takeHeard() // "and thanks" may have come after the answer was printed
        assertEquals(0, end(start("talk", "end", "Bye then.")).code)
        assertEquals("dart end Bye then.", phone.did.last())
        call.voiceEnded("")
        assertEquals(AgentCall.State.NONE, call.state)
        assertEquals("no call", end(start("talk", "status")).out)
        assertEquals(listOf(false, true, false, true, true, false), call.lines.map { it.mine })
    }

    @Test fun whatWasSaidBeforeTheAgentAskedIsNotLost() {
        val p = ringing("Hello", "--caller-id", "Shop worker")
        call.answer()
        call.userSaid("hello")
        assertEquals("hello", end(p).out)
        call.userSaid("are you there?")
        assertEquals("are you there?", end(start("talk", "listen")).out)
        // Said, then hung up: the words first, then the end.
        call.userSaid("bye")
        call.userHungUp()
        assertEquals("bye", end(start("talk", "listen")).out)
        val r = end(start("talk", "say", "wait"))
        assertEquals(5, r.code)
        assertTrue(r.err, r.err.contains("the user hung up"))
    }

    @Test fun whatTheUserSaidFirstIsNeverTheAnswerToTheNextLine() {
        val p = ringing("Hello", "--caller-id", "Shop worker")
        call.answer()
        call.userSaid("hello")
        end(p)
        // Said while the agent was thinking: its line isn't spoken, it gets the words.
        call.userSaid("okay, I'm waiting")
        var r = end(start("talk", "say", "Is it faster?"))
        assertEquals(6, r.code)
        assertEquals("okay, I'm waiting", r.out)
        assertTrue(r.err, r.err.contains("NOT SAID"))
        assertTrue("dart say Is it faster?" !in phone.did)
        // Nor does it hang up on them.
        call.userSaid("one more \"thing\"")
        r = end(start("--json", "talk", "end", "Bye."))
        assertEquals(6, r.code)
        assertEquals("one more \"thing\"", JSONObject(r.out).getString("heard"))
        assertEquals(AgentCall.State.TALKING, call.state)
        // Then it is said, and what comes after is the answer.
        val s = start("talk", "say", "Is it faster?")
        until("said") { "dart say Is it faster?" in phone.did }
        call.userSaid("yes")
        assertEquals("yes", end(s).out)
        call.userSaid("wait")
        assertEquals("without last words it ends", 0, end(start("talk", "end")).code)
        assertEquals(AgentCall.State.NONE, call.state)
    }

    @Test fun aLineWaitsWhileTheUserIsSpeaking() {
        val p = ringing("Hello", "--caller-id", "Shop worker")
        call.answer()
        call.userSaid("hello")
        end(p)
        call.speaking(true)
        var s = start("talk", "say", "First")
        Thread.sleep(700)
        assertTrue("dart say First" !in phone.did)
        call.userSaid("wait, stop")
        assertEquals(6, end(s).code)
        // Only a noise: said once it is quiet.
        call.speaking(true)
        s = start("talk", "say", "Second", "--no-wait")
        Thread.sleep(700)
        assertTrue("dart say Second" !in phone.did)
        call.speaking(false)
        assertEquals(0, end(s).code)
        assertTrue("dart say Second" in phone.did)
    }

    @Test fun notPickedUpDeclinedAndHungUp() {
        var p = ringing("Hello", "--from", "pc")
        call.ringingOver(1)
        assertEquals(3, end(p).code)
        assertTrue("missed pc: Hello" in phone.did)
        p = ringing("Hello", "--caller-id", "Shop worker")
        call.ringingOver(1) // the last call's: nothing to this one
        assertEquals(AgentCall.State.RINGING, call.state)
        call.hangUp()
        assertEquals(4, end(p).code)
        p = ringing("Hello", "--caller-id", "Shop worker")
        call.answer()
        call.hangUp()
        assertEquals(5, end(p).code)
    }

    @Test fun oneCallAtATimeAndNotDuringARealOne() {
        val p = ringing("Hello", "--from", "pc")
        val r = end(start("talk", "Me too", "--from", "x1"))
        assertEquals(1, r.code)
        assertTrue(r.err, r.err.contains("already in a call with pc"))
        call.hangUp()
        end(p)
        phone.busy = true
        assertTrue(end(start("talk", "Hello", "--from", "x1")).err.contains("on the phone"))
    }

    @Test fun badArgumentsFailAndRingNothing() {
        for (args in listOf(listOf(), listOf("--from", "x"), listOf("a", "b", "--from", "pc"), listOf("a", "--ring", "900", "--from", "pc"), listOf("a", "--what", "--from", "pc"), listOf("say"), listOf("x".repeat(1600), "--from", "pc"))) {
            val r = end(start("talk", *args.toTypedArray()))
            assertEquals(args.toString(), 1, r.code)
        }
        assertEquals(1, end(start("talk", "listen")).code)
        assertTrue(phone.did.isEmpty())
    }

    @Test fun aCallIsAtTheEarUnlessTheUserWantsTheLoudspeaker() {
        val ear = AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
        val loud = AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
        assertEquals(ear, CallRoute.builtIn(inCall = true, speaker = false, listOf(loud, ear)))
        assertEquals(loud, CallRoute.builtIn(inCall = true, speaker = true, listOf(loud, ear)))
        assertEquals(loud, CallRoute.builtIn(inCall = true, speaker = false, listOf(loud)))
        assertEquals("voice mode stays loud", loud, CallRoute.builtIn(inCall = false, speaker = false, listOf(loud, ear)))
    }

    @Test fun overSshTheAgentIsToldToKeepTheConnection() {
        val p = ringing("Hello", "--caller-id", "Shop worker")
        call.hangUp()
        assertTrue(!end(p).err.contains("ControlMaster"))
        val b = ProcessBuilder("bash", script().path, "talk", "Hello", "--from", "pc").directory(home)
        b.environment().putAll(mapOf("PHONE_BRIDGE_FILE" to File(root, "etc/tl-test/bridge").path, "HOME" to home.path, "TAPON_CACHE" to "0", "SSH_CONNECTION" to "10.0.0.2 1 10.0.0.3 2"))
        val s = b.start().also { it.outputStream.close() }
        until("ringing") { call.state == AgentCall.State.RINGING }
        call.hangUp()
        assertTrue(end(s).err.contains("ControlMaster"))
    }

    @Test fun nothingRingsWithoutACallerId() {
        val bad = listOf(listOf(), listOf("--caller-id"), listOf("--caller-id", " "), listOf("--caller-id", "Agent"), listOf("--caller-id", "claude"),
            listOf("--caller-id", "10.0.0.2"), listOf("--caller-id", "--ring", "20"), listOf("--caller-id", "x".repeat(41)))
        for (args in bad) {
            val r = end(start("talk", "Hello", *args.toTypedArray()))
            assertEquals(args.toString(), 1, r.code)
            assertTrue(r.err, r.err.contains("--caller-id"))
        }
        assertTrue(phone.did.isEmpty())
        val p = ringing("Hello", "--caller-id", "Terminal Launcher worker")
        assertTrue("ring Terminal Launcher worker" in phone.did)
        call.hangUp()
        assertEquals(4, end(p).code)
    }

    @Test fun ringsAsThePhoneIsSet() {
        assertEquals(true to true, CallRules.ringing(AudioManager.RINGER_MODE_NORMAL, false))
        assertEquals(false to true, CallRules.ringing(AudioManager.RINGER_MODE_VIBRATE, false))
        assertEquals(false to false, CallRules.ringing(AudioManager.RINGER_MODE_SILENT, false))
        assertEquals(false to false, CallRules.ringing(AudioManager.RINGER_MODE_NORMAL, true))
    }
}
