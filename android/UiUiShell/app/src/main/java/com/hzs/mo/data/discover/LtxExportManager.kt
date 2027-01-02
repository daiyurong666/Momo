package com.hzs.mo.data.discover

import com.hzs.mo.data.AtomicCacheWriter
import com.hzs.mo.domain.model.FlashLtxSearchItem
import java.io.File
import java.text.Collator
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * LTX 全站磁力 / ed2k 导出（等价 MOM 0.12.1 LTXExportFormat.swift + LTXExportManager 的落盘格式）：
 *  - UTF-8 TXT，文件名 `LTX全站磁力_ed2k_yyyyMMdd-HHmmss.txt`；
 *  - 头部输出导出时间、资源条目、含链接条目、唯一链接、女优分类、层级说明；
 *  - 按「女优名 → 番号 → 磁力 / ed2k 链接」分组，多女优条目在每个女优下重复列出，
 *    无女优归入「未标注女优」；
 *  - 只导出可播放链接（magnet: / ed2k:），同一番号内去重。
 *
 * 与 Swift 的差异：Swift 会批量调用加密 `/api/items/query` 补齐全站缺失链接（24 worker / 0.8s 串行节流）；
 * 当前 Android 导出使用本地合并目录（公开通道 + 过门后加密同步回写）里已有链接，缺失链接的条目不导出，
 * 并在结果摘要中显式说明，不伪造链接。
 */
object LtxExportFormatter {
    data class Stats(
        val itemCount: Int,
        val linkedItemCount: Int,
        val uniqueLinkCount: Int,
        val actressCount: Int,
        val missingLinkCount: Int,
    )

    data class ExportContent(
        val text: String,
        val stats: Stats,
    )

    fun build(items: List<FlashLtxSearchItem>, generatedAtMs: Long = System.currentTimeMillis()): ExportContent {
        val grouped = LinkedHashMap<String, LinkedHashMap<String, MutableList<String>>>()
        var linkedItemCount = 0
        var missingLinkCount = 0
        val uniqueLinks = LinkedHashSet<String>()

        for (item in items) {
            val links = ArrayList<String>()
            val seenForItem = HashSet<String>()
            for (resource in item.resources) {
                val link = resource.link.trim()
                if (link.isEmpty()) continue
                if (!isPlayableLink(link)) continue
                if (seenForItem.add(link)) links.add(link)
            }
            if (links.isEmpty()) {
                missingLinkCount += 1
                continue
            }
            linkedItemCount += 1
            uniqueLinks.addAll(links)

            val actresses = ArrayList<String>()
            val seenActors = HashSet<String>()
            for (raw in item.actors) {
                val name = raw.trim()
                if (name.isNotEmpty() && seenActors.add(name)) actresses.add(name)
            }
            if (actresses.isEmpty()) actresses.add("未标注女优")

            val code = item.code.trim()
            if (code.isEmpty()) continue
            for (actress in actresses) {
                val byCode = grouped.getOrPut(actress) { LinkedHashMap() }
                val existing = byCode.getOrPut(code) { ArrayList() }
                for (link in links) {
                    if (link !in existing) existing.add(link)
                }
            }
        }

        val collator = Collator.getInstance(Locale.SIMPLIFIED_CHINESE).apply {
            strength = Collator.SECONDARY
        }
        val actressNames = grouped.keys.sortedWith { lhs, rhs ->
            val result = collator.compare(lhs, rhs)
            when {
                result != 0 -> result
                else -> lhs.compareTo(rhs)
            }
        }

        val lines = ArrayList<String>()
        lines.add("LTX 全站磁力 / ed2k 链接导出")
        lines.add("导出时间：${formatDateTime(generatedAtMs)}")
        lines.add("资源条目：${items.size}")
        lines.add("含链接条目：$linkedItemCount")
        lines.add("唯一链接：${uniqueLinks.size}")
        lines.add("女优分类：${actressNames.size}")
        lines.add("层级：女优名 → 番号 → 磁力 / ed2k 链接")
        lines.add("=".repeat(52))
        lines.add("")

        if (actressNames.isEmpty()) {
            lines.add("（未获取到可导出的磁力 / ed2k 链接）")
            lines.add("")
        } else {
            for (actress in actressNames) {
                lines.add(actress)
                val byCode = grouped[actress].orEmpty()
                val codes = byCode.keys.sortedWith(::compareCodesNumeric)
                for (code in codes) {
                    lines.add("  $code")
                    for (link in byCode[code].orEmpty()) {
                        lines.add("    $link")
                    }
                }
                lines.add("")
            }
        }

        return ExportContent(
            text = lines.joinToString("\n") + "\n",
            stats = Stats(
                itemCount = items.size,
                linkedItemCount = linkedItemCount,
                uniqueLinkCount = uniqueLinks.size,
                actressCount = actressNames.size,
                missingLinkCount = missingLinkCount,
            ),
        )
    }

    fun fileName(atMs: Long = System.currentTimeMillis()): String {
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date(atMs))
        return "LTX全站磁力_ed2k_$stamp.txt"
    }

    private fun isPlayableLink(link: String): Boolean =
        link.startsWith("magnet:", ignoreCase = true) || link.startsWith("ed2k:", ignoreCase = true)

    private fun formatDateTime(atMs: Long): String {
        val formatter = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)
        formatter.timeZone = TimeZone.getDefault()
        return formatter.format(Date(atMs))
    }

    /** 对齐 Swift：番号比较忽略大小写并按数字段排序（例如 ABP-9 < ABP-10）。 */
    private fun compareCodesNumeric(lhs: String, rhs: String): Int {
        val a = lhs.lowercase(Locale.ROOT)
        val b = rhs.lowercase(Locale.ROOT)
        var i = 0
        var j = 0
        while (i < a.length && j < b.length) {
            val ca = a[i]
            val cb = b[j]
            if (ca.isDigit() && cb.isDigit()) {
                var ei = i
                while (ei < a.length && a[ei].isDigit()) ei += 1
                var ej = j
                while (ej < b.length && b[ej].isDigit()) ej += 1
                val na = a.substring(i, ei).trimStart('0').ifEmpty { "0" }
                val nb = b.substring(j, ej).trimStart('0').ifEmpty { "0" }
                val compared = if (na.length != nb.length) na.length.compareTo(nb.length) else na.compareTo(nb)
                if (compared != 0) return compared
                i = ei
                j = ej
            } else {
                if (ca != cb) return ca.compareTo(cb)
                i += 1
                j += 1
            }
        }
        val tail = (a.length - i).compareTo(b.length - j)
        return if (tail != 0) tail else lhs.compareTo(rhs)
    }
}

/** LTX 导出落盘器：统一写入 `mom/Downloads/`，不写系统相册。 */
object LtxExportManager {
    data class Result(
        val path: String,
        val fileName: String,
        val stats: LtxExportFormatter.Stats,
    )

    fun writeToDirectory(
        directory: File,
        items: List<FlashLtxSearchItem>,
        nowMs: Long = System.currentTimeMillis(),
    ): Result {
        val content = LtxExportFormatter.build(items, nowMs)
        if (content.stats.uniqueLinkCount <= 0) {
            throw IllegalStateException("当前目录中没有可导出的磁力 / ed2k 链接，请先完成过门并同步最新目录")
        }
        if (!directory.isDirectory && !directory.mkdirs()) {
            throw IllegalStateException("无法创建下载目录：${directory.absolutePath}")
        }
        val name = LtxExportFormatter.fileName(nowMs)
        val target = File(directory, name)
        AtomicCacheWriter.writeText(target, content.text)
        return Result(target.absolutePath, name, content.stats)
    }
}