package com.zouriel.terminal_launcher

import android.content.Intent
import android.view.KeyEvent
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/** The voice button: which presses count, and how the manifest offers the launcher as an assistant. */
class VoiceTriggerTest {
    private val android = "http://schemas.android.com/apk/res/android"

    @Test
    fun `headset voice command, assist and voice assist start it, a stray launch doesn't`() {
        assertTrue(VoiceTriggerRouting.isTrigger(Intent.ACTION_VOICE_COMMAND, null))
        assertTrue(VoiceTriggerRouting.isTrigger(Intent.ACTION_ASSIST, null))
        assertTrue(VoiceTriggerRouting.isTrigger("android.intent.action.VOICE_ASSIST", null))
        // From the assistant session, the lock screen or a media button.
        assertTrue(VoiceTriggerRouting.isTrigger(null, "lock screen"))
        assertFalse(VoiceTriggerRouting.isTrigger(Intent.ACTION_MAIN, null))
        assertFalse(VoiceTriggerRouting.isTrigger(null, ""))
    }

    @Test
    fun `while voice is on, a long press of the headset button or the assist key turns it off, once`() {
        val down = KeyEvent.ACTION_DOWN
        val hook = KeyEvent.KEYCODE_HEADSETHOOK
        assertFalse("a short press", VoiceTriggerRouting.isStopPress(hook, down, false, 0))
        assertTrue("becoming long", VoiceTriggerRouting.isStopPress(hook, down, true, 1))
        assertFalse("held on", VoiceTriggerRouting.isStopPress(hook, down, true, 2))
        assertFalse("let go", VoiceTriggerRouting.isStopPress(hook, KeyEvent.ACTION_UP, true, 0))
        assertTrue(VoiceTriggerRouting.isStopPress(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, down, true, 1))
        assertTrue(VoiceTriggerRouting.isStopPress(KeyEvent.KEYCODE_VOICE_ASSIST, down, false, 0))
        assertFalse(VoiceTriggerRouting.isStopPress(KeyEvent.KEYCODE_VOICE_ASSIST, down, false, 1))
        assertFalse(VoiceTriggerRouting.isStopPress(KeyEvent.KEYCODE_MEDIA_NEXT, down, true, 1))
        assertTrue(VoiceTriggerRouting.isVoiceKey(hook))
        assertFalse(VoiceTriggerRouting.isVoiceKey(KeyEvent.KEYCODE_MEDIA_NEXT))
    }

    @Test
    fun `speech input is handed on to Google's or Samsung's recognizer, never its own`() {
        val own = "com.zouriel.terminal_launcher"
        assertEquals("com.google.android.as", VoiceTriggerRouting.pickRecognizer(listOf(own, "com.samsung.android.bixby.agent", "com.google.android.as"), own))
        assertEquals("com.samsung.android.bixby.agent", VoiceTriggerRouting.pickRecognizer(listOf(own, "com.samsung.android.bixby.agent"), own))
        assertEquals("org.example.asr", VoiceTriggerRouting.pickRecognizer(listOf("org.example.asr", own), own))
        assertNull(VoiceTriggerRouting.pickRecognizer(listOf(own), own))
    }

    private fun xml(path: String): Element =
        DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }.newDocumentBuilder().parse(File(path)).documentElement

    private fun Element.children(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    private fun Element.a(name: String): String = getAttributeNS(android, name)

    @Test
    fun `the manifest has everything off until turned on, the assistant as the platform requires it`() {
        val manifest = xml("src/main/AndroidManifest.xml")
        val byName = (manifest.children("activity") + manifest.children("service")).associateBy { it.a("name") }
        for (c in VoiceTrigger.components) {
            val e = byName[".${c.simpleName}"] ?: error("${c.simpleName} not in the manifest")
            assertEquals("${c.simpleName} starts disabled", "false", e.a("enabled"))
            assertEquals("true", e.a("exported"))
        }
        val activity = byName[".VoiceTriggerActivity"]!!
        val actions = activity.children("action").map { it.a("name") }.toSet()
        assertEquals(setOf("android.intent.action.VOICE_COMMAND", "android.intent.action.ASSIST"), actions)
        assertEquals("true", activity.a("showWhenLocked"))
        assertTrue(activity.children("category").all { it.a("name") == "android.intent.category.DEFAULT" })

        val service = byName[".AssistantService"]!!
        assertEquals("android.permission.BIND_VOICE_INTERACTION", service.a("permission"))
        assertEquals("android.service.voice.VoiceInteractionService", service.children("action").single().a("name"))
        val meta = service.children("meta-data").single()
        assertEquals("android.voice_interaction", meta.a("name"))
        assertEquals("@xml/assistant_service", meta.a("resource"))
        assertEquals("android.permission.BIND_VOICE_INTERACTION", byName[".AssistantSessionService"]!!.a("permission"))
        val recognizer = byName[".AssistantRecognitionService"]!!
        assertEquals("android.speech.RecognitionService", recognizer.children("action").single().a("name"))
        assertEquals("android.speech", recognizer.children("meta-data").single().a("name"))

        // The voice interaction service names its session and recognizer (both required to be listed).
        val vis = xml("src/main/res/xml/assistant_service.xml")
        assertEquals(AssistantSessionService::class.java.name, vis.a("sessionService"))
        assertEquals(AssistantRecognitionService::class.java.name, vis.a("recognitionService"))
        assertEquals("true", vis.a("supportsAssist"))
        assertEquals("true", vis.a("supportsLaunchVoiceAssistFromKeyguard"))

        val voice = byName[".VoiceService"]!!
        assertEquals("microphone", voice.a("foregroundServiceType"))
        assertEquals("false", voice.a("exported"))
        val permissions = manifest.children("uses-permission").map { it.a("name") }
        assertTrue(permissions.contains("android.permission.FOREGROUND_SERVICE_MICROPHONE"))
    }
}
