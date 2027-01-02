package com.hzs.mo.data.discover

/** 轻量 HTML 文本工具：实体解码、去标签、属性提取（不引入 Jsoup）。 */
object HtmlText {
    private val ENTITY = Regex("&(#x?[0-9a-fA-F]+|[a-zA-Z]+);")
    private val TAGS = Regex("<[^>]+>")
    private val SPACES = Regex("\\s+")

    fun decode(input: String): String {
        return ENTITY.replace(input) { match ->
            val token = match.groupValues[1]
            when {
                token.startsWith("#x", ignoreCase = true) ->
                    token.drop(2).toIntOrNull(16)?.let { codePoint(it) } ?: match.value
                token.startsWith("#") ->
                    token.drop(1).toIntOrNull()?.let { codePoint(it) } ?: match.value
                token.equals("amp", true) -> "&"
                token.equals("lt", true) -> "<"
                token.equals("gt", true) -> ">"
                token.equals("quot", true) -> "\""
                token.equals("apos", true) || token.equals("#39", true) -> "'"
                token.equals("nbsp", true) -> " "
                token.equals("hellip", true) -> "…"
                token.equals("mdash", true) -> "—"
                token.equals("ndash", true) -> "–"
                else -> match.value
            }
        }
    }

    private fun codePoint(value: Int): String =
        if (value in 0..0x10FFFF) String(Character.toChars(value)) else ""

    fun plain(fragment: String): String =
        decode(TAGS.replace(fragment, " ")).replace(SPACES, " ").trim()

    fun attr(tag: String, name: String): String {
        val match = Regex("""\b${Regex.escape(name)}\s*=\s*(?:"([^"]*)"|'([^']*)')""", RegexOption.IGNORE_CASE)
            .find(tag) ?: return ""
        return decode(match.groups[1]?.value ?: match.groups[2]?.value ?: "")
    }

    fun absolute(base: String, raw: String): String {
        val value = raw.trim()
        if (value.isEmpty()) return ""
        if (value.startsWith("http://") || value.startsWith("https://")) return value
        if (value.startsWith("//")) return "https:" + value
        val origin = Regex("^(https?://[^/]+)").find(base)?.value.orEmpty()
        return when {
            value.startsWith("/") -> origin + value
            else -> base.trimEnd('/') + "/" + value
        }
    }

    fun firstGroup(text: String, pattern: String, group: Int = 1): String =
        Regex(pattern, setOf(RegexOption.DOT_MATCHES_ALL, RegexOption.IGNORE_CASE))
            .find(text)?.let { match -> if (match.groups.size > group) match.groups[group]?.value else null }.orEmpty().trim()

    fun allGroups(text: String, pattern: String, group: Int = 1): List<String> =
        Regex(pattern, setOf(RegexOption.DOT_MATCHES_ALL, RegexOption.IGNORE_CASE))
            .findAll(text).mapNotNull { match -> if (match.groups.size > group) match.groups[group]?.value else null }.toList()
}