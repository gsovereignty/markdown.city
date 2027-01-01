package city.markdown.core

/** Lossless Markdown source tokens for live-styled editing (mirrors web/src/core/model/sourceTokens.ts). */
enum class MarkdownSourceTokenKind { PLAIN, BOLD, ITALIC, CODE, MARK, CHECKBOX }

data class MarkdownSourceToken(val kind: MarkdownSourceTokenKind, val text: String)

data class MarkdownSourceLine(val headingLevel: Int?, val tokens: List<MarkdownSourceToken>)

object MarkdownSourceTokenizer {
    private val ESCAPABLE = "\\`*_{}[]()#+-.!".toSet()

    fun tokenize(source: String): List<MarkdownSourceLine> {
        val lines = source.split("\n")
        val out = ArrayList<MarkdownSourceLine>(lines.size)
        var fence: Pair<Char, Int>? = null

        for (line in lines) {
            val currentFence = fence
            if (currentFence != null) {
                val m = fenceMatch(line)
                if (m != null && m.first == currentFence.first && m.second >= currentFence.second && m.third.isBlank()) {
                    fence = null
                }
                out.add(MarkdownSourceLine(null, if (line.isEmpty()) emptyList() else listOf(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, line))))
                continue
            }
            val m = fenceMatch(line)
            if (m != null) {
                fence = Pair(m.first, m.second)
                out.add(MarkdownSourceLine(null, if (line.isEmpty()) emptyList() else listOf(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, line))))
                continue
            }
            val heading = headingMatch(line)
            if (heading != null) {
                val marker = line.substring(0, heading.second)
                val rest = line.substring(heading.second)
                val tokens = ArrayList<MarkdownSourceToken>()
                tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, marker))
                tokens.addAll(tokenizeInline(rest))
                out.add(MarkdownSourceLine(heading.first, tokens))
                continue
            }
            val checkbox = checkboxMatch(line)
            if (checkbox != null) {
                val tokens = ArrayList<MarkdownSourceToken>()
                if (checkbox.first > 0) {
                    tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, line.substring(0, checkbox.first)))
                }
                tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.CHECKBOX, line.substring(checkbox.first, checkbox.second)))
                tokens.addAll(tokenizeInline(line.substring(checkbox.second)))
                out.add(MarkdownSourceLine(null, tokens))
                continue
            }
            out.add(MarkdownSourceLine(null, tokenizeInline(line)))
        }
        return out
    }

    /** Reconstructs the exact original source from tokens. */
    fun joined(lines: List<MarkdownSourceLine>): String =
        lines.joinToString("\n") { line -> line.tokens.joinToString("") { it.text } }

    private fun fenceMatch(line: String): Triple<Char, Int, String>? {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') i++
        if (i >= line.length) return null
        val ch = line[i]
        if (ch != '`' && ch != '~') return null
        var run = 0
        while (i + run < line.length && line[i + run] == ch) run++
        if (run < 3) return null
        return Triple(ch, run, line.substring(i + run))
    }

    private fun headingMatch(line: String): Pair<Int, Int>? {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') i++
        var hashes = 0
        while (i + hashes < line.length && line[i + hashes] == '#') hashes++
        if (hashes !in 1..6) return null
        val next = i + hashes
        if (next < line.length && line[next] != ' ' && line[next] != '\t' && line[next] != '\r') return null
        return Pair(hashes, next)
    }

    /** Recognizes an unchecked/checked task-list marker at line start: optional 0-3 spaces then "- [ ]"/"- [x]". */
    private fun checkboxMatch(line: String): Pair<Int, Int>? {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') i++
        val start = i
        if (i + 4 >= line.length) return null
        if (line[i] != '-' || line[i + 1] != ' ' || line[i + 2] != '[') return null
        val mark = line[i + 3]
        if (mark != ' ' && mark != 'x' && mark != 'X') return null
        if (line[i + 4] != ']') return null
        val end = i + 5
        if (end < line.length) {
            val after = line[end]
            if (after != ' ' && after != '\t' && after != '\r') return null
        }
        return Pair(start, end)
    }

    private fun isAsciiAlnum(c: Char): Boolean =
        (c in '0'..'9') || (c in 'A'..'Z') || (c in 'a'..'z')

    private fun isSpace(c: Char): Boolean = c.isWhitespace()

    private fun tokenizeInline(text: String): List<MarkdownSourceToken> {
        val tokens = ArrayList<MarkdownSourceToken>()
        val plain = StringBuilder()
        fun flushPlain() {
            if (plain.isNotEmpty()) {
                tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, plain.toString()))
                plain.setLength(0)
            }
        }

        var i = 0
        while (i < text.length) {
            val ch = text[i]

            if (ch == '\\' && i + 1 < text.length && ESCAPABLE.contains(text[i + 1])) {
                plain.append(ch).append(text[i + 1])
                i += 2
                continue
            }

            if (ch == '`') {
                var run = 1
                while (i + run < text.length && text[i + run] == '`') run++
                val delimiter = "`".repeat(run)
                var close = -1
                var search = i + run
                while (search < text.length) {
                    val idx = text.indexOf('`', search)
                    if (idx == -1) break
                    var closeRun = 1
                    while (idx + closeRun < text.length && text[idx + closeRun] == '`') closeRun++
                    if (closeRun == run) {
                        close = idx
                        break
                    }
                    search = idx + closeRun
                }
                if (close != -1) {
                    val content = text.substring(i + run, close)
                    if (content.isNotEmpty()) {
                        flushPlain()
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delimiter))
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.CODE, content))
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delimiter))
                        i = close + run
                        continue
                    }
                }
                plain.append(delimiter)
                i += run
                continue
            }

            if ((text.startsWith("**", i) || text.startsWith("__", i))) {
                val delim = text.substring(i, i + 2)
                val before = if (i == 0) null else text[i - 1]
                val canOpen = delim == "**" || !(before != null && isAsciiAlnum(before))
                val close = if (canOpen) text.indexOf(delim, i + 2) else -1
                if (close > i + 2) {
                    val content = text.substring(i + 2, close)
                    val after = if (close + 2 < text.length) text[close + 2] else null
                    val validClose = delim == "**" || !(after != null && isAsciiAlnum(after))
                    if (validClose && content.isNotBlank()) {
                        flushPlain()
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delim))
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.BOLD, content))
                        tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delim))
                        i = close + 2
                        continue
                    }
                }
                plain.append(delim)
                i += 2
                continue
            }

            if (ch == '*' || ch == '_') {
                val delim = ch
                val before = if (i == 0) null else text[i - 1]
                val canOpen = delim == '*' || !(before != null && isAsciiAlnum(before))
                if (canOpen && i + 1 < text.length && !isSpace(text[i + 1]) && text[i + 1] != delim) {
                    var close = -1
                    var j = i + 1
                    while (j < text.length) {
                        if (text[j] == '\\' && j + 1 < text.length) {
                            j += 2
                            continue
                        }
                        if (text[j] == delim) {
                            if (!isSpace(text[j - 1]) && j != i + 1) {
                                val next = if (j + 1 < text.length) text[j + 1] else null
                                if (delim != '_' || !(next != null && isAsciiAlnum(next))) {
                                    close = j
                                    break
                                }
                            }
                        }
                        j += 1
                    }
                    if (close != -1) {
                        val content = text.substring(i + 1, close)
                        if (content.isNotBlank()) {
                            flushPlain()
                            tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delim.toString()))
                            tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.ITALIC, content))
                            tokens.add(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, delim.toString()))
                            i = close + 1
                            continue
                        }
                    }
                }
                plain.append(ch)
                i += 1
                continue
            }

            plain.append(ch)
            i += 1
        }
        flushPlain()
        return tokens
    }
}
