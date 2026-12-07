package io.mamahuhu.ion.data

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import org.json.JSONObject

/** Reject ambiguous JSON before org.json's permissive parser sees untrusted bytes. */
object JsonInput {
    fun read(bytes: ByteArray, maximum: Int = 32 * 1024 * 1024): JSONObject {
        require(bytes.size <= maximum) { "数据文件超出大小限制" }
        val source =
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        Parser(source).validate()
        return JSONObject(source)
    }

    private class Parser(val text: String) {
        private var position = 0
        private var nodes = 0

        fun validate() {
            space()
            require(text.getOrNull(position) == '{')
            value(0)
            space()
            require(position == text.length)
        }

        private fun space() {
            while (text.getOrNull(position) in listOf(' ', '\t', '\r', '\n')) position++
        }

        private fun take(c: Char): Boolean {
            space()
            if (text.getOrNull(position) != c) return false
            position++
            return true
        }

        private fun value(depth: Int) {
            require(depth <= 64 && ++nodes <= 2_000_000)
            space()
            when (text.getOrNull(position)) {
                '{' -> {
                    position++
                    val keys = HashSet<String>()
                    if (!take('}')) {
                        do {
                            space()
                            val key = string()
                            require(keys.add(key)) { "JSON 存在重复字段" }
                            require(take(':'))
                            value(depth + 1)
                        } while (take(','))
                        require(take('}'))
                    }
                }
                '[' -> {
                    position++
                    if (!take(']')) {
                        do {
                            value(depth + 1)
                        } while (take(','))
                        require(take(']'))
                    }
                }
                '"' -> string()
                't' -> literal("true")
                'f' -> literal("false")
                'n' -> literal("null")
                else -> number()
            }
        }

        private fun literal(word: String) {
            require(text.startsWith(word, position))
            position += word.length
        }

        private fun number() {
            if (text.getOrNull(position) == '-') position++
            if (text.getOrNull(position) == '0') position++
            else {
                require(text.getOrNull(position) in '1'..'9')
                while (text.getOrNull(position) in '0'..'9') position++
            }
            if (text.getOrNull(position) == '.') {
                position++
                val start = position
                while (text.getOrNull(position) in '0'..'9') position++
                require(position > start)
            }
            if (text.getOrNull(position) in listOf('e', 'E')) {
                position++
                if (text.getOrNull(position) in listOf('+', '-')) position++
                val start = position
                while (text.getOrNull(position) in '0'..'9') position++
                require(position > start)
            }
        }

        private fun string(): String {
            require(text.getOrNull(position++) == '"')
            val out = StringBuilder()
            while (true) {
                val c = text.getOrNull(position++) ?: error("JSON 字符串不完整")
                if (c == '"') break
                require(c >= ' ')
                if (c != '\\') out.append(c)
                else {
                    when (val escaped = text.getOrNull(position++)) {
                        '"',
                        '\\',
                        '/' -> out.append(escaped)
                        'b' -> out.append('\b')
                        'f' -> out.append('\u000c')
                        'n' -> out.append('\n')
                        'r' -> out.append('\r')
                        't' -> out.append('\t')
                        'u' -> {
                            require(position + 4 <= text.length)
                            val hex = text.substring(position, position + 4)
                            require(hex.all { it.isDigit() || it in 'a'..'f' || it in 'A'..'F' })
                            out.append(hex.toInt(16).toChar())
                            position += 4
                        }
                        else -> error("JSON 转义无效")
                    }
                }
            }
            var i = 0
            while (i < out.length) {
                val c = out[i++]
                if (c.isHighSurrogate()) {
                    require(i < out.length && out[i++].isLowSurrogate())
                } else require(!c.isLowSurrogate())
            }
            return out.toString()
        }
    }
}
