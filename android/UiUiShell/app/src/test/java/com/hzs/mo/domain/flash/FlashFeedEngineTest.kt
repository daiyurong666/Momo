package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.testing.FakeFlashRepository
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/** FlashFeedEngine：分页过滤、动漫元数据补判、快照恢复、刷新的行为测试（等价 MOM FlashFeedStore）。 */
class FlashFeedEngineTest {

    private val now = 1_000_000_000_000L

    private fun item(
        id: Int,
        duration: Int = 35,
        urlCode: String? = "code$id",
        animeTitle: String? = null,
        account: String? = "acc",
    ) = FlashItem(
        id = id,
        urlCode = urlCode,
        videoUrl = "https://video.twimg.com/$id.mp4",
        thumbUrl = "https://pbs.twimg.com/$id.jpg",
        duration = duration,
        account = account,
        animeTitle = animeTitle,
        views = 0,
        favorites = 0,
    )

    @Test
    fun loadFirstPageIfNeeded_fetchesBasePageAndPersistsSnapshot() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[FlashFeedEngine.BASE_PAGE] = listOf(item(1), item(2))
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadFirstPageIfNeeded()

        assertEquals(listOf(1, 2), engine.items.map { it.id })
        assertEquals(FlashFeedEngine.BASE_PAGE + 1, engine.nextPage)
        assertTrue(engine.hasMore)
        assertFalse(engine.isLoading)
        assertNull(engine.errorText)
        val snapshot = repository.savedSnapshots.last()
        assertEquals(FlashFeedEngine.SNAPSHOT_SCHEMA_VERSION, snapshot.schemaVersion)
        assertEquals(listOf(1, 2), snapshot.items.map { it.id })
        assertEquals(FlashFeedEngine.BASE_PAGE + 1, snapshot.nextPage)
        assertEquals(now, snapshot.savedAtMs)
    }

    @Test
    fun loadFirstPageIfNeeded_isNoOpWhenItemsAlreadyPresent() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[FlashFeedEngine.BASE_PAGE] = listOf(item(1))
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })
        engine.loadFirstPageIfNeeded()
        repository.pageRequests.clear()

        engine.loadFirstPageIfNeeded()

        assertTrue(repository.pageRequests.isEmpty())
    }

    @Test
    fun loadNext_filtersShortItemsAndBlockedMetadata() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[FlashFeedEngine.BASE_PAGE] = listOf(
                item(1, duration = 20),
                item(2, duration = 21),
                item(3, duration = 45, urlCode = "blocked"),
            )
            metadataBlocked["blocked"] = true
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertEquals(listOf(2), engine.items.map { it.id })
        assertEquals(listOf("code2", "blocked"), repository.metadataRequests)
        assertEquals(FlashFeedEngine.BASE_PAGE + 1, engine.nextPage)
    }

    @Test
    fun loadNext_skipsFullyFilteredPagesAndStopsAfterThreeAttempts() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1, duration = 10))
            pages[7] = listOf(item(2, urlCode = "blocked2"))
            pages[8] = listOf(item(3), item(4, duration = 15))
            metadataBlocked["blocked2"] = true
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertEquals(listOf(6, 7, 8), repository.pageRequests)
        assertEquals(listOf(3), engine.items.map { it.id })
        assertEquals(9, engine.nextPage)
    }

    @Test
    fun loadNext_setsErrorWhenAllAttemptsFilteredOut() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1, duration = 5))
            pages[7] = listOf(item(2, duration = 6))
            pages[8] = listOf(item(3, duration = 7))
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertEquals(listOf(6, 7, 8), repository.pageRequests)
        assertTrue(engine.items.isEmpty())
        assertEquals("暂无可播放的视频", engine.errorText)
    }

    @Test
    fun loadNext_deduplicatesAcrossPagesAndContinues() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1), item(2))
            pages[7] = listOf(item(2), item(3))
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()
        engine.loadNext()

        assertEquals(listOf(1, 2, 3), engine.items.map { it.id })
        assertEquals(8, engine.nextPage)
    }

    @Test
    fun loadNext_metadataFailureKeepsCandidateAndDoesNotCacheNegativeResult() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1), item(2, urlCode = "flaky"))
            metadataErrors.add("flaky")
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertEquals(listOf(1, 2), engine.items.map { it.id })
        val saved = repository.savedFilterCaches.last()
        assertTrue(saved.containsKey("code1"))
        assertFalse(saved.containsKey("flaky"))
    }

    @Test
    fun loadNext_usesFilterCacheAndSkipsMetadataRequests() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1, urlCode = "ok"), item(2, urlCode = "bad"), item(3, urlCode = "stale"))
            filterCache = mapOf(
                "ok" to FlashFilterCacheEntry(blocked = false, checkedAtMs = now - 1_000L),
                "bad" to FlashFilterCacheEntry(blocked = true, checkedAtMs = now - 1_000L),
                "stale" to FlashFilterCacheEntry(blocked = true, checkedAtMs = now - FlashFeedEngine.FILTER_CACHE_TTL_MS - 1L),
            )
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.hydrate()
        engine.loadNext()

        assertEquals(listOf("stale"), repository.metadataRequests)
        // stale 已过期重新判定：请求失败(null) → 不误删。
        assertEquals(listOf(1, 3), engine.items.map { it.id })
    }

    @Test
    fun loadNext_networkError_setsMessageAndResetsLoadingFlag() = runTest {
        val repository = FakeFlashRepository().apply {
            pageErrors[6] = IllegalStateException("boom")
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertTrue(engine.items.isEmpty())
        assertEquals("网络请求失败：boom", engine.errorText)
        assertFalse(engine.isLoading)
        assertTrue(engine.hasMore)
    }

    @Test
    fun loadNext_emptyPage_stopsHasMoreAndReportsEmptyParse() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = emptyList()
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.loadNext()

        assertFalse(engine.hasMore)
        assertEquals("这一页没有解析到视频", engine.errorText)
    }

    @Test
    fun retry_clearsErrorAndLoadsAgain() = runTest {
        val repository = FakeFlashRepository().apply {
            pageErrors[6] = IllegalStateException("offline")
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })
        engine.loadNext()
        assertNotNull(engine.errorText)

        repository.pageErrors.clear()
        repository.pages[6] = listOf(item(1))
        engine.retry()

        assertNull(engine.errorText)
        assertEquals(listOf(1), engine.items.map { it.id })
    }

    @Test
    fun refresh_clearsItemsAndRefetchesFromBasePage() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1))
            pages[7] = listOf(item(2))
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })
        engine.loadNext()
        engine.loadNext()
        assertEquals(listOf(1, 2), engine.items.map { it.id })

        repository.pages[6] = listOf(item(9))
        engine.refresh()

        assertEquals(listOf(9), engine.items.map { it.id })
        assertEquals(listOf(6, 7, 6), repository.pageRequests)
        assertEquals(7, engine.nextPage)
    }

    @Test
    fun hydrate_restoresFreshSnapshotAndDropsDisallowedItems() = runTest {
        val repository = FakeFlashRepository().apply {
            snapshot = FlashFeedSnapshot(
                schemaVersion = FlashFeedEngine.SNAPSHOT_SCHEMA_VERSION,
                items = listOf(item(1), item(2, duration = 10), item(3, animeTitle = "Anime clip")),
                nextPage = 11,
                savedAtMs = now - 1_000L,
            )
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.hydrate()

        assertEquals(listOf(1), engine.items.map { it.id })
        assertEquals(11, engine.nextPage)
    }

    @Test
    fun hydrate_ignoresStaleOrForeignSnapshots() = runTest {
        val repository = FakeFlashRepository().apply {
            snapshot = FlashFeedSnapshot(
                schemaVersion = FlashFeedEngine.SNAPSHOT_SCHEMA_VERSION,
                items = listOf(item(1)),
                nextPage = 11,
                savedAtMs = now - FlashFeedEngine.SNAPSHOT_MAX_AGE_MS - 1L,
            )
        }
        val staleEngine = FlashFeedEngine(repository, nowMs = { now })
        staleEngine.hydrate()
        assertTrue(staleEngine.items.isEmpty())

        repository.snapshot = FlashFeedSnapshot(
            schemaVersion = 1,
            items = listOf(item(2)),
            nextPage = 9,
            savedAtMs = now,
        )
        val foreignEngine = FlashFeedEngine(repository, nowMs = { now })
        foreignEngine.hydrate()
        assertTrue(foreignEngine.items.isEmpty())
        assertEquals(FlashFeedEngine.BASE_PAGE, foreignEngine.nextPage)
    }

    @Test
    fun hydrate_dropsExpiredFilterCacheEntries() = runTest {
        val repository = FakeFlashRepository().apply {
            pages[6] = listOf(item(1, urlCode = "old"), item(2, urlCode = "fresh"))
            filterCache = mapOf(
                "old" to FlashFilterCacheEntry(blocked = true, checkedAtMs = now - FlashFeedEngine.FILTER_CACHE_TTL_MS - 1L),
                "fresh" to FlashFilterCacheEntry(blocked = true, checkedAtMs = now - 1_000L),
            )
            metadataBlocked["old"] = false
        }
        val engine = FlashFeedEngine(repository, nowMs = { now })

        engine.hydrate()
        engine.loadNext()

        assertEquals(listOf("old"), repository.metadataRequests)
        assertEquals(listOf(1), engine.items.map { it.id })
    }

    @Test
    fun reshuffle_keepsSameItemsAndIsSeededReproducible() = runTest {
        val items = (1..12).map { item(it) }
        val repositoryA = FakeFlashRepository().apply { pages[6] = items }
        val repositoryB = FakeFlashRepository().apply { pages[6] = items }
        val engineA = FlashFeedEngine(repositoryA, { now }, Random(42))
        val engineB = FlashFeedEngine(repositoryB, { now }, Random(42))
        engineA.loadNext()
        engineB.loadNext()

        engineA.reshuffle()
        engineB.reshuffle()

        val expected = items.map { it.id }.toMutableList().also { it.shuffle(Random(42)) }
        assertEquals(expected, engineA.items.map { it.id })
        assertEquals(engineA.items.map { it.id }, engineB.items.map { it.id })
        assertEquals(items.map { it.id }.toSet(), engineA.items.map { it.id }.toSet())
    }

    @Test
    fun reshuffle_singleItemIsNoOp() = runTest {
        val repository = FakeFlashRepository().apply { pages[6] = listOf(item(1)) }
        val engine = FlashFeedEngine(repository, nowMs = { now })
        engine.loadNext()

        engine.reshuffle()

        assertEquals(listOf(1), engine.items.map { it.id })
    }
}