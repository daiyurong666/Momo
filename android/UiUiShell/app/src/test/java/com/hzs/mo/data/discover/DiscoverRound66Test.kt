package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverContentBlock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 第六十六轮：51吃瓜（买瓜）正文原站超链接可点击跳转、广告/非 http 锚点不误生成链接块，
 * 且分类只保留「最新 / 每日大赛 / 热门大瓜」。
 */
class DiscoverRound66Test {

    @Test
    fun buyGuaAnchorLinksBecomeClickableBlocksAndAdsIgnored() {
        val html = """
            <div itemprop="articleBody">
              <p>前言段落</p>
              <p><a href="/archives/282935/?from=body&amp;tab=1" target="_blank" class="btn btn-primary">👉点我查看详情帖 测试标题</a></p>
              <p><a href="https://dl.example.com/file?id=9&amp;part=2">点击下载 测试视频</a></p>
              <a class="btn-app" href="https://ad.example.com/promo">广告按钮不应进入正文</a>
              <p><a href="/archives/282935/"><img src="https://img.example.com/cover.jpg" alt="封面"></a></p>
              <p>尾段正文</p>
            </div>
        """.trimIndent()
        val blocks = BuyGuaSource().parseBlocks(html, "https://51cg5.icdswoedt.cc")
        assertEquals(listOf("text", "link", "link", "image", "text"), blocks.map { it.kind })
        assertEquals("前言段落", blocks[0].value)
        assertEquals("👉点我查看详情帖 测试标题", blocks[1].value)
        assertEquals("https://51cg5.icdswoedt.cc/archives/282935/?from=body&tab=1", blocks[1].url)
        assertEquals("点击下载 测试视频", blocks[2].value)
        assertEquals("https://dl.example.com/file?id=9&part=2", blocks[2].url)
        assertEquals("https://img.example.com/cover.jpg", blocks[3].value)
        assertEquals("封面", blocks[3].alt)
        assertEquals("尾段正文", blocks[4].value)
        assertTrue(blocks.none { it.value.contains("广告按钮") || it.url.contains("ad.example.com") })
        assertTrue(blocks.filter { it.kind == "link" }.all { it.url.startsWith("https://") })
    }

    @Test
    fun buyGuaNonHttpAnchorFallsBackToPlainText() {
        val html = """
            <div itemprop="articleBody">
              <p><a href="javascript:void(0)">不是可跳转链接</a></p>
              <p><a href="/archives/1/">相对地址也必须是 http(s)</a></p>
            </div>
        """.trimIndent()
        val blocks = BuyGuaSource().parseBlocks(html, "https://51cg5.icdswoedt.cc")
        assertEquals(listOf("text", "link"), blocks.map { it.kind })
        assertEquals("不是可跳转链接", blocks[0].value)
        assertEquals("", blocks[0].url)
        assertEquals("相对地址也必须是 http(s)", blocks[1].value)
        assertEquals("https://51cg5.icdswoedt.cc/archives/1/", blocks[1].url)
    }

    @Test
    fun discoverContentBlockCarriesLinkUrlWithLegacyDefaults() {
        val legacy = DiscoverContentBlock("text", "旧正文")
        assertEquals("", legacy.url)
        val link = DiscoverContentBlock("link", "点我查看详情帖", url = "https://51cg5.icdswoedt.cc/archives/1/")
        assertEquals("link", link.kind)
        assertEquals("", link.alt)
        assertEquals("https://51cg5.icdswoedt.cc/archives/1/", link.url)
    }

    @Test
    fun buyGuaCategoriesKeepOnlyLatestDailyHot() {
        val categories = BuyGuaSource().categories()
        assertEquals(listOf("home", "mrds", "rdsj"), categories.map { it.id })
        assertEquals(listOf("最新", "每日大赛", "热门大瓜"), categories.map { it.label })
    }
}
