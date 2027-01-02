package com.hzs.mo.domain.gate

import java.util.Locale

/** 站点过门目标（对齐 MOM 0.12.1 `GateCenterView.HostTarget`）。 */
data class GateSiteTarget(
    val host: String,
    val title: String,
    val detail: String,
    val initialUrl: String = "",
)

/** 单站点过门档案（仅保留 Android 端实际用到的字段）。 */
data class GateHostProfile(
    val host: String,
    val challengeKind: String = "unknown",
    val timeoutSeconds: Int = 32,
    val requiresVisibleWebView: Boolean = false,
    val skipAutomaticPass: Boolean = false,
    val probeBeforePass: Boolean = true,
)

/** 刮削源注册表条目（对齐 `MOMScrapeSourceCatalog.MOMScrapeSourceInfo`）。 */
data class GateScrapeSource(
    val id: String,
    val title: String,
    val baseUrl: String,
    val host: String,
    val category: String,
    val categoryTitle: String,
    val needsCredential: Boolean,
    val detail: String,
)

data class GateHostStatus(
    val host: String,
    val title: String,
    val detail: String,
    val initialUrl: String,
    val statusLabel: String,
    val statusText: String,
    val valid: Boolean,
    val hasClearance: Boolean,
    val remainingMinutes: Int,
    val skipAutomaticPass: Boolean,
    val needsCredential: Boolean,
    val canOpen: Boolean,
    val canClear: Boolean,
)

data class GateScrapeStatus(
    val id: String,
    val title: String,
    val baseUrl: String,
    val host: String,
    val category: String,
    val categoryTitle: String,
    val detail: String,
    val needsCredential: Boolean,
    val statusLabel: String,
    val statusText: String,
    val valid: Boolean,
    val remainingMinutes: Int,
    val skipAutomaticPass: Boolean,
    val canOpen: Boolean,
    val canClear: Boolean,
)

/**
 * 12 小时过门凭据账本（纯函数）：
 * 每项编码为 `host|verifiedAtEpochMs`；超出 TTL 的条目在读取时自动丢弃，保证重装/重启后的状态一致。
 */
object GateCredentialLedger {
    const val PREFS_NAME = "mom_gate_credentials"
    const val KEY_VERIFIED = "gate.verified.v1"
    const val TTL_MS: Long = GateTargets.VERIFIED_TTL_MS

    fun normalizeHost(host: String): String = host.trim().lowercase(Locale.ROOT).trimEnd('.')

    fun encode(entries: Map<String, Long>): Set<String> =
        entries.entries
            .filter { it.key.isNotBlank() && it.value > 0L }
            .map { "${normalizeHost(it.key)}|${it.value}" }
            .toSet()

    fun decode(raw: Collection<String>?, nowMs: Long, ttlMs: Long = TTL_MS): Map<String, Long> {
        val result = LinkedHashMap<String, Long>()
        raw.orEmpty().forEach { line ->
            val idx = line.lastIndexOf('|')
            if (idx <= 0 || idx >= line.length - 1 || line.indexOf('|') != idx) return@forEach
            val host = normalizeHost(line.substring(0, idx))
            val at = line.substring(idx + 1).toLongOrNull() ?: return@forEach
            if (host.isNotEmpty() && at > 0L && isFresh(at, nowMs, ttlMs)) {
                result[host] = maxOf(result[host] ?: 0L, at)
            }
        }
        return result
    }

    fun isFresh(verifiedAtMs: Long, nowMs: Long, ttlMs: Long = TTL_MS): Boolean =
        verifiedAtMs > 0L && nowMs < verifiedAtMs + ttlMs

    fun remainingMs(verifiedAtMs: Long, nowMs: Long, ttlMs: Long = TTL_MS): Long =
        if (verifiedAtMs <= 0L) 0L else maxOf(0L, verifiedAtMs + ttlMs - nowMs)

    fun remainingMinutes(verifiedAtMs: Long, nowMs: Long, ttlMs: Long = TTL_MS): Int =
        (remainingMs(verifiedAtMs, nowMs, ttlMs) / 60_000L).toInt()
}

/** 站点过门档案与 34 个刮削源目录（逐项转录自 MOMGateProfile.swift / MOMScrapeSourceCatalog.swift）。 */
object GateCatalog {
    val siteTargets: List<GateSiteTarget> = listOf(
        GateSiteTarget("javranking.cc", "JavRanking", "榜单 / 详情浏览器源"),
        GateSiteTarget("javplaypro.cc", "JavPlayPro", "JavRanking 播放资源站"),
        GateSiteTarget("www.javday.one", "JavDay", "javday.app 主站不可达时自动回退的直连镜像"),
        GateSiteTarget("jable.tv", "Jable", "订阅 / 广场 / JAV 播放源"),
        GateSiteTarget("javlibrary.com", "JavLibrary", "兼容站点"),
        GateSiteTarget("supjav.com", "SupJav", "兼容站点"),
    )

    val categories: List<Pair<String, String>> = listOf(
        "official" to "官方片商 / 官方镜像",
        "fc2Amateur" to "FC2 / 素人 / 存档",
        "index" to "综合索引 / 资料站",
        "western" to "欧美来源（独立服务）",
    )

    private val interactiveHosts: List<Pair<String, Int>> = listOf(
        "ltxlib.dpdns.org" to 90,
        "ltxlib.com" to 90,
        "jable.tv" to 75,
        "missav.ai" to 75,
        "missav.ws" to 75,
        "javranking.cc" to 75,
        "javplaypro.cc" to 75,
        "fc2ppv-db.com" to 75,
        "javten.com" to 75,
        "supjav.com" to 75,
        "javlibrary.com" to 75,
        "fc2.com" to 75,
        "mgstage.com" to 75,
        "javbus.com" to 75,
        "javdb.com" to 75,
        "spankbang.com" to 75,
        "ixxx.com" to 75,
        "itch.io" to 75,
    )

    private val skipHosts: List<String> = listOf(
        "api.video.dmm.co.jp", "r18.dev", "stashdb.org", "theporndb.net",
        "seesaawiki.jp", "whos.tv", "dmm.co.jp",
        "1pondo.tv", "k-mib.com", "fc2cmadb.com", "avbase.net",
        "vixen.com", "prestige-av.com", "faleno.jp", "dahlia-av.jp",
        "s1s1s1.com", "freejavbt.com", "airavmk.com", "javarchive.com",
        "javcosmos.com", "javday.app", "javday.one", "huangguoai.com", "51cg1.com",
        "javmenu.com", "xchina.co", "manko.fun", "sukebei.nyaa.si",
        "avscan.cc", "netflav.com", "pics.dmm.co.jp", "awsimgsrc.dmm.co.jp",
    )

    fun hostMatches(host: String, pattern: String): Boolean {
        val h = GateCredentialLedger.normalizeHost(host)
        val p = GateCredentialLedger.normalizeHost(pattern)
        if (h.isEmpty() || p.isEmpty()) return false
        return h == p || h.endsWith(".$p")
    }

    fun shouldSkipAutomaticPass(host: String): Boolean {
        val h = GateCredentialLedger.normalizeHost(host)
        if (h.isEmpty()) return false
        // 已声明过门规则（声明式确认或浏览器模式）的站点优先启用过门，不再被历史 skipHosts 拦截。
        if (GateRuleRegistry.ruleFor(h)?.usesBrowser == true) return false
        if (skipHosts.any { hostMatches(h, it) }) return true
        if (h.startsWith("api.")) return true
        if (h.endsWith(".dev")) return true
        return false
    }

    fun profileFor(host: String): GateHostProfile {
        val normalized = GateCredentialLedger.normalizeHost(host)
        if (shouldSkipAutomaticPass(normalized)) {
            return GateHostProfile(
                host = normalized,
                challengeKind = "none",
                timeoutSeconds = 32,
                requiresVisibleWebView = false,
                skipAutomaticPass = true,
                probeBeforePass = false,
            )
        }
        interactiveHosts.firstOrNull { hostMatches(normalized, it.first) }?.let { (_, timeout) ->
            return GateHostProfile(
                host = normalized,
                challengeKind = "interactive",
                timeoutSeconds = timeout,
                requiresVisibleWebView = true,
                skipAutomaticPass = false,
                probeBeforePass = false,
            )
        }
        return GateHostProfile(host = normalized)
    }

    val scrapeSources: List<GateScrapeSource> = listOf(
        // 官方片商 / 官方镜像（10）
        source("dmm", "DMM", "https://api.video.dmm.co.jp", "official", false, "GraphQL 官方 API"),
        source("fanza", "FANZA", "https://www.dmm.co.jp", "official", false, "www.dmm.co.jp digital/videoa"),
        source("1pondo", "一本道", "https://www.1pondo.tv", "official", false, "无码片商官网"),
        source("kmib", "K-MIB 官网", "https://www.k-mib.com/", "official", false, "韩国 MIB 官网"),
        source("r18dev", "r18.dev", "https://r18.dev", "official", false, "官方镜像 / 元数据"),
        source("prestige", "Prestige", "https://www.prestige-av.com", "official", false, "片商官网"),
        source("mgstage", "MGStage", "https://www.mgstage.com", "official", false, "MGS 素人系片商官网"),
        source("faleno", "FALENO", "https://faleno.jp", "official", false, "片商官网"),
        source("dahlia", "DAHLIA", "https://dahlia-av.jp", "official", false, "片商官网"),
        source("makers", "片商官网（29 家）", "https://www.s1s1s1.com", "official", false, "29 厂牌路由"),
        // FC2 / 素人 / 存档（9）
        source("fc2", "FC2", "https://adult.contents.fc2.com", "fc2Amateur", false, "FC2 官方"),
        source("fc2cmadb", "FC2CMADB", "https://fc2cmadb.com", "fc2Amateur", false, "FC2 元数据库"),
        source("fc2ppvdb", "FC2PPV-DB", "https://fc2ppv-db.com", "fc2Amateur", false, "FC2 PPV 资料库"),
        source("fc2club", "FC2Club", "https://fc2club.top", "fc2Amateur", false, "社区存档站"),
        source("javten", "JAVten", "https://javten.com", "fc2Amateur", false, "FC2 / 素人索引"),
        source("javarchive", "JavArchive", "https://javarchive.com", "fc2Amateur", false, "FC2 存档站"),
        source("sougouwiki", "素人系総合 Wiki", "https://seesaawiki.jp/w/sougouwiki/", "fc2Amateur", false, "素人 Wiki"),
        source("av_neme", "このAV女優の名前教えてwiki", "https://seesaawiki.jp/av_neme/", "fc2Amateur", false, "素人 Wiki"),
        source("av_name", "AV女優の名前特定wiki", "https://seesaawiki.jp/av_name/", "fc2Amateur", false, "素人 Wiki"),
        // 综合索引 / 资料站（12）
        source("javranking", "JavRanking", "https://javranking.cc/zh-hans/", "index", false, "榜单 / 详情 / 剧照优先源"),
        source("jable", "Jable", "https://jable.tv/", "index", false, "索引 / 播放站"),
        source("whos", "whos.tv", "https://whos.tv/", "index", false, "索引站"),
        source("missav", "MissAV", "https://missav.ws/actresses/ranking", "index", false, "索引站"),
        source("avbase", "AVBase", "https://www.avbase.net", "index", false, "AV 资料库"),
        source("javbus", "JavBus", "https://www.javbus.com", "index", false, "综合索引"),
        source("javdb", "JavDB", "https://javdb.com", "index", false, "综合索引"),
        source("supjav", "SupJav", "https://supjav.com", "index", false, "综合索引 / 播放站"),
        source("javlibrary", "JAVLibrary", "https://www.javlibrary.com/cn/", "index", false, "华语资料库"),
        source("freejavbt", "FreeJavBT", "https://freejavbt.com", "index", false, "社区转载站"),
        source("airav", "AIRAV", "https://airavmk.com", "index", false, "社区转载站"),
        source("avsox", "AVSOX", "https://avsox.click", "index", false, "无码转载索引"),
        // 欧美来源（3）
        source("stashdb", "StashDB", "https://stashdb.org", "western", true, "欧美独立服务 · 需 API Key"),
        source("theporndb", "ThePornDB", "https://theporndb.net", "western", true, "欧美独立服务 · 需 API Key"),
        source("vixen-network", "Vixen Media Group", "https://www.vixen.com", "western", false, "欧美片商官方"),
    )

    private fun source(
        id: String,
        title: String,
        baseUrl: String,
        category: String,
        needsCredential: Boolean,
        detail: String,
    ): GateScrapeSource {
        val host = runCatching { java.net.URI(baseUrl).host }.getOrNull()?.lowercase(Locale.ROOT) ?: baseUrl
        val categoryTitle = categories.firstOrNull { it.first == category }?.second ?: category
        return GateScrapeSource(id, title, baseUrl, host, category, categoryTitle, needsCredential, detail)
    }

    fun buildHostStatus(
        target: GateSiteTarget,
        verifiedAtMs: Long,
        nowMs: Long,
        hasClearance: Boolean,
    ): GateHostStatus {
        val profile = profileFor(target.host)
        val valid = GateCredentialLedger.isFresh(verifiedAtMs, nowMs)
        val remaining = GateCredentialLedger.remainingMinutes(verifiedAtMs, nowMs)
        val statusLabel = when {
            profile.skipAutomaticPass -> "直连"
            valid -> "已过门"
            else -> "待验证"
        }
        val statusText = when {
            profile.skipAutomaticPass -> "直连源 · 未启用自动过门"
            valid && hasClearance -> "已过门 · cf_clearance · 剩余 $remaining 分钟"
            valid -> "已保存会话 · 剩余 $remaining 分钟"
            else -> "尚未过门 · 可自动或手动验证"
        }
        return GateHostStatus(
            host = target.host,
            title = target.title,
            detail = target.detail,
            initialUrl = target.initialUrl.ifBlank { "https://${target.host}/" },
            statusLabel = statusLabel,
            statusText = statusText,
            valid = valid,
            hasClearance = hasClearance,
            remainingMinutes = remaining,
            skipAutomaticPass = profile.skipAutomaticPass,
            needsCredential = false,
            canOpen = !profile.skipAutomaticPass,
            canClear = valid,
        )
    }

    fun buildScrapeStatus(
        source: GateScrapeSource,
        verifiedAtMs: Long,
        nowMs: Long,
    ): GateScrapeStatus {
        val profile = profileFor(source.host)
        val valid = GateCredentialLedger.isFresh(verifiedAtMs, nowMs)
        val remaining = GateCredentialLedger.remainingMinutes(verifiedAtMs, nowMs)
        val statusLabel = when {
            source.needsCredential -> "需 API Key"
            profile.skipAutomaticPass -> "直连"
            valid -> "已过门"
            else -> "需过门"
        }
        val statusText = if (valid && !source.needsCredential) "已保存会话 · 剩余 $remaining 分钟" else ""
        return GateScrapeStatus(
            id = source.id,
            title = source.title,
            baseUrl = source.baseUrl,
            host = source.host,
            category = source.category,
            categoryTitle = source.categoryTitle,
            detail = source.detail,
            needsCredential = source.needsCredential,
            statusLabel = statusLabel,
            statusText = statusText,
            valid = valid,
            remainingMinutes = remaining,
            skipAutomaticPass = profile.skipAutomaticPass,
            canOpen = !profile.skipAutomaticPass && !source.needsCredential,
            canClear = valid && !source.needsCredential,
        )
    }
}