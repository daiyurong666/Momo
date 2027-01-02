package com.hzs.mo.domain.model

import java.util.Locale
import kotlin.math.abs

/** 设置页展示用的纯函数格式化工具（JVM 单测可覆盖）。 */
object SettingsFormat {

    /**
     * UiUiShell 专用更新清单（GitHub 元数据通道）。
     * 不能指向仓库根目录的 MOMUpdate.json：那是 MOM iOS 的清单（如 0.12.0），会被三段式比较误判为比 0.4.3 更新。
     */
    const val UI_UI_SHELL_UPDATE_MANIFEST_URL =
        "https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json"

    /**
     * 内置更新清单镜像：手机直连（不配置代理）优先走这些镜像，主源 GitHub raw 作为兜底。
     * gh-proxy / ghproxy.net 适合国内直连；jsDelivr 作为备用 CDN（可能滞后，排在最后）。
     */
    val UI_UI_SHELL_UPDATE_MANIFEST_MIRRORS: List<String> = listOf(
        "https://gh-proxy.com/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://ghproxy.net/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json",
    )

    fun bytes(value: Long): String {
        val v = value.coerceAtLeast(0L)
        if (v < 1024L) return "$v B"
        val kb = v / 1024.0
        if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
        val mb = kb / 1024.0
        if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
        return String.format(Locale.US, "%.2f GB", mb / 1024.0)
    }

    /** 语义化版本比较：均要求三段式数字；非法输入返回 0（视为相等）。 */
    fun compareVersion(a: String, b: String): Int {
        val pa = a.split('.').mapNotNull { it.toIntOrNull() }.takeIf { it.size == 3 } ?: return 0
        val pb = b.split('.').mapNotNull { it.toIntOrNull() }.takeIf { it.size == 3 } ?: return 0
        for (i in 0..2) {
            if (pa[i] != pb[i]) return pa[i].compareTo(pb[i])
        }
        return 0
    }

    fun parsePlaybackHoldSpeed(raw: String, fallback: Double): Double {
        val v = raw.toDoubleOrNull() ?: return fallback
        return listOf(0.0, 1.5, 2.0, 3.0).firstOrNull { abs(it - v) < 0.01 } ?: fallback
    }

    fun trafficRowsEncoded(rows: List<Pair<String, Long>>): String =
        rows.joinToString(";") { "${it.first}\t${it.second}" }

    fun trafficRowsDecoded(raw: String): List<Pair<String, Long>> =
        raw.split(';').mapNotNull { row ->
            val tab = row.indexOf('\t')
            if (tab <= 0) return@mapNotNull null
            val bytes = row.substring(tab + 1).toLongOrNull() ?: return@mapNotNull null
            row.substring(0, tab) to bytes
        }

    fun notesNumbered(raw: String): String {
        val lines = raw.replace("\r", "").split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        return lines.mapIndexed { index, line ->
            if (Regex("^\\d+[.、]\\s*").containsMatchIn(line)) line else "${index + 1}. $line"
        }.joinToString(";")
    }
}