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

    data class Playback(
        val candidates: List<String>,
        val headers: Map<String, String>,
    )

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

    // 云端四源并发解析：对齐上游 iOS 云模式（元数据后并行请求四个单源，哪个先返回可用即起播）。
    private val cloudPool = Executors.newFixedThreadPool(8) { runnable ->
        Thread(runnable, "jav-cloud-resolve").apply { isDaemon = true }
    }

    /**
     * MOM-Cloud 播放解析：并行向云端请求 JAV 四源播放地址（JavPlayPro / 123AV / JavDay / Jable），
     * 取最先返回且有可用线路的源及其 headers；全部失败或 9 秒未返回时回退本机 JavPlayPro 解析。
     */
    fun resolveWithCloud(code: String, cloud: com.hzs.mo.data.cloud.MOMCloudClient): Playback {
        if (!cloud.enabled) return resolveJavPlayPro(code)
        val normalized = normalizeCode(code)
        if (normalized.isEmpty()) throw DiscoverException("缺少番号，无法向 MOM-Cloud 解析正片")
        var lastError: Exception? = null
        val completion = ExecutorCompletionService<Playback?>(cloudPool)
        val futures = listOf("javplaypro", "123av", "javday", "jable").map { source ->
            completion.submit(Callable {
                val item = cloud.javResolveItem(normalized, source, timeoutMs = 9000)
                parseCloudPlayback(item, cloud.baseUrl)
            })
        }
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(9500)
        var remaining = 4
        while (remaining > 0) {
            val left = deadline - System.nanoTime()
            if (left <= 0) break
            val future = runCatching { completion.poll(left, TimeUnit.NANOSECONDS) }.getOrNull()
            if (future == null) break
            remaining -= 1
            try {
                val parsed = future.get()
                if (parsed != null && parsed.candidates.isNotEmpty()) {
                    futures.forEach { it.cancel(true) }
                    return parsed
                }
            } catch (error: ExecutionException) {
                val cause = error.cause
                if (cause is Exception) lastError = cause
            } catch (_: Exception) {
            }
        }
        futures.forEach { it.cancel(true) }
        runCatching { return resolveJavPlayPro(normalized) }
        throw (lastError ?: DiscoverException("MOM-Cloud 未解析到 $normalized 的可播放线路"))
    }

    private fun parseCloudPlayback(item: JSONObject, cloudBase: String): Playback? {
        val entries = ArrayList<JSONObject>()
        when (val raw = item.opt("playback")) {
            is JSONArray -> for (i in 0 until raw.length()) raw.optJSONObject(i)?.let(entries::add)
            is JSONObject -> entries.add(raw)
        }
        for (entry in entries) {
            val headers = headersFrom(entry.optJSONObject("headers"))
            val rawUrls = ArrayList<String>()
            fun addUrl(value: String?) {
                val text = value?.trim().orEmpty()
                if (text.isNotEmpty() && text !in rawUrls) rawUrls.add(text)
            }
            addUrl(entry.optString("url"))
            addUrl(entry.optString("play_url"))
            addUrl(entry.optString("playlist_url"))
            addUrl(entry.optString("master_playlist_url"))
            entry.optJSONArray("streams")?.let { streams ->
                for (i in 0 until streams.length()) {
                    val child = streams.optJSONObject(i) ?: continue
                    addUrl(child.optString("url").ifBlank { child.optString("playlist_url") })
                }
            }
            val candidates = ArrayList<String>()
            for (rawUrl in rawUrls) {
                val resolved = when {
                    rawUrl.startsWith("http://") || rawUrl.startsWith("https://") -> rawUrl
                    rawUrl.startsWith("/") -> cloudBase.trimEnd('/') + rawUrl
                    else -> runCatching { URL(URL(cloudBase.trimEnd('/') + "/"), rawUrl).toString() }.getOrNull() ?: continue
                }
                val lower = resolved.lowercase(Locale.ROOT)
                if (!lower.startsWith("http://") && !lower.startsWith("https://")) continue
                val pathOnly = lower.substringBefore('?').substringBefore('#')
                val pngContainer = (pathOnly.endsWith(".png") || pathOnly.endsWith(".jplp") || pathOnly.endsWith(".jpvr")) &&
                    (lower.contains("javplaypro") || pathOnly.contains("/sp/") ||
                        entry.optString("container").equals("jplp", true))
                if (JavStreamFilter.isAdOrPreview(resolved, rawUrl)) continue
                if (pathOnly.endsWith(".jpg") || pathOnly.endsWith(".jpeg") || pathOnly.endsWith(".gif") ||
                    pathOnly.endsWith(".webp") || (pathOnly.endsWith(".png") && !pngContainer)
                ) continue
                if (resolved !in candidates) candidates.add(resolved)
                if (candidates.size >= 8) break
            }
            if (candidates.isNotEmpty()) {
                val finalHeaders = headers.ifEmpty { playbackHeaders() }
                return Playback(candidates, finalHeaders)
            }
        }
        return null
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
