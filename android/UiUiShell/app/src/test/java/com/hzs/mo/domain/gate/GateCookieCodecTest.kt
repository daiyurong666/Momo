package com.hzs.mo.domain.gate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 过门 Cookie 解析/匹配门禁夹具：按来源桶隔离、精确 Cookie 名判定、Set-Cookie 合并。 */
class GateCookieCodecTest {

    private val now = 1_800_000_000_000L

    @Test
    fun parsesSetCookieAttributesAndRejectsPublicSuffixDomain() {
        val cookie = GateCookieCodec.parseSetCookie(
            "https://adult.contents.fc2.com/article/1/",
            "wei6H=1; Domain=.fc2.com; Path=/; Max-Age=3600; Secure; HttpOnly",
            now,
        )
        assertNotNull(cookie)
        assertEquals("wei6H", cookie?.name)
        assertEquals("fc2.com", cookie?.domain)
        assertEquals("/", cookie?.path)
        assertTrue(cookie?.secure == true)
        assertTrue(cookie?.httpOnly == true)
        assertTrue((cookie?.expiresAtMs ?: 0L) > now)
        assertNull(
            GateCookieCodec.parseSetCookie(
                "https://www.example.com/",
                "sid=1; Domain=com; Path=/",
                now,
            )
        )
        val expired = GateCookieCodec.parseSetCookie(
            "https://www.example.com/",
            "sid=1; Path=/; Max-Age=0",
            now,
        )
        assertTrue(expired?.isExpired(now) == true)
    }

    @Test
    fun headerMatchesHostPathSecureAndExpiry() {
        val list = listOf(
            GateCookie("wei6H", "ok", "fc2.com", "/", now + 100_000L, secure = true),
            GateCookie("root", "1", "fc2.com", "/", now + 100_000L, secure = true),
            GateCookie("api", "1", "fc2.com", "/api", now + 100_000L, secure = true),
            GateCookie("old", "1", "fc2.com", "/", now - 1_000L, secure = true),
            GateCookie("other", "1", "jable.tv", "/", now + 100_000L, secure = true),
        )
        val articleHeader = GateCookieCodec.cookieHeaderFor("https://adult.contents.fc2.com/article/1/", list, now)
        assertTrue(articleHeader.contains("wei6H=ok"))
        assertTrue(articleHeader.contains("root=1"))
        assertFalse(articleHeader.contains("api=1"))
        assertFalse(articleHeader.contains("old=1"))
        assertFalse(articleHeader.contains("other=1"))
        val apiHeader = GateCookieCodec.cookieHeaderFor("https://fc2.com/api/list", list, now)
        assertTrue(apiHeader.contains("api=1"))
        val httpHeader = GateCookieCodec.cookieHeaderFor("http://fc2.com/", list, now)
        assertFalse(httpHeader.contains("root=1"))
    }

    @Test
    fun parsesResponseHeaderAndMergesDuplicateNamesDeterministically() {
        val parsed = GateCookieCodec.parseHeader(
            "https://ltxlib.dpdns.org/",
            "ltx_pass=abc; cf_clearance=old; ltx_pass=new",
            now,
        )
        assertEquals(3, parsed.size)
        val header = GateCookieCodec.cookieHeaderFor("https://ltxlib.dpdns.org/api/items", parsed, now)
        assertTrue(header.contains("ltx_pass=new"))
        assertTrue(header.contains("cf_clearance=old"))

        val merged = GateCookieCodec.mergeCookieHeaders("sid=1; cf=old", "cf=new; extra=2")
        assertTrue(merged.contains("sid=1"))
        assertTrue(merged.contains("cf=new"))
        assertTrue(merged.contains("extra=2"))
        assertFalse(merged.contains("cf=old"))
    }

    @Test
    fun requiredCookieNamesUseExactBoundaryMatch() {
        assertTrue(GateCookieCodec.hasAllCookies("wei6H=1; adc=2", listOf("wei6H", "adc")))
        assertTrue(GateCookieCodec.hasCookie("x_wei6H=1; adc=2", "wei6H").not())
        assertFalse(GateCookieCodec.hasAllCookies("wei6H=1", listOf("wei6H", "adc")))
        assertFalse(GateCookieCodec.hasAllCookies("", listOf("wei6H")))
        assertTrue(GateCookieCodec.hasAllCookies("", emptyList()))
    }
}