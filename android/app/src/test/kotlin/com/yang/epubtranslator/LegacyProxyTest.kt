package com.yang.epubtranslator

import android.security.keystore.KeyPermanentlyInvalidatedException
import java.io.IOException
import java.security.KeyPairGenerator
import java.security.UnrecoverableKeyException
import java.security.spec.MGF1ParameterSpec
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class LegacyProxyTest {
    @Test
    fun retiresOnlyTheLostProxyWhenTheOldPrivateKeyIsGone() {
        for (missing in listOf(true, false)) {
            var retired = 0
            val result = LegacyProxy.readOrRetire({ retired++ }) {
                if (missing) null else throw UnrecoverableKeyException()
            }
            assertNull(result)
            assertEquals(1, retired)
        }
    }

    @Test
    fun retiresTheProxyIfTheKeystoreInvalidatedItsPrivateKey() {
        val invalid = KeyPermanentlyInvalidatedException()
        for (error in listOf(invalid, UnrecoverableKeyException().apply { initCause(invalid) })) {
            var retired = 0
            val result = LegacyProxy.readOrRetire({ retired++ }) { throw error }
            assertNull(result)
            assertEquals(1, retired)
        }
    }

    @Test
    fun keepsUsableAndTemporarilyUnreadableRecords() {
        var retired = 0
        assertEquals("fixture", LegacyProxy.readOrRetire({ retired++ }) { "fixture" })
        for (failure in listOf(
            IOException(), IllegalArgumentException(),
            UnrecoverableKeyException().apply { initCause(IOException()) }
        )) {
            val result = runCatching { LegacyProxy.readOrRetire({ retired++ }) { throw failure } }
            assertSame(failure, result.exceptionOrNull())
        }
        assertEquals(0, retired)
    }

    @Test
    fun readsLegacyGcmRecordAndRejectsDamagedInput() {
        val pair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val wrapper = Cipher.getInstance("RSA/ECB/OAEPPadding")
        wrapper.init(Cipher.WRAP_MODE, pair.public,
            OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT))
        val wrapped = wrapper.wrap(key)
        val writer = Cipher.getInstance("AES/GCM/NoPadding")
        writer.init(Cipher.ENCRYPT_MODE, key)
        val payload = "synthetic test 代理"
        val value = writer.iv + writer.doFinal(payload.toByteArray())
        assertEquals(payload, LegacyProxy.decode(pair.private, wrapped, value))
        value[15] = (value[15].toInt() xor 1).toByte()
        assertTrue(runCatching { LegacyProxy.decode(pair.private, wrapped, value) }.isFailure)
        assertTrue(runCatching { LegacyProxy.decode(pair.private, wrapped, byteArrayOf()) }.isFailure)
    }
}
