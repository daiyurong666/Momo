package com.hzs.mo.domain.discover

import com.hzs.mo.data.discover.JavRankingSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十轮：JAV 首页 script#discovery-pool / 榜单入口 / 女优榜 / 分区卡片解析单测。 */
class JavHomeParserTest {
    private val html = """
        <html><body><main>
        <script id="discovery-pool" type="application/json">[{"videoId":"p1","title":"Pool One","code":"IPX-001","coverUrl":"/img/p1.jpg","score":4.8},{"videoId":"p2","title":"Pool Two","code":"IPX-002","coverUrl":"https://img.example/p2.jpg","score":4.6}]</script>
        <section class="content-section home-browse-rankings">
          <h2>浏览排行榜</h2>
          <article class="ranking-card"><a href="/rankings/weekly" title="周榜"><img src="/img/rank.jpg" alt="周榜"><span class="ranking-card__badge">HOT</span></a></article>
        </section>
        <section class="content-section home-most-awarded-actors">
          <h2>女优战力榜</h2>
          <div class="awarded-actor-section"><h2><a href="/actors/a1">三上悠亚</a></h2>
            <div class="ranking-stats__item ranking-stats__item--score">评分<strong>9.9</strong></div>
            <span data-actor-specs-value>T165 B90</span>
            <article class="video-card"><a href="/videos/101/a1"><img src="/img/a1.jpg" aria-label="IPX-101: 作品A1"></a><span data-video-card-title>作品A1</span></article>
            <article class="video-card"><a href="/videos/102/a2"><img src="/img/a2.jpg" aria-label="IPX-102: 作品A2"></a><span data-video-card-title>作品A2</span></article>
          </div>
        </section>
        <section class="content-section">
          <h2>本周热门</h2><a class="section-heading__action" href="/categories/weekly">更多</a>
          <article class="video-card"><a href="/videos/201/s1"><img src="/img/s1.jpg" aria-label="ABP-201: Section One"></a><span data-video-card-title>Section One</span></article>
          <article class="video-card"><a href="/videos/202/s2"><img src="/img/s2.jpg" aria-label="ABP-202: Section Two"></a><span data-video-card-title>Section Two</span></article>
        </section>
        </main></body></html>
    """.trimIndent()

    @Test
    fun parseHomeHtml_extractsPoolRankingsActorsAndSections() {
        val home = JavRankingSource().parseHomeHtml(html, 42L)
        assertEquals(2, home.discoveryPool.size)
        assertEquals("p1", home.discoveryPool[0].id)
        assertEquals("https://javranking.cc/img/p1.jpg", home.discoveryPool[0].coverUrl)
        assertEquals(1, home.rankingLinks.size)
        assertEquals("周榜", home.rankingLinks[0].title)
        assertEquals("https://javranking.cc/rankings/weekly", home.rankingLinks[0].url)
        assertEquals(1, home.actorPreviews.size)
        assertEquals("三上悠亚", home.actorPreviews[0].name)
        assertEquals("9.9", home.actorPreviews[0].score)
        assertTrue(home.actorPreviews[0].videos.size in 1..4)
        val section = home.sections.firstOrNull { it.title.contains("本周热门") } ?: error("missing section")
        assertFalse(section.isRandom)
        assertEquals(2, section.videos.size)
        assertEquals("Section One", section.videos[0].title)
        assertEquals("https://javranking.cc/categories/weekly", section.moreUrl)
    }

    @Test
    fun parseHomeHtml_handlesEmptyAndMalformedPool() {
        val home = JavRankingSource().parseHomeHtml("<html><body>nothing</body></html>", 0L)
        assertTrue(home.sections.isEmpty())
        assertTrue(home.rankingLinks.isEmpty())
        assertTrue(home.actorPreviews.isEmpty())
        assertTrue(home.discoveryPool.isEmpty())
    }
}
