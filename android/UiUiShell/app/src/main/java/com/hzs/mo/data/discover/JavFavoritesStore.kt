package com.hzs.mo.data.discover

import android.content.Context
import android.content.SharedPreferences
import com.hzs.mo.domain.discover.DiscoverDetail
import java.net.URI
import java.util.Locale

/**
 * JAV 模块独立喜欢状态存储（对齐 MOM 0.12.1 `MOMJav/JavFavoritesStore.swift`）：
 *  - 仅记录 JavRanking / JavDay / Jable 详情页喜欢过的作品；
 *  - 与 Hub / 订阅 / ONE 收藏空间隔离，存储键固定为 `MOMJav.Favorites.v1`；
 *  - 存储 ID 口径与上游一致：`<source>|<identifier>`，其中 identifier 为详情页视频标识/编号。
 */
class JavFavoritesStore(private val prefs: SharedPreferences) {

    fun keys(): Set<String> = prefs.getStringSet(KEY_STORAGE, emptySet()).orEmpty().toSet()

    fun isFavorite(source: String, identifier: String): Boolean =
        keys().contains(storageId(source, identifier))

    fun isFavorite(detail: DiscoverDetail): Boolean =
        isFavorite(sourceOf(detail.pageUrl), identifierOf(detail))

    /** 切换喜欢状态并写回独立 SharedPreferences；返回切换后的状态。 */
    fun toggle(detail: DiscoverDetail): Boolean {
        val id = storageId(sourceOf(detail.pageUrl), identifierOf(detail))
        val next = keys().toMutableSet()
        val liked = if (next.contains(id)) {
            next.remove(id)
            false
        } else {
            next.add(id)
            true
        }
        prefs.edit().putStringSet(KEY_STORAGE, next.sorted().toSet()).apply()
        return liked
    }

    companion object {
        const val PREFS_NAME = "mom_jav_favorites"
        const val KEY_STORAGE = "MOMJav.Favorites.v1"

        fun from(context: Context): JavFavoritesStore =
            JavFavoritesStore(context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE))

        fun storageId(source: String, identifier: String): String = "$source|${identifier.trim()}"

        /** 将站点 URL 归一化为上游 JavSourceKind 口径的小写来源标识。 */
        fun sourceOf(pageUrl: String): String {
            val host = runCatching { URI(pageUrl.trim()).host }.getOrNull()
                ?.lowercase(Locale.ROOT)
                .orEmpty()
            return when {
                host.contains("javranking") -> "javranking"
                host.contains("javplaypro") -> "javplaypro"
                host.contains("javday") -> "javday"
                host.contains("jable") -> "jable"
                host.isNotBlank() -> host.removePrefix("www.").substringBefore('.')
                else -> "javranking"
            }
        }

        /** 详情 identifier：优先详情 ID（JavRanking 为视频数字 ID/slug），缺失时回退 URL 尾段与标题。 */
        fun identifierOf(detail: DiscoverDetail): String {
            val fromId = detail.id.trim()
            if (fromId.isNotEmpty()) return fromId
            val fromUrl = detail.pageUrl.trim().trimEnd('/').substringAfterLast('/')
            if (fromUrl.isNotEmpty()) return fromUrl
            return detail.title.trim()
        }
    }
}