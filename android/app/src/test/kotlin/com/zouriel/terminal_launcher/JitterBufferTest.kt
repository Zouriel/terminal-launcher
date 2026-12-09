package com.zouriel.terminal_launcher

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class JitterBufferTest {
    private fun bytes(from: Int, n: Int) = ByteArray(n) { (from + it).toByte() }

    @Test
    fun `waits for the prebuffer, then plays in order`() {
        val b = JitterBuffer(prebufferBytes = 8, maxBytes = 100)
        b.offer(bytes(0, 4))
        assertNull("not enough yet", b.take(100))
        b.offer(bytes(4, 4))
        assertArrayEquals(bytes(0, 6), b.take(6))
        assertArrayEquals(bytes(6, 2), b.take(6))
    }

    @Test
    fun `running dry starts the prebuffer over`() {
        val b = JitterBuffer(prebufferBytes = 4, maxBytes = 100)
        b.offer(bytes(0, 4))
        assertArrayEquals(bytes(0, 4), b.take(10))
        assertNull(b.take(10))
        b.offer(bytes(4, 2))
        assertNull("filling up again", b.take(10))
        b.offer(bytes(6, 2))
        assertArrayEquals(bytes(4, 4), b.take(10))
    }

    @Test
    fun `beyond the limit the oldest audio is dropped, not queued`() {
        val b = JitterBuffer(prebufferBytes = 0, maxBytes = 10)
        b.offer(bytes(0, 6))
        b.offer(bytes(6, 6))
        assertEquals(10, b.size)
        assertEquals(2L, b.dropped)
        // What is left is the newest 10 bytes.
        assertArrayEquals(bytes(2, 10), b.take(100))
    }

    @Test
    fun `whole chunks are dropped too, and sizes stay whole samples`() {
        val b = JitterBuffer(prebufferBytes = 0, maxBytes = 4)
        b.offer(bytes(0, 4))
        b.offer(bytes(4, 4))
        assertEquals(4, b.size)
        assertEquals(4L, b.dropped)
        b.offer(bytes(8, 3)) // an odd byte is cut off
        assertEquals(4, b.size)
        assertArrayEquals(bytes(6, 4), b.take(5)) // asked for 5, gets 4: no half sample
    }

    @Test
    fun `a 150 ms prebuffer and 1 s limit at 24 kHz hold a speech server's voice`() {
        val b = JitterBuffer(prebufferBytes = 24_000 * 2 * 150 / 1000, maxBytes = 24_000 * 2)
        repeat(1) { b.offer(ByteArray(3840)) } // 80 ms
        assertNull(b.take(960))
        b.offer(ByteArray(3840)) // 160 ms
        assertEquals(960, b.take(960)!!.size)
        repeat(20) { b.offer(ByteArray(3840)) } // a burst after a stall: 1.6 s more
        assertTrue(b.size <= 48_000)
        assertTrue(b.dropped > 0)
    }
}
