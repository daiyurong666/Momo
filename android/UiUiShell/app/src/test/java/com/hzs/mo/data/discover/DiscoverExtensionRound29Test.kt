package com.hzs.mo.data.discover

import android.content.SharedPreferences
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverResource
import com.hzs.mo.domain.discover.HuangguoEpisodes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十九轮：JAV 独立喜欢持久化与黄果选集顺序/自动下一集纯逻辑与持久化夹具。 */
class DiscoverExtensionRound29Test {

    private class MemPrefs : SharedPreferences {
        private val map = HashMap<String, Any?>()
        override fun getAll(): MutableMap<String, *> = HashMap(map)
        override fun getString(key: String, defValue: String?): String? = map[key] as? String ?: defValue
        @Suppress("UNCHECKED_CAST") override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
            (map[key] as? MutableSet<String>)?.let { HashSet(it) } ?: defValues
        override fun getInt(key: String, defValue: Int): Int = map[key] as? Int ?: defValue
        override fun getLong(key: String, defValue: Long): Long = map[key] as? Long ?: defValue
        override fun getFloat(key: String, defValue: Float): Float = map[key] as? Float ?: defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = map[key] as? Boolean ?: defValue
        override fun contains(key: String): Boolean = map.containsKey(key)
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = HashMap<String, Any?>()
            private var clear = false
            override fun putString(key: String, value: String?) = apply { pending[key] = value }
            override fun putStringSet(key: String, values: MutableSet<String>?) = apply {
                pending[key] = values?.let { HashSet(it) }
            }
            override fun putInt(key: String, value: Int) = apply { pending[key] = value }
            override fun putLong(key: String, value: Long) = apply { pending[key] = value }
            override fun putFloat(key: String, value: Float) = apply { pending[key] = value }
            override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }
            override fun remove(key: String) = apply { pending[key] = null }
            override fun clear() = apply { clear = true }
            override fun commit(): Boolean { apply(); return true }
            override fun apply() {
                if (clear) map.clear()
                for ((k, v) in pending) if (v == null) map.remove(k) else map[k] = v
            }
        }
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    }

    private fun detail(module: String, id: String, url: String) = DiscoverDetail(
        id = id, moduleId = module, title = "作品 $id", pageUrl = url,
    )

    @Test
    fun javFavoritesSourceAndStorageIdMatchUpstream() {
        assertEquals("javranking", JavFavoritesStore.sourceOf("https://javranking.cc/zh-hans/videos/12345/"))
        assertEquals("javday", JavFavoritesStore.sourceOf("https://www.javday.one/videos/abc/"))
        assertEquals("jable", JavFavoritesStore.sourceOf("https://jable.tv/videos/x-123/"))
        assertEquals("javplaypro", JavFavoritesStore.sourceOf("https://javplaypro.cc/v/9/"))
        assertEquals("javranking|12345", JavFavoritesStore.storageId("javranking", "12345"))
        val d = detail("jav", "12345", "https://javranking.cc/zh-hans/videos/12345/")
        assertEquals("12345", JavFavoritesStore.identifierOf(d))
        val fallback = detail("jav", "", "https://jable.tv/videos/slug-1/")
        assertEquals("slug-1", JavFavoritesStore.identifierOf(fallback))
    }

    @Test
    fun javFavoritesPersistAcrossStoreInstancesAndToggleIndependent() {
        val prefs = MemPrefs()
        val d = detail("jav", "777", "https://javranking.cc/zh-hans/videos/777/")
        val store1 = JavFavoritesStore(prefs)
        assertFalse(store1.isFavorite(d))
        assertTrue(store1.toggle(d))
        val store2 = JavFavoritesStore(prefs)
        assertTrue(store2.isFavorite(d))
        assertEquals(setOf("javranking|777"), store2.keys())
        assertFalse(store2.toggle(d))
        assertFalse(JavFavoritesStore(prefs).isFavorite(d))
        // 独立命名空间常量与上游一致。
        assertEquals("MOMJav.Favorites.v1", JavFavoritesStore.KEY_STORAGE)
        assertEquals("mom_jav_favorites", JavFavoritesStore.PREFS_NAME)
    }

    @Test
    fun huangguoEpisodeOrderSortsAscendingAndDescending() {
        val resources = listOf(
            DiscoverResource("第 3 集", "huangguo://video/88/3", "episode"),
            DiscoverResource("第 1 集", "huangguo://video/88/1", "episode"),
            DiscoverResource("第 2 集", "huangguo://video/88/2", "episode"),
        )
        assertEquals(listOf(1, 2, 3), HuangguoEpisodes.ordered(resources, true).map { HuangguoEpisodes.episodeNumber(it) })
        assertEquals(listOf(3, 2, 1), HuangguoEpisodes.ordered(resources, false).map { HuangguoEpisodes.episodeNumber(it) })
        assertEquals(3, HuangguoEpisodes.episodeNumber(DiscoverResource("任意", "huangguo://video/88/3", "episode")))
        assertEquals(4, HuangguoEpisodes.episodeNumber(DiscoverResource("第 4 集", "https://cdn/x.m3u8", "episode")))
        assertNull(HuangguoEpisodes.episodeNumber(DiscoverResource("预告", "https://cdn/trailer.mp4", "video")))
    }

    @Test
    fun huangguoNextEpisodeAlwaysNumberPlusOneEvenWhenDescending() {
        val desc = HuangguoEpisodes.ordered(
            listOf(
                DiscoverResource("第 1 集", "huangguo://video/9/1", "episode"),
                DiscoverResource("第 2 集", "huangguo://video/9/2", "episode"),
                DiscoverResource("第 3 集", "huangguo://video/9/3", "episode"),
            ),
            ascending = false,
        )
        // 倒序列表 [3,2,1]；播完第 1 集仍应按集号 +1 定位到第 2 集（索引 1），不能按列表索引取到空/更小集号。
        assertEquals(1, HuangguoEpisodes.nextEpisodeIndex(desc, 1))
        assertEquals("第 2 集", desc[HuangguoEpisodes.nextEpisodeIndex(desc, 1)!!].label)
        // 播完第 2 集必须定位到第 3 集（索引 0），而不是按索引取到第 1 集。
        assertEquals(0, HuangguoEpisodes.nextEpisodeIndex(desc, 2))
        assertEquals("第 3 集", desc[HuangguoEpisodes.nextEpisodeIndex(desc, 2)!!].label)
        assertNull(HuangguoEpisodes.nextEpisodeIndex(desc, 3))
    }
}