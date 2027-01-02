package com.hzs.mo.data

import android.content.Context
import com.hzs.mo.domain.flash.JavSearchIndex
import com.hzs.mo.domain.flash.LtxCatalog
import com.hzs.mo.domain.model.FlashJavSearchPage
import com.hzs.mo.domain.model.FlashLtxSearchItem
import com.hzs.mo.domain.repository.FlashSearchRepository
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 识图搜索仓库实现（等价 MOM 0.12.1 JavRankingSearchStore + LTXCatalogStore）：
 *  - JAV：官方 `/zh-hans/search-index.json`（约 22MB），12 小时磁盘缓存；网络失败时回退过期缓存；
 *  - LTX：读取随包 assets/ltx_catalog.json，全量约 9905 条，内存缓存。
 */
@Singleton
class FlashSearchRepositoryImpl @Inject constructor(
    @param:ApplicationContext private val context: Context,
) : FlashSearchRepository {

    private val indexCacheFile: File by lazy {
        File(context.cacheDir, "JavSearch/javranking-search-index.json")
    }

    @Volatile
    private var memoryIndex: String? = null

    @Volatile
    private var memoryIndexAtMs: Long = 0L

    @Volatile
    private var ltxItems: List<FlashLtxSearchItem>? = null

    override suspend fun searchJav(query: String, page: Int): FlashJavSearchPage = withContext(Dispatchers.Default) {
        val data = loadIndex()
        JavSearchIndex.search(data, query, page, PAGE_SIZE)
    }

    override suspend fun searchLtx(query: String, limit: Int): List<FlashLtxSearchItem> =
        withContext(Dispatchers.Default) {
            val items = loadLtxCatalog()
            LtxCatalog.search(items, query, limit)
        }

    private fun loadIndex(): String {
        val now = System.currentTimeMillis()
        val memory = memoryIndex
        if (memory != null && now - memoryIndexAtMs < CACHE_MAX_AGE_MS) return memory

        val fresh = readDiskCache(maxAgeMs = CACHE_MAX_AGE_MS)
        if (fresh != null) {
            memoryIndex = fresh
            memoryIndexAtMs = now
            return fresh
        }
        try {
            val fetched = fetchIndex()
            memoryIndex = fetched
            memoryIndexAtMs = now
            writeDiskCache(fetched)
            return fetched
        } catch (error: Exception) {
            val stale = readDiskCache(maxAgeMs = null)
            if (stale != null) {
                memoryIndex = stale
                memoryIndexAtMs = now
                return stale
            }
            throw error
        }
    }

    private fun fetchIndex(): String {
        val connection = URL(JavSearchIndex.INDEX_URL).openConnection() as HttpURLConnection
        connection.connectTimeout = FETCH_TIMEOUT_MS
        connection.readTimeout = FETCH_TIMEOUT_MS
        connection.instanceFollowRedirects = true
        connection.useCaches = false
        connection.setRequestProperty("Accept", "application/json")
        connection.setRequestProperty("Referer", "https://javranking.cc/zh-hans/")
        connection.setRequestProperty(
            "User-Agent",
            "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36",
        )
        try {
            val status = try {
                connection.responseCode
            } catch (error: SocketTimeoutException) {
                throw IOException("JavRanking 搜索索引请求超时，请检查网络后重试")
            } catch (error: IOException) {
                throw IOException("JavRanking 搜索索引请求失败：${error.message ?: "网络错误"}")
            }
            if (status !in 200..299) {
                throw IOException("JavRanking 搜索索引请求失败：HTTP $status")
            }
            val text = try {
                connection.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
            } catch (error: SocketTimeoutException) {
                throw IOException("JavRanking 搜索索引请求超时，请检查网络后重试")
            } catch (error: IOException) {
                throw IOException("JavRanking 搜索索引请求失败：${error.message ?: "读取中断"}")
            }
            if (text.length <= 1024) {
                throw IOException("JavRanking 搜索索引返回为空")
            }
            val first = text.firstOrNull { !it.isWhitespace() }
            if (first != '{' && first != '[') {
                throw IOException("JavRanking 搜索索引请求失败：返回内容不是 JSON")
            }
            return text
        } finally {
            connection.disconnect()
        }
    }

    private fun readDiskCache(maxAgeMs: Long?): String? {
        val file = indexCacheFile
        if (!file.exists() || file.length() <= 1024L) return null
        if (maxAgeMs != null && System.currentTimeMillis() - file.lastModified() > maxAgeMs) return null
        return try {
            file.readText(Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun writeDiskCache(text: String) {
        try {
            AtomicCacheWriter.writeText(indexCacheFile, text)
        } catch (_: Exception) {
            // 磁盘缓存失败不影响本次搜索。
        }
    }

    private fun loadLtxCatalog(): List<FlashLtxSearchItem> {
        ltxItems?.let { return it }
        synchronized(this) {
            ltxItems?.let { return it }
            val text = try {
                context.assets.open(LTX_ASSET_NAME).bufferedReader(Charsets.UTF_8).use { it.readText() }
            } catch (error: Exception) {
                throw IOException("LTX 内置目录读取失败：${error.message ?: "资源缺失"}")
            }
            val parsed = try {
                LtxCatalog.parse(text)
            } catch (error: Exception) {
                throw IOException("LTX 内置目录解析失败：${error.message ?: "格式错误"}")
            }
            ltxItems = parsed
            return parsed
        }
    }

    private companion object {
        const val PAGE_SIZE = 20
        const val CACHE_MAX_AGE_MS = 12L * 60L * 60L * 1000L
        const val FETCH_TIMEOUT_MS = 120_000
        const val LTX_ASSET_NAME = "ltx_catalog.json"
    }
}