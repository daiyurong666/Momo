package com.hzs.mo.domain.model

/**
 * avscan 识图模型（等价 MOM 0.12.1 FlashAVScan.swift）：
 * 识别到的番号、最高相似度，以及该番号下的全部匹配帧。
 */
data class FlashAVScanFrame(
    val imageName: String,
    val similarity: Double,
    val thumbUrl: String,
    val timestampText: String,
)

data class FlashAVScanResult(
    val videoCode: String,
    val bestSimilarity: Double,
    val frames: List<FlashAVScanFrame>,
) {
    val codeForSearch: String
        get() = videoCode.trim()
}

/** 识图搜索中 JAV 全站索引的单条结果（等价 JavRanking 索引解析后的 JavItem 预览字段）。 */
data class FlashJavSearchItem(
    val identifier: String,
    val code: String,
    val title: String,
    val coverUrl: String,
    val scoreText: String,
    val releaseDate: String,
    val actors: List<String>,
    val synopsis: String,
    val detailUrl: String,
    val maker: String,
) {
    val id: String get() = identifier
}

data class FlashJavSearchPage(
    val items: List<FlashJavSearchItem>,
    val page: Int,
    val hasMore: Boolean,
)

/** LTX 内置目录资源条目。 */
data class FlashLtxResource(
    val link: String,
    val type: String = "",
    val sizeBytes: Long = 0L,
) {
    val isPlayable: Boolean
        get() {
            val lower = link.lowercase()
            return lower.startsWith("magnet:") || lower.startsWith("ed2k:")
        }

    val typeLabel: String
        get() {
            val lower = (if (isPlayable) (if (link.lowercase().startsWith("magnet:")) "magnet" else "ed2k") else type)
                .trim()
                .lowercase()
            return when {
                lower.contains("magnet") -> "磁力"
                lower.contains("ed2k") -> "ed2k"
                type.isBlank() -> "链接"
                else -> type
            }
        }

    val displaySize: String get() = formatBytes(effectiveSize)

    val effectiveSize: Long
        get() {
            if (sizeBytes > 0L) return sizeBytes
            val lower = link.lowercase()
            if (lower.startsWith("ed2k://")) {
                val parts = link.split('|')
                if (parts.size > 4) parts[3].trim().toLongOrNull()?.let { return it }
            }
            if (lower.startsWith("magnet:?")) {
                for (pair in link.drop(8).split('&')) {
                    val kv = pair.split('=', limit = 2)
                    if (kv.size == 2 && kv[0].lowercase() == "xl") {
                        kv[1].toLongOrNull()?.let { return it }
                    }
                }
            }
            return 0L
        }
}

/** LTX 搜索结果条目（等价 MOM 0.12.1 LTXItem 的只读展示字段）。 */
data class FlashLtxSearchItem(
    val code: String,
    val title: String,
    val titleZh: String,
    val actors: List<String>,
    val date: String,
    val maker: String,
    val coverUrl: String,
    val pageUrl: String,
    val score: Double,
    val sizeBytes: Long,
    val genres: List<String>,
    val resources: List<FlashLtxResource>,
) {
    val displayTitle: String
        get() = titleZh.trim().ifEmpty { title.trim().ifEmpty { code } }

    val allResources: List<FlashLtxResource>
        get() = resources.filter { it.isPlayable }

    val displaySize: String get() = formatBytes(sizeBytes)
}

private fun formatBytes(bytes: Long): String {
    if (bytes <= 0L) return ""
    val units = arrayOf("B", "KB", "MB", "GB", "TB")
    var value = bytes.toDouble()
    var unit = 0
    while (value >= 1024.0 && unit < units.lastIndex) {
        value /= 1024.0
        unit++
    }
    return if (unit == 0) "${bytes} B" else String.format(java.util.Locale.US, "%.1f %s", value, units[unit])
}