package com.hzs.mo.data.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DiscoverSourceParsersTest {

    @Test fun html_text_decodes_entities_strips_tags_and_reads_attrs() {
        assertEquals("A & B < C > D \" ' … — –", HtmlText.decode("A &amp; B &lt; C &gt; D &quot; &apos; &hellip; &mdash; &ndash;"))
        assertEquals("中😀", HtmlText.decode("&#x4E2D;&#128512;"))
        assertEquals("标题 内容", HtmlText.plain("<h1>标题</h1>\n<div>内容</div>"))
        val tag = """<div class="post-card-image" x-bg-loader-url="/img/a.jpg" data-a='q'></div>"""
        assertEquals("/img/a.jpg", HtmlText.attr(tag, "x-bg-loader-url"))
        assertEquals("post-card-image", HtmlText.attr(tag, "class"))
    }

    @Test fun html_text_absolute_and_regex_helpers() {
        assertEquals("https://site.example/a/b.jpg", HtmlText.absolute("https://site.example/list/", "/a/b.jpg"))
        assertEquals("https://cdn.example/x.jpg", HtmlText.absolute("https://site.example", "https://cdn.example/x.jpg"))
        assertEquals("https://cdn.example/x.jpg", HtmlText.absolute("https://site.example", "//cdn.example/x.jpg"))
        assertEquals("https://site.example/list/page", HtmlText.absolute("https://site.example/list/", "page"))
        assertEquals("abc", HtmlText.firstGroup("xx<id>abc</id>yy", "<id>([\\s\\S]*?)</id>"))
        assertEquals(listOf("1", "2", "3"), HtmlText.allGroups("a1 b2 c3", "([0-9])"))
    }

    @Test fun javranking_cards_parse_titles_codes_covers_and_skip_commercials() {
        val html = """
            <article class="video-card spot-b-commercial" data-video-card>
              <a href="/zh-hans/videos/999/"><h3>广告</h3></a>
            </article>
            <article class="video-card" data-video-card>
              <a class="video-card__cover" href="/zh-hans/videos/12345/demo-title/" aria-label="示例">
                <img src="https://img.example/12345.jpg" alt="封面">
              </a>
              <div data-video-card-title>演示 &amp; 标题</div>
              <span data-video-card-code>SNOS-334</span>
              <strong data-video-card-score-value>4.8</strong>
              <span class="video-card__badge">HD</span>
            </article>
            <article class="video-card" data-video-card>
              <a class="video-card__cover" href="/zh-hans/videos/22222/second/" aria-label="第二条">
                <img src="https://img.example/22222.jpg">
              </a>
              <h3>第二条标题</h3>
              <span data-video-card-code>ABC-001</span>
            </article>
        """.trimIndent()
        val items = JavRankingSource().parseCards(html)
        assertEquals(2, items.size)
        val first = items[0]
        assertEquals("12345", first.id)
        assertEquals("演示 & 标题", first.title)
        assertEquals("https://img.example/12345.jpg", first.coverUrl)
        assertEquals("SNOS-334 · 评分 4.8", first.subtitle)
        assertEquals("HD", first.badge)
        assertEquals("https://javranking.cc/zh-hans/videos/12345/demo-title/", first.url)
        assertTrue(first.tags.contains("SNOS-334"))
        assertTrue(first.tags.contains("评分 4.8"))
        val second = items[1]
        assertEquals("第二条标题", second.title)
        assertEquals("ABC-001", second.subtitle)
        assertEquals("https://javranking.cc/zh-hans/videos/22222/second/", second.url)
    }

    @Test fun buygua_cards_parse_archives_cover_and_skip_ads() {
        val html = """
            <article class="post-card ad-item">
              <a href="/archives/99999/"><h2 class="post-card-title">广告</h2></a>
            </article>
            <article class="post-card">
              <a href="https://51cg5.com/archives/12345/">
                <h2 class="post-card-title">标题 &amp; 测试</h2>
                <div class="post-card-image" x-bg-loader-url="/img/cover.jpg"></div>
                <time datetime="2026-12-25T10:00:00+08:00">昨天</time>
              </a>
            </article>
            <article class="post-card">
              <a href="/archives/54321/"><h2>第二条</h2><img data-src="/img/b.png"></a>
            </article>
        """.trimIndent()
        val items = BuyGuaSource().parseCards(html)
        assertEquals(2, items.size)
        val first = items[0]
        assertEquals("12345", first.id)
        assertEquals("标题 & 测试", first.title)
        assertEquals("https://51cg5.com/img/cover.jpg", first.coverUrl)
        assertEquals("第 12345 号 · 2026年12月25日", first.subtitle)
        assertEquals("图文", first.badge)
        assertEquals("https://51cg5.com/archives/12345/", first.url)
        val second = items[1]
        assertEquals("54321", second.id)
        assertEquals("第二条", second.title)
        assertEquals("https://51cg5.com/img/b.png", second.coverUrl)
    }
}