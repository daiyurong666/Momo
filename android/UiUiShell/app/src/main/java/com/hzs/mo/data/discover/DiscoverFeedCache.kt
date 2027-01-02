package com.hzs.mo.data.discover

import com.hzs.mo.data.AtomicCacheWriter
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

/**
 * 发现列表第一页的磁盘快照（对齐 Swift `JavFeedSnapshotStore` 的“先出快照、再后台刷新”思路）：
 *  - 目录：`filesDir/discover_feeds/`，单文件大小上限 512KB，最多保留 24 个快照；
 *  - key 含模块、分类、查询、ONE 日期/标签、专区与子页 URL，避免不同上下文串数据；
 *  - `freshForMs` 内直接复用快照跳过网络；过期快照仍先展示，网络成功后再覆盖。
 */
class DiscoverFeedCache(
    private val dir: File,
    private val nowProvider: () -> Long = { System.currentTimeMillis() },
) {
    data class Entry(
        val feed: DiscoverFeed,
        val savedAt: Long,
    ) {
        fun isFresh(maxAgeMs: Long, now: Long = System.currentTimeMillis()): Boolean =
            now - savedAt in 0..maxAgeMs
    }

    constructor(context: android.content.Context) : this(File(context.filesDir, "discover_feeds"))

    fun load(key: String): Entry? {
        if (key.isBlank()) return null
        val file = fileFor(key)
        if (!file.isFile || file.length() <= 0L || file.length() > MAX_BYTES) return null
        return runCatching {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            if (root.optString("key") != key) return null
            val items = parseItems(root.optJSONArray("items") ?: JSONArray())
            if (items.isEmpty()) return null
            Entry(
                feed = DiscoverFeed(
                    items = items,
                    page = root.optInt("page", 1).coerceAtLeast(1),
                    hasMore = root.optBoolean("hasMore", false),
                    totalLabel = root.optString("totalLabel"),
                ),
                savedAt = root.optLong("savedAt", 0L),
            )
        }.getOrNull()
    }

    fun save(key: String, feed: DiscoverFeed) {
        if (key.isBlank() || feed.items.isEmpty()) return
        runCatching {
            dir.mkdirs()
            val root = JSONObject()
                .put("key", key)
                .put("savedAt", nowProvider())
                .put("page", feed.page)
                .put("hasMore", feed.hasMore)
                .put("totalLabel", feed.totalLabel)
                .put("items", serializeItems(feed.items.take(MAX_ITEMS)))
            val text = root.toString()
            if (text.toByteArray(Charsets.UTF_8).size > MAX_BYTES) return
            val target = fileFor(key)
            AtomicCacheWriter.writeText(target, text)
            target.setLastModified(nowProvider())
            pruneOldFiles()
        }
    }

    fun clear() {
        runCatching {
            dir.listFiles()?.forEach { it.delete() }
        }
    }

    private fun fileFor(key: String): File = File(dir, "feed_${sha256(key).take(24)}.json")

    private fun pruneOldFiles() {
        val files = dir.listFiles()?.filter { it.name.startsWith("feed_") && it.name.endsWith(".json") } ?: return
        if (files.size <= MAX_FILES) return
        files.sortedBy { it.lastModified() }.dropLast(MAX_FILES).forEach { it.delete() }
    }

    private fun serializeItems(items: List<DiscoverItem>): JSONArray {
        val array = JSONArray()
        for (item in items) {
            array.put(
                JSONObject()
                    .put("id", item.id)
                    .put("title", item.title)
                    .put("subtitle", item.subtitle)
                    .put("coverUrl", item.coverUrl)
                    .put("tags", JSONArray().apply { item.tags.forEach { put(it) } })
                    .put("badge", item.badge)
                    .put("url", item.url)
                    .put("description", item.description)
                    .put("publishedDay", item.publishedDay)
                    .put("group", item.group)
            )
        }
        return array
    }

    private fun parseItems(array: JSONArray): List<DiscoverItem> {
        val out = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val tags = ArrayList<String>()
            obj.optJSONArray("tags")?.let { tagArray ->
                for (j in 0 until tagArray.length()) {
                    tagArray.optString(j).takeIf { it.isNotBlank() }?.let(tags::add)
                }
            }
            val id = obj.optString("id")
            if (id.isBlank() && obj.optString("title").isBlank()) continue
            out.add(
                DiscoverItem(
                    id = id,
                    title = obj.optString("title"),
                    subtitle = obj.optString("subtitle"),
                    coverUrl = obj.optString("coverUrl"),
                    tags = tags,
                    badge = obj.optString("badge"),
                    url = obj.optString("url"),
                    description = obj.optString("description"),
                    publishedDay = obj.optString("publishedDay"),
                    group = obj.optString("group"),
                )
            )
        }
        return out
    }

    private fun sha256(value: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    companion object {
        const val FRESH_MS = 300_000L
        private const val MAX_ITEMS = 120
        private const val MAX_FILES = 24
        private const val MAX_BYTES = 512 * 1024
    }
}