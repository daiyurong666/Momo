package com.hzs.mo.data.discover

import com.hzs.mo.domain.gate.GateChallengeScripts
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

class DiscoverRound21Test {
    @Test fun huangguo_scope_matches_dx150_gateway() {
        assertEquals("public", HuangguoEdgeClient.scopeOf("GET", "/api/videos?page=1&size=30"))
        assertEquals("public", HuangguoEdgeClient.scopeOf("GET", "/api/videos?size=30&page=1"))
        assertEquals("dynamic", HuangguoEdgeClient.scopeOf("GET", "/api/videos/12"))
        assertEquals("dynamic", HuangguoEdgeClient.scopeOf("GET", "/api/search?q=x"))
        assertEquals("dynamic", HuangguoEdgeClient.scopeOf("GET", "/api/videos?sort=random&page=1"))
        assertEquals("playback", HuangguoEdgeClient.scopeOf("POST", "/api/videos/12/episodes/1/playback"))
        assertEquals("playback", HuangguoEdgeClient.scopeOf("GET", "/api/videos/12/play?ep=1"))
        assertEquals("user", HuangguoEdgeClient.scopeOf("POST", "/api/videos/12/like"))
        assertEquals("user", HuangguoEdgeClient.scopeOf("GET", "/api/users/me"))
        assertEquals("/api/dynamic/request", HuangguoEdgeClient.endpoint("dynamic"))
        assertEquals("/api/playback/request", HuangguoEdgeClient.endpoint("playback"))
    }

    @Test fun public_path_query_is_sorted() {
        assertEquals("/api/videos?page=2&size=30", HuangguoEdgeClient.sortPublicPath("/api/videos?size=30&page=2"))
        assertEquals("/api/ranks/hot", HuangguoEdgeClient.sortPublicPath("/api/ranks/hot"))
        assertEquals("/api/topics?size=100", HuangguoEdgeClient.sortPublicPath("/api/topics?size=100"))
    }

    @Test fun huangguo_cover_bytes_decrypt_to_jpeg_header() {
        val key = "f5d965df75336270".toByteArray(Charsets.UTF_8)
        val iv = "97b60394abc2fbe1".toByteArray(Charsets.UTF_8)
        val plain = ByteArray(4096) { i -> if (i == 0) 0xFF.toByte() else if (i == 1) 0xD8.toByte() else (i % 251).toByte() }
        val padded = plain + ByteArray(16 - (plain.size % 16)) { (16 - (plain.size % 16)).toByte() }
        val cipher = Cipher.getInstance("AES/CBC/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        val encrypted = cipher.doFinal(padded)
        val decoded = CoverCache.decryptHuangguoCover(encrypted)
        assertNotNull(decoded)
        assertArrayEquals(plain, decoded)
        assertNull(CoverCache.decryptHuangguoCover(ByteArray(15)))
        assertNull(CoverCache.decryptHuangguoCover(ByteArray(0)))
    }

    @Test fun clean_gate_scripts_use_real_ua_and_declarative_confirmation() {
        // 不再伪造 navigator/webdriver/时区/并发等浏览器指纹；过门依赖真实 WebView 环境与声明式确认引擎。
        assertTrue(GateChallengeScripts.CHALLENGE_INPUT_SCRIPT.contains("__momChallengeInput"))
        assertTrue(GateChallengeScripts.CONFIRMATION_SCRIPT.contains("__momConfirmation"))
        assertTrue(GateChallengeScripts.DOCUMENT_STATE_SCRIPT.contains("READY"))
        val script = GateChallengeScripts.confirmationStateScript(
            com.hzs.mo.domain.gate.GateRuleRegistry.ruleFor("adult.contents.fc2.com")!!,
            "https://adult.contents.fc2.com/",
            submitted = false,
        )
        assertTrue(script.contains("__momConfirmation.inspect"))
        assertTrue(script.contains("agecheck"))
        assertTrue(!script.contains("webdriver"))
    }
}
