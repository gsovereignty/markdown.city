package city.markdown.core

/** JSON helpers. Escaping matches JSON.stringify / the Swift implementation in MarkdownCityCore. */
object Json {
    fun escape(s: String): String {
        val sb = StringBuilder(s.length + 2)
        sb.append('"')
        for (ch in s) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch.code < 0x20) sb.append(String.format("\\u%04x", ch.code)) else sb.append(ch)
            }
        }
        sb.append('"')
        return sb.toString()
    }

    fun stringArray(a: List<String>): String = a.joinToString(",", "[", "]") { escape(it) }

    fun tags(t: List<List<String>>): String = t.joinToString(",", "[", "]") { stringArray(it) }
}
