package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashCloudRandomPage
import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.testing.FakeFlashRepository
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/** FlashFeedEngine 行为测试，契约来源为 ios_ref_013/MOMFlash/FlashFeedStore.swift。 */
@OptIn(ExperimentalCoroutinesApi::class)
class FlashFeedEngineTest {
    private val now = 1_000_000_000_000L

    private fun item(
        id: Int,
        duration: Int = 35,
        urlCode: String? = "code$id",
        animeTitle: String? = null,
        account: String? = "acc",
    ) = FlashItem(id, urlCode, "https://video.twimg.com/$id.mp4", "https://pbs.twimg.com/$id.jpg",
        duration, account, animeTitle, 0, 0)

    private fun TestScope.engine(repository: FakeFlashRepository, seed: Int = 7) = FlashFeedEngine(
        repository, { now }, Random(seed), StandardTestDispatcher(testScheduler))

    private fun queue(seed: Int = 7): List<Int> = (1..10).shuffled(Random(seed))

    private fun fillPages(repository: FakeFlashRepository) {
        for (page in 1..10) repository.pages[page] = listOf(item(page))
    }

    @Test
    fun loadFirstUsesRandomQueueAndPersistsSeenIdsWithoutSnapshot() = runTest {
        val repository = FakeFlashRepository().apply { fillPages(this) }
        val engine = engine(repository)

        engine.loadFirstPageIfNeeded()

        assertEquals(queue().first(), repository.pageRequests.single())
        assertEquals(1, engine.items.size)
        assertTrue(repository.savedSeenIds.last().contains(engine.items.single().id))
        assertTrue(repository.savedSnapshots.isEmpty())
        assertFalse(engine.isLoading)
        assertNull(engine.errorText)
    }

    @Test
    fun loadFirstWithExistingItemsOnlyReshuffles() = runTest {
        val repository = FakeFlashRepository().apply { fillPages(this) }
        val engine = engine(repository)
        engine.loadNext()
        repository.pageRequests.clear()
        val ids = engine.items.map { it.id }.toSet()

        engine.loadFirstPageIfNeeded()

        assertTrue(repository.pageRequests.isEmpty())
        assertEquals(ids, engine.items.map { it.id }.toSet())
    }

    @Test
    fun loadNextFiltersShortItemsAndBlockedMetadata() = runTest {
        val first = queue().first()
        val repository = FakeFlashRepository().apply {
            pages[first] = listOf(item(1, 20), item(2, 21), item(3, 45, "blocked"))
            metadataBlocked["blocked"] = true
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(2), engine.items.map { it.id })
        assertEquals(setOf("code2", "blocked"), repository.metadataRequests.toSet())
    }

    @Test
    fun refreshUsesThreeFreshAttemptsThenThreeRecycledAttempts() = runTest {
        val random = Random(7)
        val pages = (1..10).shuffled(random)
        val recycled = (1..10).shuffled(random)
        val repository = FakeFlashRepository().apply {
            this.pages[pages[0]] = listOf(item(1, 10))
            this.pages[pages[1]] = listOf(item(2, urlCode = "blocked"))
            this.pages[pages[2]] = listOf(item(3, 15))
            this.pages[recycled[0]] = listOf(item(4, 45))
            metadataBlocked["blocked"] = true
        }
        val engine = engine(repository)

        engine.refresh()

        // iOS 只有刷新会在第一轮已看过滤后清空 seen 并再扫三页；续页不回收。
        assertEquals(pages.take(3) + recycled.take(1), repository.pageRequests)
        assertEquals(listOf(4), engine.items.map { it.id })
        assertNull(engine.errorText)
    }

    @Test
    fun refreshReturnsDeterministicEmptyStateAfterBothThreeAttemptBudgets() = runTest {
        val random = Random(7)
        val pages = (1..10).shuffled(random)
        val recycled = (1..10).shuffled(random)
        val repository = FakeFlashRepository().apply {
            (pages.take(3) + recycled.take(3)).distinct().forEachIndexed { index, page ->
                this.pages[page] = listOf(item(index + 1, 15))
            }
        }
        val engine = engine(repository)

        engine.refresh()

        assertEquals(pages.take(3) + recycled.take(3), repository.pageRequests)
        assertTrue(engine.items.isEmpty())
        assertEquals("暂无可播放的视频", engine.errorText)
    }

    @Test
    fun pageNetworkFailureDoesNotPreventNextRandomPage() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            pageErrors[pages[0]] = IllegalStateException("boom")
            this.pages[pages[1]] = listOf(item(22))
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(22), engine.items.map { it.id })
        assertEquals(pages.take(2), repository.pageRequests)
        assertNull(engine.errorText)
    }

    @Test
    fun loadNextDeduplicatesAgainstCurrentAndPersistedSeenIds() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            this.pages[pages[0]] = listOf(item(1))
            this.pages[pages[1]] = listOf(item(1), item(2))
        }
        val engine = engine(repository)

        engine.loadNext()
        engine.loadNext()

        assertEquals(setOf(1, 2), engine.items.map { it.id }.toSet())
        assertEquals(2, engine.items.size)
    }

    @Test
    fun metadataFailureKeepsCandidateAndDoesNotCacheNegativeResult() = runTest {
        val first = queue().first()
        val repository = FakeFlashRepository().apply {
            pages[first] = listOf(item(1), item(2, urlCode = "flaky"))
            metadataErrors.add("flaky")
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(1, 2), engine.items.map { it.id })
        assertTrue(repository.savedFilterCaches.last().containsKey("code1"))
        assertFalse(repository.savedFilterCaches.last().containsKey("flaky"))
    }

    @Test
    fun filterCacheAvoidsFreshRequestsAndRechecksExpiredEntries() = runTest {
        val first = queue().first()
        val repository = FakeFlashRepository().apply {
            pages[first] = listOf(item(1, urlCode = "ok"), item(2, urlCode = "bad"), item(3, urlCode = "stale"))
            filterCache = mapOf(
                "ok" to FlashFilterCacheEntry(false, now - 1_000L),
                "bad" to FlashFilterCacheEntry(true, now - 1_000L),
                "stale" to FlashFilterCacheEntry(true, now - FlashFeedEngine.FILTER_CACHE_TTL_MS - 1L),
            )
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf("stale"), repository.metadataRequests)
        assertEquals(listOf(1, 3), engine.items.map { it.id })
    }

    @Test
    fun refreshFailureRetainsCurrentItems() = runTest {
        val repository = FakeFlashRepository().apply { fillPages(this) }
        val engine = engine(repository)
        engine.loadNext()
        val before = engine.items
        for (page in 1..10) repository.pageErrors[page] = IllegalStateException("offline")

        engine.refresh()

        assertEquals(before, engine.items)
        assertTrue(engine.errorText?.contains("offline") == true)
        assertFalse(engine.isLoading)
    }

    @Test
    fun emptyPageContinuesWithinAttemptBudget() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            this.pages[pages[0]] = emptyList()
            this.pages[pages[1]] = listOf(item(8))
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(8), engine.items.map { it.id })
        assertEquals(pages.take(2), repository.pageRequests)
    }

    @Test
    fun retryAfterEmptyFailureCanRefreshSuccessfully() = runTest {
        val repository = FakeFlashRepository().apply {
            for (page in 1..10) pageErrors[page] = IllegalStateException("offline")
        }
        val engine = engine(repository)
        engine.loadNext()
        assertNotNull(engine.errorText)
        repository.pageErrors.clear()
        fillPages(repository)

        engine.retry()

        assertTrue(engine.items.isNotEmpty())
        assertNull(engine.errorText)
    }

    @Test
    fun hydrateIgnoresLegacySnapshotAndRestoresPersistentSeenIds() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            snapshot = FlashFeedSnapshot(2, listOf(item(99)), 9, now - 1_000L)
            seenIds = listOf(1)
            this.pages[pages[0]] = listOf(item(1))
            this.pages[pages[1]] = listOf(item(2))
        }
        val engine = engine(repository)

        engine.loadNext()

        assertFalse(engine.items.any { it.id == 99 })
        assertEquals(listOf(2), engine.items.map { it.id })
    }

    @Test
    fun seenIdsAreBoundedToMostRecent3500() = runTest {
        val first = queue().first()
        val repository = FakeFlashRepository().apply {
            seenIds = (1..4_000).toList()
            pages[first] = listOf(item(4_001))
        }
        val engine = engine(repository)

        engine.loadNext()

        val saved = repository.savedSeenIds.last()
        assertEquals(3_500, saved.size)
        assertFalse(saved.contains(501))
        assertTrue(saved.contains(4_001))
    }

    @Test
    fun reshuffleIsSeededReproducibleAndPreservesSet() = runTest {
        val repoA = FakeFlashRepository().apply { fillPages(this) }
        val repoB = FakeFlashRepository().apply { fillPages(this) }
        val engineA = engine(repoA, 42)
        val engineB = engine(repoB, 42)
        engineA.loadNext()
        engineB.loadNext()
        val before = engineA.items.map { it.id }.toSet()

        engineA.reshuffle()
        engineB.reshuffle()

        assertEquals(engineA.items.map { it.id }, engineB.items.map { it.id })
        assertEquals(before, engineA.items.map { it.id }.toSet())
    }

    @Test
    fun cloudUses24ItemBatchWithoutLocalPageRequest() = runTest {
        val repository = FakeFlashRepository().apply {
            cloudEnabled = true
            cloudPages.add(FlashCloudRandomPage(listOf(item(101), item(102))))
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(24), repository.cloudRequests)
        assertTrue(repository.pageRequests.isEmpty())
        assertEquals(setOf(101, 102), engine.items.map { it.id }.toSet())
    }

    @Test
    fun cloudFailureFallsBackToLocalRandomQueue() = runTest {
        val repository = FakeFlashRepository().apply {
            cloudEnabled = true
            cloudErrors.add(IllegalStateException("cloud down"))
            fillPages(this)
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(24), repository.cloudRequests)
        assertEquals(queue().first(), repository.pageRequests.first())
        assertTrue(engine.items.isNotEmpty())
    }

    @Test
    fun cloudEmptyBatchFallsBackToLocalInsteadOfReturningEarly() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            cloudEnabled = true
            cloudPages.add(FlashCloudRandomPage(emptyList(), exhausted = false))
            this.pages[pages.first()] = listOf(item(77))
        }
        val engine = engine(repository)

        engine.loadNext()

        assertEquals(listOf(24), repository.cloudRequests)
        assertEquals(listOf(77), engine.items.map { it.id })
        assertNull(engine.errorText)
    }

    @Test
    fun localLoadNextDoesNotRecyclePagesOrReplaySeenItems() = runTest {
        val pages = queue()
        val repository = FakeFlashRepository().apply {
            this.pages[pages.first()] = listOf(item(1))
        }
        val engine = engine(repository)
        engine.loadNext()
        repository.pageRequests.clear()

        engine.loadNext()

        assertEquals(pages.drop(1).take(3), repository.pageRequests)
        assertEquals(listOf(1), engine.items.map { it.id })
        assertTrue(engine.hasMore)
    }
}
