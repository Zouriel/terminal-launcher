package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

class PlainHttpTest {
    private fun ip(s: String) = InetAddress.getByName(s)

    @Test
    fun privateRangesArePrivate() {
        for (a in listOf(
            "127.0.0.1", "10.0.2.2", "172.16.0.1", "172.31.255.254", "192.168.1.20",
            "100.64.0.1", "100.100.100.100", "100.127.255.254", "169.254.10.1",
            "::1", "fe80::1", "fd7a:115c:a1e0::1", "fc00::1", "::ffff:192.168.1.2",
        )) assertTrue(a, PlainHttp.isPrivate(ip(a)))
    }

    @Test
    fun publicAddressesAreNot() {
        for (a in listOf(
            "8.8.8.8", "1.1.1.1", "100.63.255.255", "100.128.0.1", "172.32.0.1", "172.15.0.1",
            "192.169.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8",
        )) assertFalse(a, PlainHttp.isPrivate(ip(a)))
    }

    @Test
    fun httpsAlwaysAllowedWithoutLookingUp() {
        assertTrue(PlainHttp.allowed("https://example.com/live/index.m3u8") { error("no lookup for https") })
    }

    @Test
    fun plainHttpOnlyToPrivateAddresses() {
        val dns = mapOf(
            "cam.example.lan" to arrayOf(ip("192.168.1.30")),
            "pc.tailnet.example" to arrayOf(ip("100.101.102.103")),
            "video.example.com" to arrayOf(ip("93.184.216.34")),
            "mixed.example.com" to arrayOf(ip("10.0.0.5"), ip("93.184.216.34")),
        )
        val resolve: (String) -> Array<InetAddress> = { h -> dns[h] ?: arrayOf(ip(h)) }
        assertTrue(PlainHttp.allowed("http://10.0.2.2:8888/cam/index.m3u8", resolve))
        assertTrue(PlainHttp.allowed("http://100.64.1.2:8888/cam/index.m3u8", resolve))
        assertTrue(PlainHttp.allowed("HTTP://192.168.0.9/a.mp4", resolve))
        assertTrue(PlainHttp.allowed("http://[fe80::1]:8080/a.webm", resolve))
        assertTrue(PlainHttp.allowed("http://localhost:8000/index.m3u8", resolve))
        assertTrue(PlainHttp.allowed("http://cam.example.lan/live.m3u8", resolve))
        assertTrue(PlainHttp.allowed("http://pc.tailnet.example:8888/cam/index.m3u8", resolve))
        assertFalse(PlainHttp.allowed("http://video.example.com/a.mp4", resolve))
        assertFalse(PlainHttp.allowed("http://mixed.example.com/a.mp4", resolve))
        assertFalse(PlainHttp.allowed("http://8.8.8.8/a.m3u8", resolve))
        assertFalse(PlainHttp.allowed("http://unknown.invalid/a.m3u8") { throw java.net.UnknownHostException(it) })
        assertFalse(PlainHttp.allowed("http:///nohost", resolve))
    }

    @Test
    fun streamStatusSaysWhatHappens() {
        val status = PhoneShowText.streamStatus(listOf("http://10.0.2.2:8000/index.m3u8")) { true }
        assertTrue(status, status.startsWith("video streaming"))
        assertTrue(status, status.contains("20 s"))
        assertEquals("video FAILED: ${PlainHttp.REFUSED}", PhoneShowText.streamStatus(listOf("http://93.184.216.34/a.mp4")) { false })
    }
}
