package com.hzs.mo.ui.flash

import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashDownloadState
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.model.FlashJavSearchItem
import com.hzs.mo.domain.model.FlashLtxSearchItem
import java.util.Locale

/** 识图半屏 Sheet 状态（等价 MOM 0.12.1 FlashRecognitionSheet 的 @State）。 */
data class FlashRecognitionUiState(
    val sheetVisible: Boolean = false,
    val loading: Boolean = false,
    val errorText: String = "",
    val localSeconds: Double = -1.0,
    val results: List<FlashAVScanResult> = emptyList(),
    val selectedIndex: Int = 0,
) {
    val selectedResult: FlashAVScanResult?
        get() = results.getOrNull(selectedIndex.coerceIn(0, maxOf(0, results.lastIndex)))

    val codeForSearch: String get() = selectedResult?.codeForSearch.orEmpty()
}

/** 识图搜索全屏页状态（等价 MOM 0.12.1 FlashRecognitionSearchModel）。 */
data class FlashSearchUiState(
    val visible: Boolean = false,
    val input: String = "",
    val keyword: String = "",
    val javLoading: Boolean = false,
    val javLoadingMore: Boolean = false,
    val javError: String = "",
    val javHasMore: Boolean = false,
    val javPage: Int = 1,
    val javItems: List<FlashJavSearchItem> = emptyList(),
    val ltxLoading: Boolean = false,
    val ltxError: String = "",
    val ltxItems: List<FlashLtxSearchItem> = emptyList(),
    /** LTX 详情页最近一次复制过的资源标识 `ltx|详情行号|资源序号`（等价 Swift copiedResourceID）。 */
    val copiedDetail: String = "",
) {
    fun javItemAt(index: Int): FlashJavSearchItem? = javItems.getOrNull(index)

    fun ltxItemAt(index: Int): FlashLtxSearchItem? = ltxItems.getOrNull(index)
}

/**
 * 快闪页 UI 状态（单向数据流）：
 * Kotlin ViewModel 只会通过 `toNativePayload()` 把状态同步给 C++ UiUi 视图重绘；
 * C++ 只通过事件 token 回传用户操作。字段与 MOM 0.12.1 FlashSection / FlashChromeOverlay 对应，
 * 并在末尾扩展了 avscan 识图 Sheet、识图搜索页、隐私模式与持久化所需状态。
 */
data class FlashUiState(
    val items: List<FlashItem> = emptyList(),
    val activeIndex: Int = 0,
    val isMuted: Boolean = true,
    val isLoading: Boolean = false,
    val isLoadingMore: Boolean = false,
    val errorText: String? = null,
    val favorites: Set<Int> = emptySet(),
    val downloadStates: Map<Int, FlashDownloadState> = emptyMap(),
    val toast: String? = null,
    val toastId: Long = 0L,
    val recognizedVisible: Boolean = false,
    val recognizedText: String = "",
    val isPaused: Boolean = false,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val thumbnails: Map<Int, ByteArray> = emptyMap(),
    val privacyMode: Boolean = false,
    val recognition: FlashRecognitionUiState = FlashRecognitionUiState(),
    val search: FlashSearchUiState = FlashSearchUiState(),
) {
    val activeItem: FlashItem? get() = items.getOrNull(activeIndex)
    val isFavorite: Boolean get() = activeItem?.let { it.id in favorites } ?: false
    val downloadState: FlashDownloadState
        get() = activeItem?.let { downloadStates[it.id] } ?: FlashDownloadState.Idle
    /** 兼容旧命名的派生属性（单测与门禁沿用）。 */
    val activeFavorite: Boolean get() = isFavorite
    val activeDownloadState: FlashDownloadState get() = downloadState
    val isPlaceholderLoading: Boolean get() = isLoading && items.isEmpty()
    val isLoadingMoreVisible: Boolean get() = isLoading && items.isNotEmpty()

    fun copyWithToast(message: String, nextToastId: Long = toastId + 1): FlashUiState =
        copy(toast = message, toastId = nextToastId)

    fun copyWithoutToast(): FlashUiState = copy(toast = null)

    /** 状态协议：每行 `key=value`，`item` / `recognizeCandidate` / `searchJavRow` / `searchLtxRow` 为可重复行。 */
    fun toNativePayload(): String {
        val lines = ArrayList<String>(32 + items.size + recognition.results.size + search.javItems.size + search.ltxItems.size)
        lines.add("active=${activeIndex.coerceAtLeast(0)}")
        lines.add("muted=${if (isMuted) 1 else 0}")
        lines.add("loading=${if (isPlaceholderLoading) 1 else 0}")
        lines.add("loadingMore=${if (isLoadingMoreVisible || isLoadingMore) 1 else 0}")
        lines.add("error=${cleanLine(errorText.orEmpty())}")
        lines.add("favorite=${if (isFavorite) 1 else 0}")
        lines.add("download=${downloadState.nativeValue}")
        // 兼容旧协议字段：旧识图文本卡片已由 0.12.1 半屏 Sheet 取代，仍保留这两行供旧门禁/状态核对。
        lines.add("recognizedVisible=${if (recognizedVisible) 1 else 0}")
        lines.add("recognizedText=${cleanLine(recognizedText)}")
        lines.add("paused=${if (isPaused) 1 else 0}")
        lines.add("positionMs=${positionMs.coerceAtLeast(0)}")
        lines.add("durationMs=${durationMs.coerceAtLeast(0)}")
        lines.add("toast=${cleanLine(toast.orEmpty())}")
        lines.add("toastId=$toastId")
        lines.add("privacy=${if (privacyMode) 1 else 0}")
        // ---- 识图 Sheet ----
        lines.add("recognitionSheet=${if (recognition.sheetVisible) 1 else 0}")
        lines.add("recognitionLoading=${if (recognition.loading) 1 else 0}")
        lines.add("recognitionError=${cleanLine(recognition.errorText)}")
        lines.add(
            "recognitionLocalSeconds=" + if (recognition.localSeconds >= 0.0) {
                String.format(Locale.US, "%.2f", recognition.localSeconds)
            } else {
                "-1"
            }
        )
        lines.add("recognitionSelected=${recognition.selectedIndex.coerceAtLeast(0)}")
        lines.add("recognizedCode=${cleanLine(recognition.codeForSearch)}")
        lines.add(
            "recognizedSimilarity=" + String.format(Locale.US, "%.1f", recognition.selectedResult?.bestSimilarity ?: 0.0)
        )
        for (result in recognition.results) {
            val frames = result.frames
            val firstFrame = frames.firstOrNull()
            val timestamp = firstFrame?.timestampText.orEmpty()
            val thumbUrl = firstFrame?.thumbUrl.orEmpty().trim()
            lines.add(
                "recognizeCandidate=" + listOf(
                    cleanField(result.videoCode),
                    String.format(Locale.US, "%.1f", result.bestSimilarity),
                    frames.size.toString(),
                    cleanField(timestamp),
                    cleanField(thumbUrl),
                ).joinToString("\t")
            )
        }
        // ---- 识图搜索页 ----
        lines.add("searchVisible=${if (search.visible) 1 else 0}")
        lines.add("searchInput=${cleanLine(search.input)}")
        lines.add("searchKeyword=${cleanLine(search.keyword)}")
        lines.add("searchJavLoading=${if (search.javLoading) 1 else 0}")
        lines.add("searchJavLoadingMore=${if (search.javLoadingMore) 1 else 0}")
        lines.add("searchJavError=${cleanLine(search.javError)}")
        lines.add("searchJavHasMore=${if (search.javHasMore) 1 else 0}")
        lines.add("searchLtxLoading=${if (search.ltxLoading) 1 else 0}")
        lines.add("searchLtxError=${cleanLine(search.ltxError)}")
        lines.add("detailCopied=${cleanLine(search.copiedDetail)}")
        for (item in search.javItems) {
            lines.add(
                "searchJavRow=" + listOf(
                    cleanField(item.code),
                    cleanField(item.scoreText),
                    cleanField(item.coverUrl),
                    cleanField(item.identifier),
                    cleanField(item.title),
                    cleanField(item.actors.joinToString("、")),
                    cleanField(item.releaseDate),
                    cleanField(item.maker),
                    cleanField(item.synopsis),
                ).joinToString("\t")
            )
        }
        for (item in search.ltxItems) {
            val resources = item.allResources.joinToString("\u001f") { resource ->
                listOf(
                    cleanField(resource.typeLabel),
                    cleanField(resource.displaySize),
                    cleanField(resource.link),
                ).joinToString("\u001e")
            }
            lines.add(
                "searchLtxRow=" + listOf(
                    cleanField(item.code),
                    cleanField(item.displayTitle),
                    cleanField(item.coverUrl),
                    cleanField(item.actors.joinToString("、")),
                    cleanField(item.date),
                    cleanField(item.maker),
                    cleanField(item.displaySize),
                    cleanField(item.genres.joinToString("、")),
                    resources,
                ).joinToString("\t")
            )
        }
        for (item in items) {
            // 旧 5 段 item 行协议（id / durationSec / videoUrl / thumbUrl / account），与 FlashPageView 解析对齐。
            lines.add(
                "item=" + listOf(
                    item.id.toString(),
                    item.duration.toString(),
                    cleanField(item.videoUrl),
                    cleanField(item.thumbUrl.orEmpty()),
                    cleanField(item.account.orEmpty()),
                ).joinToString("\t")
            )
        }
        return lines.joinToString("\n")
    }

    private fun cleanLine(value: String): String =
        value.replace('\n', ' ').replace('\r', ' ').replace('\t', ' ')

    private fun cleanField(value: String): String =
        value.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ').replace('\u001e', ' ').replace('\u001f', ' ')
}