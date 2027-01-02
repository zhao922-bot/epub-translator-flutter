package com.yang.epubtranslator

import android.content.Context
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.util.Base64
import java.security.KeyStore
import java.security.PrivateKey
import java.security.UnrecoverableKeyException
import java.security.spec.MGF1ParameterSpec
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource

/** Compatibility for this app's pre-versioned proxy setting.
 * Retire only after verified migration or confirmed loss of the old private key.
 * Never create/rotate keys, clear preferences, or fall back to a different format.
 */
internal object LegacyProxy {
    private const val SLOT = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_http_proxy_authentication"
    private const val KEY_ENTRY = "BVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"

    fun read(context: Context, retire: Boolean): String? {
        val prefs = context.getSharedPreferences("FlutterSecureStorage", Context.MODE_PRIVATE)
        val raw = prefs.getString(SLOT, null) ?: return null
        fun removeOriginal() {
            // Leave a newer value and every other preference alone.
            if (prefs.getString(SLOT, null) == raw) {
                check(prefs.edit().remove(SLOT).commit())
            }
        }
        if (retire) {
            removeOriginal()
            return null
        }
        return readOrRetire(::removeOriginal) {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val alias = context.packageName + ".FlutterSecureStoragePluginKeyOAEP"
            val key = store.getKey(alias, null)
            if (key == null && !store.containsAlias(alias)) return@readOrRetire null
            check(key is PrivateKey)
            val keys = context.getSharedPreferences("FlutterSecureKeyStorage", Context.MODE_PRIVATE)
            val wrapped = requireNotNull(keys.getString(KEY_ENTRY, null))
            decode(key, Base64.decode(wrapped, Base64.DEFAULT), Base64.decode(raw, Base64.DEFAULT))
        }
    }

    // Null means confirmed key loss. A locked device, I/O failure, malformed
    // payload or authentication error must not silently erase a recoverable slot.
    internal fun readOrRetire(retire: () -> Unit, read: () -> String?): String? {
        val value = try {
            read()
        } catch (_: KeyPermanentlyInvalidatedException) {
            null
        } catch (error: UnrecoverableKeyException) {
            // KeyStore can wrap service failures. Retry those on a later load.
            if (error.cause != null && error.cause !is KeyPermanentlyInvalidatedException) throw error
            null
        }
        if (value == null) retire()
        return value
    }

    internal fun decode(privateKey: PrivateKey, wrapped: ByteArray, value: ByteArray): String {
        require(value.size >= 28)
        val cipher = Cipher.getInstance("RSA/ECB/OAEPPadding")
        cipher.init(Cipher.UNWRAP_MODE, privateKey,
            OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT))
        val contentKey = cipher.unwrap(wrapped, "AES", Cipher.SECRET_KEY)
        val reader = Cipher.getInstance("AES/GCM/NoPadding")
        reader.init(Cipher.DECRYPT_MODE, contentKey, GCMParameterSpec(128, value, 0, 12))
        val clear = reader.doFinal(value, 12, value.size - 12)
        return try { clear.toString(Charsets.UTF_8) } finally { clear.fill(0) }
    }
}
