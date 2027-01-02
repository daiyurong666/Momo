package com.hzs.mo.domain.subscription

/**
 * Hub 源广场登录/频道认证状态（第三十轮补齐）：
 *  - 上游 Info.plist 内置 MOMHubAccessKey，登录响应返回 author.id / author.nickname / channelFrozen；
 *  - 源广场站点通过 `POST /api/authors/me/channel-refresh` 检测官方频道 @HGhubX 关注状态；
 *  - 下载票据在频道未关注时返回 HTTP 428 / CHANNEL_AUTH_REQUIRED，客户端需把状态原样展示给用户。
 */
data class HubAuthSnapshot(
    val account: String = "",
    val nickname: String = "",
    val channelFrozen: Boolean? = null,
)

object HubAuthResponseParser {
    fun parseLogin(body: String): HubAuthSnapshot {
        val root = runCatching { org.json.JSONObject(body) }.getOrNull() ?: return HubAuthSnapshot()
        val author = root.optJSONObject("author")
            ?: root.optJSONObject("data")?.optJSONObject("author")
        val id = firstText(author, "id").ifBlank { firstText(root, "author_id", "account") }
        val nickname = firstText(author, "nickname", "name").ifBlank {
            firstText(root, "nickname")
        }
        val frozen = optBoolean(root, "channelFrozen")
            ?: author?.let { optBoolean(it, "channelFrozen") }
        return HubAuthSnapshot(account = id, nickname = nickname, channelFrozen = frozen)
    }

    fun parseStatus(body: String): HubAuthSnapshot {
        val root = runCatching { org.json.JSONObject(body) }.getOrNull() ?: return HubAuthSnapshot()
        val author = root.optJSONObject("author")
            ?: root.optJSONObject("data")?.optJSONObject("author")
        val data = root.optJSONObject("data")
        val id = firstText(author, "id").ifBlank { firstText(root, "author_id", "account") }
        val nickname = firstText(author, "nickname", "name").ifBlank { firstText(root, "nickname") }
        val frozen = optBoolean(root, "channelFrozen")
            ?: optBoolean(data, "channelFrozen")
            ?: author?.let { optBoolean(it, "channelFrozen") }
        return HubAuthSnapshot(account = id, nickname = nickname, channelFrozen = frozen)
    }

    fun displayAccount(account: String, nickname: String): String {
        val cleanNickname = nickname.trim()
        val cleanAccount = account.trim()
        return when {
            cleanNickname.isNotBlank() && cleanAccount.isNotBlank() && cleanNickname != cleanAccount ->
                "$cleanNickname（$cleanAccount）"
            cleanNickname.isNotBlank() -> cleanNickname
            cleanAccount.isNotBlank() -> cleanAccount
            else -> ""
        }
    }

    fun channelLabel(frozen: Boolean, checked: Boolean = true): String = when {
        !checked -> ""
        frozen -> "频道未关注：请先关注官方频道 @HGhubX，再点「刷新认证状态」恢复下载权限"
        else -> "已确认关注官方频道 @HGhubX，账号下载权限正常"
    }

    private fun firstText(obj: org.json.JSONObject?, vararg keys: String): String {
        if (obj == null) return ""
        for (key in keys) {
            val value = obj.opt(key) ?: continue
            if (value == org.json.JSONObject.NULL) continue
            val text = value.toString().trim()
            if (text.isNotEmpty()) return text
        }
        return ""
    }

    private fun optBoolean(obj: org.json.JSONObject?, key: String): Boolean? {
        if (obj == null || !obj.has(key) || obj.isNull(key)) return null
        return when (val value = obj.opt(key)) {
            is Boolean -> value
            is Number -> value.toInt() != 0
            is String -> when (value.trim().lowercase()) {
                "true", "1", "yes" -> true
                "false", "0", "no" -> false
                else -> null
            }
            else -> null
        }
    }
}