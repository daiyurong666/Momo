package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.model.FlashMediaMetadata
import com.hzs.mo.domain.model.FlashMediaTag
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** FlashContentFilter：时长 > 20 秒、非动漫的过滤规则与元数据解析测试。 */
class FlashContentFilterTest {

    private fun item(
        id: Int = 1,
        duration: Int = 30,
        account: String? = "studio",
        animeTitle: String? = null,
    ) = FlashItem(
        id = id,
        urlCode = "c$id",
        videoUrl = "https://video.twimg.com/$id.mp4",
        thumbUrl = null,
        duration = duration,
        account = account,
        animeTitle = animeTitle,
        views = 0,
        favorites = 0,
    )

    @Test
    fun allowsBeforeMetadata_durationBoundaryIsExclusiveAtTwenty() {
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(duration = 20)))
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(duration = 5)))
        assertTrue(FlashContentFilter.allowsBeforeMetadata(item(duration = 21)))
    }

    @Test
    fun allowsBeforeMetadata_rejectsAnimeTitleAndKeywordAccounts() {
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(animeTitle = "Anime Show")))
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(animeTitle = "2DCG reel")))
        assertTrue(FlashContentFilter.allowsBeforeMetadata(item(animeTitle = "null")))
        assertTrue(FlashContentFilter.allowsBeforeMetadata(item(animeTitle = "Daily Drive")))
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(account = "Anime_Clips")))
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(account = "动漫搬运")))
        assertFalse(FlashContentFilter.allowsBeforeMetadata(item(account = "daily_mmd")))
        assertTrue(FlashContentFilter.allowsBeforeMetadata(item(account = "street_food")))
    }

    @Test
    fun metadataUrl_targetsPektinoMediaEndpoint() {
        assertEquals("https://pektino.com/api/media/ab12", FlashContentFilter.metadataUrl("ab12"))
        assertEquals("https://pektino.com/api/media/a%20b", FlashContentFilter.metadataUrl("a b"))
    }

    @Test
    fun parseMetadata_readsTimeAnimeTitleAndTags() {
        val json = """
            {"time":48,"anime_title":null,"tags":[
              {"tag_id":3,"name":"Food","name_zh_cn":"美食","name_zh_tw":"美食","code":"food"},
              {"tag_id":7,"name":"Anime","name_zh_cn":"动漫","name_zh_tw":"動漫","code":"anime"}
            ]}
        """.trimIndent()

        val metadata = FlashContentFilter.parseMetadata(json)

        assertNotNull(metadata)
        assertEquals(48, metadata!!.time)
        assertNull(metadata.animeTitle)
        assertEquals(2, metadata.tags!!.size)
        assertEquals(7, metadata.tags!![1].tagId)
        assertEquals("美食", metadata.tags!![0].nameZhCn)
    }

    @Test
    fun parseMetadata_returnsNullForNonObjectOrInvalidJson() {
        assertNull(FlashContentFilter.parseMetadata("not json"))
        assertNull(FlashContentFilter.parseMetadata("[1,2,3]"))
        assertNull(FlashContentFilter.parseMetadata(""))
        assertNull(FlashContentFilter.parseMetadata("{\"tags\":\"oops\"}")?.tags)
    }

    @Test
    fun isBlocked_shortDurationAnimeTagAndKeywords() {
        assertTrue(FlashContentFilter.isBlocked(FlashMediaMetadata(time = 20, animeTitle = null, tags = emptyList())))
        assertFalse(FlashContentFilter.isBlocked(FlashMediaMetadata(time = 21, animeTitle = null, tags = emptyList())))
        assertTrue(FlashContentFilter.isBlocked(FlashMediaMetadata(time = 60, animeTitle = "动画合集", tags = null)))
        assertTrue(
            FlashContentFilter.isBlocked(
                FlashMediaMetadata(
                    time = 60,
                    animeTitle = null,
                    tags = listOf(FlashMediaTag(tagId = 7, name = "Other", nameZhCn = null, nameZhTw = null, code = null)),
                )
            )
        )
        assertTrue(
            FlashContentFilter.isBlocked(
                FlashMediaMetadata(
                    time = 60,
                    animeTitle = null,
                    tags = listOf(FlashMediaTag(tagId = 9, name = "Cartoon", nameZhCn = null, nameZhTw = null, code = null)),
                )
            )
        )
        assertFalse(
            FlashContentFilter.isBlocked(
                FlashMediaMetadata(
                    time = 60,
                    animeTitle = null,
                    tags = listOf(FlashMediaTag(tagId = 3, name = "Food", nameZhCn = "美食", nameZhTw = null, code = "food")),
                )
            )
        )
    }

    @Test
    fun isBlocked_nullTimeAndNullTagsAreAllowed() {
        assertFalse(FlashContentFilter.isBlocked(FlashMediaMetadata(time = null, animeTitle = null, tags = null)))
    }

    @Test
    fun containsAnimeKeyword_isCaseInsensitive() {
        assertTrue(FlashContentFilter.containsAnimeKeyword("ANIMATED short"))
        assertTrue(FlashContentFilter.containsAnimeKeyword("acg"))
        assertTrue(FlashContentFilter.containsAnimeKeyword("アニメ"))
        assertFalse(FlashContentFilter.containsAnimeKeyword("street_food"))
        assertFalse(FlashContentFilter.containsAnimeKeyword("daily clips"))
    }
}