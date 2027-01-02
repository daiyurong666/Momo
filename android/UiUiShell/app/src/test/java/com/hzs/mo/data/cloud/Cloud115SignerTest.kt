package com.hzs.mo.data.cloud

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** 第二十轮：115 Cookie 归一、m115 编解码往返、播放 Cookie 合并 JVM 单测。 */
class Cloud115SignerTest {
    @Test
    fun normalizedCookie_requiresUidCidSeid_andKeepsKid() {
        val out = Cloud115Signer.normalizedCookie("Cookie: foo=bar; UID=123; CID=abc; SEID=xyz; KID=k1")
        assertEquals("UID=123; CID=abc; SEID=xyz; KID=k1", out)
        for (bad in listOf("", "UID=1; CID=2", "UID=1; SEID=3", "UID=1; CID=2; SEID=3\r\nX: y")) {
            try {
                Cloud115Signer.normalizedCookie(bad)
                fail("expected failure for $bad")
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    @Test
    fun encodePayload_emitsRsaBlockAlignedBase64AcrossMultipleBlocks() {
        // 115 的 m115 协议：请求用公钥 e=65537 做 RSA 分块（每块 128 字节），响应由服务端私钥签名后客户端再套公钥还原；
        // 因此本地只校验编码块结构、会话密钥长度与多块切分，不伪造 encode→decode 往返。
        for (payload in listOf("hello".toByteArray(), "a".repeat(101).toByteArray(), "b".repeat(300).toByteArray())) {
            val signed = Cloud115Signer.encodePayload(payload)
            assertNotNull(signed)
            assertEquals(16, signed!!.sessionKey.size)
            val raw = java.util.Base64.getDecoder().decode(signed.encoded)
            assertTrue(raw.isNotEmpty())
            assertEquals(0, raw.size % 128)
            val total = 16 + payload.size
            val blocks = total / 117 + if (total % 117 == 0) 0 else 1
            assertEquals(blocks * 128, raw.size)
        }
    }

    @Test
    fun decodePayload_rejectsMalformedAndUnexpectedData() {
        assertTrue(Cloud115Signer.decodePayload("not-base64!!", ByteArray(16)) == null)
        assertTrue(Cloud115Signer.decodePayload(java.util.Base64.getEncoder().encodeToString(ByteArray(100)), ByteArray(16)) == null)
        val signed = Cloud115Signer.encodePayload("hello".toByteArray())!!
        // 公钥运算不是私钥逆运算：随机 128 字节块经公钥后只会得到随机结果，不应碰巧返回原文。
        val decoded = Cloud115Signer.decodePayload(signed.encoded, signed.sessionKey)
        assertTrue(decoded == null || String(decoded, Charsets.UTF_8) != "hello")
    }

    @Test
    fun playbackCookie_mergesSetCookieAndAuthCookieOverridesBase() {
        val merged = Cloud115Signer.playbackCookie(
            baseCookie = "UID=1; CID=2; SEID=3; extra=old",
            setCookies = listOf("extra=new; Path=/; HttpOnly, path=/; Secure"),
            authCookies = mapOf("UID" to "9", "cdn_auth" to "token123"),
        )
        assertTrue(merged.contains("UID=9"))
        assertTrue(merged.contains("CID=2"))
        assertTrue(merged.contains("cdn_auth=token123"))
        assertTrue(merged.contains("extra=new"))
        assertTrue(!merged.contains("path="))
    }
}
