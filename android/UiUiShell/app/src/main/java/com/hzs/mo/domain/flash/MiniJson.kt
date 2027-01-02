package com.hzs.mo.domain.flash

/**
 * 极简 JSON 解析器：只服务于 domain 层的纯 Kotlin 解析（快闪元数据 / 识图结果），
 * 不依赖 Android 的 org.json，保证 JVM 单测可直接运行。
 *
 * 支持：对象、数组、字符串（含 \" \\ \/ \b \f \n \r \t \uXXXX）、数字、true/false/null。
 * 解析失败抛 [IllegalArgumentException]，由调用方 runCatching 兜底。
 */
internal object MiniJson {

    fun parseOrNull(text: String): Any? = try {
        Parser(text).parseDocument()
    } catch (_: RuntimeException) {
        null
    }

    private class Parser(private val source: String) {
        private var index = 0

        fun parseDocument(): Any? {
            val value = parseValue()
            skipWhitespace()
            require(index == source.length) { "trailing characters at $index" }
            return value
        }

        private fun parseValue(): Any? {
            skipWhitespace()
            require(index < source.length) { "unexpected end of input" }
            return when (val ch = source[index]) {
                '{' -> parseObject()
                '[' -> parseArray()
                '"' -> parseString()
                't' -> parseLiteral("true", true)
                'f' -> parseLiteral("false", false)
                'n' -> parseLiteral("null", null)
                else -> {
                    require(ch == '-' || ch.isDigit()) { "unexpected character $ch at $index" }
                    parseNumber()
                }
            }
        }

        private fun parseLiteral(literal: String, value: Any?): Any? {
            require(source.startsWith(literal, index)) { "invalid literal at $index" }
            index += literal.length
            return value
        }

        private fun parseObject(): Map<String, Any?> {
            expect('{')
            val result = LinkedHashMap<String, Any?>()
            skipWhitespace()
            if (peek() == '}') {
                index += 1
                return result
            }
            while (true) {
                skipWhitespace()
                val key = parseString()
                skipWhitespace()
                expect(':')
                result[key] = parseValue()
                skipWhitespace()
                when (val ch = peek()) {
                    ',' -> index += 1
                    '}' -> {
                        index += 1
                        return result
                    }
                    else -> throw IllegalArgumentException("expected , or } at $index (got $ch)")
                }
            }
        }

        private fun parseArray(): List<Any?> {
            expect('[')
            val result = ArrayList<Any?>()
            skipWhitespace()
            if (peek() == ']') {
                index += 1
                return result
            }
            while (true) {
                result.add(parseValue())
                skipWhitespace()
                when (val ch = peek()) {
                    ',' -> index += 1
                    ']' -> {
                        index += 1
                        return result
                    }
                    else -> throw IllegalArgumentException("expected , or ] at $index (got $ch)")
                }
            }
        }

        private fun parseString(): String {
            expect('"')
            val builder = StringBuilder()
            while (index < source.length) {
                val ch = source[index++]
                when (ch) {
                    '"' -> return builder.toString()
                    '\\' -> {
                        require(index < source.length) { "bad escape" }
                        when (val esc = source[index++]) {
                            '"' -> builder.append('"')
                            '\\' -> builder.append('\\')
                            '/' -> builder.append('/')
                            'b' -> builder.append('\b')
                            'f' -> builder.append('\u000C')
                            'n' -> builder.append('\n')
                            'r' -> builder.append('\r')
                            't' -> builder.append('\t')
                            'u' -> {
                                require(index + 4 <= source.length) { "bad unicode escape" }
                                val hex = source.substring(index, index + 4)
                                builder.append(hex.toInt(16).toChar())
                                index += 4
                            }
                            else -> throw IllegalArgumentException("bad escape \\$esc")
                        }
                    }
                    else -> builder.append(ch)
                }
            }
            throw IllegalArgumentException("unterminated string")
        }

        private fun parseNumber(): Number {
            val start = index
            if (peek() == '-') {
                index += 1
            }
            while (index < source.length && source[index].isDigit()) {
                index += 1
            }
            var isFloat = false
            if (index < source.length && source[index] == '.') {
                isFloat = true
                index += 1
                while (index < source.length && source[index].isDigit()) {
                    index += 1
                }
            }
            if (index < source.length && (source[index] == 'e' || source[index] == 'E')) {
                isFloat = true
                index += 1
                if (index < source.length && (source[index] == '+' || source[index] == '-')) {
                    index += 1
                }
                while (index < source.length && source[index].isDigit()) {
                    index += 1
                }
            }
            val token = source.substring(start, index)
            return if (isFloat) token.toDouble() else token.toLong()
        }

        private fun expect(expected: Char) {
            require(peek() == expected) { "expected $expected at $index" }
            index += 1
        }

        private fun peek(): Char {
            require(index < source.length) { "unexpected end of input" }
            return source[index]
        }

        private fun skipWhitespace() {
            while (index < source.length) {
                when (source[index]) {
                    ' ', '\n', '\r', '\t' -> index += 1
                    else -> return
                }
            }
        }
    }
}