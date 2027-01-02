package com.hzs.mo.domain.model

import java.time.OffsetDateTime

/**
 * UiUiShell 更新清单（UiUiShellUpdate.json）的纯 Kotlin 解析与镜像地址规划。
 *
 * 清单同时被 Android / JVM 单测使用，不依赖 Android SDK 或第三方 JSON 库，避免本地单测
 * 因 org.json 桩实现失败。清单保持扁平 JSON，解析只读取白名单字段。
 */
data class UpdateManifest(
    val version: String,
    val notes: String = "",
    val apkUrl: String = "",
    val apkMirrors: List<String> = emptyList(),
    val apkSha256: String = "",
    val apkSizeBytes: Long = 0L,
    /** 清单 build / version_code：同版本重建时用于判断构建号是否更高。 */
    val build: Int = 0,
    /** 清单 updated_at：用于在多镜像返回不同版本清单时挑选最新的一份。 */
    val updatedAt: String = "",
    val pageUrl: String = "",
    /** 构建标识：由源码指纹生成，同 versionName/versionCode 重建后必然变化。 */
    val buildId: String = "",
)

/** 单个清单来源的观测结果（镜像并发返回时用于挑选最新清单）。 */
data class UpdateManifestCandidate(
    val manifest: UpdateManifest,
    val sourceUrl: String,
)

/**
 * 多镜像清单选择器：更新检查不再「谁先返回用谁」，而是收集同一轮所有成功结果，
 * 按 版本号 → updated_at → build → 是否含 build_id → 来源可信度 选出最新清单。
 * 这样即使某个代理边缘缓存仍是旧清单，也不会把新构建误判成「当前已是最新版本」。
 */
object UpdateManifestSelector {

    fun newest(
        candidates: List<UpdateManifestCandidate>,
        primaryUrl: String = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL,
    ): UpdateManifestCandidate? {
        if (candidates.isEmpty()) return null
        var best = candidates.first()
        for (index in 1 until candidates.size) {
            val next = candidates[index]
            if (isNewer(next, best, primaryUrl)) best = next
        }
        return best
    }

    fun isNewer(
        candidate: UpdateManifestCandidate,
        current: UpdateManifestCandidate,
        primaryUrl: String = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL,
    ): Boolean {
        val versionCmp = SettingsFormat.compareVersion(candidate.manifest.version, current.manifest.version)
        if (versionCmp != 0) return versionCmp > 0

        val candidateAt = parseTimestamp(candidate.manifest.updatedAt)
        val currentAt = parseTimestamp(current.manifest.updatedAt)
        if (candidateAt != currentAt) {
            if (candidateAt > 0L && currentAt > 0L) return candidateAt > currentAt
            if (candidateAt > 0L) return true
            if (currentAt > 0L) return false
        }

        if (candidate.manifest.build != current.manifest.build) {
            return candidate.manifest.build > current.manifest.build
        }

        val candidateHasBuildId = UpdateManifestParser.isValidBuildId(candidate.manifest.buildId)
        val currentHasBuildId = UpdateManifestParser.isValidBuildId(current.manifest.buildId)
        if (candidateHasBuildId != currentHasBuildId) return candidateHasBuildId

        val candidateRank = sourceRank(candidate.sourceUrl, primaryUrl)
        val currentRank = sourceRank(current.sourceUrl, primaryUrl)
        if (candidateRank != currentRank) return candidateRank > currentRank

        val candidateSha = candidate.manifest.apkSha256.trim().lowercase()
        val currentSha = current.manifest.apkSha256.trim().lowercase()
        if (candidateSha.isNotEmpty() && currentSha.isEmpty()) return true
        return false
    }

    fun parseTimestamp(raw: String): Long = runCatching {
        OffsetDateTime.parse(raw.trim()).toInstant().toEpochMilli()
    }.getOrDefault(0L)

    private fun sourceRank(sourceUrl: String, primaryUrl: String): Int = when {
        sourceUrl == primaryUrl -> 4
        sourceUrl.contains("raw.githubusercontent.com") -> 3
        sourceUrl.contains("gh-proxy.com") || sourceUrl.contains("ghproxy.net") -> 2
        sourceUrl.contains("cdn.jsdelivr.net") -> 1
        else -> 0
    }
}

object UpdateManifestParser {

    private val VERSION_REGEX = Regex("^[0-9]+\\.[0-9]+\\.[0-9]+$")
    private val SHA256_REGEX = Regex("^[0-9a-fA-F]{64}$")
    private val BUILD_ID_REGEX = Regex("^[0-9a-fA-F]{8,64}$")
    private const val MAX_APK_BYTES = 512L * 1024L * 1024L

    /** 内置更新清单镜像：不依赖用户配置代理，手机直连即可拉取。 */
    val BUILT_IN_MANIFEST_MIRRORS: List<String> = listOf(
        "https://gh-proxy.com/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://ghproxy.net/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json",
    )

    /** 主源（GitHub raw）与内置镜像组成候选清单地址；镜像优先，主源兜底。 */
    fun manifestCandidateUrls(): List<String> {
        val primary = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL
        val mirrors = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_MIRRORS.ifEmpty { BUILT_IN_MANIFEST_MIRRORS }
        return (mirrors + primary).mapNotNull { sanitizeHttpUrl(it) }.distinct()
    }

    /** 解析清单；version 必须是三段式，否则报错；apk_url / apk_mirrors / sha256 允许缺失。 */
    fun parse(body: String): UpdateManifest {
        val version = jsonString(body, "version")
            ?: jsonString(body, "versionName")
            ?: throw IllegalArgumentException("更新源未提供三段式版本号")
        if (!VERSION_REGEX.matches(version)) {
            throw IllegalArgumentException("更新源版本号不是三段式：$version")
        }
        val notes = jsonString(body, "notes")
            ?: jsonString(body, "changelog")
            ?: jsonString(body, "body")
            ?: ""
        val apkUrl = firstAllowedUpdateUrl(
            body,
            listOf("apk_url", "apkUrl", "download_url", "downloadUrl"),
        )
        val mirrorsRaw = jsonStringArray(body, "apk_mirrors") + jsonStringArray(body, "apkMirrors") +
            jsonStringArray(body, "mirrors")
        val apkMirrors = mirrorsRaw.mapNotNull { sanitizeHttpUrl(it) }
            .filter { isAllowedUpdateUrl(it) }
            .distinct()
        val apkSha256 = (jsonString(body, "apk_sha256") ?: jsonString(body, "apkSha256") ?: "").trim()
        val rawSize = jsonLong(body, "apk_size")
            ?: jsonLong(body, "apk_size_bytes")
            ?: jsonLong(body, "apkSizeBytes")
            ?: 0L
        val apkSize = if (rawSize in 1..MAX_APK_BYTES) rawSize else 0L
        val rawBuild = jsonLong(body, "build")
            ?: jsonLong(body, "version_code")
            ?: jsonLong(body, "versionCode")
            ?: 0L
        val build = rawBuild.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        val updatedAt = (jsonString(body, "updated_at") ?: jsonString(body, "updatedAt") ?: "").trim()
        val pageUrl = firstAllowedUpdateUrl(body, listOf("page_url", "pageUrl", "release_url", "releaseUrl"))
        val rawBuildId = (jsonString(body, "build_id") ?: jsonString(body, "buildId") ?: "").trim()
        val buildId = if (isValidBuildId(rawBuildId)) rawBuildId.lowercase() else ""
        return UpdateManifest(
            version = version,
            notes = notes,
            apkUrl = apkUrl,
            apkMirrors = apkMirrors,
            apkSha256 = apkSha256,
            apkSizeBytes = apkSize,
            build = build,
            updatedAt = updatedAt,
            pageUrl = pageUrl,
            buildId = buildId,
        )
    }

    /**
     * 安装包候选地址：只接受 GitHub 与 GitHub 直连镜像；清单 apk_url 优先，其次 apk_mirrors，
     * 再为 GitHub 直链自动补齐内置镜像。豆包 CDN / Feishu 等非 GitHub 地址一律丢弃。
     */
    fun apkCandidateUrls(apkUrl: String, apkMirrors: List<String>): List<String> {
        val result = LinkedHashSet<String>()
        val declared = listOf(apkUrl) + apkMirrors
        for (raw in declared) {
            val clean = sanitizeHttpUrl(raw) ?: continue
            if (!isAllowedUpdateUrl(clean)) continue
            result += clean
            result += builtInMirrorsFor(clean)
        }
        return result.toList()
    }

    /** 对 GitHub 直链补内置代理；raw 文件补 jsDelivr 镜像。只采用实测可直连的 GitHub 镜像。 */
    fun builtInMirrorsFor(url: String): List<String> {
        val clean = sanitizeHttpUrl(url) ?: return emptyList()
        if (!isAllowedUpdateUrl(clean)) return emptyList()
        val host = hostOf(clean).lowercase()
        if (host != "github.com" && host != "raw.githubusercontent.com") return emptyList()
        val mirrors = linkedSetOf<String>()
        for (prefix in listOf("https://gh-proxy.com/", "https://ghproxy.net/")) {
            mirrors += prefix + clean
        }
        if (host == "raw.githubusercontent.com") {
            val rest = clean.removePrefix("https://raw.githubusercontent.com/")
            val parts = rest.split("/", limit = 4)
            if (parts.size == 4 && parts.all { it.isNotBlank() }) {
                mirrors += "https://cdn.jsdelivr.net/gh/${parts[0]}/${parts[1]}@${parts[2]}/${parts[3]}"
            }
        }
        return mirrors.toList()
    }

    /**
     * 更新通道白名单：只允许 GitHub 直链（github.com / raw.githubusercontent.com）与
     * GitHub 镜像（gh-proxy.com / ghproxy.net / jsDelivr 仓库镜像），且必须为 HTTPS。
     * 回源目标也必须是 GitHub 地址，避免被任意代理拼接或豆包 CDN/Feishu 链接混入。
     */
    fun isAllowedUpdateUrl(raw: String): Boolean {
        val clean = sanitizeHttpUrl(raw) ?: return false
        if (!clean.lowercase().startsWith("https://")) return false
        val host = hostOf(clean).lowercase()
        if (host == "github.com" || host == "raw.githubusercontent.com") return true
        if (host == "gh-proxy.com" || host == "ghproxy.net") {
            val prefix = "https://$host/"
            if (!clean.startsWith(prefix)) return false
            val target = clean.removePrefix(prefix)
            return target.startsWith("https://github.com/") ||
                target.startsWith("https://raw.githubusercontent.com/")
        }
        if (host == "cdn.jsdelivr.net") {
            return clean.startsWith("https://cdn.jsdelivr.net/gh/daiyurong666/Momo@")
        }
        return false
    }

    fun isValidSha256(value: String): Boolean = SHA256_REGEX.matches(value.trim())

    fun isValidBuildId(value: String): Boolean = BUILD_ID_REGEX.matches(value.trim())

    fun manifestSourceLabel(url: String): String = when {
        url.contains("gh-proxy.com") -> "gh-proxy 内置镜像"
        url.contains("ghproxy.net") -> "ghproxy.net 内置镜像"
        url.contains("jsdelivr.net") -> "jsDelivr 内置镜像"
        url.contains("raw.githubusercontent.com") -> "GitHub 直连"
        else -> "更新源"
    }

    fun sanitizeHttpUrl(raw: String): String? {
        val value = raw.trim()
        if (value.isEmpty()) return null
        if (value.any { it.isWhitespace() || it == '"' || it == '\'' || it == '<' || it == '>' }) return null
        val lower = value.lowercase()
        if (!lower.startsWith("https://") && !lower.startsWith("http://")) return null
        return value
    }

    private fun firstAllowedUpdateUrl(body: String, keys: List<String>): String {
        for (key in keys) {
            val value = jsonString(body, key) ?: continue
            sanitizeHttpUrl(value)?.takeIf(::isAllowedUpdateUrl)?.let { return it }
        }
        return ""
    }

    private fun hostOf(url: String): String {
        val withoutScheme = url.substringAfter("://", "")
        return withoutScheme.substringBefore('/').substringBefore(':')
    }

    private fun jsonString(body: String, key: String): String? {
        val pattern = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"")
        val raw = pattern.find(body)?.groupValues?.getOrNull(1) ?: return null
        return unescape(raw)
    }

    private fun jsonLong(body: String, key: String): Long? {
        val pattern = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*([0-9]{1,15})")
        return pattern.find(body)?.groupValues?.getOrNull(1)?.toLongOrNull()
    }

    private fun jsonStringArray(body: String, key: String): List<String> {
        val arrayPattern = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*\\[(.*?)]", RegexOption.DOT_MATCHES_ALL)
        val arrayBody = arrayPattern.find(body)?.groupValues?.getOrNull(1) ?: return emptyList()
        return Regex("\"((?:[^\"\\\\]|\\\\.)*)\"").findAll(arrayBody)
            .mapNotNull { it.groupValues.getOrNull(1)?.let(::unescape) }
            .toList()
    }

    private fun unescape(raw: String): String {
        if (!raw.contains('\\')) return raw
        val out = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch != '\\' || i + 1 >= raw.length) {
                out.append(ch)
                i += 1
                continue
            }
            val next = raw[i + 1]
            when (next) {
                'n' -> { out.append('\n'); i += 2 }
                'r' -> { out.append('\r'); i += 2 }
                't' -> { out.append('\t'); i += 2 }
                '"' -> { out.append('"'); i += 2 }
                '\\' -> { out.append('\\'); i += 2 }
                '/' -> { out.append('/'); i += 2 }
                'u' -> {
                    val hex = raw.substring(i + 2, minOf(raw.length, i + 6))
                    val code = hex.toIntOrNull(16)
                    if (hex.length == 4 && code != null) {
                        out.append(code.toChar())
                        i += 6
                    } else {
                        out.append(next)
                        i += 2
                    }
                }
                else -> { out.append(next); i += 2 }
            }
        }
        return out.toString()
    }
}

/**
 * 更新判定：仅比较 versionName 会漏掉「同版本号重新构建并重发安装包」。
 * 同版本时优先级：构建标识 build_id（源码指纹，DEBUG/RELEASE 同源码一致）→
 * 安装包 SHA-256（旧清单无 build_id 时兼容）→ build 号 → 清单更新时间与安装时间兜底。
 */
object UpdateDecision {
    data class Result(
        val available: Boolean,
        val sameVersionRebuild: Boolean,
        val reason: String,
    )

    fun evaluate(
        manifestVersion: String,
        manifestBuild: Int,
        manifestSha256: String,
        currentVersion: String,
        currentBuild: Int,
        installedSha256: String,
        manifestBuildId: String = "",
        currentBuildId: String = "",
        manifestUpdatedAt: String = "",
        installedLastUpdateTimeMs: Long = 0L,
    ): Result {
        val cmp = SettingsFormat.compareVersion(manifestVersion, currentVersion)
        if (cmp > 0) return Result(true, false, "版本号升级 $currentVersion → $manifestVersion")
        if (cmp < 0) return Result(false, false, "清单版本 $manifestVersion 低于当前版本 $currentVersion")

        val candidateBuildId = manifestBuildId.trim().lowercase()
        val installedBuildId = currentBuildId.trim().lowercase()
        if (UpdateManifestParser.isValidBuildId(candidateBuildId) &&
            UpdateManifestParser.isValidBuildId(installedBuildId)
        ) {
            if (candidateBuildId != installedBuildId) {
                return Result(
                    true,
                    true,
                    "同版本新构建：构建标识 ${installedBuildId.take(8)} → ${candidateBuildId.take(8)}",
                )
            }
            return Result(false, false, "同版本构建标识一致（${installedBuildId.take(8)}）")
        }

        val candidateSha = manifestSha256.trim().lowercase()
        val installed = installedSha256.trim().lowercase()
        if (UpdateManifestParser.isValidSha256(candidateSha) && UpdateManifestParser.isValidSha256(installed)) {
            if (candidateSha != installed) {
                return Result(true, true, "同版本新构建：安装包 SHA-256 与当前安装包不同")
            }
            return Result(false, false, "安装包 SHA-256 与当前安装包一致")
        }

        if (manifestBuild > 0 && currentBuild > 0 && manifestBuild > currentBuild) {
            return Result(true, true, "同版本新构建：清单 build=$manifestBuild 高于当前 $currentBuild")
        }

        val manifestTime = UpdateManifestSelector.parseTimestamp(manifestUpdatedAt)
        if (manifestTime > 0L && installedLastUpdateTimeMs > 0L && manifestTime > installedLastUpdateTimeMs) {
            return Result(true, true, "同版本新构建：更新清单发布时间晚于当前安装时间")
        }
        return Result(false, false, "版本号、构建标识、安装包哈希与构建号均未变化")
    }
}