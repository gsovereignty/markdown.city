package city.markdown.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import city.markdown.core.TodoAppend

/** Small deterministic markdown renderer for the preview pane (headings, lists, code, quotes, rules, tables, inline styles). */
@Composable
fun MarkdownView(markdown: String, modifier: Modifier = Modifier) {
    val lines = markdown.replace("\r\n", "\n").split("\n")
    Column(modifier = modifier.verticalScroll(rememberScrollState()).padding(4.dp)) {
        var i = 0
        while (i < lines.size) {
            val line = lines[i]
            val table = MarkdownTables.parseAt(lines, i)
            when {
                line.trimStart().startsWith("```") -> {
                    val code = StringBuilder()
                    i += 1
                    while (i < lines.size && !lines[i].trimStart().startsWith("```")) {
                        if (code.isNotEmpty()) code.append("\n")
                        code.append(lines[i])
                        i += 1
                    }
                    if (i < lines.size) i += 1
                    Text(
                        code.toString(),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceVariant, MaterialTheme.shapes.small)
                            .padding(10.dp).horizontalScroll(rememberScrollState())
                    )
                    Spacer(Modifier.height(8.dp))
                }
                line.trim().matches(Regex("^(---|\\*\\*\\*|___)\\s*$")) -> {
                    HorizontalDivider(Modifier.padding(vertical = 8.dp))
                    i += 1
                }
                Regex("^(#{1,6})\\s+.*").matches(line) -> {
                    val level = line.takeWhile { it == '#' }.length
                    val text = line.drop(level).trim()
                    val size = when (level) { 1 -> 28.sp; 2 -> 23.sp; 3 -> 20.sp; 4 -> 18.sp; else -> 16.sp }
                    Text(themedInlineMarkdown(text), fontSize = size, fontWeight = FontWeight.Bold, modifier = Modifier.padding(vertical = 4.dp), lineHeight = size * 1.25f)
                    if (level <= 2) HorizontalDivider(Modifier.padding(bottom = 6.dp))
                    i += 1
                }
                line.trimStart().startsWith("> ") || line.trim() == ">" -> {
                    val quote = StringBuilder()
                    while (i < lines.size && (lines[i].trimStart().startsWith("> ") || lines[i].trim() == ">")) {
                        if (quote.isNotEmpty()) quote.append("\n")
                        quote.append(lines[i].trimStart().removePrefix(">").trimStart())
                        i += 1
                    }
                    Row(Modifier.padding(vertical = 4.dp).height(IntrinsicSize.Min)) {
                        Box(Modifier.width(3.dp).fillMaxHeight().background(MaterialTheme.colorScheme.primary))
                        Spacer(Modifier.width(8.dp))
                        Text(themedInlineMarkdown(quote.toString()), color = MaterialTheme.colorScheme.onSurfaceVariant, fontStyle = FontStyle.Italic, modifier = Modifier.weight(1f))
                    }
                }
                Regex("^\\s*[-*+]\\s+.*").matches(line) -> {
                    val content = line.replaceFirst(Regex("^\\s*[-*+]\\s+"), "")
                    val task = taskCheckbox(content)
                    Row(Modifier.padding(vertical = 2.dp, horizontal = 4.dp)) {
                        Text(
                            if (task != null) task.first else "•",
                            modifier = Modifier.width(18.dp),
                            fontWeight = FontWeight.Bold,
                        )
                        Text(themedInlineMarkdown(if (task != null) task.second else content))
                    }
                    i += 1
                }
                Regex("^\\s*\\d+\\.\\s+.*").matches(line) -> {
                    val num = Regex("^\\s*(\\d+)\\.").find(line)!!.groupValues[1]
                    Row(Modifier.padding(vertical = 2.dp, horizontal = 4.dp)) {
                        Text("$num.", modifier = Modifier.width(26.dp), fontWeight = FontWeight.Bold)
                        Text(themedInlineMarkdown(line.replaceFirst(Regex("^\\s*\\d+\\.\\s+"), "")))
                    }
                    i += 1
                }
                table != null -> {
                    MarkdownTableView(table.table)
                    i = table.nextIndex
                }
                line.isBlank() -> { Spacer(Modifier.height(6.dp)); i += 1 }
                else -> {
                    val para = StringBuilder()
                    while (i < lines.size && lines[i].isNotBlank() && !isBlockStart(lines, i)) {
                        if (para.isNotEmpty()) para.append("\n")
                        para.append(lines[i])
                        i += 1
                    }
                    if (para.isEmpty() && i < lines.size) {
                        // Defensive: always consume the current line so preview rendering can never stall.
                        para.append(lines[i])
                        i += 1
                    }
                    Text(themedInlineMarkdown(para.toString()), lineHeight = 22.sp, modifier = Modifier.padding(vertical = 2.dp))
                }
            }
        }
    }
}

/** Returns (checkbox glyph, text without marker) when a bullet item is a task-list item. */
private fun taskCheckbox(content: String): Pair<String, String>? {
    val marker = Regex("^\\[( |x|X)\\](?:\\s+|$)").find(content) ?: return null
    val glyph = if (marker.groupValues[1] == " ") TodoAppend.UNCHECKED else TodoAppend.CHECKED
    return glyph to content.substring(marker.range.last + 1)
}

private fun isBlockStart(lines: List<String>, index: Int): Boolean {
    val line = lines[index]
    val t = line.trimStart()
    val heading = Regex("^(#{1,6})\\s+.*").matches(line)
    val blockStart = heading || t.startsWith("```") || t.startsWith("> ") || t == ">" || Regex("^\\s*[-*+]\\s+").containsMatchIn(line) || Regex("^\\s*\\d+\\.\\s+").containsMatchIn(line) || t.matches(Regex("^(---|\\*\\*\\*|___)\\s*$"))
    return blockStart || MarkdownTables.parseAt(lines, index) != null
}

@Composable
private fun MarkdownTableView(table: MarkdownTable) {
    val widths = table.header.indices.map { col ->
        val longest = (sequenceOf(table.header[col]) + table.rows.asSequence().map { it[col] }).maxOf { it.length }
        (longest * 7.2f + 18f).coerceIn(76f, 260f).dp
    }
    val totalWidth = widths.fold(0.dp) { acc, w -> acc + w } + (widths.size - 1).coerceAtLeast(0).dp
    Box(Modifier.fillMaxWidth().padding(vertical = 6.dp).horizontalScroll(rememberScrollState())) {
        Column(
            Modifier
                .width(totalWidth)
                .clip(MaterialTheme.shapes.small)
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.small)
        ) {
            TableRowView(table.header, table.alignments, widths, isHeader = true)
            table.rows.forEach { row ->
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                TableRowView(row, table.alignments, widths, isHeader = false)
            }
        }
    }
}

@Composable
private fun TableRowView(cells: List<String>, alignments: List<TableAlignment>, widths: List<Dp>, isHeader: Boolean) {
    Row(Modifier.height(IntrinsicSize.Min)) {
        cells.forEachIndexed { index, cell ->
            if (index > 0) {
                Box(Modifier.width(1.dp).fillMaxHeight().background(MaterialTheme.colorScheme.outlineVariant))
            }
            val textAlign = when (alignments.getOrElse(index) { TableAlignment.LEFT }) {
                TableAlignment.LEFT -> TextAlign.Start
                TableAlignment.CENTER -> TextAlign.Center
                TableAlignment.RIGHT -> TextAlign.End
            }
            Box(
                Modifier
                    .width(widths[index])
                    .fillMaxHeight()
                    .background(if (isHeader) MaterialTheme.colorScheme.surfaceVariant else Color.Transparent)
                    .padding(horizontal = 8.dp, vertical = 6.dp)
            ) {
                Text(
                    themedInlineMarkdown(cell),
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                    fontWeight = if (isHeader) FontWeight.Bold else FontWeight.Normal,
                    textAlign = textAlign,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }
    }
}

@Composable
private fun themedInlineMarkdown(text: String): AnnotatedString =
    inlineMarkdown(text, MaterialTheme.colorScheme.tertiary)

/** Inline markdown: **bold**, *italic*, _italic_, __bold__, `code`, ~~strike~~, [text](url).
 *  [codeBackground] is null in e-ink mode so inline code stays monospace without a gray fill. */
fun inlineMarkdown(
    text: String,
    linkColor: Color = Color(0xFF419CFF),
    codeBackground: Color? = Color(0x22888888),
): AnnotatedString = buildAnnotatedString {
    val patterns = listOf(
        Triple(Regex("\\[([^\\]]+)\\]\\(([^)]+)\\)"), SpanStyle(color = linkColor, textDecoration = TextDecoration.Underline), "link"),
        Triple(Regex("\\*\\*(.+?)\\*\\*"), SpanStyle(fontWeight = FontWeight.Bold), "bold"),
        Triple(Regex("__(.+?)__"), SpanStyle(fontWeight = FontWeight.Bold), "bold"),
        Triple(Regex("~~(.+?)~~"), SpanStyle(textDecoration = TextDecoration.LineThrough), "strike"),
        Triple(Regex("(?<!\\*)\\*(?!\\*)(.+?)(?<!\\*)\\*(?!\\*)"), SpanStyle(fontStyle = FontStyle.Italic), "italic"),
        Triple(Regex("(?<!_)_(?!_)([^_\\n]+?)(?<!_)_(?!_)"), SpanStyle(fontStyle = FontStyle.Italic), "italic"),
        Triple(
            Regex("\\u0060([^\\u0060]+)\\u0060"),
            SpanStyle(fontFamily = FontFamily.Monospace, background = codeBackground ?: Color.Unspecified),
            "code",
        ),
    )
    // tokenise left to right by earliest match among patterns
    var pos = 0
    while (pos < text.length) {
        var bestStart = Int.MAX_VALUE
        var bestMatch: MatchResult? = null
        var bestStyle: SpanStyle? = null
        for ((regex, style, _) in patterns) {
            val m = regex.find(text, pos) ?: continue
            if (m.range.first < bestStart) {
                bestStart = m.range.first
                bestMatch = m
                bestStyle = style
            }
        }
        if (bestMatch == null) {
            append(text.substring(pos))
            break
        }
        if (bestStart > pos) append(text.substring(pos, bestStart))
        val inner = bestMatch.groupValues[1]
        pushStyle(bestStyle!!)
        append(inner)
        pop()
        pos = bestMatch.range.last + 1
    }
}
