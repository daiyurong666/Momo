package com.hzs.mo.domain.discover

import java.util.Locale

/**
 * ONE 分类派生（对齐 MOM 0.12.1 OneStore.categoryTitles / classifyPart / normalizedTag / matchesSelectedTag）。
 * 纯 Kotlin 无 Android 依赖，供 OneSource 与 JVM 单测共用：
 *  - 条目标签全部并入分类集合；
 *  - 标题强特征、标签计数兜底判定直播/欧美/日本/国产；
 *  - 去掉「全部」「抽奖」；
 *  - 固定六类（欧美 / 日本 / LTX破解 / 国产 / AI短剧 / 直播）按当前归档计数过滤，计数为 0 不展示。
 */
object OneCategoryTaxonomy {
    val requiredTitles: List<String> = listOf("欧美", "日本", "LTX破解", "国产", "AI短剧", "直播")

    enum class Part { Live, Us, Jp, Cn }

    private val usTitle = Regex(
        "p站|onlyfans|fansly|faphouse|推特|pornhub|blacked|brazzers|vixen|tushy",
        RegexOption.IGNORE_CASE,
    )
    private val cnTitle = Regex(
        "ai短剧|短剧|探花|门事件|微密圈|抖音|快手|91|抖阴|杏吧|麻豆|天美|糖心|精东|国语|华语|国产精品",
        RegexOption.IGNORE_CASE,
    )
    private val jpKana = Regex("[\\u3040-\\u30ff]")
    private val jpCode = Regex("\\b[a-z]{2,5}[-_]\\d{2,5}\\b", RegexOption.IGNORE_CASE)

    private val usTags = setOf(
        "欧美", "美国", "英国", "德国", "法国", "俄罗斯", "乌克兰", "巴西", "拉美", "拉丁", "加拿大",
        "澳洲", "印度", "泰国", "越南", "菲律宾", "印尼", "马来西亚", "阿拉伯", "异域", "土耳其",
        "以色列", "韩国", "黑人", "金发", "白人", "外国",
    )
    private val cnTags = setOf("国产", "国语", "华语", "国产精品", "港台", "台湾", "香港", "新加坡")
    private val jpTags = setOf("日本", "日系", "日韩", "日本无码", "日本精品")

    fun normalizedTag(value: String): String =
        value.trim().trim { it <= ' ' || it == '\u3000' }.lowercase(Locale.ROOT)

    /** 对齐 Swift classifyPart：标题强特征优先，其次标签计数，最后默认国产。 */
    fun classifyPart(title: String, tags: List<String>): Part {
        val lower = title.lowercase(Locale.ROOT)
        if (lower.contains("[one直播") || lower.contains("one直播")) return Part.Live
        if (usTitle.containsMatchIn(lower)) return Part.Us
        if (cnTitle.containsMatchIn(lower)) return Part.Cn
        if (jpKana.containsMatchIn(lower)) return Part.Jp
        if (jpCode.containsMatchIn(lower)) return Part.Jp
        var us = 0
        var cn = 0
        var jp = 0
        for (raw in tags) {
            val tag = raw.trim()
            when {
                usTags.contains(tag) -> us += 1
                cnTags.contains(tag) -> cn += 1
                jpTags.contains(tag) -> jp += 1
            }
        }
        if (us > 0 && us >= jp && us >= cn) return Part.Us
        if (jp > 0 && jp >= cn) return Part.Jp
        return Part.Cn
    }

    /** 对齐 Swift categoryTitles：全部标签 + 直播/地域兜底，去除「全部」「抽奖」。 */
    fun categoryTitles(title: String, tags: List<String>): Set<String> {
        val names = linkedSetOf<String>()
        for (raw in tags) {
            val value = raw.trim()
            if (value.isNotEmpty()) names.add(value)
        }
        when (classifyPart(title, tags)) {
            Part.Live -> names.add("直播")
            Part.Us -> names.add("欧美")
            Part.Jp -> names.add("日本")
            Part.Cn -> names.add("国产")
        }
        names.remove("全部")
        names.remove("抽奖")
        return names
    }

    fun matchesTag(item: DiscoverItem, tagLabel: String): Boolean {
        val target = normalizedTag(tagLabel)
        if (target.isEmpty()) return true
        return categoryTitles(item.title, item.tags).any { normalizedTag(it) == target }
    }

    /** 固定六类按当前归档计数生成展示项，计数为 0 不展示；保持 Swift 顺序。 */
    fun tagOptions(items: List<DiscoverItem>): List<OneTagOption> {
        val counts = HashMap<String, Int>()
        for (item in items) {
            for (title in categoryTitles(item.title, item.tags)) {
                val key = normalizedTag(title)
                if (key.isEmpty()) continue
                counts[key] = (counts[key] ?: 0) + 1
            }
        }
        val ordered = ArrayList<Pair<String, String>>()
        val seen = HashSet<String>()
        for (title in requiredTitles) {
            val key = normalizedTag(title)
            if (seen.add(key)) ordered.add(key to title)
        }
        val result = ArrayList<OneTagOption>()
        for ((key, title) in ordered) {
            val count = counts[key] ?: 0
            if (count > 0) result.add(OneTagOption(key = key, label = title, count = count))
        }
        return result
    }

    fun summary(items: List<DiscoverItem>): OneTagSummary = OneTagSummary(
        totalCount = items.size,
        options = tagOptions(items),
    )

    fun matchesZoneKeyword(item: DiscoverItem, keyword: String): Boolean {
        val needle = keyword.trim().lowercase(Locale.ROOT)
        if (needle.isEmpty()) return false
        val fields = listOf(
            item.title,
            item.description,
            item.subtitle,
            item.tags.joinToString(" "),
            item.badge,
        )
        return fields.any { it.lowercase(Locale.ROOT).contains(needle) }
    }
}
