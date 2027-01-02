package com.hzs.mo.data.discover

import java.net.URI

/**
 * JavDay（dadi2026 视频 CDN）HLS 播放列表净化，逐行对齐 iOS MOMJav/JavPlaylistFilter.swift：
 *  - 仅对 dadi2026.com / dadi260522 / 已知广告目录 `/20261009/RCP0FQBQ/` 生效；
 *  - 只保留与 variant 所在目录一致的媒体分片及其 EXTINF/KEY/MAP 标签；
 *  - 广告分片块与 `#EXT-X-DISCONTINUITY` 一并剔除；master 播放列表原样保留。
 */
object JavPlaylistFilter {
    data class Result(val text: String, val removedSegments: Int, val keptSegments: Int)

    private val headerPrefixes = listOf(
        "#EXTM3U",
        "#EXT-X-VERSION",
        "#EXT-X-TARGETDURATION",
        "#EXT-X-MEDIA-SEQUENCE",
        "#EXT-X-PLAYLIST-TYPE",
        "#EXT-X-INDEPENDENT-SEGMENTS",
        "#EXT-X-START",
        "#EXT-X-DISCONTINUITY-SEQUENCE",
    )

    fun shouldFilter(text: String, baseURL: String): Boolean {
        val host = runCatching { URI(baseURL).host }.getOrNull()?.lowercase().orEmpty()
        if (host.contains("dadi2026.com") || host.contains("dadi260522")) return true
        return text.contains("/20261009/RCP0FQBQ/")
    }

    fun normalizedDirectory(url: String): String {
        val path = runCatching { URI(url).path }.getOrNull().orEmpty()
        val directory = path.substringBeforeLast('/', "")
        val collapsed = StringBuilder()
        var previousSlash = false
        for (ch in directory) {
            if (ch == '/') {
                if (previousSlash) continue
                previousSlash = true
            } else {
                previousSlash = false
            }
            collapsed.append(ch)
        }
        return collapsed.toString().trim('/')
    }

    fun filterAdSegments(text: String, baseURL: String): Result {
        if (!text.contains("#EXTINF")) return Result(text, 0, 0)
        if (!shouldFilter(text, baseURL)) return Result(text, 0, 0)
        val targetDirectory = normalizedDirectory(baseURL)
        if (targetDirectory.isEmpty()) return Result(text, 0, 0)

        val lines = text.replace("\r\n", "\n").replace('\r', '\n').split('\n')
        val output = ArrayList<String>()
        val pendingTags = ArrayList<String>()
        var kept = 0
        var removed = 0
        for (rawLine in lines) {
            val line = rawLine.trim()
            if (line.isEmpty()) continue
            if (line.startsWith("#")) {
                if (line == "#EXT-X-DISCONTINUITY") continue
                if (line.startsWith("#EXT-X-ENDLIST")) {
                    output.addAll(pendingTags)
                    pendingTags.clear()
                    output.add(line)
                    continue
                }
                if (headerPrefixes.any { line.startsWith(it) } && pendingTags.isEmpty()) {
                    output.add(line)
                    continue
                }
                pendingTags.add(line)
                continue
            }
            val absolute = runCatching { URI(baseURL).resolve(line).toString() }.getOrNull()
            if (absolute == null) {
                pendingTags.clear()
                removed += 1
                continue
            }
            if (normalizedDirectory(absolute) == targetDirectory) {
                output.addAll(pendingTags)
                output.add(line)
                kept += 1
            } else {
                removed += 1
            }
            pendingTags.clear()
        }
        if (removed <= 0 || kept <= 0) return Result(text, 0, kept)
        return Result(output.joinToString("\n") + "\n", removed, kept)
    }
}
