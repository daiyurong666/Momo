package com.hzs.mo.data.discover

import com.hzs.mo.domain.model.FlashLtxResource
import com.hzs.mo.domain.model.FlashLtxSearchItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** 对齐 LTXExportFormat.swift 的导出格式与分组规则。 */
class LtxExportFormatTest {

    private fun item(
        code: String,
        actors: List<String>,
        links: List<String>,
        size: Long = 0L,
    ) = FlashLtxSearchItem(
        code = code,
        title = "Title $code",
        titleZh = "标题 $code",
        actors = actors,
        date = "2026-12-26",
        maker = "Maker",
        coverUrl = "https://example.com/$code.jpg",
        pageUrl = "https://example.com/v/$code",
        score = 4.5,
        sizeBytes = size,
        genres = listOf("剧情"),
        resources = links.map { FlashLtxResource(link = it, type = "") },
    )

    @Test
    fun build_groupsByActressThenCodeAndDeduplicatesLinks() {
        val items = listOf(
            item("ABP-10", listOf("Actor A", "Actor B"), listOf("magnet:?xt=urn:btih:aaa", "magnet:?xt=urn:btih:aaa")),
            item("ABP-9", listOf("Actor A"), listOf("ed2k://|file|demo|1|abc|/")),
            item("ZZZ-1", emptyList(), listOf("magnet:?xt=urn:btih:bbb")),
            item("NOLINK-1", listOf("Actor A"), emptyList()),
        )
        val built = LtxExportFormatter.build(items, 1_798_254_175_000L)
        val lines = built.text.lines()
        assertEquals("LTX 全站磁力 / ed2k 链接导出", lines.first())
        assertTrue(built.text.contains("资源条目：4"))
        assertTrue(built.text.contains("含链接条目：3"))
        assertTrue(built.text.contains("唯一链接：3"))
        assertTrue(built.text.contains("女优分类：3"))
        assertEquals(4, built.stats.itemCount)
        assertEquals(3, built.stats.linkedItemCount)
        assertEquals(3, built.stats.uniqueLinkCount)
        assertEquals(3, built.stats.actressCount)
        assertEquals(1, built.stats.missingLinkCount)

        val text = built.text
        val aIdx = text.indexOf("Actor A")
        val bIdx = text.indexOf("Actor B")
        assertTrue(aIdx >= 0 && bIdx > aIdx)
        assertTrue(text.contains("  ABP-9\n    ed2k://|file|demo|1|abc|/"))
        assertTrue(text.contains("  ABP-10\n    magnet:?xt=urn:btih:aaa"))
        // 多女优条目在两个分组下都出现
        val actorASection = text.substring(aIdx, bIdx)
        assertTrue(actorASection.contains("ABP-10"))
        assertTrue(actorASection.contains("ABP-9"))
        assertTrue(text.indexOf("ABP-9") < text.indexOf("ABP-10"))
        assertTrue(text.contains("未标注女优\n  ZZZ-1"))
        assertFalse(text.contains("NOLINK-1"))
    }

    @Test
    fun build_withoutLinksProducesEmptyMarker() {
        val built = LtxExportFormatter.build(listOf(item("A-1", listOf("X"), emptyList())), 0L)
        assertTrue(built.text.contains("（未获取到可导出的磁力 / ed2k 链接）"))
        assertEquals(0, built.stats.uniqueLinkCount)
        assertEquals(1, built.stats.missingLinkCount)
    }

    @Test
    fun writeToDirectory_writesUtf8TxtUnderDownloads() {
        val dir = Files.createTempDirectory("ltx-export-test").toFile()
        val result = LtxExportManager.writeToDirectory(
            directory = File(dir, "Downloads"),
            items = listOf(item("KUSE-034", listOf("演员甲"), listOf("magnet:?xt=urn:btih:ccc"))),
            nowMs = 1_798_254_175_000L,
        )
        val file = File(result.path)
        assertTrue(file.isFile)
        assertTrue(result.fileName.startsWith("LTX全站磁力_ed2k_"))
        assertTrue(result.fileName.endsWith(".txt"))
        assertTrue(file.readText(Charsets.UTF_8).contains("    magnet:?xt=urn:btih:ccc"))
        dir.deleteRecursively()
    }

    @Test
    fun fileName_usesExpectedPattern() {
        val name = LtxExportFormatter.fileName(1_798_254_175_000L)
        assertTrue(Regex("""LTX全站磁力_ed2k_\d{8}-\d{6}\.txt""").matches(name))
    }
}