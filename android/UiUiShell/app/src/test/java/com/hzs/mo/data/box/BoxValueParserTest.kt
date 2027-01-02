package com.hzs.mo.data.box

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 对齐 MOMBox/BOXData.swift 的 BOXValueParser 解析测试。 */
class BoxValueParserTest {

    @Test
    fun page_parsesItemsAndNextCursor() {
        val raw = JSONObject(
            """{"items":[
              {"id":"v1","title":"示例一","poster":"https://img/a.jpg","subtitle":"演示","kind":"movie","rating":{"value":9.1,"label":"高分"}},
              {"contentId":"v2","name":"示例二","kind":"series"}
            ],"nextCursor":"cursor-2"}"""
        )
        val page = BoxValueParser.page(raw)
        assertEquals(2, page.items.size)
        assertEquals("v1", page.items[0].id)
        assertEquals("示例一", page.items[0].title)
        assertEquals("https://img/a.jpg", page.items[0].poster)
        assertEquals("9.1 高分", page.items[0].ratingText)
        assertEquals("v2", page.items[1].id)
        assertEquals("series", page.items[1].kind)
        assertEquals("cursor-2", page.nextCursor)
    }

    @Test
    fun page_supportsDataNestedAndListFallbacks() {
        val nested = JSONObject("""{"data":{"items":[{"vid":"a1","vod_name":"A"}]},"cursor":"next-1"}""")
        val page = BoxValueParser.page(nested)
        assertEquals(1, page.items.size)
        assertEquals("A", page.items[0].title)
        assertEquals("next-1", page.nextCursor)

        val list = JSONObject("""{"list":[{"id":"b1","title":"B"}]}""")
        assertEquals("b1", BoxValueParser.page(list).items.single().id)
    }

    @Test
    fun detail_parsesGroupsAndEpisodeIds() {
        val raw = JSONObject(
            """{"id":"v1","title":"剧集","kind":"series","summary":"简介文本",
              "groups":[{"id":"g1","name":"线路一","episodes":[
                {"id":"e1","name":"第 1 集"},
                {"episodeId":"e2","title":"第 2 集","subtitle":"HD"}
              ]}]}"""
        )
        val detail = BoxValueParser.detail(raw, BoxCatalogItem(id = "v1", title = "fallback"))
        assertEquals("v1", detail.item.id)
        assertEquals("简介文本", detail.summary)
        assertEquals(2, detail.episodes.size)
        assertEquals("g1", detail.episodes[0].groupId)
        assertEquals("线路一", detail.episodes[0].groupName)
        assertEquals("e2", detail.episodes[1].id)
        assertEquals("第 2 集", detail.episodes[1].name)
        assertEquals("HD", detail.episodes[1].subtitle)
    }

    @Test
    fun detail_fallsBackToTopLevelEpisodes() {
        val raw = JSONObject("""{"id":"m1","title":"电影","kind":"movie","episodes":[{"id":"full","name":"正片"}]}""")
        val detail = BoxValueParser.detail(raw, BoxCatalogItem(id = "m1", title = "电影"))
        assertEquals("默认", detail.episodes.single().groupName)
        assertEquals("default", detail.episodes.single().groupId)
        assertEquals("正片", detail.episodes.single().name)
    }

    @Test
    fun playbackSources_parsesUrlManifestHeadersMetadata() {
        val raw = JSONObject(
            """{"sources":[
              {"id":"s1","name":"线路一","url":"https://cdn/a.m3u8","mime":"application/vnd.apple.mpegurl",
               "headers":{"Referer":"https://example.com/","User-Agent":"UA"},"downloadable":false,"summary":"HLS"},
              {"id":"s2","name":"线路二","manifest":"#EXTM3U\n#EXT-X-VERSION:3","baseUrl":"https://cdn/b/","mime":"audio/mpegurl"}
            ]}"""
        )
        val sources = BoxValueParser.playbackSources(raw)
        assertEquals(2, sources.size)
        val first = sources[0]
        assertEquals("s1", first.id)
        assertEquals("线路一", first.name)
        assertTrue(first.isHls)
        assertEquals("https://example.com/", first.headers["Referer"])
        assertFalse(first.downloadable)
        assertEquals("HLS", first.summary)
        val second = sources[1]
        assertTrue(second.isHls)
        assertEquals("#EXTM3U\n#EXT-X-VERSION:3", second.manifest)
        assertEquals("https://cdn/b/", second.baseUrl)

        val direct = BoxValueParser.playbackSourcesFromArray(JSONArray("""[{"sourceId":"x","title":"直链","url":"https://cdn/c.mp4"}]"""))
        assertEquals("x", direct.single().id)
        assertEquals("直链", direct.single().name)
        assertFalse(direct.single().isHls)
    }

    @Test
    fun manifest_fromWeBoxMetadata() {
        val meta = JSONObject(
            """{"id":"demo-box","title":"演示 BOX 源","name":"演示 BOX 源","version":"1.0.0",
              "nativeApi":"1.0","sourceCategory":"js","requires":["html","crypto"],
              "icon":"https://example.com/i.png","allowHttp":false,"supportsLogin":true,"search":{"id":"native-search"}}"""
        )
        val manifest = BoxModuleManifest.fromMetadata(meta, "fallback")
        assertEquals("demo-box", manifest.id)
        assertEquals("演示 BOX 源", manifest.title)
        assertEquals("1.0.0", manifest.version)
        assertEquals("1.0", manifest.apiVersion)
        assertEquals(listOf("html", "crypto"), manifest.requires)
        assertFalse(manifest.allowHttp)
        assertTrue(manifest.supportsLogin)
        assertTrue(manifest.hasSearch)

        val fallback = BoxModuleManifest.fromMetadata(JSONObject("{}"), "m1")
        assertEquals("m1", fallback.id)
        assertEquals("m1", fallback.title)
        assertEquals("1.0", fallback.apiVersion)
    }
}