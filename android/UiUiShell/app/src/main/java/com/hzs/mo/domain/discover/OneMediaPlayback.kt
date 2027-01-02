package com.hzs.mo.domain.discover

import java.util.Locale
import kotlin.math.min

/**
 * ONE 媒体播放与详情展示的纯 Kotlin 规则（对齐 MOM 0.12.1 OneArticle / OneStore / OneSourceProbe）：
 *  - directVideoPaths 排序与占位片过滤（model 6 点播不再先命中统一占位视频）；
 *  - HLS 路径选择、媒体域名展开与基础请求头（不带账号 token）；
 *  - 收藏/播放/相似度格式化等可在 JVM 单测直接断言的纯函数。
 */
object OneMediaPlayback {
    const val PLACEHOLDER_VIDEO = "onefxxku0326.mp4"

    /** 对齐 OneEffectiveConfig.builtinUserAgent（桌面 Chrome UA，媒体 CDN 只认这组基础头）。 */
    const val DEFAULT_MEDIA_UA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private val THUMBNAIL_PATTERN = Regex("""_thumbnail(\.[A-Za-z0-9]+)(?=$|[?#])""")

    /** Swift OneArticle.directVideoPaths：model 6 优先 video_download → video_file → preview_video → video；影视按 download → video → file → preview。 */
    fun directVideoPaths(
        modelId: Int,
        videoDownload: String?,
        video: String?,
        videoFile: String?,
        previewVideo: String?,
    ): List<String> {
        val ordered = if (modelId == 6) {
            listOf(videoDownload, videoFile, previewVideo, video)
        } else {
            listOf(videoDownload, video, videoFile, previewVideo)
        }
        val result = ArrayList<String>()
        for (candidate in ordered) {
            val value = candidate?.trim().orEmpty()
            if (value.isEmpty()) continue
            if (value.lowercase(Locale.ROOT).contains(PLACEHOLDER_VIDEO)) continue
            if (!result.contains(value)) result.add(value)
        }
        return result
    }

    /** Swift OneArticle.hlsPath：video_hls 优先，空时回退 video_hls_h265（对应 hlsPreferH264 = true）。 */
    fun preferredHlsPath(videoHls: String?, videoHlsH265: String?, preferH264: Boolean = true): String? {
        val h264 = videoHls?.trim().orEmpty()
        val h265 = videoHlsH265?.trim().orEmpty()
        if (preferH264) {
            return h264.ifEmpty { h265 }.ifEmpty { null }
        }
        return h265.ifEmpty { h264 }.ifEmpty { null }
    }

    /** Swift OneArticle.hasFullVideoDownload：video_download 非空且不是占位视频。 */
    fun hasFullVideoDownload(videoDownload: String?): Boolean {
        val value = videoDownload?.trim().orEmpty()
        return value.isNotEmpty() && !value.lowercase(Locale.ROOT).contains(PLACEHOLDER_VIDEO)
    }

    /** 文章视频字段丰富度评分（旧协议多轮详情挑最优结果的依据）。 */
    fun videoRichness(
        videoDownload: String?,
        video: String?,
        videoFile: String?,
        previewVideo: String?,
        videoHls: String?,
        videoHlsH265: String?,
    ): Int {
        var score = 0
        for (candidate in listOf(videoDownload, video, videoFile, previewVideo, videoHls, videoHlsH265)) {
            val value = candidate?.trim().orEmpty()
            if (value.isEmpty()) continue
            if (value.lowercase(Locale.ROOT).contains(PLACEHOLDER_VIDEO)) continue
            score += 1
        }
        if (hasFullVideoDownload(videoDownload)) score += 10
        return score
    }

    /** 每个相对路径展开为同一组线路（Swift absoluteURLs）；已知绝对 URL 原样保留并去重。 */
    fun expand(paths: List<String>, hosts: List<String>): List<String> {
        val result = ArrayList<String>()
        val seen = HashSet<String>()
        for (raw in paths) {
            val path = raw.trim()
            if (path.isEmpty()) continue
            if (path.startsWith("http://") || path.startsWith("https://")) {
                if (seen.add(path)) result.add(path)
                continue
            }
            val suffix = if (path.startsWith("/")) path else "/$path"
            for (host in hosts) {
                val base = host.trim().trimEnd('/')
                if (base.isEmpty()) continue
                val url = base + suffix
                if (seen.add(url)) result.add(url)
            }
        }
        return result
    }

    /** Swift OneStore.playbackPlan：UA / Accept / Referer，Referer 取当前 API 源站根地址，不携带 token。 */
    fun playbackHeaders(refererHost: String): Map<String, String> {
        val base = refererHost.trim().trimEnd('/').ifEmpty { "https://api.em1oifd0.com" }
        return linkedMapOf(
            "User-Agent" to DEFAULT_MEDIA_UA,
            "Accept" to "*/*",
            "Referer" to "$base/",
        )
    }

    /** 封面候选：去掉 `_thumbnail` 的原图优先，再退回缩略图；字段顺序 thumb/thumbnail/video_cover/cover/cover_path。 */
    fun coverCandidates(
        thumb: String?,
        thumbnail: String?,
        videoCover: String?,
        cover: String?,
        coverPath: String?,
    ): List<String> {
        val result = ArrayList<String>()
        for (candidate in listOf(thumb, thumbnail, videoCover, cover, coverPath)) {
            val value = candidate?.trim().orEmpty()
            if (value.isEmpty()) continue
            val original = THUMBNAIL_PATTERN.replace(value) { match -> match.groupValues[1] }
            if (!result.contains(original)) result.add(original)
            if (original != value && !result.contains(value)) result.add(value)
        }
        return result
    }

    /** Swift OneStore.countText：≥1 亿显示 x.x亿，≥1 万显示 x.x万，其他原样，空/≤0 显示 0。 */

    /** ONE 播放器倍速档位：对齐 MOMPlayerView 的 0.75x / 1x / 1.25x / 1.5x / 2x 循环切换。 */
    val SPEED_STEPS: List<Float> = listOf(0.75f, 1.0f, 1.25f, 1.5f, 2.0f)

    fun speedClamp(value: Float): Float {
        if (!value.isFinite()) return 1f
        return value.coerceIn(0.5f, 2.0f)
    }

    fun speedNext(current: Float): Float {
        val safe = speedClamp(current)
        val index = SPEED_STEPS.indexOfFirst { kotlin.math.abs(it - safe) < 0.03f }
        return if (index >= 0) SPEED_STEPS[(index + 1) % SPEED_STEPS.size] else SPEED_STEPS[0]
    }

    /** 显示格式与原生 C++ 侧一致：去掉多余的尾零，例如 1x / 1.5x / 1.25x。 */
    fun speedLabel(value: Float): String {
        val safe = speedClamp(value)
        var text = String.format(Locale.ROOT, "%.2f", safe)
        text = text.trimEnd('0').trimEnd('.')
        return text + "x"
    }

    fun countText(value: Int?): String {
        val v = value ?: 0
        if (v <= 0) return "0"
        if (v >= 100_000_000) return String.format(Locale.ROOT, "%.1f亿", v / 100_000_000.0)
        if (v >= 10_000) return String.format(Locale.ROOT, "%.1f万", v / 10_000.0)
        return v.toString()
    }

    /** 播放时间：不足 1 小时 mm:ss，超过 1 小时 hh:mm:ss（向下取整，非法输入按 0）。 */
    fun clock(ms: Long): String {
        val total = if (ms > 0) (ms / 1000L) else 0L
        val hours = total / 3600L
        val minutes = (total % 3600L) / 60L
        val seconds = total % 60L
        return if (hours > 0) {
            String.format(Locale.ROOT, "%02d:%02d:%02d", hours, minutes, seconds)
        } else {
            String.format(Locale.ROOT, "%02d:%02d", minutes, seconds)
        }
    }

    /** Swift OneDetailView.normalizedTitle：小写后仅保留字母与数字。 */
    fun normalizedTitle(text: String): String =
        text.lowercase(Locale.ROOT).filter { it.isLetterOrDigit() }

    /** Swift OneDetailView.titleSimilarity：归一化标题的编辑距离相似度。 */
    fun titleSimilarity(lhs: String, rhs: String): Double {
        val a = normalizedTitle(lhs)
        val b = normalizedTitle(rhs)
        if (a.isEmpty() || b.isEmpty()) return if (a.isEmpty() && b.isEmpty()) 1.0 else 0.0
        if (a == b) return 1.0
        var previous = IntArray(b.length + 1) { it }
        var current = IntArray(b.length + 1)
        for (i in 1..a.length) {
            current[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                current[j] = min(previous[j] + 1, min(current[j - 1] + 1, previous[j - 1] + cost))
            }
            val swap = previous
            previous = current
            current = swap
        }
        val distance = previous[b.length]
        return 1.0 - distance.toDouble() / maxOf(a.length, b.length).toDouble()
    }

    /** Swift OneDetailView.collectionTitle：所有标题的公共前缀，去掉标点空白后不足 4 字则回退种子标题。 */
    fun collectionTitle(seed: String, others: List<String>): String {
        val titles = listOf(seed) + others
        var prefix = titles.firstOrNull().orEmpty()
        for (title in titles.drop(1)) {
            var i = 0
            val limit = min(prefix.length, title.length)
            while (i < limit && prefix[i] == title[i]) i++
            prefix = prefix.substring(0, i)
            if (prefix.length < 4) break
        }
        val trimmed = prefix.trim { it.isWhitespace() || !it.isLetterOrDigit() }
        return if (trimmed.length >= 4) trimmed else seed
    }
}
