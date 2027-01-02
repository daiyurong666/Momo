package com.hzs.mo.domain.subscription

import com.hzs.mo.data.subscription.HubCookieJar
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十轮：Hub 详情内嵌视频 / 相关推荐 / Cookie 授权域白名单单测。 */
class HubRound20Test {
    @Test
    fun post_extractsEmbeddedVideosFromMediaAndVideosFields() {
        val raw = """
            {"post":{"title":"Demo Post","content":"<p>Hello</p><img src=\"https://img.example/a.jpg\">",
            "media":[{"kind":"video","url":"https://v.example/one.mp4"},{"type":"image","url":"https://img.example/b.jpg"}],
            "videos":["//v.example/two.m3u8",{"play_url":"http://v.example/three.mp4"}],
            "video_url":"https://v.example/four.mp4"}}
        """.trimIndent()
        val detail = HubValueParser.post(raw, HubItem(id = "x", title = "fallback", kind = "post"))
        assertEquals("Demo Post", detail.item.title)
        assertEquals(listOf(
            "https://v.example/one.mp4",
            "https://v.example/two.m3u8",
            "http://v.example/three.mp4",
            "https://v.example/four.mp4",
        ), detail.videos)
        assertTrue(detail.images.contains("https://img.example/b.jpg"))
        assertTrue(detail.images.contains("https://img.example/a.jpg"))
    }

    @Test
    fun related_parsesWrappedAndDirectArrays_andDedupes() {
        val wrapped = """{"related":[{"id":"r1","title":"Rel 1","cover":"https://img/r1.jpg"},{"id":"r1","title":"Dup"},{"id":"r2","title":"Rel 2"}]}"""
        val list = HubValueParser.related(wrapped)
        assertEquals(2, list.size)
        assertEquals("r1", list[0].id)
        assertEquals("Rel 2", list[1].title)
        assertEquals(1, HubValueParser.related("""[{"id":"a","title":"A"}]""").size)
        assertTrue(HubValueParser.related("not-json").isEmpty())
    }

    @Test
    fun cookieOrigins_onlyAuthorizeDeclaredHostsAndSubdomains() {
        val origins = listOf("https://site.example.com/", "https://api.other.example")
        assertEquals(listOf("site.example.com", "api.other.example"), HubCookieJar.allowedHosts(origins))
        assertTrue(HubCookieJar.isAuthorized(".example.com", origins))
        assertTrue(HubCookieJar.isAuthorized("site.example.com", origins))
        assertFalse(HubCookieJar.isAuthorized("evil.com", origins))
        assertFalse(HubCookieJar.isAuthorized("example.com.evil.com", origins))
        assertFalse(HubCookieJar.isAuthorized("", origins))
    }
}
