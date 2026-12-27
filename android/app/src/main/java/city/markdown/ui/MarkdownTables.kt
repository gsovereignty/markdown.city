package city.markdown.ui

/** Column alignment parsed from a GFM pipe-table delimiter row. */
enum class TableAlignment { LEFT, CENTER, RIGHT }

/** A parsed GitHub-flavoured markdown pipe table. Rows are normalised to [columnCount] cells. */
data class MarkdownTable(
    val header: List<String>,
    val alignments: List<TableAlignment>,
    val rows: List<List<String>>,
) {
    val columnCount: Int get() = header.size
}

data class ParsedMarkdownTable(val table: MarkdownTable, val nextIndex: Int)

/** Deterministic GFM pipe-table parser shared by the Android markdown preview and unit tests. */
object MarkdownTables {
    private val DELIMITER_CELL = Regex("^:?-+:?$")
    private val HEADING = Regex("^#{1,6}\\s+")
    private val RULE = Regex("^(---|\\*\\*\\*|___)\\s*$")
    private val BULLET = Regex("^\\s*[-*+]\\s+")
    private val NUMBERED = Regex("^\\s*\\d+\\.\\s+")

    /**
     * Parses a pipe table starting at [start] when lines[start] is a header row followed by a
     * delimiter row (e.g. `|---|---|`) with the same number of cells. Returns the table and the
     * index of the first line after it, or null when the lines are not a table.
     */
    fun parseAt(lines: List<String>, start: Int): ParsedMarkdownTable? {
        if (start + 1 >= lines.size) return null
        val headerLine = lines[start]
        val delimiterLine = lines[start + 1]
        if (!headerLine.contains('|') || !delimiterLine.contains('|')) return null
        val header = splitRow(headerLine)
        val delimiter = splitRow(delimiterLine)
        if (header.isEmpty() || delimiter.size != header.size) return null
        if (!delimiter.all { DELIMITER_CELL.matches(it) }) return null
        val alignments = delimiter.map { cell ->
            val left = cell.startsWith(":")
            val right = cell.endsWith(":")
            when {
                left && right -> TableAlignment.CENTER
                right -> TableAlignment.RIGHT
                else -> TableAlignment.LEFT
            }
        }
        val rows = ArrayList<List<String>>()
        var i = start + 2
        while (i < lines.size) {
            val line = lines[i]
            if (line.isBlank() || !line.contains('|') || isOtherBlockStart(line)) break
            val cells = splitRow(line)
            rows.add(List(header.size) { col -> cells.getOrElse(col) { "" } })
            i += 1
        }
        return ParsedMarkdownTable(MarkdownTable(header, alignments, rows), i)
    }

    /** Splits one table row into trimmed cells, handling optional outer pipes and escaped `\|`. */
    fun splitRow(line: String): List<String> {
        var s = line.trim()
        if (s.startsWith("|")) s = s.substring(1)
        if (s.endsWith("|") && !isEscaped(s, s.length - 1)) s = s.dropLast(1)
        val cells = ArrayList<String>()
        val cell = StringBuilder()
        var i = 0
        while (i < s.length) {
            val ch = s[i]
            if (ch == '\\' && i + 1 < s.length && s[i + 1] == '|') {
                cell.append('|')
                i += 2
                continue
            }
            if (ch == '|') {
                cells.add(cell.toString().trim())
                cell.setLength(0)
            } else {
                cell.append(ch)
            }
            i += 1
        }
        cells.add(cell.toString().trim())
        return cells
    }

    private fun isEscaped(s: String, index: Int): Boolean {
        var backslashes = 0
        var i = index - 1
        while (i >= 0 && s[i] == '\\') {
            backslashes += 1
            i -= 1
        }
        return backslashes % 2 == 1
    }

    private fun isOtherBlockStart(line: String): Boolean {
        val t = line.trimStart()
        return t.startsWith("```") ||
            HEADING.containsMatchIn(t) ||
            RULE.matches(t.trim()) ||
            t.startsWith("> ") || t == ">" ||
            BULLET.containsMatchIn(line) ||
            NUMBERED.containsMatchIn(line)
    }
}
