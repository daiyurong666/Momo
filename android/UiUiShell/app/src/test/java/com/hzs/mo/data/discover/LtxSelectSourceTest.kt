package com.hzs.mo.data.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** LTX精选（iOS MOMLTXSelect 等价）数据源契约测试：五榜顺序、详情 HTML 解析、磁力 / ed2k 解析。 */
class LtxSelectSourceTest {

    @Test
    fun fiveCategoriesMatchIosOrderAndTitles() {
        assertEquals(
            listOf("recent", "rated", "daily", "weekly", "sales"),
            LtxSelectSource.Category.entries.map { it.id },
        )
        assertEquals(
            listOf("最近加入", "评分最高", "日热度榜", "周热度榜", "销量榜"),
            LtxSelectSource.Category.entries.map { it.title },
        )
        assertEquals(LtxSelectSource.Category.Recent, LtxSelectSource.Category.fromId("recent"))
        assertEquals(LtxSelectSource.Category.Sales, LtxSelectSource.Category.fromId("sales"))
        assertEquals(LtxSelectSource.Category.Recent, LtxSelectSource.Category.fromId("unknown"))
        assertEquals("/zones/ltx?sort=rated", LtxSelectSource.Category.Rated.pagePath)
        assertEquals("/rankings/daily", LtxSelectSource.Category.Daily.pagePath)
        assertEquals("/rankings/dmm", LtxSelectSource.Category.Sales.pagePath)
    }

    @Test
    fun workDetailHtmlParsesCodeTitleFactsAndStills() {
        val html = """
            <html><body>
            <header class="catalogue-heading">
              <h1><strong>SNOS-334</strong><span>真夏のプールサイド &amp; 彼女</span></h1>
            </header>
            <section class="detail-facts">
              <dl><dt>番号</dt><dd>SNOS-334</dd><dt>出演者</dt><dd>水川スミレ 天月あず</dd><dt>类别</dt><dd>水着 痴女</dd></dl>
            </section>
            <section class="work-stills">
              <a href="https://cdn.example.test/still1.jpg"><img src="https://cdn.example.test/still1.jpg"></a>
              <a href="https://cdn.example.test/still2.jpg"><img src="https://cdn.example.test/still2.jpg"></a>
            </section>
            </body></html>
        """.trimIndent()
        val detail = JavcosmosSource.parseWorkDetail(html, "123456")
        assertEquals("SNOS-334", detail.code)
        assertTrue(detail.title.contains("真夏のプールサイド & 彼女"))
        assertTrue(detail.actresses.contains("水川スミレ"))
        assertTrue(detail.genres.contains("痴女"))
        assertTrue(detail.stills.any { it.contains("still1.jpg") })
        assertEquals("&", JavcosmosSource.decodeEntities("&amp;"))
    }

    @Test
    fun magnetsJsonPrefersOwnerLtxThenItems() {
        val json = """
            {
              "state": "ready",
              "owner": {"magnet": "magnet:?xt=urn:btih:OWNER1", "size": "6.2GB", "date": "2026-12-20"},
              "items": [
                {"magnet": "magnet:?xt=urn:btih:ITEM2", "provider": "sukebei", "title": "SNOS-334 LTX 4K", "size": "8.1GB", "is_ltx": true},
                {"ed2k": "ed2k://|file|SNOS-334.mp4|123|ABC|/", "provider": "ed2k", "title": "SNOS-334", "size": "4.4GB"}
              ],
              "total": 3
            }
        """.trimIndent()
        val magnets = JavcosmosSource.parseMagnets(json.toByteArray(), "123456", "SNOS-334")
        assertEquals(3, magnets.resources.size)
        assertEquals("magnet", magnets.resources[0].kind)
        assertTrue(magnets.resources[0].isLtx)
        assertEquals("6.2GB", magnets.resources[0].sizeText)
        assertEquals("8.1GB", magnets.resources[1].sizeText)
        assertTrue(magnets.resources[1].isLtx)
        assertEquals("ed2k", magnets.resources[2].kind)
    }
}
