package com.hzs.mo.ui.player

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.nio.charset.Charset
import java.util.Locale

/** 一条字幕轨道；path 为本地字幕文件路径（在线下载与本地导入都会落盘）。 */
data class SubtitleTrack(
    val path: String,
    val title: String,
    val language: String,
    val isOnline: Boolean,
) {
    val languagePriority: Int get() = SubtitleParser.languagePriority(language, title)
    val label: String get() = "$title · $language"
}

/** 单条字幕时间轴（毫秒）。 */
data class SubtitleCue(val startMs: Long, val endMs: Long, val text: String)

/** 在线字幕候选（SubtitleCat / 迅雷字幕）。 */
data class SubtitleCandidate(
    val id: String,
    val fileName: String,
    val language: String,
    val releaseName: String,
    val downloadURL: String,
    val sourceName: String,
) {
    val languagePriority: Int get() = SubtitleParser.languagePriority(language, fileName)
}

/**
 * 字幕解析与检索纯逻辑（对齐 MOM 0.12.1 `MOMCaptionRenderer` / `MOMSubtitleService` 的对外口径）：
 * 支持 SRT / WebVTT / ASS / SSA 的常见文本字幕，不依赖 Android 类，便于宿主机单测。
 */
object SubtitleParser {
    private val timeToken = Regex("""(\d{1,3}:\d{1,2}:\d{2}(?:[.,]\d{1,3})?|\d{1,2}:\d{2}(?:[.,]\d{1,3})?)""")
    private val htmlTag = Regex("""<[^>]+>""")
    private val assOverride = Regex("""\{[^}]*\}""")

    fun fileExtension(text: String): String? {
        val head = text.trimStart('\uFEFF', ' ', '\t', '\r', '\n').take(4096)
        if (head.startsWith("[Script Info]", ignoreCase = true) || head.contains(Regex("""(?m)^\s*Dialogue\s*:"""))) return "ass"
        if (head.startsWith("WEBVTT", ignoreCase = true)) return "vtt"
        if (head.contains("-->")) return "srt"
        return null
    }

    fun parseTimeMs(raw: String): Long? {
        val token = raw.trim().replace(',', '.')
        val parts = token.split(':')
        if (parts.size !in 2..3) return null
        val msPart: Long
        val h: Long
        val m: Long
        val s: Long
        if (parts.size == 3) {
            h = parts[0].toLongOrNull() ?: return null
            m = parts[1].toLongOrNull() ?: return null
            val sec = parts[2].split('.')
            s = sec[0].toLongOrNull() ?: return null
            msPart = fractionMs(sec.getOrNull(1))
        } else {
            h = 0
            m = parts[0].toLongOrNull() ?: return null
            val sec = parts[1].split('.')
            s = sec[0].toLongOrNull() ?: return null
            msPart = fractionMs(sec.getOrNull(1))
        }
        if (m < 0 || m > 59 || s < 0 || s > 60) return null
        return ((h * 3600 + m * 60 + s) * 1000 + msPart).coerceAtLeast(0)
    }

    private fun fractionMs(part: String?): Long {
        if (part.isNullOrEmpty()) return 0
        val digits = part.filter { it.isDigit() }.take(3)
        if (digits.isEmpty()) return 0
        return when (digits.length) {
            1 -> digits.toLong() * 100
            2 -> digits.toLong() * 10
            else -> digits.toLong()
        }
    }

    private fun cleanText(raw: String, ass: Boolean = false): String {
        var value = raw
        if (ass) value = value.replace("\\N", "\n").replace("\\n", "\n")
        value = value.replace(assOverride, "")
        value = value.replace(htmlTag, "")
        return value.split('\n').joinToString("\n") { it.trim() }.trim()
    }

    fun parseCues(rawText: String): List<SubtitleCue> {
        val text = rawText.removePrefix("\uFEFF").replace("\r\n", "\n").replace('\r', '\n')
        if (text.isBlank()) return emptyList()
        val kind = fileExtension(text) ?: return emptyList()
        val cues = if (kind == "ass") parseAss(text) else parseBlock(text)
        return cues.filter { it.endMs > it.startMs && it.text.isNotBlank() }
            .sortedBy { it.startMs }
            .let { dedupeOverlaps(it) }
    }

    private fun dedupeOverlaps(sorted: List<SubtitleCue>): List<SubtitleCue> {
        if (sorted.size < 2) return sorted
        val result = ArrayList<SubtitleCue>(sorted.size)
        for (cue in sorted) {
            if (result.isEmpty()) {
                result.add(cue)
                continue
            }
            val last = result.last()
            if (cue.startMs == last.startMs && cue.endMs == last.endMs && cue.text == last.text) continue
            result.add(cue)
        }
        return result
    }

    private fun parseBlock(text: String): List<SubtitleCue> {
        val result = ArrayList<SubtitleCue>()
        val lines = text.split('\n')
        var i = 0
        while (i < lines.size) {
            val line = lines[i].trim()
            i++
            if (line.isEmpty() || line.equals("WEBVTT", true) || line.startsWith("NOTE", true) ||
                line.startsWith("STYLE", true) || line.startsWith("REGION", true)
            ) continue
            if (!line.contains("-->")) continue
            val times = line.split("-->")
            if (times.size < 2) continue
            val startToken = timeToken.find(times[0])?.value ?: continue
            val endToken = timeToken.find(times[1])?.value ?: continue
            val start = parseTimeMs(startToken) ?: continue
            val end = parseTimeMs(endToken) ?: continue
            val body = ArrayList<String>()
            while (i < lines.size && lines[i].isNotBlank()) {
                val next = lines[i].trim()
                if (next.contains("-->")) break
                body.add(next)
                i++
            }
            val value = cleanText(body.joinToString("\n"))
            if (value.isNotEmpty()) result.add(SubtitleCue(start, end, value))
        }
        return result
    }

    private fun parseAss(text: String): List<SubtitleCue> {
        val result = ArrayList<SubtitleCue>()
        for (line in text.split('\n')) {
            val trimmed = line.trim()
            if (!trimmed.startsWith("Dialogue:", ignoreCase = true)) continue
            val payload = trimmed.substringAfter(':').trimStart()
            val fields = payload.split(',', limit = 10)
            if (fields.size < 10) continue
            val start = parseTimeMs(fields[1].trim()) ?: continue
            val end = parseTimeMs(fields[2].trim()) ?: continue
            val value = cleanText(fields[9], ass = true)
            if (value.isNotEmpty()) result.add(SubtitleCue(start, end, value))
        }
        return result
    }

    /** 二分命中当前时间轴字幕；空档返回 null。 */
    fun cueAt(cues: List<SubtitleCue>, positionMs: Long): SubtitleCue? {
        if (cues.isEmpty()) return null
        var low = 0
        var high = cues.size - 1
        var candidate = -1
        while (low <= high) {
            val mid = (low + high) ushr 1
            if (cues[mid].startMs <= positionMs) {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        var index = candidate
        var checked = 0
        while (index >= 0 && checked < 4) {
            val cue = cues[index]
            if (positionMs >= cue.startMs && positionMs < cue.endMs) return cue
            index--
            checked++
        }
        return null
    }

    fun languagePriority(language: String, title: String): Int {
        val lower = (language + " " + title).lowercase(Locale.ROOT)
        if (lower.contains("zh-cn") || lower.contains("chs") || lower.contains("简体") || lower.contains("简中") ||
            lower.contains("zh-hans") || lower.contains("zh_cn")
        ) return 5
        if (lower.contains("zh-tw") || lower.contains("cht") || lower.contains("繁体") || lower.contains("繁中") ||
            lower.contains("zh-hant") || lower.contains("zh_tw")
        ) return 4
        if (lower.contains("zh") || lower.contains("中文") || lower.contains("chinese")) return 3
        if (lower.contains("en") || lower.contains("英文") || lower.contains("english")) return 1
        return 2
    }

    fun languageName(name: String): String = when (languagePriority("", name)) {
        5 -> "简体中文"
        4 -> "繁体中文"
        1 -> "English"
        else -> "中文"
    }

    /** 内容级中文检测：优先汉字数量不低于假名/韩文，过滤纯日文/韩文字幕。 */
    fun containsChineseText(text: String): Boolean {
        var cjk = 0
        var kanaOrHangul = 0
        for (ch in text) {
            val code = ch.code
            if (code <= 0x20) continue
            if (code in 0x4E00..0x9FFF) cjk++
            else if (code in 0x3040..0x30FF || code in 0xAC00..0xD7AF) kanaOrHangul++
        }
        return cjk >= 8 && cjk >= kanaOrHangul
    }

    /** 从标题/番号文本提取归一化番号（如 SNOS-334、200GANA-2245）。 */
    fun extractCode(text: String): String? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null
        val first = Regex("""(?i)(?<![A-Z0-9])([A-Z]{2,10})[-_ ]?(\d{2,5})(?![0-9])""").find(trimmed)
        if (first != null) {
            return first.groupValues[1].uppercase(Locale.ROOT) + "-" + first.groupValues[2]
        }
        val second = Regex("""(?i)(?<![A-Z0-9])(\d{2,4})([A-Z]{2,10})[-_ ]?(\d{2,5})(?![0-9])""").find(trimmed)
        if (second != null) {
            return second.groupValues[1] + second.groupValues[2].uppercase(Locale.ROOT) + "-" + second.groupValues[3]
        }
        return null
    }
}

/**
 * 本地字幕库（对齐 `MOMCaptionStore` 关键口径）：
 * 按视频标题分目录保存，按视频记忆选中轨与偏移，显式关闭用 "__none__" 记忆，
 * 未指定时默认自动选择优先级 >= 3 的中文字幕。
 */
class PlayerSubtitleStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("mom_player_subtitles", Context.MODE_PRIVATE)

    private fun safeKey(value: String): String {
        val base = value.trim().ifEmpty { "video" }
        return base.map { ch ->
            if (ch.isLetterOrDigit() || ch == '-' || ch == '_' || ch == '.') ch else '_'
        }.joinToString("").take(96).ifEmpty { "video" }
    }

    private fun dirFor(videoKey: String): File =
        File(File(context.filesDir, "MOM/Subtitles"), safeKey(videoKey)).apply { mkdirs() }

    fun tracks(videoKey: String): List<SubtitleTrack> {
        val dir = dirFor(videoKey)
        val files = dir.listFiles { file ->
            file.isFile && file.extension.lowercase(Locale.ROOT) in setOf("srt", "vtt", "ass", "ssa")
        } ?: emptyArray()
        return files.map { file ->
            val name = file.nameWithoutExtension
            SubtitleTrack(file.absolutePath, name, SubtitleParser.languageName(name), isOnline = true)
        }.sortedWith(compareByDescending<SubtitleTrack> { it.languagePriority }.thenBy { it.title })
    }

    private fun selectedKey(videoKey: String) = "sel_" + safeKey(videoKey)
    private fun offsetKey(path: String) = "off_" + Integer.toHexString(path.hashCode())

    fun selectedTrack(videoKey: String, tracks: List<SubtitleTrack> = tracks(videoKey)): SubtitleTrack? {
        val stored = prefs.getString(selectedKey(videoKey), null)
        if (stored == NONE) return null
        if (!stored.isNullOrEmpty()) {
            tracks.firstOrNull { it.path == stored }?.let { return it }
        }
        return tracks.firstOrNull { it.languagePriority >= 3 }
    }

    fun select(videoKey: String, track: SubtitleTrack?) {
        prefs.edit().putString(selectedKey(videoKey), track?.path ?: NONE).apply()
    }

    fun offsetSeconds(track: SubtitleTrack): Double =
        prefs.getFloat(offsetKey(track.path), 0f).toDouble().coerceIn(-60.0, 60.0)

    fun setOffset(track: SubtitleTrack, seconds: Double) {
        val safe = seconds.coerceIn(-60.0, 60.0)
        prefs.edit().apply {
            if (kotlin.math.abs(safe) < 0.001) remove(offsetKey(track.path)) else putFloat(offsetKey(track.path), safe.toFloat())
        }.apply()
    }

    /** 保存在线下载/本地导入的字幕文本；不是可识别字幕格式返回 null。 */
    fun saveSubtitle(text: String, fileName: String, videoKey: String): SubtitleTrack? {
        val ext = SubtitleParser.fileExtension(text) ?: return null
        val rawBase = fileName.trim().substringBeforeLast('.').ifEmpty { "subtitle" }
        val base = rawBase.map { ch ->
            if (ch.isLetterOrDigit() || ch == '-' || ch == '_' || ch == '.' || ch in '\u4e00'..'\u9fff') ch else '_'
        }.joinToString("").take(72).ifEmpty { "subtitle" }
        val dir = dirFor(videoKey)
        val target = File(dir, "$base.$ext")
        return runCatching {
            target.writeText(text, Charsets.UTF_8)
            val name = target.nameWithoutExtension
            SubtitleTrack(target.absolutePath, name, SubtitleParser.languageName(name), isOnline = true)
        }.getOrNull()
    }

    fun loadCues(track: SubtitleTrack): List<SubtitleCue> = loadCues(track.path)

    fun loadCues(path: String): List<SubtitleCue> {
        val file = File(path)
        if (!file.isFile) return emptyList()
        val bytes = runCatching { file.readBytes() }.getOrNull() ?: return emptyList()
        val utf8 = String(bytes, Charsets.UTF_8).removePrefix("\uFEFF")
        val replacements = utf8.count { it == '\uFFFD' }
        val text = if (replacements > 2) {
            runCatching { String(bytes, Charset.forName("GB18030")) }.getOrDefault(utf8)
        } else {
            utf8
        }
        return SubtitleParser.parseCues(text)
    }

    companion object {
        private const val NONE = "__none__"
    }
}

/**
 * 在线字幕搜索/下载（逐条对齐 `MOMSubtitleService`）：
 * SubtitleCat 搜索页 → 详情页 → 简中/繁中/英文直链；迅雷字幕 JSON。
 * 所有 URL 做 host/path/后缀白名单校验，UTF-8 文本最大 4MB，网络失败返回空候选。
 */
object PlayerSubtitleSearchService {
    private const val MAX_BYTES = 4 * 1024 * 1024
    private const val UA =
        "Mozilla/5.0 (Linux; Android 15; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36"

    private fun fetchData(url: String, accept: String): ByteArray? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 25000
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", UA)
                setRequestProperty("Accept", accept)
                setRequestProperty("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.6")
                setRequestProperty("Cache-Control", "no-cache")
            }
            if (connection.responseCode != 200) return null
            val input = connection.inputStream ?: return null
            input.use { stream ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > MAX_BYTES) return null
                }
                out.toByteArray()
            }
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun fetchText(url: String, accept: String): String? {
        val data = fetchData(url, accept) ?: return null
        return String(data, Charsets.UTF_8)
    }

    fun search(code: String, title: String): List<SubtitleCandidate> {
        val rawCode = code.trim()
        val trimmedTitle = title.trim()
        val extracted = SubtitleParser.extractCode(rawCode) ?: SubtitleParser.extractCode(trimmedTitle)
        val normalized = if (rawCode.isEmpty()) trimmedTitle else rawCode
        val lookupCode = when {
            extracted != null -> extracted
            rawCode.isNotEmpty() && rawCode.length <= 24 -> rawCode
            else -> trimmedTitle
        }
        val catQuery = if (rawCode.length >= 3) rawCode else trimmedTitle
        val xunleiQuery = extracted ?: if (looksLikeCode(normalized)) normalized else catQuery
        if (catQuery.length < 3 && xunleiQuery.length < 3) return emptyList()
        val merged = ArrayList<SubtitleCandidate>()
        merged.addAll(subtitleCatCandidates(catQuery, lookupCode))
        merged.addAll(xunleiCandidates(xunleiQuery))
        val seen = HashSet<String>()
        return merged.filter { seen.add(it.downloadURL) }
            .sortedWith(compareByDescending<SubtitleCandidate> { it.languagePriority }.thenBy { it.fileName })
    }

    private fun looksLikeCode(value: String): Boolean {
        val trimmed = value.trim()
        if (trimmed.length !in 3..20 || trimmed.contains(' ')) return false
        return SubtitleParser.extractCode(trimmed) != null || Regex("^[A-Za-z0-9_-]+$").matches(trimmed)
    }

    private fun normalizeCode(value: String): String =
        value.uppercase(Locale.ROOT).filter { it.isLetterOrDigit() }

    private fun titleMatchesCode(title: String, code: String): Boolean {
        val normalized = normalizeCode(code)
        if (normalized.isEmpty()) return false
        if (normalizeCode(title).contains(normalized)) return true
        val letters = code.takeWhile { it.isLetter() }
        val digits = code.filter { it.isDigit() }
        if (letters.isEmpty() || digits.isEmpty()) return false
        val pattern = Regex("(?i)(?<![A-Za-z0-9])" + Regex.escape(letters) + "[-_ ]?" + digits + "(?![A-Za-z0-9])")
        return pattern.containsMatchIn(title)
    }

    private fun cleanHtml(value: String): String {
        val stripped = value.replace(Regex("<[^>]+>"), "")
        return stripped
            .replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
            .replace("&quot;", "\"").replace("&#39;", "'").replace("&nbsp;", " ")
            .trim()
    }

    private fun resolve(base: String, href: String): URL? = runCatching { URL(URL(base), href) }.getOrNull()

    private fun validateSubtitleCat(url: URL, suffix: String): URL? {
        if (url.protocol.lowercase(Locale.ROOT) != "https") return null
        if (url.host.lowercase(Locale.ROOT) != "www.subtitlecat.com") return null
        if (url.port != -1 && url.port != 443) return null
        if (url.userInfo != null || url.query != null || url.ref != null) return null
        val path = url.path
        if (!path.startsWith("/subs/")) return null
        val pieces = path.split('/')
        if (pieces.size != 4) return null
        if (pieces[2].isEmpty() || !pieces[2].all { it.isDigit() }) return null
        if (suffix.isNotEmpty() && !path.lowercase(Locale.ROOT).endsWith(suffix.lowercase(Locale.ROOT))) return null
        return url
    }

    private fun subtitleCatCandidates(query: String, code: String): List<SubtitleCandidate> {
        val encoded = URLEncoder.encode(query, "UTF-8")
        val html = fetchText("https://www.subtitlecat.com/index.php?search=$encoded", "text/html") ?: return emptyList()
        val table = Regex("""(?is)<table[^>]*class="[^"]*sub-table[^"]*"[^>]*>(.*?)</table>""")
            .find(html)?.groupValues?.get(1) ?: return emptyList()
        data class Link(val url: URL, val title: String)
        val links = ArrayList<Link>()
        val seenLinks = HashSet<String>()
        val anchor = Regex("""(?is)<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>""")
        for (match in anchor.findAll(table)) {
            val href = match.groupValues[1]
            val title = cleanHtml(match.groupValues[2])
            val base = "https://www.subtitlecat.com/"
            val resolved = resolve(base, href) ?: continue
            val validated = validateSubtitleCat(resolved, ".html") ?: continue
            if (code.isNotEmpty() && looksLikeCode(code) && !titleMatchesCode(title, code)) continue
            if (!seenLinks.add(validated.toString())) continue
            links.add(Link(validated, title))
            if (links.size >= 12) break
        }
        val result = ArrayList<SubtitleCandidate>()
        val suffixes = listOf("-zh-CN.srt" to "简体中文", "-zh-TW.srt" to "繁体中文", "-en.srt" to "English")
        for (link in links) {
            val detail = fetchText(link.url.toString(), "text/html") ?: continue
            val taken = HashSet<String>()
            for (match in anchor.findAll(detail)) {
                val href = match.groupValues[1]
                for ((suffix, language) in suffixes) {
                    if (taken.contains(suffix)) continue
                    if (!href.lowercase(Locale.ROOT).endsWith(suffix.lowercase(Locale.ROOT))) continue
                    val resolved = resolve(link.url.toString(), href) ?: continue
                    val validated = validateSubtitleCat(resolved, suffix) ?: continue
                    taken.add(suffix)
                    val fileName = validated.path.substringAfterLast('/')
                    result.add(
                        SubtitleCandidate(
                            id = validated.toString(),
                            fileName = fileName,
                            language = language,
                            releaseName = link.title,
                            downloadURL = validated.toString(),
                            sourceName = "subtitlecat",
                        )
                    )
                }
                if (result.size >= 8) break
            }
        }
        return result
    }

    private fun xunleiCandidates(code: String): List<SubtitleCandidate> {
        if (code.length < 3) return emptyList()
        val encoded = URLEncoder.encode(code, "UTF-8")
        val text = fetchText("https://api-shoulei-ssl.xunlei.com/oracle/subtitle?name=$encoded", "application/json")
            ?: return emptyList()
        val rows = runCatching { JSONObject(text).optJSONArray("data") }.getOrNull() ?: return emptyList()
        val result = ArrayList<SubtitleCandidate>()
        val seen = HashSet<String>()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            val name = row.optString("name").ifEmpty { row.optString("simple_name") }
            val rawUrl = row.optString("url")
            if (name.isEmpty() || rawUrl.isEmpty()) continue
            val parsed = runCatching { URL(rawUrl) }.getOrNull() ?: continue
            val validated = validateXunlei(parsed) ?: continue
            if (looksLikeCode(code) && !titleMatchesCode(name, code)) continue
            if (!seen.add(validated.toString())) continue
            val simpleName = row.optString("simple_name")
            val languages = row.optJSONArray("languages")?.let { arr ->
                (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotEmpty) }.joinToString(" ")
            }.orEmpty()
            val label = (name + " " + simpleName + " " + languages).lowercase(Locale.ROOT)
            val language = when {
                label.contains("zh-tw") || label.contains("cht") || label.contains("繁体") || label.contains("繁體") -> "繁体中文"
                label.contains("zh") || label.contains("chs") || label.contains("简体") || label.contains("簡體") ||
                    label.contains("中文") || label.contains("简") -> "简体中文"
                label.contains("eng") || label.contains("英文") -> "English"
                else -> "字幕"
            }
            val lowerName = name.lowercase(Locale.ROOT)
            val displayName = if (lowerName.endsWith(".srt") || lowerName.endsWith(".ass") || lowerName.endsWith(".vtt")) {
                name
            } else {
                "$name.srt"
            }
            result.add(
                SubtitleCandidate(
                    id = validated.toString(),
                    fileName = displayName,
                    language = language,
                    releaseName = simpleName.ifEmpty { displayName },
                    downloadURL = validated.toString(),
                    sourceName = "xunlei",
                )
            )
            if (result.size >= 8) break
        }
        return result
    }

    private fun validateXunlei(url: URL): URL? {
        if (url.protocol.lowercase(Locale.ROOT) != "https") return null
        if (url.host.lowercase(Locale.ROOT) != "subtitle.v.geilijiasu.com") return null
        if (url.port != -1 && url.port != 443) return null
        if (url.userInfo != null || url.query != null || url.ref != null) return null
        val path = url.path.lowercase(Locale.ROOT)
        val allowed = listOf(".srt", ".ass", ".ssa", ".vtt")
        if (path.length <= 4 || allowed.none { path.endsWith(it) }) return null
        return url
    }

    fun download(candidate: SubtitleCandidate): String? {
        val data = fetchData(candidate.downloadURL, "*/*") ?: return null
        val text = runCatching { String(data, Charsets.UTF_8) }.getOrNull() ?: return null
        if (SubtitleParser.fileExtension(text) == null) return null
        if (SubtitleParser.parseCues(text).isEmpty()) return null
        return text
    }
}