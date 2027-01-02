package com.hzs.mo.data.discover

import java.net.URI
import java.util.Locale

/** JAV 正片/封面共用过滤规则，与 iOS JavStreamFilter 保持同一组标记。 */
object JavStreamFilter {
    private val nonFeatureMarkers = listOf(
        "preview", "sample", "trailer", "teaser", "/demo", "_demo", "vast", "advert",
        "preroll", "preroll_card", "keepshare.cc", "pikpak", "magnet:", "ed2k://",
    )

    private val adHosts = listOf(
        "growcdnssedge", "greentrafsa", "youdianse", "ads.", "adservice", "doubleclick",
    )

    fun isAdOrPreview(url: String?, raw: String): Boolean {
        val text = raw.lowercase(Locale.ROOT)
        if (nonFeatureMarkers.any(text::contains)) return true
        val host = runCatching { url?.let(::URI)?.host?.lowercase(Locale.ROOT) }.getOrNull()
        return host != null && adHosts.any(host::contains)
    }

    fun isDirectMedia(url: String): Boolean {
        val uri = runCatching { URI(url) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return false
        val name = uri.path.orEmpty().substringAfterLast('/')
        val extension = if ('.' in name) name.substringAfterLast('.').lowercase(Locale.ROOT) else ""
        return extension == "m3u8" || extension == "mp4"
    }
}
