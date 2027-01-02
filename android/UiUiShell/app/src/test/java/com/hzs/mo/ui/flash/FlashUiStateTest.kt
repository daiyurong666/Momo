package com.hzs.mo.ui.flash

import com.hzs.mo.domain.model.FlashAVScanFrame
import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashDownloadState
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.model.FlashJavSearchItem
import com.hzs.mo.domain.model.FlashLtxResource
import com.hzs.mo.domain.model.FlashLtxSearchItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** FlashUiState：派生属性与 native 行协议（setFlashState payload，含 0.12.1 识图/搜索扩展）的契约测试。 */
class FlashUiStateTest {

    private fun item(id: Int, duration: Int = 30, account: String? = "acc$id") = FlashItem(
        id = id,
        urlCode = "code$id",
        videoUrl = "https://video.twimg.com/$id.mp4",
        thumbUrl = "https://pbs.twimg.com/$id.jpg",
        duration = duration,
        account = account,
        animeTitle = null,
        views = 0,
        favorites = 0,
    )

    private fun recognitionState() = FlashRecognitionUiState(
        sheetVisible = true,
        loading = false,
        localSeconds = 12.34,
        results = listOf(
            FlashAVScanResult(
                videoCode = "ABC-123",
                bestSimilarity = 95.0,
                frames = listOf(
                    FlashAVScanFrame(
                        imageName = "frame1.jpg",
                        similarity = 95.0,
                        thumbUrl = "https://www.avscan.cc/frame1.jpg",
                        timestampText = "00:12",
                    )
                ),
            )
        ),
        selectedIndex = 0,
    )

    private fun searchState() = FlashSearchUiState(
        visible = true,
        input = "ABC-123",
        keyword = "ABC-123",
        copiedDetail = "ltx|0|1",
        javHasMore = true,
        javItems = listOf(
            FlashJavSearchItem(
                identifier = "abc-123",
                code = "ABC-123",
                title = "示例标题",
                coverUrl = "https://pics.javranking.cc/cover.jpg",
                scoreText = "95",
                releaseDate = "2025-01-01",
                actors = listOf("演员甲", "演员乙"),
                synopsis = "简介",
                detailUrl = "https://javranking.cc/zh-hans/video/abc-123",
                maker = "厂商",
            )
        ),
        ltxItems = listOf(
            FlashLtxSearchItem(
                code = "ABC-123",
                title = "Original Title",
                titleZh = "中文标题",
                actors = listOf("演员甲"),
                date = "2025-01-01",
                maker = "厂商",
                coverUrl = "https://pics.dmm.co.jp/cover.jpg",
                pageUrl = "https://example.invalid/abc",
                score = 1.0,
                sizeBytes = 1_073_741_824L,
                genres = listOf("类型甲"),
                resources = listOf(
                    FlashLtxResource(link = "magnet:?xt=urn:btih:abc&xl=1073741824", type = "magnet")
                ),
            )
        ),
    )

    @Test
    fun derivedProperties_followActiveIndex() {
        val state = FlashUiState(
            items = listOf(item(1), item(2)),
            activeIndex = 1,
            favorites = setOf(2),
            downloadStates = mapOf(2 to FlashDownloadState.Done),
        )

        assertEquals(2, state.activeItem?.id)
        assertTrue(state.activeFavorite)
        assertTrue(state.isFavorite)
        assertEquals(FlashDownloadState.Done, state.activeDownloadState)
        assertEquals(FlashDownloadState.Done, state.downloadState)
    }

    @Test
    fun derivedProperties_areSafeWhenEmpty() {
        val state = FlashUiState()

        assertEquals(null, state.activeItem)
        assertFalse(state.activeFavorite)
        assertEquals(FlashDownloadState.Idle, state.activeDownloadState)
        assertFalse(state.isPlaceholderLoading)
        assertFalse(state.isLoadingMoreVisible)
    }

    @Test
    fun loadingFlags_areMutuallyExclusiveDerivations() {
        assertTrue(FlashUiState(isLoading = true).isPlaceholderLoading)
        assertFalse(FlashUiState(isLoading = true).isLoadingMoreVisible)

        val loadingMore = FlashUiState(items = listOf(item(1)), isLoading = true)
        assertFalse(loadingMore.isPlaceholderLoading)
        assertTrue(loadingMore.isLoadingMoreVisible)

        val idle = FlashUiState(items = listOf(item(1)))
        assertFalse(idle.isPlaceholderLoading)
        assertFalse(idle.isLoadingMoreVisible)
    }

    @Test
    fun toNativePayload_emitsHeaderLinesInFixedOrder() {
        val state = FlashUiState(
            items = listOf(item(1, duration = 42, account = "studio"), item(2)),
            activeIndex = 0,
            isMuted = false,
            isLoading = false,
            errorText = null,
            favorites = setOf(1),
            downloadStates = mapOf(1 to FlashDownloadState.Downloading),
            recognizedVisible = true,
            recognizedText = "ABC-123 · 相似度 88%",
            isPaused = false,
            positionMs = 1234L,
            durationMs = 42000L,
            toast = "已收藏",
            toastId = 7L,
        )

        val lines = state.toNativePayload().split('\n').filter { it.isNotEmpty() }

        assertEquals(
            listOf(
                "active=0",
                "muted=0",
                "loading=0",
                "loadingMore=0",
                "error=",
                "favorite=1",
                "download=1",
                "recognizedVisible=1",
                "recognizedText=ABC-123 · 相似度 88%",
                "paused=0",
                "positionMs=1234",
                "durationMs=42000",
                "toast=已收藏",
                "toastId=7",
                "privacy=0",
            ),
            lines.take(15),
        )
        assertEquals(
            listOf(
                "item=1\t42\thttps://video.twimg.com/1.mp4\thttps://pbs.twimg.com/1.jpg\tstudio",
                "item=2\t30\thttps://video.twimg.com/2.mp4\thttps://pbs.twimg.com/2.jpg\tacc2",
            ),
            lines.filter { it.startsWith("item=") },
        )
    }

    @Test
    fun toNativePayload_emitsRecognitionAndSearchLines() {
        val state = FlashUiState(
            activeIndex = 0,
            privacyMode = true,
            recognition = recognitionState(),
            search = searchState(),
        )

        val lines = state.toNativePayload().split('\n')
        assertTrue(lines.contains("privacy=1"))
        assertTrue(lines.contains("recognitionSheet=1"))
        assertTrue(lines.contains("recognitionLoading=0"))
        assertTrue(lines.contains("recognitionError="))
        assertTrue(lines.contains("recognitionLocalSeconds=12.34"))
        assertTrue(lines.contains("recognitionSelected=0"))
        assertTrue(lines.contains("recognizedCode=ABC-123"))
        assertTrue(lines.contains("recognizedSimilarity=95.0"))
        assertTrue(lines.contains("recognizeCandidate=ABC-123\t95.0\t1\t00:12\thttps://www.avscan.cc/frame1.jpg"))
        assertTrue(lines.contains("searchVisible=1"))
        assertTrue(lines.contains("searchInput=ABC-123"))
        assertTrue(lines.contains("searchKeyword=ABC-123"))
        assertTrue(lines.contains("searchJavLoading=0"))
        assertTrue(lines.contains("searchJavHasMore=1"))
        assertTrue(lines.contains("detailCopied=ltx|0|1"))
        assertTrue(
            lines.contains(
                "searchJavRow=ABC-123\t95\thttps://pics.javranking.cc/cover.jpg\tabc-123\t示例标题\t" +
                    "演员甲、演员乙\t2025-01-01\t厂商\t简介"
            )
        )
        assertTrue(
            lines.contains(
                "searchLtxRow=ABC-123\t中文标题\thttps://pics.dmm.co.jp/cover.jpg\t演员甲\t2025-01-01\t厂商\t" +
                    "1.0 GB\t类型甲\t磁力\u001e1.0 GB\u001emagnet:?xt=urn:btih:abc&xl=1073741824"
            )
        )
    }

    @Test
    fun toNativePayload_loadingAndLoadingMoreReflectPlaceholderVsPagination() {
        val placeholder = FlashUiState(isLoading = true).toNativePayload()
        assertTrue(placeholder.contains("loading=1\n"))
        assertTrue(placeholder.contains("loadingMore=0\n"))

        val pagination = FlashUiState(items = listOf(item(1)), isLoading = true).toNativePayload()
        assertTrue(pagination.contains("loading=0\n"))
        assertTrue(pagination.contains("loadingMore=1\n"))

        val explicitLoadMore = FlashUiState(items = listOf(item(1)), isLoadingMore = true).toNativePayload()
        assertTrue(explicitLoadMore.contains("loading=0\n"))
        assertTrue(explicitLoadMore.contains("loadingMore=1\n"))
    }

    @Test
    fun toNativePayload_sanitizesLineBreaksAndTabsInTextFields() {
        val state = FlashUiState(
            errorText = "第一行\n第二行\t制表",
            toast = "a\r\nb",
            recognizedText = "x\ty",
            items = listOf(item(1, account = "line1\nline2\tend")),
        )

        val payload = state.toNativePayload()

        assertTrue(payload.contains("error=第一行 第二行 制表\n"))
        assertTrue(payload.contains("toast=a  b\n"))
        assertTrue(payload.contains("recognizedText=x y\n"))
        val itemLine = payload.split('\n').first { it.startsWith("item=1\t") }
        // 账号字段内的换行/制表被折叠：仍然是固定的 5 段（item=id / duration / video / thumb / account）。
        assertEquals(5, itemLine.split('\t').size)
        assertTrue(itemLine.endsWith("\tline1 line2 end"))
    }

    @Test
    fun toNativePayload_sanitizesSearchFieldDelimiters() {
        val dirty = FlashLtxSearchItem(
            code = "CODE\t1",
            title = "标题\n二",
            titleZh = "中文\u001f标题",
            actors = listOf("演员\t甲"),
            date = "2025-01-01",
            maker = "厂商",
            coverUrl = "https://pics.dmm.co.jp/cover.jpg",
            pageUrl = "",
            score = 1.0,
            sizeBytes = 0L,
            genres = emptyList(),
            resources = emptyList(),
        )
        val state = FlashUiState(search = FlashSearchUiState(visible = true, ltxItems = listOf(dirty)))
        val row = state.toNativePayload().split('\n').first { it.startsWith("searchLtxRow=") }
        assertEquals(9, row.substringAfter("searchLtxRow=").split('\t').size)
        assertFalse(row.contains("\n"))
    }

    @Test
    fun equals_distinguishesNewThumbnailBytesSoStateFlowEmits() {
        val base = FlashUiState(items = listOf(item(1)))
        val bytesA = byteArrayOf(1, 2, 3)
        val bytesB = byteArrayOf(1, 2, 3)

        val withA = base.copy(thumbnails = mapOf(1 to bytesA))
        val withSameRef = base.copy(thumbnails = mapOf(1 to bytesA))
        val withB = base.copy(thumbnails = mapOf(1 to bytesB))

        assertEquals(base, base.copy())
        assertEquals(withA, withSameRef)
        assertNotEquals(base, withA)
        assertNotEquals(withA, withB)
    }
}