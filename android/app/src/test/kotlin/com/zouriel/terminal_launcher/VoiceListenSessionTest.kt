package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceListenSessionTest {
    private val events = mutableListOf<String>()
    private val s = VoiceListenSession { events.add(it) }

    @Test
    fun speechStartAndEndAreTold_thenTheResult() {
        s.beginningOfSpeech()
        s.partial("what time")
        s.endOfSpeech()
        s.results("what time is it")
        assertEquals(listOf(VoiceListenSession.START, VoiceListenSession.END), events)
        assertEquals(true to "what time is it", s.outcome())
        assertTrue(s.done)
    }

    @Test
    fun aResultWithoutEndOfSpeechStillEndsTheSpeech() {
        s.beginningOfSpeech()
        s.beginningOfSpeech() // once per speech
        s.results("hello")
        s.finish()
        assertEquals(listOf(VoiceListenSession.START, VoiceListenSession.END), events)
    }

    @Test
    fun timeoutKeepsThePartialWords() {
        s.beginningOfSpeech()
        s.partial("turn on the")
        s.finish()
        assertEquals(true to "turn on the", s.outcome())
        assertEquals(VoiceListenSession.END, events.last())
    }

    @Test
    fun nothingSaid_noEvents_andTheQuietErrorTheVoiceLoopKnows() {
        s.error(6)
        val (ok, why) = s.outcome()
        assertFalse(ok)
        assertTrue(why, Regex("nothing|didn.t catch", RegexOption.IGNORE_CASE).containsMatchIn(why))
        assertTrue(events.isEmpty())
        // A late begin after the end is ignored.
        s.beginningOfSpeech()
        assertTrue(events.isEmpty())
    }
}
