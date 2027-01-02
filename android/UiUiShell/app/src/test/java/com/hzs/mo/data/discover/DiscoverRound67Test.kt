package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 第六十七轮：51吃瓜（买瓜）详情/播放加载链路回归。
 * 覆盖：Cloud 优先、Cloud 返回活动页/空正文时镜像回退、全部镜像均非文章页时给出明确下架提示、
 * 首页列表 Cloud 解析、播放解析按页面路径走 Cloud。
 */
class DiscoverRound67Test {

    private val articleHtml = """
        <html><head><meta property="og:title" content="云端文章"></head><body>
        <h1>云端文章</h1>
        <meta property="og:image" content="https://img.example.com/cover.jpg">
        <div itemprop="articleBody">
          <p>云端正文第一段</p>
          <div data-video_id="291091001" data-config='{"video":{"url":"https://cdn.example.com/a.m3u8"}}'></div>
          <p>云端正文第二段</p>
        </div>
        </body></html>
    """.trimIndent()

    private val mirrorArticleHtml = """
        <html><body>
        <h1>镜像文章</h1>
        <div itemprop="articleBody"><p>镜像线路正文</p></div>
        </body></html>
    """.trimIndent()

    // 真实活动页没有 articleBody；长度必须 > 256 才会进入 Cloud 校验分支。
    private val promoHtml = "<html><body><div class=\"lottery\">" + "新年活动页".repeat(80) + "</div></body></html>"

    private val listHtml = """
        <html><body>
        <article class="post-card">
          <a href="/archives/321/"><h2 class="post-card-title">列表标题</h2><img data-src="/img/c.jpg"></a>
        </article>
        <div>""" + "列表填充".repeat(100) + """</div>
        </body></html>
    """.trimIndent()

    private fun cloudPage(html: String, home: String, finalUrl: String): JSONObject =
        JSONObject().put("ok", true).put("home", home).put("final_url", finalUrl).put("html", html)

    private fun response(body: String, finalUrl: String, status: Int = 200): DomainHttp.Response =
        DomainHttp.Response(status, body, finalUrl)

    @Test
    fun detailPrefersCloudPageAndResolvesPlayback() {
        var directCalls = 0
        var requestedPath = ""
        val source = BuyGuaSource(
            cloudEnabled = { true },
            cloudPage = { path ->
                requestedPath = path
                cloudPage(articleHtml, "https://51cg1.com", "https://51cg1.com/archives/291091/")
            },
            directFetch = { _, _, _ ->
                directCalls += 1
                throw AssertionError("Cloud 命中时不应再走本机镜像")
            },
        )
        val detail = source.detail("291091")
        assertEquals("/archives/291091/", requestedPath)
        assertEquals("云端文章", detail.title)
        assertEquals("https://51cg1.com/archives/291091/", detail.pageUrl)
        assertTrue(detail.synopsis.contains("云端正文第一段"))
        assertEquals("https://cdn.example.com/a.m3u8", detail.resources.first().url)
        assertEquals(0, directCalls)
    }

    @Test
    fun detailFallsBackToNextMirrorWhenCloudReturnsPromotionPage() {
        val attempts = ArrayList<String>()
        val source = BuyGuaSource(
            cloudEnabled = { true },
            cloudPage = { cloudPage(promoHtml, "https://51cg1.com", "https://51cg1.com/archives/291091/") },
            directFetch = { url, _, _ ->
                attempts.add(url)
                when {
                    url.startsWith("https://51cg5.com/") -> response(promoHtml, "https://51cg5.com/archives/291091/")
                    url.startsWith("https://51cg5.crodbjgy.cc/") ->
                        response(mirrorArticleHtml, "https://51cg5.crodbjgy.cc/archives/291091/")
                    else -> response("", url, 503)
                }
            },
        )
        val detail = source.detail("291091")
        assertEquals("镜像文章", detail.title)
        assertEquals("https://51cg5.crodbjgy.cc/archives/291091/", detail.pageUrl)
        assertTrue(attempts.any { it.contains("51cg5.com") })
        assertTrue(attempts.any { it.contains("crodbjgy.cc") })
    }

    @Test
    fun detailReportsDelistedArticleWhenAllLinesServePromotionPage() {
        val source = BuyGuaSource(
            cloudEnabled = { true },
            cloudPage = { cloudPage(promoHtml, "https://51cg1.com", "https://c1e6.fcmfbqghp.cc/lottery/newyear2026/index.html") },
            directFetch = { url, _, _ -> response(promoHtml, url) },
        )
        val error = runCatching { source.detail("290713") }.exceptionOrNull()
        assertTrue(error is DiscoverException)
        assertTrue(error?.message.orEmpty().contains("文章已下架或站点已跳转到活动页"))
    }

    @Test
    fun feedParsesCardsFromCloudHtml() {
        var requestedPath = ""
        val source = BuyGuaSource(
            cloudEnabled = { true },
            cloudPage = { path ->
                requestedPath = path
                cloudPage(listHtml, "https://51cg1.com", "https://51cg1.com/")
            },
            directFetch = { _, _, _ -> throw AssertionError("Cloud 命中时不应再走本机镜像") },
        )
        val feed = source.feed("home", 1, "")
        assertEquals("/", requestedPath)
        assertEquals(1, feed.items.size)
        assertEquals("321", feed.items.first().id)
        assertEquals("列表标题", feed.items.first().title)
        assertEquals("https://51cg1.com/img/c.jpg", feed.items.first().coverUrl)
        assertTrue(feed.totalLabel.contains("51cg1.com"))
    }

    @Test
    fun playbackUsesPagePathAgainstCloud() {
        var requestedPath = ""
        val source = BuyGuaSource(
            cloudEnabled = { true },
            cloudPage = { path ->
                requestedPath = path
                cloudPage(articleHtml, "https://51cg1.com", "https://51cg1.com/archives/291091/")
            },
            directFetch = { _, _, _ -> throw AssertionError("Cloud 命中时不应再走本机镜像") },
        )
        val url = source.resolvePlayback("https://51cg1.com/archives/291091/", "291091001")
        assertEquals("/archives/291091/", requestedPath)
        assertEquals("https://cdn.example.com/a.m3u8", url)
    }
}
