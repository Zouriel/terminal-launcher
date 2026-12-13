package com.zouriel.terminal_launcher

import java.io.IOException
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.URI

// Plain http (no TLS) for the canvas's media, and only to addresses that
// never leave a private network: a LAN camera, a home server on Tailscale,
// the emulator's host. Android's network security config can name hosts
// but not address ranges (a tailnet is 100.64.0.0/10), so the manifest's
// config permits cleartext and this check is where the line is drawn: every
// address the host resolves to must be private, else the link is refused
// before a byte is sent. https links are never affected.

object PlainHttp {
    const val REFUSED = "plain http plays only from a private address (LAN, Tailscale, localhost); use https"

    /** True when [url] is plain http. */
    fun isPlain(url: String) = url.regionMatches(0, "http://", 0, 7, ignoreCase = true)

    /** The host of [url] (without IPv6 brackets), or null. */
    fun host(url: String): String? = try {
        URI(url).host?.removePrefix("[")?.removeSuffix("]")?.takeIf { it.isNotEmpty() }
    } catch (_: Exception) {
        null
    }

    /**
     * Whether [address] stays on a private network: loopback, RFC 1918
     * (10/8, 172.16/12, 192.168/16), CGNAT / Tailscale (100.64.0.0/10),
     * link-local (169.254/16, fe80::/10), IPv6 unique-local (fc00::/7,
     * including Tailscale's fd7a:115c:a1e0::/48), or an IPv4-mapped one of those.
     */
    fun isPrivate(address: InetAddress): Boolean {
        if (address.isLoopbackAddress || address.isLinkLocalAddress || address.isSiteLocalAddress) return true
        val b = address.address
        return when (address) {
            is Inet4Address -> cgnat(b)
            is Inet6Address -> (b[0].toInt() and 0xfe) == 0xfc ||
                (b.copyOfRange(0, 10).all { it == 0.toByte() } && b[10] == 0xff.toByte() && b[11] == 0xff.toByte() &&
                    isPrivate(InetAddress.getByAddress(b.copyOfRange(12, 16))))
            else -> false
        }
    }

    private fun cgnat(b: ByteArray) = (b[0].toInt() and 0xff) == 100 && (b[1].toInt() and 0xc0) == 64

    /**
     * Whether [url] may be fetched: https (and anything not http) always;
     * plain http only when every address its host resolves to is private.
     * Resolves the name, so call it off the main thread.
     */
    fun allowed(url: String, resolve: (String) -> Array<InetAddress> = InetAddress::getAllByName): Boolean {
        if (!isPlain(url)) return true
        val host = host(url) ?: return false
        if (host.equals("localhost", ignoreCase = true)) return true
        val addresses = try { resolve(host) } catch (_: Exception) { return false }
        return addresses.isNotEmpty() && addresses.all(::isPrivate)
    }

    /** Throws when [url] is plain http to a public address (see [allowed]). */
    fun check(url: String) {
        if (!allowed(url)) throw IOException(REFUSED)
    }
}
