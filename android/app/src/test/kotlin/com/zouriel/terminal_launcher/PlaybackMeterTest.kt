package com.zouriel.terminal_launcher

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** When the voice server's audio counts as playing (the server tells barge-in from echo by it). */
class PlaybackMeterTest {
    private val ms = 1_000_000L

    @Test
    fun `silent until something is written`() {
        assertFalse(PlaybackMeter(24_000).playing(0))
    }

    @Test
    fun `playing for the length written, plus the hold`() {
        val m = PlaybackMeter(24_000, holdNanos = 250 * ms)
        m.wrote(24_000, 0) // one second
        assertTrue(m.playing(900 * ms))
        assertTrue(m.playing(1_200 * ms)) // within the hold: a gap between sentences
        assertFalse(m.playing(1_300 * ms))
    }

    @Test
    fun `writes queue after each other, and after a pause start from now`() {
        val m = PlaybackMeter(24_000, holdNanos = 0)
        m.wrote(12_000, 0)
        m.wrote(12_000, 100 * ms) // queued behind the first half second
        assertTrue(m.playing(999 * ms))
        assertFalse(m.playing(1_001 * ms))
        m.wrote(2_400, 5_000 * ms) // later: 100 ms from then
        assertTrue(m.playing(5_090 * ms))
        assertFalse(m.playing(5_110 * ms))
    }

    @Test
    fun `a flush stops it at once`() {
        val m = PlaybackMeter(24_000)
        m.wrote(240_000, 0)
        m.reset()
        assertFalse(m.playing(1 * ms))
    }
}
