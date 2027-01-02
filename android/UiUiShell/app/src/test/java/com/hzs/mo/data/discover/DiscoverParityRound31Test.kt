package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverContentBlock
import com.hzs.mo.domain.discover.DiscoverDetail
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第三十一轮：黄果榜单分类 / 线路面板纯逻辑，以及买瓜正文块解析与详情默认字段夹具。 */
class DiscoverParityRound31Test {

    @Test
    fun huangguoCategoriesIncludeThreeRankingEntries() {
        val categories = HuangguoSource().categories()
        val ids = categories.map { it.id }
        assertEquals(listOf("original", "recommend", "latest", "ai-duanju", "ai-manju", "all", "rank_hot", "rank_recommend", "rank_potential"), ids)
        assertEquals("热播榜", categories.first { it.id == "rank_hot" }.label)
        assertEquals("推荐榜", categories.first { it.id == "rank_recommend" }.label)
        assertEquals("潜力榜", categories.first { it.id == "rank_potential" }.label)
    }

    @Test
    fun huangguoLinePreferencesPersistInMemoryAndReset() {
        val source = HuangguoSource()
        assertEquals(HuangguoSource.DEFAULT_LINE, source.activeLine())
        assertFalse(source.setCustomLine("ftp://bad.example.com"))
        assertTrue(source.setCustomLine("https://custom.example.com/"))
        assertEquals("https://custom.example.com", source.activeLine())
        val lines = source.lines()
        assertEquals("https://custom.example.com", lines.first())
        assertTrue(lines.contains(HuangguoSource.DEFAULT_LINE))
        source.resetAutomaticLine()
        assertEquals(HuangguoSource.DEFAULT_LINE, source.activeLine())
        source.removeLines(listOf(HuangguoSource.STATIC_MIRRORS.first()))
        assertFalse(source.lines().contains(HuangguoSource.STATIC_MIRRORS.first()))
    }

    @Test
    fun huangguoKeywordLinesFromPublishJsFixture() {
        val literals = """
            const lineA = ['https://mirror-a.example.com/', 'https://mirror-b.example.com'];
            createFieldElem({title:'永久高速线路', items: lineA});
        """.trimIndent()
        assertEquals(
            listOf("https://mirror-a.example.com", "https://mirror-b.example.com"),
            HuangguoSource().keywordLinesFromPublishJS(literals),
        )
        val generated = """
            var newestLines = [];
            var subdomains = ['s1', 's2'];
            var urls = ['d1.example.com', 'd2.example.com'];
            function getRandomSubdomain() { return subdomains[0]; }
            createFieldElem({title:'最新地址', items: newestLines});
        """.trimIndent()
        val lines = HuangguoSource().keywordLinesFromPublishJS(generated)
        assertEquals(4, lines.size)
        assertTrue(lines.contains("https://s1.d1.example.com"))
        assertTrue(lines.contains("https://s2.d2.example.com"))
        // 标题不含关键词或域名非法的条目必须跳过。
        val ignored = """
            const bad = ['https://not-a-domain', 'http://plain.example.com', 'https://ok.example.com'];
            createFieldElem({title:'其他栏目', items: bad});
        """.trimIndent()
        assertTrue(HuangguoSource().keywordLinesFromPublishJS(ignored).isEmpty())
        val filtered = """
            const good = ['https://not-a-domain', 'http://plain.example.com', 'https://ok.example.com/'];
            createFieldElem({title:'最新地址', items: good});
        """.trimIndent()
        assertEquals(listOf("https://ok.example.com"), HuangguoSource().keywordLinesFromPublishJS(filtered))
    }

    @Test
    fun huangguoPublishMirrorsStaticFallbackCountMatchesUpstream() {
        assertEquals(14, HuangguoSource.STATIC_MIRRORS.size)
        assertEquals("https://huangguoai.com", HuangguoSource.DEFAULT_LINE)
        assertEquals(listOf("https://huangguoai.pages.dev/", "https://huang-guo.pages.dev/"), HuangguoSource.PUBLISH_PAGES)
        assertTrue(HuangguoSource().lines().size >= 15)
    }

    @Test
    fun buyGuaArticleBlocksOrderTextImageAndVideoFiltered() {
        val html = """
            <div itemprop="articleBody">
              <p>第一段正文内容</p>
              <img src="https://img.example.com/a.jpg" alt="配图一">
              <div data-video_id="12345" data-video_title="原站视频"></div>
              <p>第二段正文内容</p>
              <img src="/usr/themes/x/logo.png" alt="站点图标">
            </div>
            <div class="content-tabs">广告标签页</div>
            <div class="post-actions">尾部操作</div>
        """.trimIndent()
        val blocks = BuyGuaSource().parseBlocks(html)
        assertEquals(listOf("text", "image", "video", "text"), blocks.map { it.kind })
        assertEquals("第一段正文内容", blocks[0].value)
        assertEquals("https://img.example.com/a.jpg", blocks[1].value)
        assertEquals("配图一", blocks[1].alt)
        assertEquals("12345", blocks[2].value)
        assertEquals("原站视频", blocks[2].alt)
        assertEquals("第二段正文内容", blocks[3].value)
        // 主题/插件目录图片必须被过滤，content-tabs 之后的页尾广告不进入正文块。
        assertTrue(blocks.none { it.value.contains("/usr/themes/") || it.value.contains("广告") })
        // 仅命中尾部标记之后的文本不得泄漏进正文；验证前文完整保序。
        assertEquals("第二段正文内容", blocks[3].value)
    }

    @Test
    fun discoverDetailCarriesTagsDateAndBlocks() {
        val detail = DiscoverDetail(
            id = "1",
            moduleId = "buygua",
            title = "标题",
            dateText = "2026年12月28日",
            tags = listOf("标签一", "标签二"),
            blocks = listOf(DiscoverContentBlock("text", "正文"), DiscoverContentBlock("image", "https://img/x.jpg", "图")),
        )
        assertEquals("2026年12月28日", detail.dateText)
        assertEquals(2, detail.tags.size)
        assertEquals(2, detail.blocks.size)
        assertEquals("image", detail.blocks[1].kind)
        assertEquals("图", detail.blocks[1].alt)
        // 旧调用方不传新字段仍保持默认空值，保证兼容。
        val legacy = DiscoverDetail(id = "2", moduleId = "huangguo", title = "旧")
        assertTrue(legacy.tags.isEmpty())
        assertTrue(legacy.blocks.isEmpty())
        assertEquals("", legacy.dateText)
    }
}
