package com.yang.epubtranslator

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val SECURE_PREFS_NAME = "secure_secrets"
private const val SECRET_KEY_ALIAS = "epub_translator_secure_settings"
private const val SECRET_TRANSFORMATION = "AES/GCM/NoPadding"

/**
 * Process-lifetime main-thread handler for secret-op replies (P-#45):
 * the Activity may be gone by the time a queued secret op runs, so
 * the failure reply cannot go through the Activity's handler.
 */
private val secretOpMainHandler = Handler(Looper.getMainLooper())

/** KeyStore/secret ops run on the application-scoped [SecretExecutor]
 * (single background thread, process lifetime): a per-Activity executor
 * shut down in onDestroy let an old Activity's still-queued op race a
 * new Activity's executor on the same key alias, breaking the
 * serialization guarantee. */

/**
 * Runs a KeyStore/secret op off the UI thread and replies on it.
 *
 * P-#45: [SecretExecutor] is process-lifetime, so the queued Runnable
 * must not strongly capture the Activity — a queued op would otherwise
 * pin a destroyed Activity until it runs. The op is a receiver lambda
 * (no captured `this`) and the Runnable holds the Activity only weakly:
 * if it is gone when the op runs, the call fails on the UI thread
 * instead of leaking the Activity or hanging Dart.
 */
internal fun MainActivity.runSecretOp(
    result: MethodChannel.Result,
    errorCode: String,
    op: MainActivity.() -> Any?,
) {
    val activityRef = WeakReference(this)
    SecretExecutor.execute {
        val activity = activityRef.get()
        if (activity == null) {
            secretOpMainHandler.post {
                result.error(
                    errorCode,
                    "Activity was destroyed before the secret operation ran.",
                    null,
                )
            }
            return@execute
        }
        try {
            val value = activity.op()
            activity.replyOnUiThread(result) { result.success(value) }
        } catch (error: SecretKeyRotatedException) {
            // Distinct from a generic read failure: the key itself was
            // regenerated (see getOrCreateSecretKey), so Dart must tell
            // the user to re-enter their keys instead of reporting a
            // transient error.
            activity.replyOnUiThread(result) {
                result.error("SECRET_KEY_ROTATED", error.message, null)
            }
        } catch (error: Exception) {
            activity.replyOnUiThread(result) { result.error(errorCode, error.message, null) }
        }
    }
}

/** Thrown when the Android KeyStore key was invalidated (lock-screen
 * credential or biometric enrollment changed) and had to be regenerated:
 * anything encrypted with the old key is unrecoverable, so the stale
 * ciphertext is deleted and Dart is told the key rotated. */
private class SecretKeyRotatedException : Exception(
    "The device key was invalidated and regenerated; " +
        "previously stored secrets can no longer be decrypted."
)

internal fun MainActivity.readSecret(call: MethodCall, result: MethodChannel.Result) {
    // KeyStore unlock + AES-GCM can block (first unlock may prompt the
    // keystore daemon); never do it on the platform thread.
    runSecretOp(result, "SECRET_READ_FAILED") {
        val name = sanitizeSecretName(call.argument<String>("name").orEmpty())
        val prefs = getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE)
        val iv = prefs.getString("${name}_iv", null)
        val encrypted = prefs.getString("${name}_value", null)
        if (iv.isNullOrBlank() || encrypted.isNullOrBlank()) {
            return@runSecretOp null
        }
        val (key, rotated) = getOrCreateSecretKey()
        if (!rotated) {
            try {
                return@runSecretOp decryptSecret(key, iv, encrypted)
            } catch (error: KeyPermanentlyInvalidatedException) {
                // Android reported the invalidation at Cipher.init() /
                // doFinal time instead of getEntry(): drop the dead
                // entry and regenerate below, then fall through to the
                // rotation handling.
                invalidateSecretKeyEntry()
                getOrCreateSecretKey()
            }
        }
        // The key was invalidated (lock-screen credential or biometric
        // enrollment changed) and regenerated: the stored ciphertext can
        // never be decrypted again. Wipe every stored secret — they are
        // all undecryptable now, and leaving them would make later
        // reads fail with a confusing decrypt error — and report the
        // rotation distinctly so Dart tells the user to re-enter their
        // keys (rather than a generic "read failed", which would invite
        // pointless retries).
        clearAllSecretValues()
        throw SecretKeyRotatedException()
    }
}

private fun decryptSecret(key: SecretKey, iv: String, encrypted: String): String {
    val cipher = Cipher.getInstance(SECRET_TRANSFORMATION)
    cipher.init(
        Cipher.DECRYPT_MODE,
        key,
        GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP))
    )
    val decrypted = cipher.doFinal(Base64.decode(encrypted, Base64.NO_WRAP))
    return String(decrypted, Charsets.UTF_8)
}

internal fun MainActivity.writeSecret(call: MethodCall, result: MethodChannel.Result) {
    runSecretOp(result, "SECRET_WRITE_FAILED") {
        val name = sanitizeSecretName(call.argument<String>("name").orEmpty())
        val value = call.argument<String>("value").orEmpty()
        if (value.isBlank()) {
            deleteSecretValues(name)
            return@runSecretOp null
        }
        try {
            putSecretValues(name, value)
        } catch (error: KeyPermanentlyInvalidatedException) {
            // The key died between getEntry() and Cipher.init(): drop
            // the dead entry, wipe the now-undecryptable stale secrets,
            // and retry once with a fresh key. The user's just-entered
            // value is not lost, and no rotation is reported — the
            // write succeeded, so there is nothing to re-enter.
            invalidateSecretKeyEntry()
            clearAllSecretValues()
            putSecretValues(name, value)
        }
        null
    }
}

/**
 * Encrypts [value] with the current key and stores it. If the key had
 * to be regenerated (the old one was permanently invalidated), the
 * other stored secrets are wiped first: their ciphertext is
 * unrecoverable with the new key, and leaving it would make their next
 * read fail with a confusing decrypt error instead of cleanly
 * reporting "no stored key".
 */
private fun MainActivity.putSecretValues(name: String, value: String) {
    val (key, rotated) = getOrCreateSecretKey()
    if (rotated) {
        clearAllSecretValues()
    }
    val cipher = Cipher.getInstance(SECRET_TRANSFORMATION)
    cipher.init(Cipher.ENCRYPT_MODE, key)
    val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
    getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE)
        .edit()
        .putString("${name}_iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
        .putString("${name}_value", Base64.encodeToString(encrypted, Base64.NO_WRAP))
        .apply()
}

internal fun MainActivity.deleteSecret(call: MethodCall, result: MethodChannel.Result) {
    runSecretOp(result, "SECRET_DELETE_FAILED") {
        val name = sanitizeSecretName(call.argument<String>("name").orEmpty())
        deleteSecretValues(name)
        null
    }
}

private fun MainActivity.deleteSecretValues(name: String) {
    getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE)
        .edit()
        .remove("${name}_iv")
        .remove("${name}_value")
        .apply()
}

/**
 * Wipes every stored secret. Called when the KeyStore key was
 * permanently invalidated and regenerated: all ciphertext is
 * unrecoverable then. SECURE_PREFS_NAME holds nothing but secrets, so
 * a full clear is safe.
 */
private fun MainActivity.clearAllSecretValues() {
    getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE)
        .edit()
        .clear()
        .apply()
}

/**
 * Returns the secret key plus whether the previous key was found
 * permanently invalidated and had to be regenerated. The rotation flag
 * is op-local (part of the return value), so a rotation triggered by
 * one op can never leak into the next — e.g. a write that regenerated
 * the key must not make the following read delete the just-written
 * ciphertext and report a phantom rotation.
 */
private data class SecretKeyResult(
    val key: SecretKey,
    val rotated: Boolean,
)

private fun getOrCreateSecretKey(): SecretKeyResult = synchronized(SecretExecutor.keyStoreLock) {
    val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    var rotated = false
    val existing = try {
        keyStore.getEntry(SECRET_KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
    } catch (error: KeyPermanentlyInvalidatedException) {
        // The user changed their lock-screen credential or re-enrolled
        // biometrics: Android permanently invalidated the old key, and
        // getEntry() throws instead of returning it. Without this catch
        // the code below would never run (the exception propagates) and
        // every later secret op would fail until the app data was
        // cleared. Delete the dead entry and fall through to generate a
        // fresh key; the stale ciphertext encrypted with the old key is
        // unrecoverable, so readSecret() reports the rotation distinctly
        // (see SecretKeyRotatedException) instead of a generic failure.
        try {
            keyStore.deleteEntry(SECRET_KEY_ALIAS)
        } catch (_: Exception) {
            // Best effort: generateKey() below recreates the alias.
        }
        rotated = true
        null
    }
    if (existing != null) {
        return@synchronized SecretKeyResult(existing.secretKey, false)
    }

    val keyGenerator = KeyGenerator.getInstance(
        KeyProperties.KEY_ALGORITHM_AES,
        "AndroidKeyStore"
    )
    val keySpecBuilder = KeyGenParameterSpec.Builder(
        SECRET_KEY_ALIAS,
        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
    )
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setRandomizedEncryptionRequired(true)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        // Don't tie the key's lifetime to biometric enrollment changes:
        // the stored API keys are never gated on biometrics, so a
        // re-enrolled fingerprint must not nuke them. (API 24+ only.)
        keySpecBuilder.setInvalidatedByBiometricEnrollment(false)
    }
    keyGenerator.init(keySpecBuilder.build())
    return@synchronized SecretKeyResult(keyGenerator.generateKey(), rotated)
}

/**
 * Deletes the (possibly dead) key entry so the next
 * [getOrCreateSecretKey] generates a fresh key. Called when a crypto op
 * throws KeyPermanentlyInvalidatedException — Android can report the
 * invalidation at Cipher.init()/doFinal time even when getEntry()
 * succeeded.
 */
private fun invalidateSecretKeyEntry() = synchronized(SecretExecutor.keyStoreLock) {
    try {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            .deleteEntry(SECRET_KEY_ALIAS)
    } catch (_: Exception) {
        // Best effort: the next getOrCreateSecretKey() recreates the alias.
    }
}

private fun sanitizeSecretName(name: String): String {
    val sanitized = name.replace(Regex("[^A-Za-z0-9_.-]"), "_").trim('_', '.', '-')
    return sanitized.ifBlank { "secret" }
}
