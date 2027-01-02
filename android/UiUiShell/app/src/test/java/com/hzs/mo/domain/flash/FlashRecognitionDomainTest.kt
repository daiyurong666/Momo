package com.hzs.mo.domain.flash

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0.12.1 识图搜索纯领域逻辑单测：avscan 解析、JAV 全站索引、LTX 内置目录。 */
class FlashAVScanParserTest {

    @Test
    fun parse_mapsDirectResultsFramesRelativeThumbsAndTimestamps() {
        val json = """
            {
              "results": [
                {
                  "video_code": " JUR-748 ",
                  "best_similarity": "92.5",
                  "frames": [
                    {"image_name": "JUR-748_01-05-38.jpg", "similarity": 92.5, "thumb": "/frames/a.jpg"},
                    {"image_name": "JUR-748_01-05-38.jpg", "similarity": 92.5, "thumb": "/frames/a.jpg"},
                    {"image_name": "JUR-748_01-06-00.jpg", "similarity": 80, "thumb": "frames/b.jpg"}
                  ]
                },
                {"video_code": "JUR-748", "frames": []},
                {"video_code": "ABP-001", "frames": [{"image_name": "ABP-001_00-01-02.jpg", "similarity": 55, "thumb": "https://cdn.example/x.jpg"}]}
              ]
            }
        """.trimIndent()

        val results = FlashAVScanParser.parse(json)

        assertEquals(2, results.size)
        val first = results[0]
        assertEquals("JUR-748", first.videoCode)
        assertEquals(92.5, first.bestSimilarity, 0.001)
        assertEquals(2, first.frames.size)
        assertEquals("https://www.avscan.cc/frames/a.jpg", first.frames[0].thumbUrl)
        assertEquals("01:05:38", first.frames[0].timestampText)
        assertEquals("https://www.avscan.cc/frames/b.jpg", first.frames[1].thumbUrl)
        assertEquals("01:06:00", first.frames[1].timestampText)

        val second = results[1]
        assertEquals("ABP-001", second.videoCode)
        assertEquals(55.0, second.bestSimilarity, 0.001)
        assertEquals("00:01:02", second.frames.single().timestampText)
    }

    @Test
    fun parse_supportsNestedDataResultsAndEmptyForInvalidJson() {
        val nested = """{"data":{"results":[{"code":"SSIS-001","best_similarity":88,"frames":[]}]}}"""
        assertEquals("SSIS-001", FlashAVScanParser.parse(nested).single().videoCode)
        assertEquals(88.0, FlashAVScanParser.parse(nested).single().bestSimilarity, 0.001)
        assertTrue(FlashAVScanParser.parse("not-json").isEmpty())
        assertTrue(FlashAVScanParser.parse("[]").isEmpty())
    }

    @Test
    fun normalizeError_matchesSwiftText() {
        assertEquals("识图请求过于频繁（HTTP 429），请稍后重试", FlashAVScanParser.normalizeError(429, "slow down"))
        assertEquals("服务维护中", FlashAVScanParser.normalizeError(503, "服务维护中"))
        assertEquals("avscan 识图服务返回 HTTP 500", FlashAVScanParser.normalizeError(500, ""))
        assertEquals("", FlashAVScanParser.normalizeError(200, ""))
        assertEquals("维护中", FlashAVScanParser.errorDetail("""{"detail":" 维护中 "}"""))
    }

    @Test
    fun timestampText_requiresUnderscoreTimestampSuffix() {
        assertEquals("01:02:03", FlashAVScanParser.timestampText("dir/ABC-123_01-02-03.jpg"))
        assertEquals("", FlashAVScanParser.timestampText("ABC-123.jpg"))
        assertEquals("", FlashAVScanParser.timestampText("ABC-123_foo-bar.jpg"))
    }
}

class JavSearchIndexTest {

    private val sampleIndex = """
        {
          "schemaVersion": 3,
          "cols": ["id","code","title","score","cover","date","actors","maker","directors"],
          "entities": [
            {"kind":"actor","name":"三上悠亚","slug":"actor-aaa","aliases":["三上"]},
            {"kind":"maker","name":"S1 NO.1 STYLE","slug":"maker-s1","aliases":[]},
            {"kind":"director","name":"导演甲","slug":"director-1","aliases":[]}
          ],
          "videos": [
            [1,"SSNI-001","特别篇 标题",100,"https://img.example/1.jpg","2024-01-01",[["actor-aaa","三上悠亚",1],["actor-m","男优甲",0]],1,[]],
            [2,"SSNI-002","普通标题",200,1,"2023-01-01",[["actor-aaa","三上悠亚",1]],1,[2]],
            [3,"ABP-123","另一部特别篇",50,null,"2022-01-01",[],0,[]],
            [4,"SSNI-003","高热度条目",300,"//img.example/4.jpg","2024-02-02",[],1,[]],
            [5,"SSNI-003","重复番号",50,"https://img.example/dup.jpg","",[],1,[]]
          ]
        }
    """.trimIndent()

    @Test
    fun search_exactCodeWinsAndCoverFallsBackForNumericFlagAndNull() {
        val exact = JavSearchIndex.search(sampleIndex, "ssni 001")
        // 查询 "ssni 001" 归一化为 "ssni001"，与 "SSNI-001" 相等 → tier 3。
        assertEquals(listOf("SSNI-001"), exact.items.map { it.code })

        val broad = JavSearchIndex.search(sampleIndex, "SSNI")
        // tier2：SSNI-001(100)、SSNI-003(300，重复码取第一条 score 300)、SSNI-002(200)；按分数降序且去重。
        assertEquals(listOf("SSNI-003", "SSNI-002", "SSNI-001"), broad.items.map { it.code })
        val s2 = broad.items.first { it.code == "SSNI-002" }
        assertEquals("https://static.javranking.cc/video/cover/2.webp", s2.coverUrl)
        assertEquals("S1 NO.1 STYLE", s2.maker)
        assertEquals(listOf("三上悠亚"), s2.actors)
        assertEquals("200", s2.scoreText)
        val s3 = broad.items.first { it.code == "SSNI-003" }
        assertEquals("https://img.example/4.jpg", s3.coverUrl)
    }

    @Test
    fun search_matchesActorMakerDirectorAndTitleTier() {
        val actor = JavSearchIndex.search(sampleIndex, "三上")
        assertEquals(listOf("SSNI-002", "SSNI-001"), actor.items.map { it.code })

        val maker = JavSearchIndex.search(sampleIndex, "S1 NO")
        assertTrue(maker.items.isNotEmpty())
        assertTrue(maker.items.all { it.code.startsWith("SSNI-") })

        val director = JavSearchIndex.search(sampleIndex, "导演甲")
        assertEquals(listOf("SSNI-002"), director.items.map { it.code })

        val title = JavSearchIndex.search(sampleIndex, "特别篇")
        // tier1：标题命中按分数降序（100 分在前、50 分在后）。
        assertEquals(listOf("SSNI-001", "ABP-123"), title.items.map { it.code })
        assertEquals("https://static.javranking.cc/video/cover/3.webp", title.items[1].coverUrl)
    }

    @Test
    fun search_pagesAndCapsAtTwentyByDefault() {
        val page1 = JavSearchIndex.search(sampleIndex, "SSNI", page = 1, pageSize = 2)
        assertEquals(2, page1.items.size)
        assertTrue(page1.hasMore)
        val page2 = JavSearchIndex.search(sampleIndex, "SSNI", page = 2, pageSize = 2)
        assertEquals(listOf("SSNI-001"), page2.items.map { it.code })
        assertFalse(page2.hasMore)
        val beyond = JavSearchIndex.search(sampleIndex, "SSNI", page = 9, pageSize = 2)
        assertTrue(beyond.items.isEmpty())
        assertFalse(beyond.hasMore)
        assertEquals(3, JavSearchIndex.search(sampleIndex, "SSNI").items.size)
    }

    @Test
    fun search_blankOrMalformedReturnsEmpty() {
        assertTrue(JavSearchIndex.search(sampleIndex, "  ").items.isEmpty())
        assertTrue(JavSearchIndex.search("not json", "SSNI").items.isEmpty())
        assertTrue(JavSearchIndex.search("""{"videos":[]}""", "SSNI").items.isEmpty())
    }
}

class LtxCatalogTest {

    private val sampleCatalog = """
        {
          "items": [
            {
              "code": "STAR-123",
              "title": "Original Special",
              "title_zh": "中文 特别篇",
              "actors": ["三上悠亚", " 演员乙 "],
              "date": "2024-05-01",
              "maker": "片商甲",
              "cover": "nowprinting",
              "url": "https://www.ltx.cool/item/1",
              "score": 9.5,
              "size": 2147483648,
              "genres": ["剧情", "高清"],
              "link": "magnet:?xt=urn:btih:legacy&xl=2147483648",
              "linkType": "magnet",
              "resources": [
                {"link": "magnet:?xt=urn:btih:legacy&xl=2147483648", "type": "magnet", "size": 2147483648},
                {"link": "https://example.invalid/page", "type": "web", "size": 0},
                {"link": "ed2k://|file|STAR-123.mp4|1073741824|ABC|/", "type": "ed2k", "size": 0}
              ]
            },
            {
              "code": "ABP-123",
              "title": "Another",
              "cover": "https://pics.dmm.co.jp/abp123pl.jpg",
              "actors": ["演员甲"],
              "genres": ["单体作品"]
            }
          ]
        }
    """.trimIndent()

    @Test
    fun parse_mapsFieldsMergesLegacyAndFiltersNonPlayableResources() {
        val items = LtxCatalog.parse(sampleCatalog)
        assertEquals(2, items.size)
        val first = items[0]
        assertEquals("STAR-123", first.code)
        assertEquals("中文 特别篇", first.displayTitle)
        assertEquals(listOf("三上悠亚", "演员乙"), first.actors)
        assertEquals("片商甲", first.maker)
        assertEquals("2024-05-01", first.date)
        assertEquals(listOf("剧情", "高清"), first.genres)
        assertEquals(2_147_483_648L, first.sizeBytes)
        assertEquals("2.0 GB", first.displaySize)
        assertEquals("https://pics.dmm.co.jp/digital/video/1star00123/1star00123pl.jpg", first.coverUrl)
        assertEquals(2, first.allResources.size)
        assertEquals("磁力", first.resources[0].typeLabel)
        assertEquals("ed2k", first.resources[1].typeLabel)
        assertEquals("1.0 GB", first.resources[1].displaySize)
        assertFalse(first.resources.any { it.link.startsWith("https://") })

        val second = items[1]
        assertEquals("Another", second.displayTitle)
        assertEquals("https://pics.dmm.co.jp/abp123pl.jpg", second.coverUrl)
        assertTrue(second.resources.isEmpty())
    }

    @Test
    fun dmmCandidates_respectSeriesRulesAndPlaceholderCover() {
        assertEquals(
            "https://pics.dmm.co.jp/digital/video/1star00123/1star00123pl.jpg",
            LtxCatalog.dmmCandidates("STAR-123").first(),
        )
        assertEquals(
            "https://pics.dmm.co.jp/digital/video/118abp00123/118abp00123pl.jpg",
            LtxCatalog.dmmCandidates("ABP-123").first(),
        )
        val other = LtxCatalog.dmmCandidates("XYZ-7")
        assertEquals(3, other.size)
        assertTrue(other[0].endsWith("/xyz00007/xyz00007pl.jpg"))
        assertEquals(
            "https://pics.dmm.co.jp/digital/video/1star00123/1star00123pl.jpg",
            LtxCatalog.resolvedCover("https://example.invalid/noimage.jpg", "STAR-123"),
        )
        assertEquals("https://img.example/cover.jpg", LtxCatalog.resolvedCover("https://img.example/cover.jpg", "STAR-123"))
    }

    @Test
    fun search_requiresAllWhitespaceTokensAndHonorsLimit() {
        val items = LtxCatalog.parse(sampleCatalog)
        assertEquals(listOf("STAR-123"), LtxCatalog.search(items, "三上 中文").map { it.code })
        assertEquals(listOf("STAR-123"), LtxCatalog.search(items, "  特别篇  剧情  ").map { it.code })
        assertTrue(LtxCatalog.search(items, "三上 不存在的词").isEmpty())
        assertTrue(LtxCatalog.search(items, "   ").isEmpty())
        assertEquals(1, LtxCatalog.search(items, "演员", limit = 1).size)
        assertEquals(2, LtxCatalog.search(items, "演员", limit = 200).size)
    }
}