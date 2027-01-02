package com.hzs.mo.data.box

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** 第二十轮：WeBox WBXJS1 加密容器解析与 AES-256-GCM 解密单测（对齐 Swift BOXDecryptor）。 */
class BoxCryptoTest {
    private fun sealed(plain: String, keyId: Int, key: ByteArray, nonce: ByteArray): String {
        val aad = "WBXJS1.".toByteArray(Charsets.UTF_8) + byteArrayOf(keyId.toByte())
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        val sealed = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        val raw = byteArrayOf(keyId.toByte()) + nonce + sealed
        return "WBXJS1." + Base64.getUrlEncoder().withoutPadding().encodeToString(raw)
    }

    @Test
    fun encryptedVersion_acceptsCaseAndBom_andRejectsPlainJs() {
        assertEquals("1", BoxCrypto.encryptedVersion("\uFEFF  wbxjs1.abc  "))
        assertEquals("2", BoxCrypto.encryptedVersion("WBXJS2.abc"))
        assertFalse(BoxCrypto.isEncryptedScript("module.exports = { api: '1.0' }"))
        assertFalse(BoxCrypto.isEncryptedScript("WBXJS.abc"))
        assertFalse(BoxCrypto.isEncryptedScript("WBXJSX.abc"))
    }

    @Test
    fun decryptScriptSource_roundTrips_andRejectsWrongKeyOrTamper() {
        val key = ByteArray(32) { (it * 7 + 3).toByte() }
        val nonce = ByteArray(12) { (it + 1).toByte() }
        val source = sealed("Widget.register({ id: 'demo', version: '1.0' })", 7, key, nonce)
        val keys = mapOf("7" to Base64.getEncoder().encodeToString(key))
        assertEquals("Widget.register({ id: 'demo', version: '1.0' })", BoxCrypto.decryptScriptSource(source, keys))

        val wrongKeys = mapOf("7" to Base64.getEncoder().encodeToString(ByteArray(32) { 9 }))
        val wrong = runCatching { BoxCrypto.decryptScriptSource(source, wrongKeys) }.exceptionOrNull()
        assertTrue(wrong is IllegalArgumentException)
        assertTrue(wrong!!.message.orEmpty().contains("GCM"))

        val tampered = source.dropLast(1) + (if (source.last() == 'A') 'B' else 'A')
        val bad = runCatching { BoxCrypto.decryptScriptSource(tampered, keys) }.exceptionOrNull()
        assertTrue(bad is IllegalArgumentException)
    }

    @Test
    fun decryptScriptSource_rejectsUnsupportedVersion_andMissingKey() {
        val key = ByteArray(32) { 1 }
        val nonce = ByteArray(12) { 2 }
        val source = sealed("ok", 3, key, nonce)
        assertEquals("ok", BoxCrypto.decryptScriptSource(source, mapOf("3" to Base64.getEncoder().encodeToString(key))))
        assertTrue(runCatching { BoxCrypto.decryptScriptSource("WBXJS2." + source.removePrefix("WBXJS1."), mapOf("3" to Base64.getEncoder().encodeToString(key))) }.exceptionOrNull() is IllegalArgumentException)
        assertTrue(runCatching { BoxCrypto.decryptScriptSource(source, mapOf("4" to Base64.getEncoder().encodeToString(key))) }.exceptionOrNull() is IllegalArgumentException)
    }
}
