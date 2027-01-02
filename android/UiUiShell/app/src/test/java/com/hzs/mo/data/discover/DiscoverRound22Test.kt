package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class DiscoverRound22Test {
    private fun tempDir(): File = Files.createTempDirectory("discover-feed-cache").toFile()

    private fun sampleFeed(count: Int): DiscoverFeed {
        val items = (1..count).map { index ->
            DiscoverItem(
                id = index.toString(),
                title = "条目 $index",
                subtitle = "副标题 $index",
                coverUrl = "https://example.invalid/cover-$index.jpg",
                tags = listOf("标签A", "标签B"),
                badge = "HD",
                url = "https://example.invalid/video/$index",
                description = "描述 $index",
                publishedDay = "2026-12-27",
                group = if (index % 2 == 0) "3" else "6",
            )
        }
        return DiscoverFeed(items = items, page = 1, hasMore = true, totalLabel = "测试 · $count 条")
    }

    @Test fun feed_snapshot_round_trips_all_fields() {
        val dir = tempDir()
        val cache = DiscoverFeedCache(dir) { 1_000L }
        val key = "v22|buygua|all|||||"
        val feed = sampleFeed(3)
        cache.save(key, feed)
        val loaded = cache.load(key)
        assertNotNull(loaded)
        assertEquals(1_000L, loaded!!.savedAt)
        assertEquals(feed.totalLabel, loaded.feed.totalLabel)
        assertEquals(feed.hasMore, loaded.feed.hasMore)
        assertEquals(feed.items, loaded.feed.items)
        assertNull("不同 key 必须隔离，不能串快照", cache.load("v22|huangguo|all|||||"))
    }

    @Test fun feed_snapshot_freshness_uses_300s_window() {
        val dir = tempDir()
        val cache = DiscoverFeedCache(dir) { 10_000L }
        val key = "v22|jav|home|||||"
        cache.save(key, sampleFeed(2))
        val entry = cache.load(key)!!
        assertTrue(entry.isFresh(DiscoverFeedCache.FRESH_MS, 10_000L))
        assertTrue(entry.isFresh(DiscoverFeedCache.FRESH_MS, 10_000L + DiscoverFeedCache.FRESH_MS))
        assertFalse(entry.isFresh(DiscoverFeedCache.FRESH_MS, 10_000L + DiscoverFeedCache.FRESH_MS + 1))
        assertFalse("时钟回拨不得误判新鲜", entry.isFresh(DiscoverFeedCache.FRESH_MS, 9_999L))
    }

    @Test fun feed_snapshot_keeps_latest_and_bounds_file_count() {
        val dir = tempDir()
        var clock = 1_000L
        val cache = DiscoverFeedCache(dir) { clock }
        for (i in 0 until 30) {
            clock += 1_000L
            cache.save("v22|one|zone-$i", sampleFeed(2))
        }
        val files = dir.listFiles()?.filter { it.name.startsWith("feed_") } ?: emptyList()
        assertTrue("快照文件数量需有上界，实际 ${files.size}", files.size <= 24)
        val latest = cache.load("v22|one|zone-29")
        assertNotNull("最新快照必须保留", latest)
        assertNull("最旧快照应被淘汰", cache.load("v22|one|zone-0"))
        cache.clear()
        assertEquals(0, dir.listFiles()?.size ?: 0)
    }

    @Test fun empty_feed_is_not_saved_and_bad_key_is_rejected() {
        val dir = tempDir()
        val cache = DiscoverFeedCache(dir) { 1L }
        cache.save("k", DiscoverFeed(emptyList(), 1, false, ""))
        assertEquals(0, dir.listFiles()?.size ?: 0)
        val target = File(dir, "feed_bad.json")
        target.writeText("{\"key\":\"other\",\"savedAt\":1,\"items\":[{\"id\":\"1\",\"title\":\"x\"}]}")
        assertNull("文件内 key 不匹配必须拒绝", cache.load("k"))
        val beforeBlank = dir.listFiles()?.size ?: 0
        cache.save("", sampleFeed(1))
        assertEquals("空 key 不得写入新快照", beforeBlank, dir.listFiles()?.size ?: 0)
    }
}