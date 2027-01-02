package com.hzs.mo.data

import android.annotation.SuppressLint
import android.content.Context
import android.webkit.CookieManager
import com.hzs.mo.domain.gate.GateCatalog
import com.hzs.mo.domain.gate.GateCredentialLedger
import com.hzs.mo.domain.gate.GateHostStatus
import com.hzs.mo.domain.gate.GateScrapeStatus
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 过门能力中心账本：持久化每 host 的 12 小时过门时间戳，并按 CookieManager 实时状态计算
 * `cf_clearance` 与剩余分钟数。账本与业务页面无关，供设置 → 过门能力与 GateWebSession 复用。
 */
@Singleton
class GateHostStore @Inject constructor(
    @param:ApplicationContext private val context: Context,
) {
    private val prefs by lazy {
        context.getSharedPreferences(GateCredentialLedger.PREFS_NAME, Context.MODE_PRIVATE)
    }

    private val gateCookies by lazy { GateCookieStore(context) }

    private fun nowMs(): Long = System.currentTimeMillis()

    fun verifiedEntries(nowMs: Long = nowMs()): Map<String, Long> =
        GateCredentialLedger.decode(
            prefs.getStringSet(GateCredentialLedger.KEY_VERIFIED, emptySet()).orEmpty(),
            nowMs,
        )

    fun isValid(host: String, nowMs: Long = nowMs()): Boolean =
        verifiedEntries(nowMs).containsKey(GateCredentialLedger.normalizeHost(host))

    fun verifiedAt(host: String, nowMs: Long = nowMs()): Long =
        verifiedEntries(nowMs)[GateCredentialLedger.normalizeHost(host)] ?: 0L

    fun markVerified(host: String, verifiedAtMs: Long = nowMs()) {
        val normalized = GateCredentialLedger.normalizeHost(host)
        if (normalized.isEmpty()) return
        val next = verifiedEntries().toMutableMap()
        next[normalized] = verifiedAtMs
        prefs.edit()
            .putStringSet(GateCredentialLedger.KEY_VERIFIED, GateCredentialLedger.encode(next))
            .apply()
    }

    fun clear(host: String) {
        val normalized = GateCredentialLedger.normalizeHost(host)
        if (normalized.isEmpty()) return
        val next = verifiedEntries().toMutableMap()
        next.remove(normalized)
        prefs.edit()
            .putStringSet(GateCredentialLedger.KEY_VERIFIED, GateCredentialLedger.encode(next))
            .apply()
    }

    fun clearAll() {
        prefs.edit().remove(GateCredentialLedger.KEY_VERIFIED).apply()
    }

    @SuppressLint("SetJavaScriptEnabled")
    fun hasClearance(host: String): Boolean {
        val url = "https://${GateCredentialLedger.normalizeHost(host)}/"
        val global = runCatching { CookieManager.getInstance().getCookie(url) }.getOrNull().orEmpty()
        if (global.contains("cf_clearance=", ignoreCase = true)) return true
        // 多 Profile / 按来源分桶收割的 Cookie 不在全局 CookieManager 中，需要同时查过门 Cookie 仓。
        return gateCookies.cookieHeaderFor(url).contains("cf_clearance=", ignoreCase = true)
    }

    fun hostStatuses(nowMs: Long = nowMs()): List<GateHostStatus> {
        val entries = verifiedEntries(nowMs)
        return GateCatalog.siteTargets.map { target ->
            val host = GateCredentialLedger.normalizeHost(target.host)
            GateCatalog.buildHostStatus(
                target = target,
                verifiedAtMs = entries[host] ?: 0L,
                nowMs = nowMs,
                hasClearance = hasClearance(host),
            )
        }
    }

    fun scrapeStatuses(nowMs: Long = nowMs()): List<GateScrapeStatus> {
        val entries = verifiedEntries(nowMs)
        return GateCatalog.scrapeSources.map { source ->
            val host = GateCredentialLedger.normalizeHost(source.host)
            GateCatalog.buildScrapeStatus(
                source = source,
                verifiedAtMs = entries[host] ?: 0L,
                nowMs = nowMs,
            )
        }
    }
}