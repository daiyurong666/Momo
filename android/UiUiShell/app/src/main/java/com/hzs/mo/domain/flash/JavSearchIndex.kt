package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashJavSearchItem
import com.hzs.mo.domain.model.FlashJavSearchPage
import java.text.Normalizer
import java.util.Locale

/**
 * JavRanking 全站搜索索引解析（等价 MOM 0.12.1 JavHTMLParser.searchJavRankingIndex）：
 *  - 命中规则：番号完全匹配(3) > 番号包含(2) > 标题/女优/片商/导演命中(1)；
 *  - 排序：命中层级降序 → 分数降序 → 索引原始顺序；
 *  - 去重：番号（大写）与 id 双重去重；分页默认每页 20 条；
 *  - 封面：数字 1 / 空值 / 非 URL 时回退 static CDN 的 id 路径。
 *
 * 第四十六轮性能改造：整份索引只解析一次并缓存为紧凑记录；同一查询词的分页结果复用同一份
 * 已排序/去重列表，翻页（加载更多）不再重新扫描整份 22MB JSON，也不再构造全部命中对象。
 */
object JavSearchIndex {

    val INDEX_URL = "https://javranking.cc/zh-hans/search-index.json"

    private data class ActorRaw(
        val slug: String,
        val name: String,
        val normalizedName: String,
        val female: Boolean,
    )

    private data class Entity(
        val kind: String,
        val name: String,
        val normalizedName: String,
        val slug: String,
        val normalizedAliases: List<String>,
    )

    private data class VideoRecord(
        val identifier: String,
        val code: String,
        val title: String,
        val scoreText: String,
        val score: Double,
        val coverUrl: String,
        val date: String,
        val actorSlugs: List<String>,
        val actorNormalizedNames: List<String>,
        val femaleActors: List<String>,
        val makerIndex: Int?,
        val directorIndices: List<Int>,
        val order: Int,
        val normalizedCode: String,
        val normalizedTitle: String,
    )

    private data class ParsedIndex(
        val token: Long,
        val entities: List<Entity>,
        val makerNames: Map<Int, String>,
        val videos: List<VideoRecord>,
    )

    private data class EntityMatches(
        val matchedActors: Set<String>,
        val matchedMakers: Set<Int>,
        val matchedDirectors: Set<Int>,
    )

    private data class Hit(
        val tier: Int,
        val score: Double,
        val order: Int,
        val item: FlashJavSearchItem,
    )

    private data class QueryKey(val indexToken: Long, val normalizedQuery: String, val pageSize: Int)
    private var indexTokenCounter = 0L

    // 单槽解析缓存：仓库层长期持有同一份 memoryIndex 字符串引用，命中时直接复用解析树。
    @Volatile
    private var cachedSource: String? = null

    @Volatile
    private var cachedParsed: ParsedIndex? = null

    // 只缓存最近 8 个查询词的完整有序去重结果；翻页/加载更多直接切片，不重扫索引。
    private val queryCache = object : LinkedHashMap<QueryKey, List<FlashJavSearchItem>>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<QueryKey, List<FlashJavSearchItem>>?): Boolean =
            size > 8
    }

    fun normalizeSearchText(raw: String): String {
        val folded = Normalizer.normalize(raw, Normalizer.Form.NFKD).lowercase(Locale.ROOT)
        val builder = StringBuilder(folded.length)
        for (ch in folded) {
            if (ch.isWhitespace() || ch == '_' || ch == '-') continue
            builder.append(ch)
        }
        return builder.toString()
    }

    fun normalizeCode(raw: String): String = raw.trim().uppercase(Locale.ROOT)
        .replace('＿', '-')
        .replace('－', '-')

    fun search(indexJson: String, query: String, page: Int = 1, pageSize: Int = 20): FlashJavSearchPage {
        val normalizedQuery = normalizeSearchText(query)
        val safePage = maxOf(1, page)
        if (normalizedQuery.isEmpty()) return FlashJavSearchPage(emptyList(), safePage, false)
        val parsed = parsedIndex(indexJson) ?: return FlashJavSearchPage(emptyList(), safePage, false)
        val size = maxOf(1, pageSize)
        val unique = cachedUniqueHits(parsed, normalizedQuery, size)
        val start = (safePage - 1) * size
        if (start >= unique.size) return FlashJavSearchPage(emptyList(), safePage, false)
        val end = minOf(unique.size, start + size)
        return FlashJavSearchPage(unique.subList(start, end).toList(), safePage, end < unique.size)
    }

    private fun parsedIndex(indexJson: String): ParsedIndex? {
        val cached = cachedParsed
        if (cached != null && cachedSource === indexJson) return cached
        val fresh = try {
            parseIndex(indexJson)
        } catch (_: RuntimeException) {
            return null
        }
        cachedSource = indexJson
        cachedParsed = fresh
        return fresh
    }

    private fun cachedUniqueHits(parsed: ParsedIndex, normalizedQuery: String, pageSize: Int): List<FlashJavSearchItem> {
        val key = QueryKey(parsed.token, normalizedQuery, pageSize)
        synchronized(queryCache) {
            queryCache[key]?.let { return it }
        }
        val unique = computeUniqueHits(parsed, normalizedQuery, pageSize)
        synchronized(queryCache) {
            queryCache[key] = unique
        }
        return unique
    }

    private fun computeUniqueHits(parsed: ParsedIndex, normalizedQuery: String, pageSize: Int): List<FlashJavSearchItem> {
        val matches = matchEntities(parsed, normalizedQuery)
        val hits = ArrayList<Hit>()
        for (video in parsed.videos) {
            var tier = 0
            if (video.normalizedCode.isNotEmpty() && video.normalizedCode == normalizedQuery) {
                tier = 3
            } else if (video.normalizedCode.isNotEmpty() && video.normalizedCode.contains(normalizedQuery)) {
                tier = 2
            } else {
                var matched = video.normalizedTitle.contains(normalizedQuery)
                if (!matched) {
                    for (index in video.actorSlugs.indices) {
                        val actorMatched = video.actorSlugs[index] in matches.matchedActors ||
                            video.actorNormalizedNames.getOrNull(index)?.contains(normalizedQuery) == true
                        if (actorMatched) {
                            matched = true
                            break
                        }
                    }
                }
                if (!matched && video.makerIndex != null && video.makerIndex in matches.matchedMakers) matched = true
                if (!matched && video.directorIndices.any { it in matches.matchedDirectors }) matched = true
                if (matched) tier = 1
            }
            if (tier <= 0) continue
            val item = FlashJavSearchItem(
                identifier = video.identifier,
                code = video.code,
                title = video.title.ifEmpty { video.code },
                coverUrl = video.coverUrl,
                scoreText = video.scoreText,
                releaseDate = video.date,
                actors = video.femaleActors,
                synopsis = video.title,
                detailUrl = "https://javranking.cc/zh-hans/videos/${video.identifier}/",
                maker = video.makerIndex?.let { parsed.makerNames[it] }.orEmpty(),
            )
            hits.add(Hit(tier, video.score, video.order, item))
        }
        hits.sortWith(compareByDescending<Hit> { it.tier }.thenByDescending { it.score }.thenBy { it.order })
        val unique = ArrayList<FlashJavSearchItem>(minOf(hits.size, pageSize * 4))
        val seenCodes = HashSet<String>()
        val seenIds = HashSet<String>()
        for (hit in hits) {
            val codeKey = hit.item.code.uppercase(Locale.ROOT)
            if (codeKey.isNotEmpty() && !seenCodes.add(codeKey)) continue
            if (!seenIds.add(hit.item.id)) continue
            unique.add(hit.item)
        }
        return unique
    }

    private fun matchEntities(parsed: ParsedIndex, normalizedQuery: String): EntityMatches {
        val actors = HashSet<String>()
        val makers = HashSet<Int>()
        val directors = HashSet<Int>()
        for (index in parsed.entities.indices) {
            val entity = parsed.entities[index]
            val hit = entity.normalizedName.contains(normalizedQuery) ||
                entity.normalizedAliases.any { it.contains(normalizedQuery) }
            if (!hit) continue
            when (entity.kind) {
                "maker" -> makers.add(index)
                "director" -> directors.add(index)
                "actor" -> if (entity.slug.isNotEmpty()) actors.add(entity.slug)
            }
        }
        return EntityMatches(actors, makers, directors)
    }

    private fun parseIndex(json: String): ParsedIndex {
        val cols = LinkedHashMap<String, Int>()
        val entities = ArrayList<Entity>()
        val makerNames = HashMap<Int, String>()
        val actorSlugs = ArrayList<String>()
        val actorNormalizedNames = ArrayList<String>()
        val femaleActors = ArrayList<String>()
        var order = 0
        var videos: MutableList<VideoRecord>? = null
        val reader = JsonStreamReader(json)
        reader.skipWhitespace()
        reader.expect('{')
        if (reader.peek() != '}') {
            while (true) {
                val key = reader.readString()
                reader.expect(':')
                when (key) {
                    "cols" -> reader.readStringList().forEachIndexed { i, name -> cols[name] = i }
                    "entities" -> {
                        val parsedEntities = parseEntities(reader)
                        entities.addAll(parsedEntities)
                        for (entityIndex in entities.indices) {
                            val entity = entities[entityIndex]
                            if (entity.kind == "maker" && entity.name.isNotBlank()) {
                                makerNames[entityIndex] = entity.name
                            }
                        }
                    }
                    "videos" -> {
                        val records = ArrayList<VideoRecord>()
                        parseVideos(reader, cols) { identifier, code, title, scoreText, score, coverRaw, date, actorsRaw, makerIndex, directorIndices, rowOrder ->
                            val normalizedCode = normalizeSearchText(code)
                            val normalizedTitle = normalizeSearchText(title)
                            actorSlugs.clear()
                            actorNormalizedNames.clear()
                            femaleActors.clear()
                            for (actor in actorsRaw) {
                                actorSlugs.add(actor.slug)
                                actorNormalizedNames.add(actor.normalizedName)
                                if (!actor.female) continue
                                if (actor.name.isNotEmpty() && !femaleActors.contains(actor.name)) {
                                    femaleActors.add(actor.name)
                                }
                            }
                            records.add(
                                VideoRecord(
                                    identifier = identifier,
                                    code = code,
                                    title = title,
                                    scoreText = scoreText,
                                    score = score,
                                    coverUrl = resolveCover(identifier, coverRaw),
                                    date = date,
                                    actorSlugs = actorSlugs.toList(),
                                    actorNormalizedNames = actorNormalizedNames.toList(),
                                    femaleActors = femaleActors.toList(),
                                    makerIndex = makerIndex,
                                    directorIndices = directorIndices,
                                    order = rowOrder,
                                    normalizedCode = normalizedCode,
                                    normalizedTitle = normalizedTitle,
                                )
                            )
                        }
                        videos = records
                    }
                    else -> reader.skipValue()
                }
                when (reader.consume()) {
                    ',' -> continue
                    '}' -> break
                    else -> throw IllegalArgumentException("bad top-level separator")
                }
            }
        } else {
            reader.consume()
        }
        val token = synchronized(this) { ++indexTokenCounter }
        return ParsedIndex(token, entities, makerNames, videos ?: emptyList())
    }

    private fun parseEntities(reader: JsonStreamReader): List<Entity> {
        val result = ArrayList<Entity>()
        reader.expect('[')
        if (reader.peek() == ']') {
            reader.consume()
            return result
        }
        while (true) {
            val entity = parseEntity(reader)
            result.add(
                Entity(
                    kind = entity.kind,
                    name = entity.name,
                    normalizedName = normalizeSearchText(entity.name),
                    slug = entity.slug,
                    normalizedAliases = entity.aliases.map { normalizeSearchText(it) },
                )
            )
            when (reader.consume()) {
                ',' -> continue
                ']' -> break
                else -> throw IllegalArgumentException("bad entities separator")
            }
        }
        return result
    }

    private data class EntityRaw(val kind: String, val name: String, val slug: String, val aliases: List<String>)

    private fun parseEntity(reader: JsonStreamReader): EntityRaw {
        reader.expect('{')
        var kind = ""
        var name = ""
        var slug = ""
        var aliases = emptyList<String>()
        if (reader.peek() == '}') {
            reader.consume()
            return EntityRaw(kind, name, slug, aliases)
        }
        while (true) {
            val key = reader.readString()
            reader.expect(':')
            when (key) {
                "kind" -> kind = JsonStreamReader.flexibleString(reader.readScalar())
                "name" -> name = JsonStreamReader.flexibleString(reader.readScalar())
                "slug" -> slug = JsonStreamReader.flexibleString(reader.readScalar())
                "aliases" -> aliases = reader.readStringList()
                else -> reader.skipValue()
            }
            when (reader.consume()) {
                ',' -> continue
                '}' -> break
                else -> throw IllegalArgumentException("bad entity separator")
            }
        }
        return EntityRaw(kind, name, slug, aliases)
    }

    private fun parseVideos(
        reader: JsonStreamReader,
        cols: Map<String, Int>,
        onRow: (
            identifier: String,
            code: String,
            title: String,
            scoreText: String,
            score: Double,
            coverRaw: Any?,
            date: String,
            actorsRaw: List<ActorRaw>,
            makerIndex: Int?,
            directorIndices: List<Int>,
            order: Int,
        ) -> Unit,
    ) {
        val columnByIndex = HashMap<Int, String>()
        for ((name, idx) in cols) {
            if (name in KNOWN_COLUMNS) {
                columnByIndex[idx] = name
            }
        }
        reader.expect('[')
        if (reader.peek() == ']') {
            reader.consume()
            return
        }
        var order = 0
        while (true) {
            reader.expect('[')
            var identifier = ""
            var code = ""
            var title = ""
            var scoreText = ""
            var score = 0.0
            var coverRaw: Any? = null
            var date = ""
            var actorsRaw = emptyList<ActorRaw>()
            var makerIndex: Int? = null
            var directorIndices = emptyList<Int>()
            var colIndex = 0
            if (reader.peek() != ']') {
                while (true) {
                    val column = columnByIndex[colIndex]
                    when (column) {
                        "id" -> identifier = JsonStreamReader.flexibleString(reader.readScalar())
                        "code" -> code = normalizeCode(JsonStreamReader.flexibleString(reader.readScalar()))
                        "title" -> title = JsonStreamReader.flexibleString(reader.readScalar())
                        "score" -> {
                            val raw = reader.readScalar()
                            score = JsonStreamReader.flexibleDouble(raw)
                            scoreText = JsonStreamReader.flexibleString(raw).trim()
                        }
                        "cover" -> coverRaw = reader.readScalar()
                        "date" -> date = JsonStreamReader.flexibleString(reader.readScalar())
                        "actors" -> actorsRaw = parseActors(reader)
                        "maker" -> makerIndex = JsonStreamReader.flexibleDouble(reader.readScalar()).toInt()
                        "directors" -> directorIndices = parseIntList(reader)
                        else -> reader.skipValue()
                    }
                    colIndex++
                    when (reader.consume()) {
                        ',' -> continue
                        ']' -> break
                        else -> throw IllegalArgumentException("bad row separator")
                    }
                }
            } else {
                reader.consume()
            }
            order++
            if (identifier.isNotEmpty()) {
                onRow(
                    identifier, code, title, scoreText, score, coverRaw, date,
                    actorsRaw, makerIndex, directorIndices, order,
                )
            }
            when (reader.consume()) {
                ',' -> continue
                ']' -> break
                else -> throw IllegalArgumentException("bad videos separator")
            }
        }
    }

    private fun resolveCover(identifier: String, raw: Any?): String {
        val value = JsonStreamReader.flexibleString(raw).trim()
        val numericFlag = (raw is Number && raw.toInt() == 1) || value == "1"
        val lower = value.lowercase(Locale.ROOT)
        return when {
            numericFlag || value.isEmpty() || !(lower.startsWith("http://") || lower.startsWith("https://") || value.startsWith("//")) ->
                "https://static.javranking.cc/video/cover/$identifier.webp"
            value.startsWith("//") -> "https:$value"
            else -> value
        }
    }

    private fun parseActors(reader: JsonStreamReader): List<ActorRaw> {
        reader.expect('[')
        val result = ArrayList<ActorRaw>()
        if (reader.peek() == ']') {
            reader.consume()
            return result
        }
        while (true) {
            when (reader.peek()) {
                '[' -> result.add(parseActorArray(reader))
                '{' -> result.add(parseActorObject(reader))
                else -> reader.skipValue()
            }
            when (reader.consume()) {
                ',' -> continue
                ']' -> return result
                else -> throw IllegalArgumentException("bad actors separator")
            }
        }
    }

    private fun parseActorArray(reader: JsonStreamReader): ActorRaw {
        reader.expect('[')
        val fields = ArrayList<Any?>()
        if (reader.peek() == ']') {
            reader.consume()
            return ActorRaw("", "", "", false)
        }
        while (true) {
            fields.add(reader.readScalar())
            when (reader.consume()) {
                ',' -> continue
                ']' -> break
                else -> throw IllegalArgumentException("bad actor array separator")
            }
        }
        val slug = JsonStreamReader.flexibleString(fields.getOrNull(0))
        val name = JsonStreamReader.flexibleString(fields.getOrNull(1))
        val female = fields.size > 2 && JsonStreamReader.flexibleDouble(fields[2]) == 1.0
        return ActorRaw(slug, name, normalizeSearchText(name), female)
    }

    private fun parseActorObject(reader: JsonStreamReader): ActorRaw {
        reader.expect('{')
        var slug = ""
        var name = ""
        var alias = ""
        var female = false
        if (reader.peek() == '}') {
            reader.consume()
            return ActorRaw("", "", "", false)
        }
        while (true) {
            val key = reader.readString()
            reader.expect(':')
            when (key) {
                "slug" -> slug = JsonStreamReader.flexibleString(reader.readScalar())
                "name" -> name = JsonStreamReader.flexibleString(reader.readScalar())
                "alias" -> alias = JsonStreamReader.flexibleString(reader.readScalar())
                "gender" -> {
                    val raw = reader.readScalar()
                    if (raw is String) {
                        female = raw.lowercase(Locale.ROOT) == "female" || raw == "1"
                    } else {
                        female = JsonStreamReader.flexibleDouble(raw) == 1.0
                    }
                }
                else -> reader.skipValue()
            }
            when (reader.consume()) {
                ',' -> continue
                '}' -> break
                else -> throw IllegalArgumentException("bad actor object separator")
            }
        }
        val displayName = name.ifEmpty { alias }
        return ActorRaw(slug, displayName, normalizeSearchText(displayName), female)
    }

    private fun parseIntList(reader: JsonStreamReader): List<Int> {
        reader.expect('[')
        val result = ArrayList<Int>()
        if (reader.peek() == ']') {
            reader.consume()
            return result
        }
        while (true) {
            result.add(JsonStreamReader.flexibleDouble(reader.readScalar()).toInt())
            when (reader.consume()) {
                ',' -> continue
                ']' -> return result
                else -> throw IllegalArgumentException("bad number list separator")
            }
        }
    }

    private val KNOWN_COLUMNS = setOf("id", "code", "title", "score", "cover", "date", "actors", "maker", "directors")
}
