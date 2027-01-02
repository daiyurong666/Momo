package com.hzs.mo.domain.subscription

import org.json.JSONArray
import org.json.JSONObject

/** Hub `/api/download-link` 返回 402 时的积分要求（对齐官网 DownloadLinkError 字段）。 */
data class HubPointsRequest(
    val error: String,
    val code: String,
    val cost: Int,
    val balance: Int,
    val missingSlugs: List<String>,
)

/** `/api/points/unlock` 自动同意后的结果。 */
data class HubUnlockResult(
    val cost: Int,
    val balance: Int,
    val unlockedSlugs: List<String>,
    val notice: String,
)

data class HubAccountPoints(
    val points: Int,
    val unlockedSlugs: List<String>,
)

/** 官网 `GET /api/authors/me` 的 points / unlockedSlugs 快照。 */
object HubPointsPolicy {
    fun parsePointsRequired(body: String): HubPointsRequest {
        val root = runCatching { JSONObject(body) }.getOrNull()
        val missing = ArrayList<String>()
        root?.optJSONArray("missingSlugs")?.let { array ->
            for (i in 0 until array.length()) {
                val value = array.optString(i).trim()
                if (value.isNotEmpty()) missing.add(value)
            }
        }
        return HubPointsRequest(
            error = root?.optString("error").orEmpty().trim(),
            code = root?.optString("code").orEmpty().trim(),
            cost = root?.optInt("cost", -1) ?: -1,
            balance = root?.optInt("balance", -1) ?: -1,
            missingSlugs = missing,
        )
    }

    fun parseUnlock(
        body: String,
        fallbackSlugs: List<String>,
        fallbackCost: Int,
        fallbackBalance: Int,
        entryName: String,
    ): HubUnlockResult {
        val root = runCatching { JSONObject(body) }.getOrNull() ?: return HubUnlockResult(fallbackCost, fallbackBalance, fallbackSlugs, "")
        val data = root.optJSONObject("data") ?: root
        val unlocked = ArrayList<String>()
        (data.optJSONArray("unlockedSlugs") ?: root.optJSONArray("unlockedSlugs"))?.let { array ->
            for (i in 0 until array.length()) {
                val value = array.optString(i).trim()
                if (value.isNotEmpty()) unlocked.add(value)
            }
        }
        if (unlocked.isEmpty()) unlocked.addAll(fallbackSlugs)
        val cost = data.optInt("cost", root.optInt("cost", fallbackCost))
        val fallbackRemaining = if (fallbackBalance >= 0) fallbackBalance - cost else -1
        val balance = data.optInt("balance", root.optInt("balance", fallbackRemaining))
        val notice = "已自动同意消耗 $cost 积分解锁「$entryName」，当前余额 $balance 积分"
        return HubUnlockResult(cost, balance, unlocked, notice)
    }

    fun parseAccountPoints(body: String): HubAccountPoints? {
        val root = runCatching { JSONObject(body) }.getOrNull() ?: return null
        if (!root.optBoolean("authed", true)) return null
        val slugs = ArrayList<String>()
        root.optJSONArray("unlockedSlugs")?.let { array ->
            for (i in 0 until array.length()) {
                val value = array.optString(i).trim()
                if (value.isNotEmpty()) slugs.add(value)
            }
        }
        return HubAccountPoints(root.optInt("points", -1), slugs)
    }

    fun catalogUnlockCost(body: String, fallback: Int): Int {
        val root = runCatching { JSONObject(body) }.getOrNull() ?: return fallback
        return root.optJSONObject("site")?.optJSONObject("points")?.optInt("unlockCost", fallback)
            ?.takeIf { it > 0 } ?: fallback
    }

    fun entryUnlockCost(entry: JSONObject, packageObj: JSONObject, fallback: Int): Int {
        return entry.optJSONObject("points")?.optInt("unlockCost", 0)?.takeIf { it > 0 }
            ?: packageObj.optJSONObject("points")?.optInt("unlockCost", 0)?.takeIf { it > 0 }
            ?: fallback
    }

    fun unlockSlugs(slug: String, missingSlugs: List<String>): List<String> =
        missingSlugs.ifEmpty { listOf(slug) }

    fun effectiveCost(reportedCost: Int, entryCost: Int, savedCost: Int): Int =
        if (reportedCost > 0) reportedCost else if (entryCost > 0) entryCost else savedCost

    fun insufficientMessage(balance: Int, cost: Int, entryName: String): String {
        val deficit = (cost - balance).coerceAtLeast(0)
        return "积分不足：当前余额 $balance 积分，解锁「$entryName」需要 $cost 积分（还差 $deficit 积分）。"
    }

    fun isInsufficient(status: Int, code: String): Boolean = status == 402 || code == "POINTS_INSUFFICIENT"

    fun importHitPending(attempted: Set<String>, slug: String): Boolean = slug !in attempted

    fun hitsConfirmed(header: String, slug: String): Boolean =
        header.split(',').any { it.trim() == slug }

    fun unlockPayload(slugs: List<String>, expectedCost: Int): String =
        JSONObject()
            .put("slugs", JSONArray().apply { slugs.forEach { put(it) } })
            .put("expectedCost", expectedCost)
            .toString()
}