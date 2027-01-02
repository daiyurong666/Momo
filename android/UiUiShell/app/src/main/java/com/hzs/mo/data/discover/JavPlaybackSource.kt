package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONArray
import org.json.JSONObject
import java.net.URL
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * JAV 详情页正片解析（第二十五轮：应用内播放，不再跳浏览器）：
 *  - 对齐上游 JavService.resolveJavPlayPro：`/api/v1/play/{code}` 返回 stream/asset 媒体地址；
 *  - 仅用于 JavPlayPro 原生线路，与 115 云播完全隔离（115 仍走 LTX/云播链路）；
 *  - 多条线路按返回顺序作为回退候选，全部注入 JavPlayPro Referer/Origin。
 */
object JavPlaybackSource {
    private const val UA = "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    const val PLAY_SCHEME = "javplaypro://"

    data class Variant(
        val url: String,
        val headers: Map<String, String>,
        val quality: String = "未知",
        val title: String = "",
        val kind: String = "",
        val container: String = "",
    )

    data class Playback(
        val candidates: List<String>,
        val headers: Map<String, String>,
        val sourceId: String = "javplaypro",
        val variants: List<Variant> = candidates.map { Variant(it, headers) },
    )

    data class SourceSpec(val id: String, val title: String, val detail: String)

    val primarySources = listOf(
        SourceSpec("javplaypro", "JavPlayPro", "正片解析，通常响应最快"),
        SourceSpec("123av", "123AV", "多清晰度 HLS 线路"),
        SourceSpec("javday", "JavDay", "JavDay 独立正片源"),
        SourceSpec("jable", "Jable", "Jable 独立 HLS / MP4 源"),
    )

    fun sourceSpec(sourceId: String): SourceSpec =
        primarySources.firstOrNull { it.id == sourceId }
            ?: throw DiscoverException("不支持的 JAV 播放源：$sourceId")

    /** iOS finalizeAutoSelectionIfNeeded：高优先级源未结束时，低优先级结果不能提前顶替。 */
    fun automaticSource(pending: Set<String>, ready: Set<String>): String? {
        if ("javplaypro" in ready) return "javplaypro"
        if ("javplaypro" in pending) return null
        if ("123av" in ready) return "123av"
        if ("123av" in pending) return null
        if ("javday" in ready) return "javday"
        if ("javday" in pending) return null
        return if ("jable" in ready) "jable" else null
    }

    fun normalizeCode(code: String): String =
        code.trim().uppercase(Locale.ROOT)
            .replace(Regex("[^A-Z0-9-]"), "")
            .trim('-')

    fun playbackHeaders(): Map<String, String> = mapOf(
        "User-Agent" to UA,
        "Referer" to "https://javplaypro.cc/",
        "Origin" to "https://javplaypro.cc",
        "Accept" to "*/*",
    )

    fun resolveJavPlayPro(code: String): Playback {
        val normalized = normalizeCode(code)
        if (normalized.isEmpty()) throw DiscoverException("缺少番号，无法向 JavPlayPro 解析正片")
        val url = "https://javplaypro.cc/api/v1/play/${normalized.lowercase(Locale.ROOT)}"
        val response = DomainHttp.get(
            url,
            mapOf(
                "Accept" to "application/json",
                "Referer" to "https://javplaypro.cc/",
                "Origin" to "https://javplaypro.cc",
                "User-Agent" to UA,
            ),
            timeoutMs = 16000,
        )
        if (!response.isSuccessful) {
            throw DiscoverException(
                when (response.status) {
                    404 -> "JavPlayPro 未收录 $normalized（目录暂无正片资源或仍在处理中）"
                    403, 429 -> "JavPlayPro 需要过门验证（HTTP ${response.status}）"
                    else -> "JavPlayPro 播放接口返回 HTTP ${response.status}"
                }
            )
        }
        val root = runCatching { JSONObject(response.body) }.getOrElse {
            throw DiscoverException("JavPlayPro 播放接口未返回有效 JSON")
        }
        val codeValue = root.optInt("code", 0)
        if (codeValue != 200) {
            val status = root.optString("status").lowercase(Locale.ROOT)
            val message = root.optString("message").trim()
            val reason = when (status) {
                "pending" -> "该作品仍在 JavPlayPro 处理中"
                "ignored" -> "该作品不在 JavPlayPro 收录范围"
                "not_found" -> "JavPlayPro 目录未收录该番号"
                else -> "JavPlayPro 未返回正片（code=$codeValue）"
            }
            throw DiscoverException(reason + if (message.isNotEmpty()) "：$message" else "")
        }
        val raw = ArrayList<String>()
        fun collect(obj: JSONObject?, depth: Int = 0) {
            if (obj == null || depth > 3) return
            val keys = obj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                when (val value = obj.opt(key)) {
                    is String -> {
                        if (value.isNotBlank()) raw.add(value.trim())
                    }
                    is JSONArray -> {
                        for (i in 0 until value.length()) {
                            when (val child = value.opt(i)) {
                                is String -> if (child.isNotBlank()) raw.add(child.trim())
                                is JSONObject -> collect(child, depth + 1)
                            }
                        }
                    }
                    is JSONObject -> {
                        if (key.equals("stream", true) || key.equals("asset", true) ||
                            key.equals("sources", true) || key.equals("playlist", true) ||
                            key.equals("data", true)
                        ) {
                            collect(value, depth + 1)
                        }
                    }
                }
            }
        }
        collect(root.optJSONObject("stream"))
        collect(root.optJSONObject("asset"))
        listOf("url", "master_playlist_url", "playlist_url", "m3u8_url", "video_url").forEach { key ->
            root.optString(key).takeIf { it.isNotBlank() }?.let { raw.add(it.trim()) }
        }
        val candidates = ArrayList<String>()
        val seen = HashSet<String>()
        for (candidate in raw) {
            val resolved = runCatching { URL(URL(url), candidate).toString() }.getOrNull() ?: continue
            val lower = resolved.lowercase(Locale.ROOT)
            if (!lower.startsWith("http://") && !lower.startsWith("https://")) continue
            if (JavStreamFilter.isAdOrPreview(resolved, candidate)) continue
            val pathOnly = lower.substringBefore('?').substringBefore('#')
            val pngContainer = pathOnly.endsWith(".png") &&
                (lower.contains("javplaypro") || pathOnly.contains("/sp/"))
            if (pathOnly.endsWith(".jpg") || pathOnly.endsWith(".jpeg") || pathOnly.endsWith(".gif") ||
                pathOnly.endsWith(".webp") || (pathOnly.endsWith(".png") && !pngContainer)
            ) continue
            if (seen.add(resolved)) candidates.add(resolved)
            if (candidates.size >= 8) break
        }
        if (candidates.isEmpty()) throw DiscoverException("JavPlayPro 当前作品没有可播放的正片资源")
        return Playback(candidates, playbackHeaders())
    }

    // 云端四源并发解析：对齐 iOS 的优先级与等待规则，不再“谁先返回用谁”。
    private val cloudPool = Executors.newFixedThreadPool(8) { runnable ->
        Thread(runnable, "jav-cloud-resolve").apply { isDaemon = true }
    }

    fun resolveSourceWithCloud(
        code: String,
        sourceId: String,
        cloud: com.hzs.mo.data.cloud.MOMCloudClient,
        timeoutMs: Int = 16_000,
    ): Playback {
        val spec = sourceSpec(sourceId)
        val normalized = normalizeCode(code)
        if (normalized.isEmpty()) throw DiscoverException("缺少番号，无法向 ${spec.title} 解析正片")
        if (!cloud.enabled) return JavLocalSources.resolve(normalized, sourceId)
        val item = cloud.javResolveItem(normalized, sourceId, timeoutMs = timeoutMs)
        return parseCloudPlayback(item, cloud.baseUrl, sourceId)
            ?: throw DiscoverException("MOM-Cloud 未返回 ${spec.title} 的可播放正片线路")
    }

    fun resolveWithCloud(code: String, cloud: com.hzs.mo.data.cloud.MOMCloudClient): Playback {
        if (!cloud.enabled) return resolveJavPlayPro(code)
        val normalized = normalizeCode(code)
        if (normalized.isEmpty()) throw DiscoverException("缺少番号，无法向 MOM-Cloud 解析正片")
        var lastError: Exception? = null
        val completion = ExecutorCompletionService<Pair<String, Playback>>(cloudPool)
        val futures = primarySources.map { spec ->
            completion.submit(Callable {
                spec.id to resolveSourceWithCloud(normalized, spec.id, cloud, timeoutMs = 9_000)
            })
        }
        val pending = primarySources.map { it.id }.toMutableSet()
        val ready = mutableMapOf<String, Playback>()
        fun chooseIfReady(): Playback? {
            return automaticSource(pending, ready.keys)?.let(ready::get)
        }
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(9_500)
        while (pending.isNotEmpty()) {
            val left = deadline - System.nanoTime()
            if (left <= 0) break
            val future = runCatching { completion.poll(left, TimeUnit.NANOSECONDS) }.getOrNull() ?: break
            try {
                val (sourceId, playback) = future.get()
                pending.remove(sourceId)
                ready[sourceId] = playback
            } catch (error: ExecutionException) {
                val finished = primarySources.firstOrNull { spec ->
                    futures[primarySources.indexOf(spec)] == future
                }?.id
                if (finished != null) pending.remove(finished)
                val cause = error.cause
                if (cause is Exception) lastError = cause
            } catch (_: Exception) {
                if (pending.size == 1) pending.clear()
            }
            chooseIfReady()?.let { chosen ->
                futures.forEach { it.cancel(true) }
                return chosen
            }
        }
        futures.forEach { it.cancel(true) }
        runCatching { return resolveJavPlayPro(normalized) }
        throw (lastError ?: DiscoverException("MOM-Cloud 未解析到 $normalized 的可播放线路"))
    }

    internal fun parseCloudPlayback(item: JSONObject, cloudBase: String, sourceId: String): Playback? {
        val spec = sourceSpec(sourceId)
        val entries = ArrayList<JSONObject>()
        when (val raw = item.opt("playback")) {
            is JSONArray -> for (i in 0 until raw.length()) raw.optJSONObject(i)?.let(entries::add)
            is JSONObject -> entries.add(raw)
        }
        val variants = ArrayList<Variant>()
        val seen = HashSet<String>()
        fun qualityOf(entry: JSONObject, child: JSONObject? = null): String {
            val raw = (child?.optString("quality") ?: "").trim().ifBlank {
                (child?.optString("resolution") ?: "").trim()
            }.ifBlank { entry.optString("quality").trim() }
            if (raw.isEmpty() || raw == "自动" || raw == "原画" || raw == "未知") return "未知"
            val resolution = Regex("""(?i)(\d{2,5})\s*[x×]\s*(\d{2,5})""").find(raw)
            if (resolution != null) {
                return JavQualityProbe.label(
                    resolution.groupValues[1].toIntOrNull() ?: 0,
                    resolution.groupValues[2].toIntOrNull() ?: 0,
                ).ifBlank { "未知" }
            }
            return raw.uppercase(Locale.ROOT)
        }
        fun addVariant(rawUrl: String?, entry: JSONObject, child: JSONObject? = null, index: Int = 0) {
            val text = rawUrl?.trim().orEmpty()
            if (text.isEmpty()) return
            val resolved = when {
                text.startsWith("http://") || text.startsWith("https://") -> text
                text.startsWith("/") -> cloudBase.trimEnd('/') + text
                else -> runCatching { URL(URL(cloudBase.trimEnd('/') + "/"), text).toString() }.getOrNull() ?: return
            }
            val lower = resolved.lowercase(Locale.ROOT)
            if (!lower.startsWith("http://") && !lower.startsWith("https://")) return
            val pathOnly = lower.substringBefore('?').substringBefore('#')
            val extension = pathOnly.substringAfterLast('.', "")
            val pngContainer = (extension == "png" || extension == "jplp" || extension == "jpvr") &&
                (lower.contains("javplaypro") || pathOnly.contains("/sp/") ||
                    entry.optString("container").equals("jplp", true))
            if (JavStreamFilter.isAdOrPreview(resolved, text)) return
            if (extension == "jpg" || extension == "jpeg" || extension == "gif" ||
                extension == "webp" || (extension == "png" && !pngContainer)
            ) return
            if (!seen.add(resolved)) return
            val headers = headersFrom(entry.optJSONObject("headers"))
            val quality = qualityOf(entry, child)
            val kind = when {
                sourceId == "123av" -> "m3u8"
                extension.isNotEmpty() -> extension
                else -> entry.optString("kind").ifBlank { "m3u8" }
            }
            val container = if (sourceId == "javplaypro" && pngContainer) "jplp" else entry.optString("container")
            variants.add(Variant(
                url = resolved,
                headers = headers,
                quality = quality,
                title = "MOM-Cloud · ${spec.title} · $quality",
                kind = kind,
                container = container,
            ))
        }
        for ((entryIndex, entry) in entries.withIndex()) {
            val entrySource = entry.optString("source_id").trim().lowercase(Locale.ROOT)
            if (entrySource.isNotEmpty() && entrySource != sourceId) continue
            val children = entry.optJSONArray("streams")
            if (children != null && children.length() > 0) {
                for (i in 0 until children.length()) {
                    val child = children.optJSONObject(i) ?: continue
                    addVariant(child.optString("url").ifBlank { child.optString("playlist_url") }, entry, child, i)
                }
            } else {
                listOf("play_url", "url", "playlist_url", "master_playlist_url").forEach { key ->
                    addVariant(entry.optString(key), entry, null, entryIndex)
                }
            }
            if (variants.size >= 16) break
        }
        if (variants.isEmpty()) return null
        val limited = variants.take(16)
        return Playback(
            candidates = limited.map { it.url },
            headers = limited.first().headers,
            sourceId = sourceId,
            variants = limited,
        )
    }

    private fun headersFrom(obj: JSONObject?): Map<String, String> {
        if (obj == null) return emptyMap()
        val out = LinkedHashMap<String, String>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = obj.optString(key).trim()
            if (key.isNotBlank() && value.isNotBlank()) out[key] = value
        }
        return out
    }
}
