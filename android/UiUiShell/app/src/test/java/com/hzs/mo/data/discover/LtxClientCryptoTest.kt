package com.hzs.mo.data.discover

import org.junit.Assert.assertArrayEquals
import org.junit.Test

/** LTX 加密目录协议（0.12.1 LTXCrypto.swift）HKDF-SHA256 向量校验，纯 JVM 可运行。 */
class LtxClientCryptoTest {

    @Test fun hkdf_sha256_matches_rfc5869_case1() {
        val ikm = ByteArray(22) { 0x0b }
        val salt = hex("000102030405060708090a0b0c")
        val info = hex("f0f1f2f3f4f5f6f7f8f9")
        val expected = hex(
            "3cb25f25faacd57a90434f64d0362f2a" +
                "2d2d0a90cf1a5a4c5db02d56ecc4c5bf" +
                "34007208d5b887185865"
        )
        assertArrayEquals(expected, LtxClient.hkdfSha256(ikm, salt, info, 42))
    }

    @Test fun hkdf_sha256_empty_salt_and_zero_fill_length() {
        val ikm = hex("01020304")
        val info = "ltx-api-response-v1:sid-test".toByteArray(Charsets.UTF_8)
        val key = LtxClient.hkdfSha256(ikm, ByteArray(0), info, 32)
        org.junit.Assert.assertEquals(32, key.size)
        assertArrayEquals(key, LtxClient.hkdfSha256(ikm, ByteArray(0), info, 32))
        val extended = LtxClient.hkdfSha256(ikm, ByteArray(0), info, 48)
        assertArrayEquals(key, extended.copyOfRange(0, 32))
        org.junit.Assert.assertEquals(48, extended.size)
    }

    private fun hex(text: String): ByteArray {
        val clean = text.trim()
        require(clean.length % 2 == 0)
        return ByteArray(clean.length / 2) { index ->
            clean.substring(index * 2, index * 2 + 2).toInt(16).toByte()
        }
    }
}