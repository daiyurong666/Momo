package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashLtxResource
import com.hzs.mo.domain.model.FlashLtxSearchItem
import java.util.Locale

/**
 * LTX 内置目录解析与离线检索（等价 MOM 0.12.1 LTXCatalogStore.search / LTXModels 的展示字段）：
 *  - 目录 JSON `items` 数组按原顺序读取；
 *  - 查询按空白分词，所有词都出现在 code/title/title_zh/maker/actors/genres 拼接文本中才算命中；
 *  - 最多返回 limit（默认 200）条；
 *  - nowprinting / noimage / placeholder 视为无效封面，并按 DMM 规则回退候选封面。
 */
object LtxCatalog {

    private val SERIES_ONE = setOf(
        "AEGE", "AKDL", "DANDY", "DLDSS", "DRPT", "DVDES", "FNS", "FSDSS", "FSET", "FTAV", "HAWA", "HBAD",
        "HNAMH", "IENF", "INDI", "KIRE", "MSFH", "MTALL", "NAMH", "NAMHVR", "NHDTA", "NHDTB", "NHDTC",
        "NOSKN", "PFT", "PIH", "RCTD", "SDAB", "SDAM", "SDDE", "SDEN", "SDJS", "SDMT", "SDMU", "SDNM",
        "SDSI", "SGKI", "STAR", "STARS", "START", "SUN", "SVDVD", "SVFLA", "SVMGM", "SVVRT", "SW", "SYBI",
    )
    private val SERIES_118 = setOf(
        "ABP", "ABS", "BGN", "CHN", "DOCP", "EDD", "EIKR", "EVO", "FRD", "GNAB", "INU", "JBS", "JOB",
        "MAS", "MEK", "PXH", "SGA", "SRS", "TEM", "WAT", "YRZ",
    )
    private val CODE_PATTERN = Regex("^([A-Za-z0-9]+)-?(\\d+)$")

    fun isPlaceholderCover(raw: String): Boolean {
        val lower = raw.trim().lowercase(Locale.ROOT)
        return lower.contains("nowprinting") || lower.contains("noimage") || lower.contains("placeholder")
    }

    fun dmmCandidates(code: String): List<String> {
        val normalized = code.trim()
        val match = CODE_PATTERN.matchEntire(normalized) ?: return emptyList()
        val prefix = match.groupValues[1].uppercase(Locale.ROOT)
        val number = match.groupValues[2]
        val padded = number.padStart(5, '0')
        val lower = prefix.lowercase(Locale.ROOT) + padded
        val ids = when (prefix) {
            in SERIES_ONE -> listOf("1$lower")
            in SERIES_118 -> listOf("118$lower")
            else -> listOf(lower, "1$lower", "118$lower")
        }
        return ids.map { "https://pics.dmm.co.jp/digital/video/$it/${it}pl.jpg" }
    }

    fun resolvedCover(raw: String, code: String): String {
        val trimmed = raw.trim()
        if (trimmed.isNotEmpty() && !isPlaceholderCover(trimmed)) return trimmed
        val fallback = dmmCandidates(code).firstOrNull().orEmpty()
        return if (isPlaceholderCover(fallback)) "" else fallback
    }

    fun parse(catalogJson: String): List<FlashLtxSearchItem> {
        val reader = JsonStreamReader(catalogJson)
        val result = ArrayList<FlashLtxSearchItem>(10000)
        reader.skipWhitespace()
        reader.expect('{')
        if (reader.peek() == '}') {
            reader.consume()
            return result
        }
        while (true) {
            val key = reader.readString()
            reader.expect(':')
            if (key == "items") {
                parseItems(reader, result)
            } else {
                reader.skipValue()
            }
            when (reader.consume()) {
                ',' -> continue
                '}' -> break
                else -> throw IllegalArgumentException("bad LTX catalog separator")
            }
        }
        return result
    }

    private fun parseItems(reader: JsonStreamReader, output: MutableList<FlashLtxSearchItem>) {
        reader.expect('[')
        if (reader.peek() == ']') {
            reader.consume()
            return
        }
        while (true) {
            output.add(parseItem(reader))
            when (reader.consume()) {
                ',' -> continue
                ']' -> return
                else -> throw IllegalArgumentException("bad LTX items separator")
            }
        }
    }

    private fun parseItem(reader: JsonStreamReader): FlashLtxSearchItem {
        reader.expect('{')
        var code = ""
        var title = ""
        var titleZh = ""
        var actors = emptyList<String>()
        var date = ""
        var maker = ""
        var cover = ""
        var url = ""
        var score = 0.0
        var size = 0L
        var genres = emptyList<String>()
        var link = ""
        var linkType = ""
        var resources = emptyList<FlashLtxResource>()
        if (reader.peek() != '}') {
            while (true) {
                val key = reader.readString()
                reader.expect(':')
                when (key) {
                    "code" -> code = JsonStreamReader.flexibleString(reader.readScalar())
                    "title" -> title = JsonStreamReader.flexibleString(reader.readScalar())
                    "title_zh" -> titleZh = JsonStreamReader.flexibleString(reader.readScalar())
                    "actors" -> actors = reader.readStringList()
                    "date" -> date = JsonStreamReader.flexibleString(reader.readScalar())
                    "maker" -> maker = JsonStreamReader.flexibleString(reader.readScalar())
                    "cover" -> cover = JsonStreamReader.flexibleString(reader.readScalar())
                    "url" -> url = JsonStreamReader.flexibleString(reader.readScalar())
                    "score" -> score = JsonStreamReader.flexibleDouble(reader.readScalar())
                    "size" -> size = JsonStreamReader.flexibleDouble(reader.readScalar()).toLong()
                    "genres" -> genres = reader.readStringList()
                    "link" -> link = JsonStreamReader.flexibleString(reader.readScalar())
                    "linkType" -> linkType = JsonStreamReader.flexibleString(reader.readScalar())
                    "resources" -> resources = parseResources(reader)
                    else -> reader.skipValue()
                }
                when (reader.consume()) {
                    ',' -> continue
                    '}' -> break
                    else -> throw IllegalArgumentException("bad LTX item separator")
                }
            }
        } else {
            reader.consume()
        }
        val legacy = link.trim()
        val merged = ArrayList<FlashLtxResource>()
        merged.addAll(resources.filter { it.isPlayable })
        val legacyPlayable = legacy.lowercase(Locale.ROOT).let { it.startsWith("magnet:") || it.startsWith("ed2k:") }
        if (legacyPlayable && merged.none { it.link == legacy }) {
            merged.add(0, FlashLtxResource(legacy, linkType, if (size > 0) size else 0L))
        }
        return FlashLtxSearchItem(
            code = code,
            title = title,
            titleZh = titleZh,
            actors = actors.map { it.trim() }.filter { it.isNotEmpty() },
            date = date,
            maker = maker,
            coverUrl = resolvedCover(cover, code),
            pageUrl = url,
            score = score,
            sizeBytes = size,
            genres = genres,
            resources = merged,
        )
    }

    private fun parseResources(reader: JsonStreamReader): List<FlashLtxResource> {
        reader.expect('[')
        val result = ArrayList<FlashLtxResource>()
        if (reader.peek() == ']') {
            reader.consume()
            return result
        }
        while (true) {
            when (reader.peek()) {
                '{' -> {
                    val resource = parseResource(reader)
                    if (resource != null) result.add(resource)
                }
                else -> reader.skipValue()
            }
            when (reader.consume()) {
                ',' -> continue
                ']' -> return result
                else -> throw IllegalArgumentException("bad LTX resources separator")
            }
        }
    }

    private fun parseResource(reader: JsonStreamReader): FlashLtxResource? {
        reader.expect('{')
        var link = ""
        var type = ""
        var size = 0L
        if (reader.peek() != '}') {
            while (true) {
                val key = reader.readString()
                reader.expect(':')
                when (key) {
                    "link" -> link = JsonStreamReader.flexibleString(reader.readScalar()).trim()
                    "type" -> type = JsonStreamReader.flexibleString(reader.readScalar())
                    "size" -> size = JsonStreamReader.flexibleDouble(reader.readScalar()).toLong()
                    else -> reader.skipValue()
                }
                when (reader.consume()) {
                    ',' -> continue
                    '}' -> break
                    else -> throw IllegalArgumentException("bad LTX resource separator")
                }
            }
        } else {
            reader.consume()
        }
        return if (link.isEmpty()) null else FlashLtxResource(link, type, size)
    }

    fun search(items: List<FlashLtxSearchItem>, query: String, limit: Int = 200): List<FlashLtxSearchItem> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()
        val tokens = trimmed.lowercase(Locale.ROOT).split(Regex("\\s+")).filter { it.isNotEmpty() }
        val result = ArrayList<FlashLtxSearchItem>(minOf(limit, 200))
        for (item in items) {
            val haystack = buildString {
                append(item.code).append(' ')
                append(item.title).append(' ')
                append(item.titleZh).append(' ')
                append(item.maker).append(' ')
                for (actor in item.actors) append(actor).append(' ')
                for (genre in item.genres) append(genre).append(' ')
            }.lowercase(Locale.ROOT)
            if (tokens.all { haystack.contains(it) }) {
                result.add(item)
                if (result.size >= limit) break
            }
        }
        return result
    }
}