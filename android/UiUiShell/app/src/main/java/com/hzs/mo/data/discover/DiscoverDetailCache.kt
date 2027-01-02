package com.hzs.mo.data.discover

import com.hzs.mo.data.AtomicCacheWriter
import android.content.Context
import com.hzs.mo.domain.discover.DiscoverContentBlock
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverResource
import dagger.hilt.android.qualifiers.ApplicationContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 发现详情页秒开缓存（第二十五轮）：
 *  - 内存 LRU + 磁盘 JSON 双级缓存，键为 module/id/url；
 *  - 列表加载后后台预取前几条详情写入缓存，用户点开直接命中并立即渲染；
 *  - 过期条目先展示旧详情再后台刷新，避免每次进入都白屏等待网络。
 */
@Singleton
class DiscoverDetailCache @Inject constructor(
    @param:ApplicationContext private val context: Context,
) {
    data class Entry(
        val detail: DiscoverDetail,
        val savedAtMs: Long,
    )

    private val memory = ConcurrentHashMap<String, Entry>()
    private val dir: File by lazy {
        val base = runCatching { context.cacheDir }.getOrNull()
            ?: File(System.getProperty("java.io.tmpdir").orEmpty().ifBlank { "/tmp" }, "mom_discover_details")
        File(base, "discover_details").apply { runCatching { mkdirs() } }
    }

    fun key(moduleId: String, itemId: String, url: String): String = "$moduleId|$itemId|$url"

    fun get(moduleId: String, itemId: String, url: String, nowMs: Long = System.currentTimeMillis()): Entry? {
        val key = key(moduleId, itemId, url)
        val cached = memory[key]
        if (cached != null) return cached.copy(savedAtMs = cached.savedAtMs)
        val entry = readDisk(key, nowMs) ?: return null
        memory[key] = entry
        trimMemory()
        return entry
    }

    fun put(moduleId: String, itemId: String, url: String, detail: DiscoverDetail, nowMs: Long = System.currentTimeMillis()) {
        val key = key(moduleId, itemId, url)
        val entry = Entry(detail, nowMs)
        memory[key] = entry
        trimMemory()
        runCatching { writeDisk(key, entry) }
    }

    fun remove(moduleId: String, itemId: String, url: String) {
        val key = key(moduleId, itemId, url)
        memory.remove(key)
        runCatching { File(dir, fileName(key)).delete() }
    }

    private fun trimMemory() {
        if (memory.size <= MEMORY_LIMIT) return
        val sorted = memory.entries.sortedBy { it.value.savedAtMs }
        for (item in sorted.take(memory.size - MEMORY_LIMIT)) memory.remove(item.key)
    }

    private fun writeDisk(key: String, entry: Entry) {
        runCatching { dir.mkdirs() }
        val detail = entry.detail
        val json = JSONObject()
            .put("savedAtMs", entry.savedAtMs)
            .put("id", detail.id)
            .put("moduleId", detail.moduleId)
            .put("title", detail.title)
            .put("subtitle", detail.subtitle)
            .put("coverUrl", detail.coverUrl)
            .put("meta", detail.meta)
            .put("synopsis", detail.synopsis)
            .put("pageUrl", detail.pageUrl)
            .put("dateText", detail.dateText)
        val tags = JSONArray()
        detail.tags.forEach { tags.put(it) }
        json.put("tags", tags)
        val resources = JSONArray()
        detail.resources.forEach { resource ->
            resources.put(
                JSONObject()
                    .put("label", resource.label)
                    .put("url", resource.url)
                    .put("kind", resource.kind),
            )
        }
        json.put("resources", resources)
        val blocks = JSONArray()
        detail.blocks.forEach { block ->
            blocks.put(
                JSONObject()
                    .put("kind", block.kind)
                    .put("value", block.value)
                    .put("alt", block.alt)
                    .put("url", block.url),
            )
        }
        json.put("blocks", blocks)
        val target = File(dir, fileName(key))
        AtomicCacheWriter.writeText(target, json.toString())
        trimDisk()
    }

    private fun readDisk(key: String, nowMs: Long): Entry? = runCatching {
        val file = File(dir, fileName(key))
        if (!file.isFile || file.length() <= 0L || file.length() > MAX_FILE_BYTES) return@runCatching null
        val json = JSONObject(file.readText(Charsets.UTF_8))
        val savedAt = json.optLong("savedAtMs", 0L)
        if (savedAt <= 0L || nowMs - savedAt > DISK_TTL_MS) return@runCatching null
        val resources = ArrayList<DiscoverResource>()
        val array = json.optJSONArray("resources") ?: JSONArray()
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            resources.add(
                DiscoverResource(
                    label = item.optString("label"),
                    url = item.optString("url"),
                    kind = item.optString("kind", "link"),
                )
            )
        }
        val tags = ArrayList<String>()
        json.optJSONArray("tags")?.let { tagArray ->
            for (index in 0 until tagArray.length()) {
                val tag = tagArray.optString(index).trim()
                if (tag.isNotEmpty()) tags.add(tag)
            }
        }
        val blocks = ArrayList<DiscoverContentBlock>()
        json.optJSONArray("blocks")?.let { blockArray ->
            for (index in 0 until blockArray.length()) {
                val item = blockArray.optJSONObject(index) ?: continue
                val kind = item.optString("kind").trim()
                if (kind.isEmpty()) continue
                blocks.add(
                    DiscoverContentBlock(
                        kind = kind,
                        value = item.optString("value"),
                        alt = item.optString("alt"),
                        url = item.optString("url"),
                    )
                )
            }
        }
        val detail = DiscoverDetail(
            id = json.optString("id"),
            moduleId = json.optString("moduleId"),
            title = json.optString("title"),
            subtitle = json.optString("subtitle"),
            coverUrl = json.optString("coverUrl"),
            meta = json.optString("meta"),
            synopsis = json.optString("synopsis"),
            pageUrl = json.optString("pageUrl"),
            resources = resources,
            tags = tags,
            blocks = blocks,
            dateText = json.optString("dateText"),
        )
        Entry(detail, savedAt)
    }.getOrNull()

    private fun trimDisk() {
        val files = runCatching { dir.listFiles { file -> file.isFile && file.name.endsWith(".json") } }.getOrNull() ?: return
        if (files.size <= DISK_LIMIT) return
        files.sortedBy { it.lastModified() }.take(files.size - DISK_LIMIT).forEach { runCatching { it.delete() } }
    }

    private fun fileName(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(Locale.ROOT, it) }.take(40) + ".json"
    }

    companion object {
        const val FRESH_MS = 5 * 60 * 1000L
        const val DISK_TTL_MS = 24 * 60 * 60 * 1000L
        private const val MEMORY_LIMIT = 48
        private const val DISK_LIMIT = 240
        private const val MAX_FILE_BYTES = 512 * 1024L
    }
}
