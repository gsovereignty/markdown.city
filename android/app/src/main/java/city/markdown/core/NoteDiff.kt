package city.markdown.core

/** Line-based unified body diff result (same algorithm/cap as the bridge tool diff). */
data class BodyDiff(
    val unified: String,
    val truncated: Boolean,
    val addedLines: Int,
    val removedLines: Int,
    val beforeChars: Int,
    val afterChars: Int,
)

/** Deterministic before/after diff between two note revisions (Agent Tooling Spec §12.1). */
data class NoteDiff(
    val titleBefore: String,
    val titleAfter: String,
    val tagsBefore: List<String>,
    val tagsAfter: List<String>,
    val body: BodyDiff,
)

object NoteDiffBuilder {
    const val DIFF_CAP_BYTES = 65536

    private sealed class Token {
        data class Equal(val line: String) : Token()
        data class Remove(val line: String) : Token()
        data class Add(val line: String) : Token()
    }

    /** Mirrors Python str.splitlines() for line boundaries without keeping terminators. */
    private fun splitLines(text: String): List<String> {
        if (text.isEmpty()) return emptyList()
        val out = ArrayList<String>()
        var i = 0
        var start = 0
        while (i < text.length) {
            val c = text[i]
            if (c == '\n' || c == '\r') {
                out.add(text.substring(start, i))
                if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++
                i++
                start = i
            } else {
                i++
            }
        }
        if (start < text.length) out.add(text.substring(start))
        return out
    }

    private fun editScript(before: List<String>, after: List<String>): List<Token> {
        val tokens = ArrayList<Token>()
        var prefix = 0
        while (prefix < before.size && prefix < after.size && before[prefix] == after[prefix]) {
            tokens.add(Token.Equal(before[prefix]))
            prefix++
        }
        var beforeEnd = before.size
        var afterEnd = after.size
        val suffix = ArrayList<String>()
        while (beforeEnd > prefix && afterEnd > prefix && before[beforeEnd - 1] == after[afterEnd - 1]) {
            suffix.add(before[beforeEnd - 1])
            beforeEnd--
            afterEnd--
        }
        val a = before.subList(prefix, beforeEnd)
        val b = after.subList(prefix, afterEnd)
        val n = a.size
        val m = b.size
        if (n == 0) {
            for (line in b) tokens.add(Token.Add(line))
        } else if (m == 0) {
            for (line in a) tokens.add(Token.Remove(line))
        } else if (n.toLong() * m.toLong() > 4_000_000L) {
            // Very large middle section: deterministic replace-all fallback.
            for (line in a) tokens.add(Token.Remove(line))
            for (line in b) tokens.add(Token.Add(line))
        } else {
            // LCS dynamic programming; ties prefer removal so replacements list deletions first.
            val dp = Array(n + 1) { IntArray(m + 1) }
            for (i in n - 1 downTo 0) {
                for (j in m - 1 downTo 0) {
                    dp[i][j] = if (a[i] == b[j]) dp[i + 1][j + 1] + 1 else maxOf(dp[i + 1][j], dp[i][j + 1])
                }
            }
            var i = 0
            var j = 0
            while (i < n && j < m) {
                when {
                    a[i] == b[j] -> { tokens.add(Token.Equal(a[i])); i++; j++ }
                    dp[i + 1][j] >= dp[i][j + 1] -> { tokens.add(Token.Remove(a[i])); i++ }
                    else -> { tokens.add(Token.Add(b[j])); j++ }
                }
            }
            while (i < n) { tokens.add(Token.Remove(a[i])); i++ }
            while (j < m) { tokens.add(Token.Add(b[j])); j++ }
        }
        for (line in suffix.asReversed()) tokens.add(Token.Equal(line))
        return tokens
    }

    private fun formatRange(start0: Int, count: Int): String {
        if (count == 0) return "$start0,0"
        val beginning = start0 + 1
        return if (count == 1) "$beginning" else "$beginning,$count"
    }

    fun bodyDiff(before: String, after: String): BodyDiff {
        val tokens = editScript(splitLines(before), splitLines(after))
        val changeIndices = ArrayList<Int>()
        for (idx in tokens.indices) if (tokens[idx] !is Token.Equal) changeIndices.add(idx)
        var added = 0
        var removed = 0
        for (t in tokens) {
            when (t) {
                is Token.Add -> added++
                is Token.Remove -> removed++
                else -> {}
            }
        }
        val out = ArrayList<String>()
        if (changeIndices.isNotEmpty()) {
            out.add("--- before")
            out.add("+++ after")
            val groups = ArrayList<Pair<Int, Int>>() // (firstChange, lastChange)
            var first = changeIndices[0]
            var last = changeIndices[0]
            for (k in 1 until changeIndices.size) {
                val next = changeIndices[k]
                val between = next - last - 1
                if (between <= 6) {
                    last = next
                } else {
                    groups.add(Pair(first, last))
                    first = next
                    last = next
                }
            }
            groups.add(Pair(first, last))
            for ((gFirst, gLast) in groups) {
                val start = maxOf(0, gFirst - 3)
                val end = minOf(tokens.size, gLast + 4)
                var oldBefore = 0
                var newBefore = 0
                for (idx in 0 until start) {
                    when (tokens[idx]) {
                        is Token.Equal -> { oldBefore++; newBefore++ }
                        is Token.Remove -> oldBefore++
                        is Token.Add -> newBefore++
                    }
                }
                var oldCount = 0
                var newCount = 0
                val hunkLines = ArrayList<String>()
                for (idx in start until end) {
                    when (val t = tokens[idx]) {
                        is Token.Equal -> { oldCount++; newCount++; hunkLines.add(" " + t.line) }
                        is Token.Remove -> { oldCount++; hunkLines.add("-" + t.line) }
                        is Token.Add -> { newCount++; hunkLines.add("+" + t.line) }
                    }
                }
                out.add("@@ -${formatRange(oldBefore, oldCount)} +${formatRange(newBefore, newCount)} @@")
                out.addAll(hunkLines)
            }
        }
        val full = out.joinToString("\n")
        val bytes = full.toByteArray(Charsets.UTF_8)
        val truncated = bytes.size > DIFF_CAP_BYTES
        val unified = if (!truncated) {
            full
        } else {
            val sb = StringBuilder()
            var used = 0
            var i = 0
            while (i < full.length) {
                val cp = full.codePointAt(i)
                val ch = String(Character.toChars(cp))
                val size = ch.toByteArray(Charsets.UTF_8).size
                if (used + size > DIFF_CAP_BYTES) break
                sb.append(ch)
                used += size
                i += Character.charCount(cp)
            }
            sb.toString()
        }
        return BodyDiff(
            unified = unified,
            truncated = truncated,
            addedLines = added,
            removedLines = removed,
            beforeChars = before.codePointCount(0, before.length),
            afterChars = after.codePointCount(0, after.length),
        )
    }

    fun diff(
        beforeTitle: String,
        beforeBody: String,
        beforeTags: List<String>,
        afterTitle: String,
        afterBody: String,
        afterTags: List<String>,
    ): NoteDiff = NoteDiff(
        titleBefore = beforeTitle,
        titleAfter = afterTitle,
        tagsBefore = beforeTags,
        tagsAfter = afterTags,
        body = bodyDiff(beforeBody, afterBody),
    )
}
