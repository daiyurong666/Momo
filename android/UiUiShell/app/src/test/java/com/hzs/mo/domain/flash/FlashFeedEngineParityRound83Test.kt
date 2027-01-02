package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.testing.FakeFlashRepository
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/** 第八十三轮：以 ios_ref_013 MOMFlash/FlashFeedStore.swift 为行为契约。 */
class FlashFeedEngineParityRound83Test {
    private val now = 1_000_000_000_000L

    private fun item(id: Int) = com.hzs.mo.domain.model.FlashItem(
        id = id,
        urlCode = "code$id",
        videoUrl = "https://video.twimg.com/$id.mp4",
        thumbUrl = null,
        duration = 45,
        account = "account",
        animeTitle = null,
        views = 0,
        favorites = 0,
    )

    @Test
    fun localFeedUsesRandomPagesOneThroughTenInsteadOfFixedPageSix() = runTest {
        val repository = FakeFlashRepository().apply {
            for (page in 1..10) pages[page] = listOf(item(page))
        }
        val engine = FlashFeedEngine(repository, { now }, Random(7))

        engine.loadNext()

        val expectedFirst = (1..10).shuffled(Random(7)).first()
        assertTrue("页码必须来自打乱的 1...10 队列，实际=${repository.pageRequests}",
            repository.pageRequests.isNotEmpty() && repository.pageRequests.all { it in 1..10 })
        assertEquals("固定 BASE_PAGE=6 不符合随机页队列", expectedFirst, repository.pageRequests.first())
        assertEquals(1, engine.items.size)
    }

    @Test
    fun refreshFailureKeepsCurrentItemsLikeFlashFeedStore() = runTest {
        val repository = FakeFlashRepository().apply {
            for (page in 1..10) pages[page] = listOf(item(page))
        }
        val engine = FlashFeedEngine(repository, { now }, Random(9))
        engine.loadNext()
        val before = engine.items.map { it.id }
        assertTrue(before.isNotEmpty())
        for (page in 1..10) repository.pageErrors[page] = IllegalStateException("offline")

        engine.refresh()

        assertEquals("刷新失败不得把现有列表清空", before, engine.items.map { it.id })
        assertTrue(engine.errorText?.contains("offline") == true)
    }

    @Test
    fun hydrateDoesNotReplayLegacyFeedSnapshot() = runTest {
        val repository = FakeFlashRepository().apply {
            snapshot = FlashFeedSnapshot(
                schemaVersion = FlashFeedEngine.SNAPSHOT_SCHEMA_VERSION,
                items = listOf(item(1)),
                nextPage = 9,
                savedAtMs = now - 1_000L,
            )
        }
        val engine = FlashFeedEngine(repository, { now }, Random(3))

        engine.hydrate()

        assertTrue("iOS 当前只恢复过滤缓存和已看 ID，不回放旧 Feed 快照", engine.items.isEmpty())
    }
}
