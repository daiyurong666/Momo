package com.hzs.mo.ui.flash

import com.hzs.mo.domain.model.FlashAVScanFrame
import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.model.FlashJavSearchPage
import com.hzs.mo.domain.model.FlashJavSearchItem
import com.hzs.mo.domain.model.FlashLtxResource
import com.hzs.mo.domain.model.FlashLtxSearchItem
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.testing.FakeFlashRepository
import com.hzs.mo.testing.FakeFlashSearchRepository
import com.hzs.mo.testing.FakeSettingsRepository
import com.hzs.mo.testing.MainDispatcherRule
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** FlashViewModel 识图/搜索状态机单测：覆盖 0.12.1 剩余逻辑对齐点。 */
@OptIn(ExperimentalCoroutinesApi::class)
class FlashViewModelRecognitionTest {

    @get:Rule
    val mainDispatcherRule = MainDispatcherRule()

    private lateinit var flashRepository: FakeFlashRepository
    private lateinit var searchRepository: FakeFlashSearchRepository
    private lateinit var clipboard: FakeClipboard
    private lateinit var viewModel: FlashViewModel
    private val pushedImages = mutableListOf<Pair<String, ByteArray>>()

    private class FakeClipboard : FlashClipboard {
        data class Call(val label: String, val text: String)
        val calls = mutableListOf<Call>()
        var succeeds: Boolean = true
        override fun copy(label: String, text: String): Boolean {
            calls.add(Call(label, text))
            return succeeds
        }
    }

    private fun item(id: Int = 1) = FlashItem(
        id = id,
        urlCode = "code$id",
        videoUrl = "https://video.twimg.com/$id.mp4",
        thumbUrl = "https://pbs.twimg.com/$id.jpg",
        duration = 30,
        account = "acc$id",
        animeTitle = null,
        views = 0,
        favorites = 0,
    )

    private fun scanResult(code: String = "ABC-123", thumb: String = "https://www.avscan.cc/frame1.jpg") =
        FlashAVScanResult(
            videoCode = code,
            bestSimilarity = 95.0,
            frames = listOf(
                FlashAVScanFrame(
                    imageName = "frame1.jpg",
                    similarity = 95.0,
                    thumbUrl = thumb,
                    timestampText = "00:12",
                )
            ),
        )

    private fun ltxItem(
        cover: String = "https://pics.dmm.co.jp/cover.jpg",
        resources: List<FlashLtxResource> = listOf(
            FlashLtxResource(link = "magnet:?xt=urn:btih:ABC123", type = "magnet", sizeBytes = 1_073_741_824L),
            FlashLtxResource(link = "ed2k://|file|demo.mp4|1024|ABCD|/", type = "ed2k", sizeBytes = 1024L),
        ),
    ) = FlashLtxSearchItem(
        code = "ABC-123",
        title = "Original Title",
        titleZh = "中文标题",
        actors = listOf("演员甲"),
        date = "2025-01-01",
        maker = "厂商",
        coverUrl = cover,
        pageUrl = "https://example.invalid/abc",
        score = 1.0,
        sizeBytes = 1_073_741_824L,
        genres = listOf("类型甲"),
        resources = resources,
    )

    private fun javItem() = FlashJavSearchItem(
        identifier = "abc-123",
        code = "ABC-123",
        title = "示例标题",
        coverUrl = "https://pics.javranking.cc/cover.jpg",
        scoreText = "95",
        releaseDate = "2025-01-01",
        actors = listOf("演员甲"),
        synopsis = "简介",
        detailUrl = "https://javranking.cc/zh-hans/video/abc-123",
        maker = "厂商",
    )

    @Before
    fun setUp() {
        flashRepository = FakeFlashRepository().apply {
            // FlashFeedEngine 使用 iOS 的 1...10 随机页队列，夹具必须覆盖整个队列。
            for (page in 1..10) pages[page] = listOf(item())
        }
        searchRepository = FakeFlashSearchRepository().apply {
            ltxResult = listOf(ltxItem())
            javPage = FlashJavSearchPage(page = 1, items = listOf(javItem()), hasMore = false)
        }
        clipboard = FakeClipboard()
        viewModel = FlashViewModel(
            repository = flashRepository,
            searchRepository = searchRepository,
            settingsRepository = FakeSettingsRepository(),
            clipboard = clipboard,
            engineDispatcher = Dispatchers.Main,
        )
        viewModel.imageListener = { key, bytes -> pushedImages.add(key to bytes) }
    }

    private fun TestScope.enterFlashWithOneItem() {
        viewModel.onSelectedTabChanged(ShellTab.Flash)
        runCurrent()
        assertEquals(1, viewModel.uiState.value.items.size)
    }

    @Test
    fun recognition_capturesFrameAtNullPlaybackTimeAndLoadsCandidateThumbnail() = runTest {
        enterFlashWithOneItem()
        val thumb = " https://www.avscan.cc/frame1.jpg "
        flashRepository.capturedFrame = byteArrayOf(1, 2, 3)
        flashRepository.scanResults = listOf(scanResult(thumb = thumb))
        flashRepository.remoteImages["https://www.avscan.cc/frame1.jpg"] = byteArrayOf(7, 8)

        viewModel.onRecognizeClicked()
        runCurrent()

        // 播放器未就绪 → seconds=null（Swift nil 语义），不是 0.0；实际抽帧回退 1.0 秒。
        assertEquals(listOf("https://video.twimg.com/1.mp4" to null), flashRepository.captureFrameRequests)
        assertEquals(1, flashRepository.scanRequests.size)
        val state = viewModel.uiState.value
        assertTrue(state.recognition.sheetVisible)
        assertFalse(state.recognition.loading)
        assertEquals(-1.0, state.recognition.localSeconds, 0.0)
        assertEquals("ABC-123", state.recognizedText)
        assertTrue(pushedImages.any { it.first == "recognition:local" && it.second.contentEquals(byteArrayOf(1, 2, 3)) })

        viewModel.onSearchCoverRequested("avscan", 0)
        runCurrent()

        assertTrue(
            flashRepository.remoteImageRequests.contains(
                "https://www.avscan.cc/frame1.jpg" to "https://www.avscan.cc/"
            )
        )
        assertTrue(pushedImages.any { it.first == "search:avscan:0" && it.second.contentEquals(byteArrayOf(7, 8)) })
    }

    @Test
    fun recognition_failsWithoutCaptureOrRenderedFallbackFrame() = runTest {
        enterFlashWithOneItem()
        flashRepository.capturedFrame = null

        viewModel.onRecognizeClicked()
        runCurrent()

        val state = viewModel.uiState.value
        assertTrue(state.recognition.sheetVisible)
        assertFalse(state.recognition.loading)
        assertEquals("取不到当前播放画面，无法识图", state.recognition.errorText)
        assertTrue(flashRepository.scanRequests.isEmpty())
    }

    @Test
    fun openingSearchDismissesRecognitionSheet_andClosingSearchReturnsToFeed() = runTest {
        enterFlashWithOneItem()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()
        assertTrue(viewModel.uiState.value.recognition.sheetVisible)

        viewModel.onRecognitionSearch()
        runCurrent()
        assertFalse(viewModel.uiState.value.recognition.sheetVisible)
        assertTrue(viewModel.uiState.value.search.visible)
        assertEquals("ABC-123", viewModel.uiState.value.search.keyword)
        assertEquals(listOf("ltx", "jav:1"), searchRepository.calls)

        viewModel.onSearchClose()
        runCurrent()
        assertFalse(viewModel.uiState.value.search.visible)
        assertFalse(viewModel.uiState.value.recognition.sheetVisible)
    }

    @Test
    fun searchClear_cancelsPendingSearch_andKeepsSearchPageOpenWithEmptyResults() = runTest {
        enterFlashWithOneItem()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()

        val gate = CompletableDeferred<Unit>()
        searchRepository.ltxGate = gate
        viewModel.onRecognitionSearch()
        runCurrent()
        assertEquals(listOf("ltx"), searchRepository.calls)

        viewModel.onSearchCleared()
        runCurrent()
        gate.complete(Unit)
        runCurrent()

        val state = viewModel.uiState.value
        assertTrue(state.search.visible)
        assertEquals("", state.search.input)
        assertEquals("", state.search.keyword)
        assertTrue(state.search.ltxItems.isEmpty())
        assertTrue(state.search.javItems.isEmpty())
        assertFalse(state.search.ltxLoading)
        assertFalse(state.search.javLoading)
        // 取消后不应继续启动 JAV 搜索。
        assertEquals(listOf("ltx"), searchRepository.calls)
    }

    @Test
    fun detailCopy_writesSystemClipboard_tracksCopiedKey_andResetsOnBack() = runTest {
        enterFlashWithOneItem()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()
        viewModel.onRecognitionSearch()
        runCurrent()

        viewModel.onDetailCopyRequested("ltx", 0, 1)
        runCurrent()
        assertEquals(1, clipboard.calls.size)
        assertEquals("MOM ABC-123 资源链接", clipboard.calls[0].label)
        assertEquals("ed2k://|file|demo.mp4|1024|ABCD|/", clipboard.calls[0].text)
        assertEquals("ltx|0|1", viewModel.uiState.value.search.copiedDetail)
        assertTrue(viewModel.uiState.value.toNativePayload().contains("detailCopied=ltx|0|1"))

        // 非法分组/越界索引不会触碰剪贴板或覆盖已复制标记。
        viewModel.onDetailCopyRequested("jav", 0, 0)
        viewModel.onDetailCopyRequested("ltx", 5, 0)
        viewModel.onDetailCopyRequested("ltx", 0, 9)
        runCurrent()
        assertEquals(1, clipboard.calls.size)
        assertEquals("ltx|0|1", viewModel.uiState.value.search.copiedDetail)

        viewModel.onDetailClosed()
        assertEquals("", viewModel.uiState.value.search.copiedDetail)
    }

    @Test
    fun detailCopy_whenClipboardUnavailable_doesNotMarkCopied() = runTest {
        clipboard.succeeds = false
        enterFlashWithOneItem()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()
        viewModel.onRecognitionSearch()
        runCurrent()

        viewModel.onDetailCopyRequested("ltx", 0, 0)
        runCurrent()

        assertEquals(1, clipboard.calls.size)
        assertEquals("", viewModel.uiState.value.search.copiedDetail)
        assertEquals("复制失败：系统剪贴板不可用", viewModel.uiState.value.toast)
    }

    @Test
    fun search_rendersLtxBeforeWaitingForJav() = runTest {
        enterFlashWithOneItem()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()

        val ltxGate = CompletableDeferred<Unit>()
        searchRepository.ltxGate = ltxGate
        viewModel.onRecognitionSearch()
        runCurrent()

        assertEquals(listOf("ltx"), searchRepository.calls)
        assertFalse(viewModel.uiState.value.search.visible.not())
        assertTrue(viewModel.uiState.value.search.ltxLoading)
        assertTrue(viewModel.uiState.value.search.javLoading)
        assertTrue(searchRepository.javRequests.isEmpty())

        ltxGate.complete(Unit)
        runCurrent()

        assertEquals(listOf("ltx", "jav:1"), searchRepository.calls)
        assertEquals(1, viewModel.uiState.value.search.ltxItems.size)
        assertFalse(viewModel.uiState.value.search.ltxLoading)
        assertFalse(viewModel.uiState.value.search.javLoading)
        assertEquals(1, viewModel.uiState.value.search.javItems.size)
    }

    @Test
    fun search_stillQueriesJavWhenLtxFails_andLtxCoverUsesSwiftReferer() = runTest {
        searchRepository.ltxError = IllegalStateException("LTX 目录读取失败")
        viewModel.onSelectedTabChanged(ShellTab.Flash)
        runCurrent()
        flashRepository.capturedFrame = byteArrayOf(1)
        flashRepository.scanResults = listOf(scanResult())
        viewModel.onRecognizeClicked()
        runCurrent()

        viewModel.onRecognitionSearch()
        runCurrent()

        assertEquals(listOf("ltx", "jav:1"), searchRepository.calls)
        assertEquals("LTX 目录读取失败", viewModel.uiState.value.search.ltxError)
        assertEquals(1, viewModel.uiState.value.search.javItems.size)
        assertFalse(viewModel.uiState.value.search.javLoading)

        viewModel.onSearchClose()
        runCurrent()
        // 重新进入搜索后请求 LTX 封面：Referer 必须对齐 Swift FlashSearchCoverCache（ltxlib.dpdns.org）。
        val gate = CompletableDeferred<Unit>()
        searchRepository.ltxError = null
        searchRepository.ltxGate = gate
        flashRepository.capturedFrame = byteArrayOf(1)
        viewModel.onRecognizeClicked()
        runCurrent()
        viewModel.onRecognitionSearch()
        runCurrent()
        gate.complete(Unit)
        runCurrent()
        flashRepository.remoteImages["https://pics.dmm.co.jp/cover.jpg"] = byteArrayOf(5)
        viewModel.onSearchCoverRequested("ltx", 0)
        runCurrent()

        assertTrue(
            flashRepository.remoteImageRequests.contains(
                "https://pics.dmm.co.jp/cover.jpg" to "https://ltxlib.dpdns.org/"
            )
        )
        assertTrue(pushedImages.any { it.first == "search:ltx:0" && it.second.contentEquals(byteArrayOf(5)) })
    }
}