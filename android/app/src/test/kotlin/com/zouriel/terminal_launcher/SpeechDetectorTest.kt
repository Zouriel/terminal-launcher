package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.sin

class SpeechDetectorTest {
    private val events = mutableListOf<String>()
    private val d = SpeechDetector(16000, { events.add(it) })

    /** 20 ms of a 220 Hz tone at [amplitude] (0..1), as the mic link reads it. */
    private fun frame(amplitude: Double): ByteArray {
        val b = ByteArray(640)
        for (i in 0 until 320) {
            val v = (amplitude * 32767 * sin(2 * PI * 220 * i / 16000)).toInt()
            b[2 * i] = (v and 0xff).toByte()
            b[2 * i + 1] = (v shr 8).toByte()
        }
        return b
    }

    private fun feed(amplitude: Double, ms: Int) = repeat(ms / 20) { frame(amplitude).let { d.feed(it, it.size) } }

    @Test
    fun speechStartsAfterABriefLoudStretch_andEndsAfterAQuietOne() {
        feed(0.001, 400) // room noise
        assertTrue(events.isEmpty())
        feed(0.2, 40) // a click is not speech
        feed(0.001, 40)
        assertTrue(events.isEmpty())
        feed(0.2, 400)
        assertEquals(listOf(VoiceListenSession.START), events)
        assertTrue(d.speaking)
        feed(0.001, 300) // a pause between words: still speaking
        feed(0.2, 200)
        assertEquals(1, events.size)
        feed(0.001, 800)
        assertEquals(listOf(VoiceListenSession.START, VoiceListenSession.END), events)
        assertFalse(d.speaking)
    }

    @Test
    fun endWhileSpeaking_tellsTheEndOnce() {
        feed(0.3, 200)
        d.end()
        d.end()
        assertEquals(listOf(VoiceListenSession.START, VoiceListenSession.END), events)
    }

    @Test
    fun silenceOfAMutedMicIsNeverSpeech() {
        repeat(100) { d.feed(ByteArray(640), 640) }
        assertTrue(events.isEmpty())
    }
}
