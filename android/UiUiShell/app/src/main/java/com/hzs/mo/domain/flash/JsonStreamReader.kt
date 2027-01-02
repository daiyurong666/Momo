package com.hzs.mo.domain.flash

/**
 * 纯 Kotlin 流式 JSON 读取器（JVM 单测可运行）：
 * 用于 20MB+ 的 JavRanking 全站索引与 7MB 的 LTX 内置目录，只读取需要的字段并跳过其余内容，
 * 避免把整份索引一次性构造成对象树导致内存峰值过高。
 */
internal class JsonStreamReader(private val source: String) {
    var index: Int = 0
        private set

    fun skipWhitespace() {
        while (index < source.length) {
            when (source[index]) {
                ' ', '\n', '\r', '\t' -> index++
                else -> return
            }
        }
    }

    fun peek(): Char {
        skipWhitespace()
        require(index < source.length) { "unexpected end of JSON at $index" }
        return source[index]
    }

    fun consume(): Char {
        val ch = peek()
        index++
        return ch
    }

    fun expect(expected: Char) {
        val actual = consume()
        require(actual == expected) { "expected '$expected' at ${index - 1}, got '$actual'" }
    }

    fun readString(): String {
        skipWhitespace()
        expect('"')
        val builder = StringBuilder()
        while (index < source.length) {
            val ch = source[index++]
            when (ch) {
                '"' -> return builder.toString()
                '\\' -> {
                    require(index < source.length) { "bad escape at $index" }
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
                            builder.append(source.substring(index, index + 4).toInt(16).toChar())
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

    fun readScalar(): Any? {
        skipWhitespace()
        require(index < source.length) { "unexpected end of JSON" }
        return when (val ch = source[index]) {
            '"' -> readString()
            't' -> readLiteral("true", true)
            'f' -> readLiteral("false", false)
            'n' -> readLiteral("null", null)
            else -> {
                require(ch == '-' || ch.isDigit()) { "unexpected char '$ch' at $index" }
                readNumber()
            }
        }
    }

    fun readStringList(): List<String> {
        expect('[')
        val result = ArrayList<String>()
        skipWhitespace()
        if (peek() == ']') {
            index++
            return result
        }
        while (true) {
            result.add(flexibleString(readScalar()))
            skipWhitespace()
            when (consume()) {
                ',' -> continue
                ']' -> return result
                else -> throw IllegalArgumentException("expected , or ] at $index")
            }
        }
    }

    fun skipValue() {
        when (peek()) {
            '"' -> readString()
            '{' -> {
                consume()
                skipWhitespace()
                if (peek() == '}') {
                    index++
                    return
                }
                while (true) {
                    readString()
                    expect(':')
                    skipValue()
                    skipWhitespace()
                    when (consume()) {
                        ',' -> continue
                        '}' -> return
                        else -> throw IllegalArgumentException("expected , or } at $index")
                    }
                }
            }
            '[' -> {
                consume()
                skipWhitespace()
                if (peek() == ']') {
                    index++
                    return
                }
                while (true) {
                    skipValue()
                    skipWhitespace()
                    when (consume()) {
                        ',' -> continue
                        ']' -> return
                        else -> throw IllegalArgumentException("expected , or ] at $index")
                    }
                }
            }
            else -> readScalar()
        }
    }

    private fun readLiteral(literal: String, value: Any?): Any? {
        require(source.startsWith(literal, index)) { "invalid literal at $index" }
        index += literal.length
        return value
    }

    private fun readNumber(): Number {
        val start = index
        if (source[index] == '-') index++
        while (index < source.length && source[index].isDigit()) index++
        var isFloat = false
        if (index < source.length && source[index] == '.') {
            isFloat = true
            index++
            while (index < source.length && source[index].isDigit()) index++
        }
        if (index < source.length && (source[index] == 'e' || source[index] == 'E')) {
            isFloat = true
            index++
            if (index < source.length && (source[index] == '+' || source[index] == '-')) index++
            while (index < source.length && source[index].isDigit()) index++
        }
        val token = source.substring(start, index)
        return if (isFloat) token.toDouble() else (token.toLongOrNull() ?: token.toDouble())
    }

    companion object {
        fun flexibleString(value: Any?): String = when (value) {
            null -> ""
            is String -> value
            is Number -> if (value.toDouble() % 1.0 == 0.0) value.toLong().toString() else value.toString()
            else -> value.toString()
        }

        fun flexibleDouble(value: Any?): Double = when (value) {
            is Number -> value.toDouble()
            is String -> value.trim().toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
    }
}