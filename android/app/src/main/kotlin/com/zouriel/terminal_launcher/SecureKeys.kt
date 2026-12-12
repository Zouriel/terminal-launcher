package com.zouriel.terminal_launcher

import android.content.Context
import java.util.Base64
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Where the ciphertexts live: SharedPreferences on the phone, a map in tests. */
interface SecretStore {
    fun read(name: String): String?
    fun write(name: String, value: String)
    fun remove(name: String)
}

/**
 * Small encrypted store for provider keys; values never enter Flutter settings.
 * Call off the main thread (KeyStore work); one call at a time, so two
 * first uses never make two KeyStore keys. A key that can't be decrypted (its
 * KeyStore key is gone, e.g. after a restore to another phone) is deleted and
 * reads as not set; a KeyStore that won't work throws.
 */
class SecureKeys internal constructor(private val store: SecretStore, private val key: () -> SecretKey) {
    constructor(context: Context) : this(PrefsStore(context), ::androidKey)

    @Synchronized fun set(provider: String, value: String) {
        if (provider.isBlank() || value.isBlank()) return
        val encoded = encode(key(), value.trim().toByteArray(StandardCharsets.UTF_8))
        store.write(provider, encoded)
    }

    @Synchronized fun get(provider: String): String? {
        val encoded = store.read(provider)
        if (encoded.isNullOrEmpty()) return null
        val k = key()
        return try {
            String(decode(k, encoded), StandardCharsets.UTF_8)
        } catch (e: GeneralSecurityException) {
            store.remove(provider)
            null
        } catch (e: IllegalArgumentException) {
            store.remove(provider)
            null
        }
    }

    @Synchronized fun delete(provider: String) = store.remove(provider)

    /** Set and readable: an unreadable one is dropped here too. */
    @Synchronized fun has(provider: String): Boolean = get(provider) != null

    private class PrefsStore(context: Context) : SecretStore {
        // Excluded from backups (res/xml/backup_rules.xml, data_extraction_rules.xml):
        // its KeyStore key never leaves the phone, so a restored copy can't be read.
        private val prefs by lazy { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
        override fun read(name: String): String? = prefs.getString(name, null)
        override fun write(name: String, value: String) {
            if (!prefs.edit().putString(name, value).commit()) throw IllegalStateException("couldn't write")
        }
        override fun remove(name: String) { prefs.edit().remove(name).apply() }
    }

    companion object {
        const val PREFS = "secure_api_keys"
        private const val KEY_ALIAS = "terminal_launcher_api_keys"

        private fun androidKey(): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val existing = store.getKey(KEY_ALIAS, null)
            if (existing is SecretKey) return existing
            val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
            generator.init(android.security.keystore.KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or
                    android.security.keystore.KeyProperties.PURPOSE_DECRYPT,
            ).setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(false)
                .build())
            return generator.generateKey()
        }

        /** Testable ciphertext envelope: base64(iv) + ":" + base64(ciphertext). */
        fun encode(key: SecretKey, plain: ByteArray): String {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = Base64.getEncoder().encodeToString(cipher.iv)
            val body = Base64.getEncoder().encodeToString(cipher.doFinal(plain))
            return "$iv:$body"
        }

        fun decode(key: SecretKey, encoded: String): ByteArray {
            val parts = encoded.split(':', limit = 2)
            require(parts.size == 2)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key,
                GCMParameterSpec(128, Base64.getDecoder().decode(parts[0])))
            return cipher.doFinal(Base64.getDecoder().decode(parts[1]))
        }
    }
}
