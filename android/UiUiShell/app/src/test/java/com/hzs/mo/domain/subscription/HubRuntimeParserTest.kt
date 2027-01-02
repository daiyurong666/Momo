package com.hzs.mo.domain.subscription

import com.hzs.mo.data.subscription.SubscriptionPackageDecoder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HubRuntimeParserTest {

    private val fallback = HubItem(id = "7", title = "旧标题", kind = "video")

    @Test fun page_parses_flat_items_pagination_and_dedupes_by_kind_uid() {
        val json = """
            {
              "items": [
                {"id": "1", "title": "视频一", "kind": "video", "cover": "https://img/1.jpg", "tags": ["A", "B"]},
                {"id": "1", "title": "重复视频"},
                {"id": "2", "title": "图文帖", "type": "post", "tags": "x,y"},
                {"id": "3", "title": "视频三", "kind": "video", "episode_count": 2}
              ],
              "pagination": {"page": 2, "total": 50, "pages": 5}
            }
        """.trimIndent()
        val page = HubValueParser.page(json, requestedPage = 1, size = 24)
        assertEquals(3, page.items.size)
        assertEquals(listOf("video:1", "post:2", "video:3"), page.items.map { it.uid })
        assertEquals("图文帖", page.items[1].title)
        assertEquals(listOf("x", "y"), page.items[1].tags)
        assertEquals(0, page.items[1].episodeCount)
        assertEquals(2, page.items[2].episodeCount)
        assertEquals(2, page.page)
        assertEquals(5, page.pages)
        assertEquals(50, page.total)
        assertTrue(page.hasMore)
    }

    @Test fun page_supports_section_arrays_and_list_alias() {
        val sections = """
            [
              {"kind": "post", "items": [{"id": "9", "title": "图文"}]},
              {"type": "video", "items": [{"id": "9", "title": "视频"}, {"id": "10", "title": "视频二"}]}
            ]
        """.trimIndent()
        val sectionPage = HubValueParser.page(sections)
        assertEquals(3, sectionPage.items.size)
        assertEquals(listOf("post:9", "video:9", "video:10"), sectionPage.items.map { it.uid })
        assertFalse(sectionPage.hasMore)

        val listPage = HubValueParser.page("""{"list":[{"id":"a","title":"A"}],"total":1}""")
        assertEquals(1, listPage.items.size)
        assertEquals("video:a", listPage.items.first().uid)
        assertEquals(1, listPage.pages)
        assertFalse(listPage.hasMore)
    }

    @Test fun page_handles_has_more_flag_and_empty_payload() {
        val json = """{"videos":[{"video_id":"88","vodName":"别名","vodPic":"https://p/1.jpg","vodClass":"剧情,悬疑"}],"has_more":true,"page":1}"""
        val page = HubValueParser.page(json)
        assertEquals(1, page.items.size)
        assertEquals("88", page.items.first().id)
        assertEquals("别名", page.items.first().title)
        assertEquals("https://p/1.jpg", page.items.first().cover)
        assertEquals(listOf("剧情", "悬疑"), page.items.first().tags)
        assertTrue(page.hasMore)
        val empty = HubValueParser.page("""{"items":[],"has_more":true}""")
        assertFalse(empty.hasMore)
        assertTrue(HubValueParser.page("not json").items.isEmpty())
        assertTrue(HubValueParser.page("[]").items.isEmpty())
    }

    @Test fun detail_merges_description_episodes_and_rating() {
        val json = """
            {
              "detail": {
                "id": "7",
                "title": "新标题",
                "description": "<p>Hello &amp; world</p>",
                "episodes": [
                  {"ep_num": 2, "title": "第二集"},
                  {"ep_num": 1, "title": "第一集"},
                  "特别篇"
                ],
                "score": "9.1",
                "publish_time": "2026-12-20"
              }
            }
        """.trimIndent()
        val detail = HubValueParser.detail(json, fallback)
        assertEquals("7", detail.item.id)
        assertEquals("新标题", detail.item.title)
        assertEquals("Hello & world", detail.description)
        assertEquals(listOf(1 to "第一集", 2 to "第二集", 3 to "特别篇"), detail.episodes)
        assertEquals("2026-12-20", detail.createdAt)
        assertEquals("9.1", detail.ratingText)
        assertEquals("video", detail.kind)
    }

    @Test fun detail_falls_back_to_episode_count_and_original_item() {
        val detail = HubValueParser.detail("""{"data":{"episode_count":3,"score":7.5}}""", fallback.copy(episodeCount = 3))
        assertEquals("7", detail.item.id)
        assertEquals("video", detail.kind)
        assertEquals("video", detail.item.kind)
        assertEquals(3, detail.item.episodeCount)
        assertEquals(listOf(1 to "", 2 to "", 3 to ""), detail.episodes)
        assertEquals("7.5", detail.ratingText)
    }

    @Test fun post_combines_html_text_and_images() {
        val json = """{"post":{"id":"88","title":"帖子","description":"<b>正文</b> &amp; 内容","images":["https://img/1.jpg","","https://img/2.jpg"]}}"""
        val detail = HubValueParser.post(json, fallback)
        assertEquals("post", detail.kind)
        assertEquals("post:88", detail.item.uid)
        assertEquals("帖子", detail.item.title)
        assertTrue(detail.episodes.isEmpty())
        assertEquals("正文 & 内容", detail.description)
        assertEquals(listOf("https://img/1.jpg", "https://img/2.jpg"), detail.images)
    }

    @Test fun post_extracts_html_images_and_protocol_relative_urls() {
        val json = """{"post":{"id":"89","title":"HTML 帖子","content":"<p>第一段</p><img src=\"https://img/a.jpg\"><img src='//cdn.example/b.jpg'><p>第二段</p>"}}"""
        val detail = HubValueParser.post(json, fallback)
        assertEquals("第一段 第二段", detail.description)
        assertEquals(listOf("https://img/a.jpg", "https://cdn.example/b.jpg"), detail.images)
        assertTrue(detail.description.contains("img") == false)
    }

    @Test fun playback_url_extracts_nested_sources_and_headers() {
        val json = """
            {"data":{"playback":{"sources":[{"url":"https://cdn.example/v.m3u8"}],
            "headers":{"X-Token":"abc","Referer":"https://ref.example"}}}}
        """.trimIndent()
        val found = HubValueParser.playbackUrl(json, "https://fallback.example")
        assertNotNull(found)
        assertEquals("https://cdn.example/v.m3u8", found!!.first)
        assertEquals("abc", found.second["X-Token"])
        assertEquals("https://ref.example", found.second["Referer"])

        val plain = HubValueParser.playbackUrl("\"https://cdn.example/a.mp4\"", "https://ref.example/page")
        assertNotNull(plain)
        assertEquals("https://cdn.example/a.mp4", plain!!.first)
        assertEquals("https://ref.example/page", plain.second["Referer"])

        val missing = HubValueParser.playbackUrl("""{"data":{"token":"x"}}""", "https://ref.example")
        assertTrue(missing == null)
    }

    @Test fun decoder_restores_hub_manifest_channels_and_code() {
        val text = """
            {
              "schemaVersion": 1,
              "manifest": {
                "id": "demo.hub",
                "name": "演示 Hub",
                "version": "2.1",
                "description": "描述",
                "author": "作者",
                "apiVersion": "2",
                "network": {"origins": ["https://api.example.com/"], "mode": "browser"},
                "capabilities": {"search": false, "posts": true},
                "catalog": {"channels": [
                  {"id": "posts", "name": "图文", "kind": "post"},
                  {"cate": "videos", "title": "视频"}
                ]}
              },
              "code": "export default { home() { return []; } }"
            }
        """.trimIndent()
        val pkg = SubscriptionPackageDecoder.decodeHub(text.toByteArray())
        assertEquals("demo.hub", pkg.id)
        assertEquals("演示 Hub", pkg.name)
        assertEquals("2.1", pkg.version)
        assertEquals("2", pkg.apiVersion)
        assertEquals("https://api.example.com", pkg.baseUrl)
        assertEquals("browser", pkg.networkMode)
        assertEquals(listOf("https://api.example.com/"), pkg.origins)
        assertEquals(2, pkg.channels.size)
        assertEquals(HubChannel("posts", "图文", "post"), pkg.channels[0])
        assertEquals(HubChannel("videos", "视频", "video"), pkg.channels[1])
        assertFalse(pkg.supportsSearch)
        assertTrue(pkg.supportsPosts)
        assertFalse(pkg.isPostFirstSource)
        assertTrue(pkg.code.contains("home()"))
    }

    @Test fun decoder_marks_post_first_and_rejects_invalid_hub() {
        val text = """
            {"manifest":{"id":"p","name":"","version":"","catalog":{"channels":[{"id":"a","kind":"post"}]}},"code":"x"}
        """.trimIndent()
        val pkg = SubscriptionPackageDecoder.decodeHub(text.toByteArray())
        assertEquals("未命名 Hub 订阅", pkg.name)
        assertEquals("1.0", pkg.version)
        assertTrue(pkg.isPostFirstSource)
        assertTrue(pkg.supportsSearch)
        var failed = false
        try { SubscriptionPackageDecoder.decodeHub("{}".toByteArray()) } catch (e: IllegalArgumentException) { failed = e.message!!.contains("manifest") }
        assertTrue(failed)
    }

    @Test fun decoder_restores_box_collection_and_single_js() {
        val collection = """{"version":1,"name":"WeBox 合集","sources":[
            {"name":"源一","url":"https://one.example/a.js","type":"js"},
            {"name":"坏地址","url":"ftp://bad/x.js","type":"js"},
            {"name":"源二","url":"https://two.example/b.js"}
        ]}"""
        val decoded = SubscriptionPackageDecoder.decodeBox(collection.toByteArray(), "box.json")
        assertTrue(decoded is DecodedBoxPackage.Collection)
        val col = decoded as DecodedBoxPackage.Collection
        assertEquals("WeBox 合集", col.name)
        assertEquals(2, col.sources.size)
        assertEquals("源一", col.sources[0].name)
        assertEquals("js", col.sources[1].type)

        val js = """WeBox.define({ id: 'demo-box', title: '演示 BOX 源', version: '1.0' })"""
        val single = SubscriptionPackageDecoder.decodeBox(js.toByteArray(), "demo.js")
        assertTrue(single is DecodedBoxPackage.SingleSource)
        val src = single as DecodedBoxPackage.SingleSource
        assertEquals("demo-box", src.moduleId)
        assertEquals("演示 BOX 源", src.title)
        assertTrue(src.code.contains("WeBox.define"))
    }
}