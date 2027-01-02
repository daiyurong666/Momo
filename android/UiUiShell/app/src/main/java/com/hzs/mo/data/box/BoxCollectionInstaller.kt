package com.hzs.mo.data.box

import android.content.Context
import com.hzs.mo.data.AtomicCacheWriter
import com.hzs.mo.domain.subscription.SubscriptionSource
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * BOX 来源合集安装器（对齐 MOM 0.12.1 BOXStore.installCollection）：
 *  - 只安装 type=js 且启用的来源；6 路并发下载、3 MB 上限、UTF-8 校验、必须含 WeBox.define/WidgetMetadata；
 *  - 每个来源落盘到 `filesDir/box_collection/<recordId>/<index>.js`，索引写入 `index.json`；
 *  - 已安装且来源 URL 未变化时直接复用，不重复下载；模块 ID 稳定为 `box.c.<sha256 前 16 位>`；
 *  - 下载/校验失败的来源单独记录 skipped 原因，不阻断其他来源安装。
 */
object BoxCollectionInstaller {
    data class InstalledModule(
        val index: Int,
        val name: String,
        val url: String,
        val moduleId: String,
        val filePath: String,
    )

    data class PrepareResult(
        val modules: List<InstalledModule>,
        val skipped: List<String>,
        val fromCache: Boolean,
    )

    private const val MAX_SOURCE_BYTES = 3 * 1024 * 1024
    private const val MAX_CONCURRENT = 6
    private const val USER_AGENT =
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    fun prepare(context: Context, recordId: String, sources: List<SubscriptionSource>): PrepareResult {
        val safeId = recordId.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80)
        val dir = File(File(context.applicationContext.filesDir, "box_collection"), safeId)
        dir.mkdirs()
        val skipped = ArrayList<String>()
        val candidates = ArrayList<Pair<Int, SubscriptionSource>>()
        for ((index, source) in sources.withIndex()) {
            val type = source.type.trim().lowercase()
            if (type != "js") {
                skipped.add("${source.name}：暂未接入 ${type.uppercase()} 来源，仅安装 JS 内容源")
                continue
            }
            candidates.add(index to source)
        }
        cachedModules(dir, recordId, candidates)?.let { cached ->
            return PrepareResult(cached, skipped, fromCache = true)
        }
        if (candidates.isEmpty()) return PrepareResult(emptyList(), skipped, fromCache = false)

        val pool = Executors.newFixedThreadPool(MAX_CONCURRENT) { runnable ->
            Thread(runnable, "box-installer").apply { isDaemon = true }
        }
        val futures = candidates.map { (index, source) ->
            pool.submit<Result<InstalledModule>> {
                runCatching {
                    val bytes = download(source.url)
                    var raw = String(bytes, Charsets.UTF_8).trim().trimStart('\uFEFF')
                    if (raw.isEmpty()) throw IllegalArgumentException("内容为空")
                    if (BoxCrypto.isEncryptedScript(raw)) {
                        raw = BoxCrypto.decryptScriptSource(raw, BoxCrypto.keyTable(context)).trim()
                    }
                    if (!raw.contains("WeBox.define") && !raw.contains("WeBox . define") && !raw.contains("WidgetMetadata")) {
                        throw IllegalArgumentException("不是 WeBox JS 内容源")
                    }
                    val moduleId = "box.c." + sha256Hex("$recordId|$index|${source.url}").take(16)
                    val target = File(dir, "$index.js")
                    AtomicCacheWriter.writeText(target, raw)
                    InstalledModule(index, source.name, source.url, moduleId, target.absolutePath)
                }
            }
        }
        pool.shutdown()
        pool.awaitTermination(120, TimeUnit.SECONDS)

        val modules = ArrayList<InstalledModule>()
        for ((pos, future) in futures.withIndex()) {
            val (index, source) = candidates[pos]
            val result = runCatching { future.get(5, TimeUnit.SECONDS) }
                .getOrElse { Result.failure(it) }
            result.onSuccess { modules.add(it) }
                .onFailure { skipped.add("${source.name}：${it.cause?.message ?: it.message ?: "下载失败"}") }
        }
        if (modules.isNotEmpty()) writeIndex(dir, modules)
        return PrepareResult(modules.sortedBy { it.index }, skipped, fromCache = false)
    }

    fun readCached(context: Context, recordId: String): List<InstalledModule> {
        val safeId = recordId.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80)
        val dir = File(File(context.applicationContext.filesDir, "box_collection"), safeId)
        return readIndex(dir).filter { File(it.filePath).isFile }
    }

    fun readSource(module: InstalledModule): String =
        runCatching { File(module.filePath).readText(Charsets.UTF_8) }.getOrDefault("")

    private fun cachedModules(
        dir: File,
        recordId: String,
        candidates: List<Pair<Int, SubscriptionSource>>,
    ): List<InstalledModule>? {
        val saved = readIndex(dir)
        if (saved.isEmpty() || saved.size != candidates.size) return null
        for ((pos, pair) in candidates.withIndex()) {
            val (index, source) = pair
            val module = saved.firstOrNull { it.index == index } ?: return null
            if (module.url != source.url || module.name != source.name || !File(module.filePath).isFile) return null
            if (!module.moduleId.startsWith("box.c.")) return null
            if (pos == candidates.lastIndex && !module.filePath.contains(dir.name)) return null
        }
        return saved.sortedBy { it.index }
    }

    private fun readIndex(dir: File): List<InstalledModule> {
        val file = File(dir, "index.json")
        if (!file.isFile || file.length() <= 0L) return emptyList()
        return runCatching {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            val array = root.optJSONArray("modules") ?: JSONArray()
            val out = ArrayList<InstalledModule>()
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val path = obj.optString("file")
                if (path.isBlank()) continue
                out.add(
                    InstalledModule(
                        index = obj.optInt("index"),
                        name = obj.optString("name"),
                        url = obj.optString("url"),
                        moduleId = obj.optString("moduleId"),
                        filePath = path,
                    )
                )
            }
            out
        }.getOrDefault(emptyList())
    }

    private fun writeIndex(dir: File, modules: List<InstalledModule>) {
        runCatching {
            val array = JSONArray()
            for (module in modules) {
                array.put(
                    JSONObject()
                        .put("index", module.index)
                        .put("name", module.name)
                        .put("url", module.url)
                        .put("moduleId", module.moduleId)
                        .put("file", module.filePath)
                )
            }
            val target = File(dir, "index.json")
            AtomicCacheWriter.writeText(target, JSONObject().put("modules", array).toString())
        }
    }

    private fun download(urlString: String): ByteArray {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Accept", "*/*")
        }
        try {
            val status = conn.responseCode
            if (status !in 200..299) throw IllegalStateException("HTTP $status")
            if (conn.contentLengthLong > MAX_SOURCE_BYTES) throw IllegalStateException("超过 3 MB 上限")
            val out = java.io.ByteArrayOutputStream()
            conn.inputStream.use { input ->
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > MAX_SOURCE_BYTES) throw IllegalStateException("超过 3 MB 上限")
                }
            }
            return out.toByteArray()
        } finally {
            conn.disconnect()
        }
    }

    private fun sha256Hex(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
}
