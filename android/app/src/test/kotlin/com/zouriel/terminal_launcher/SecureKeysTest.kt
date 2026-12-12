package com.zouriel.terminal_launcher

import java.nio.charset.StandardCharsets
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class SecureKeysTest {
    private class MapStore : SecretStore {
        val map = linkedMapOf<String, String>()
        override fun read(name: String) = map[name]
        override fun write(name: String, value: String) { map[name] = value }
        override fun remove(name: String) { map.remove(name) }
    }

    private fun aesKey(): SecretKey = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    @Test fun encodeDecodeRoundTripsAndDoesNotExposePlaintext() {
        val key = aesKey()
        val plain = "key with spaces and newlines".toByteArray(StandardCharsets.UTF_8)
        val encoded = SecureKeys.encode(key, plain)
        assertNotEquals(String(plain, StandardCharsets.UTF_8), encoded)
        assertArrayEquals(plain, SecureKeys.decode(key, encoded))
    }

    @Test fun setGetHasDelete() {
        val store = MapStore()
        val key = aesKey()
        val keys = SecureKeys(store) { key }
        keys.set("anthropic", "  made-up-key-1234 ")
        assertFalse(store.map.getValue("anthropic").contains("made-up"))
        assertEquals("made-up-key-1234", keys.get("anthropic"))
        assertTrue(keys.has("anthropic"))
        assertFalse(keys.has("openai"))
        keys.delete("anthropic")
        assertNull(keys.get("anthropic"))
    }

    @Test fun tamperedCiphertextIsDroppedNotThrown() {
        val store = MapStore()
        val key = aesKey()
        val keys = SecureKeys(store) { key }
        keys.set("anthropic", "made-up-key-1234")
        val (iv, body) = store.map.getValue("anthropic").split(':')
        val flipped = body.toCharArray().also { it[0] = if (it[0] == 'A') 'B' else 'A' }.concatToString()
        store.map["anthropic"] = "$iv:$flipped"
        assertNull(keys.get("anthropic"))
        assertFalse(store.map.containsKey("anthropic"))
        for (junk in listOf("no-colon", "!!:!!", ":")) {
            store.map["openai"] = junk
            assertFalse(keys.has("openai"))
            assertFalse(store.map.containsKey("openai"))
        }
    }

    @Test fun restoredOnAnotherPhoneReadsAsNotSet() {
        // Same ciphertext, a different KeyStore key (a backup restored elsewhere).
        val store = MapStore()
        SecureKeys(store) { aesKey() }.set("anthropic", "made-up-key-1234")
        val elsewhere = SecureKeys(store) { aesKey() }
        assertFalse(elsewhere.has("anthropic"))
        assertNull(elsewhere.get("anthropic"))
        assertTrue(store.map.isEmpty())
    }

    @Test fun keyStoreFailureThrowsAndKeepsTheEntry() {
        val store = MapStore()
        val key = aesKey()
        SecureKeys(store) { key }.set("anthropic", "made-up-key-1234")
        val broken = SecureKeys(store) { throw java.security.KeyStoreException("keystore unavailable") }
        try {
            broken.get("anthropic")
            fail("expected the KeyStore error")
        } catch (e: java.security.KeyStoreException) {
            assertFalse(e.message.orEmpty().contains("made-up"))
        }
        assertTrue(store.map.containsKey("anthropic"))
    }
}
