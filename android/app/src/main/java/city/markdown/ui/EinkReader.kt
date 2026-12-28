package city.markdown.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

private const val EINK_MIN_TEXT_SP = 14
private val EINK_HEADING_FACTORS = floatArrayOf(1.6f, 1.35f, 1.2f, 1.1f, 1.05f, 1.05f)

/** Parsed markdown blocks used by the paginated e-ink reader. */
sealed interface EinkBlock {
    data class Heading(val level: Int, val text: String) : EinkBlock
    data class Paragraph(val text: String) : EinkBlock
    data class ListItem(val marker: String, val text: String) : EinkBlock
    data class Quote(val text: String) : EinkBlock
    data class Code(val text: String) : EinkBlock
    data object Rule : EinkBlock
    data class Table(val table: MarkdownTable) : EinkBlock
}

private val EINK_HEADING = Regex("^(#{1,6})\\s+.*")
private val EINK_RULE = Regex("^(?:-{3,}|\\*{3,}|_{3,})\\s*$")
private val EINK_BULLET = Regex("^\\s*[-*+]\\s+")
private val EINK_NUMBERED = Regex("^\\s*(\\d+)\\.\\s+")

/** Deterministic markdown block parser for the e-ink reader (same block model as the standard
 *  preview: headings, paragraphs, lists, quotes, fenced code, rules, tables). */
fun parseEinkBlocks(markdown: String): List<EinkBlock> {
    val lines = markdown.replace("\r\n", "\n").replace('\r', '\n').split("\n")
    val blocks = ArrayList<EinkBlock>()
    var i = 0
    while (i < lines.size) {
        val line = lines[i]
        val table = MarkdownTables.parseAt(lines, i)
        when {
            table != null -> {
                blocks.add(EinkBlock.Table(table.table))
                i = table.nextIndex
            }
            line.trimStart().startsWith("```") -> {
                val code = StringBuilder()
                i += 1
                while (i < lines.size && !lines[i].trimStart().startsWith("```")) {
                    if (code.isNotEmpty()) code.append("\n")
                    code.append(lines[i])
                    i += 1
                }
                if (i < lines.size) i += 1
                blocks.add(EinkBlock.Code(code.toString()))
            }
            EINK_RULE.matches(line.trim()) -> {
                blocks.add(EinkBlock.Rule)
                i += 1
            }
            EINK_HEADING.matches(line) -> {
                val level = line.takeWhile { it == '#' }.length
                val text = line.drop(level).trim()
                blocks.add(EinkBlock.Heading(level, text))
                i += 1
            }
            line.trimStart().startsWith("> ") || line.trim() == ">" -> {
                val quote = StringBuilder()
                while (i < lines.size && (lines[i].trimStart().startsWith("> ") || lines[i].trim() == ">")) {
                    if (quote.isNotEmpty()) quote.append("\n")
                    quote.append(lines[i].trimStart().removePrefix(">").trimStart())
                    i += 1
                }
                blocks.add(EinkBlock.Quote(quote.toString()))
            }
            EINK_BULLET.containsMatchIn(line) -> {
                blocks.add(EinkBlock.ListItem("•", line.replaceFirst(EINK_BULLET, "")))
                i += 1
            }
            EINK_NUMBERED.containsMatchIn(line) -> {
                val num = Regex("^\\s*(\\d+)\\.").find(line)?.groupValues?.getOrNull(1) ?: "1"
                blocks.add(EinkBlock.ListItem("$num.", line.replaceFirst(Regex("^\\s*\\d+\\.\\s+"), "")))
                i += 1
            }
            line.isBlank() -> i += 1
            else -> {
                val para = StringBuilder()
                while (i < lines.size && lines[i].isNotBlank() && !isEinkBlockStart(lines, i)) {
                    if (para.isNotEmpty()) para.append("\n")
                    para.append(lines[i])
                    i += 1
                }
                if (para.isEmpty() && i < lines.size) {
                    // Defensive: always consume the current line so parsing can never stall.
                    para.append(lines[i])
                    i += 1
                }
                blocks.add(EinkBlock.Paragraph(para.toString()))
            }
        }
    }
    return blocks
}

private fun isEinkBlockStart(lines: List<String>, index: Int): Boolean {
    val line = lines[index]
    val t = line.trimStart()
    val blockStart = EINK_HEADING.matches(line) || t.startsWith("```") || t.startsWith("> ") || t == ">" ||
        EINK_BULLET.containsMatchIn(line) || EINK_NUMBERED.containsMatchIn(line) || EINK_RULE.matches(t.trim())
    return blockStart || MarkdownTables.parseAt(lines, index) != null
}

private fun einkInline(text: String): AnnotatedString = inlineMarkdown(text, Color.Black, codeBackground = null)

private class EinkReaderStyles(baseSizeSp: Int, lineSpacingTenths: Int) {
    val bodySize: Int = baseSizeSp.coerceAtLeast(EINK_MIN_TEXT_SP)
    val bodyLineHeight = (bodySize * lineSpacingTenths / 10f).sp
    val bodyStyle = TextStyle(
        color = Color.Black,
        fontSize = bodySize.sp,
        lineHeight = bodyLineHeight,
        fontWeight = FontWeight.Medium,
    )
    val markerStyle = TextStyle(
        color = Color.Black,
        fontSize = bodySize.sp,
        lineHeight = bodyLineHeight,
        fontWeight = FontWeight.Bold,
    )
    val headingStyles: List<TextStyle> = (1..6).map { level ->
        val size = maxOf(EINK_MIN_TEXT_SP, (bodySize * EINK_HEADING_FACTORS[level - 1]).roundToInt())
        TextStyle(
            color = Color.Black,
            fontSize = size.sp,
            lineHeight = (size * 1.25f).sp,
            fontWeight = FontWeight.Bold,
        )
    }
    val codeSize = maxOf(EINK_MIN_TEXT_SP, (bodySize * 0.9f).roundToInt())
    val codeStyle = TextStyle(
        color = Color.Black,
        fontSize = codeSize.sp,
        lineHeight = (codeSize * 1.4f).sp,
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.Medium,
    )
    val tableSize = maxOf(EINK_MIN_TEXT_SP, (bodySize * 0.88f).roundToInt())
    val tableLineHeight = (tableSize * 1.3f).sp
    val tableCellStyle = TextStyle(
        color = Color.Black,
        fontSize = tableSize.sp,
        lineHeight = tableLineHeight,
        fontWeight = FontWeight.Medium,
    )
    val tableHeaderStyle = tableCellStyle.copy(fontWeight = FontWeight.Bold)
}

private data class TextBlockInfo(
    val annotated: AnnotatedString,
    val style: TextStyle,
    val marker: String? = null,
    val markerStyle: TextStyle? = null,
    val isQuote: Boolean = false,
    val isCode: Boolean = false,
)

private data class TableBlockInfo(
    val header: List<AnnotatedString>,
    val rows: List<List<AnnotatedString>>,
    val alignments: List<TableAlignment>,
    val widthsPx: List<Float>,
    val cellStyle: TextStyle,
    val headerStyle: TextStyle,
    val padH: Float,
    val padV: Float,
    val cardMode: Boolean = false,
    val cardGapPx: Float = 0f,
    val fieldGapPx: Float = 0f,
)

private class MeasuredEinkDoc(
    val blocks: List<EinkBlock>,
    val flow: List<FlowBlock>,
    val textInfo: Map<Int, TextBlockInfo>,
    val tableInfo: Map<Int, TableBlockInfo>,
    val markerWidthPx: Float,
)

private fun flowLinesFrom(layout: TextLayoutResult): List<FlowLine> {
    val out = ArrayList<FlowLine>(layout.lineCount)
    for (line in 0 until layout.lineCount) {
        val start = layout.getLineStart(line)
        val end = layout.getLineEnd(line, visibleEnd = true)
        val height = (layout.getLineBottom(line) - layout.getLineTop(line)).toFloat().coerceAtLeast(1f)
        out.add(FlowLine(start, end, height))
    }
    return out
}

private fun measureEinkDoc(
    markdown: String,
    measurer: TextMeasurer,
    widthPx: Float,
    density: Density,
    baseSizeSp: Int,
    lineSpacingTenths: Int,
): MeasuredEinkDoc {
    val blocks = parseEinkBlocks(markdown)
    val styles = EinkReaderStyles(baseSizeSp, lineSpacingTenths)
    val flow = ArrayList<FlowBlock>()
    val textInfo = HashMap<Int, TextBlockInfo>()
    val tableInfo = HashMap<Int, TableBlockInfo>()
    val widthInt = widthPx.toInt().coerceAtLeast(1)
    val gapPx = with(density) { 8.dp.toPx() }
    val headingGapPx = with(density) { 14.dp.toPx() }
    val rulePx = with(density) { 2.dp.toPx() }
    val quoteBarPx = with(density) { 4.dp.toPx() }
    val quoteSpacingPx = with(density) { 12.dp.toPx() }
    val codePadPx = with(density) { 10.dp.toPx() }
    val tablePadH = with(density) { 6.dp.toPx() }
    val tablePadV = with(density) { 5.dp.toPx() }
    val tableDividerPx = with(density) { 1.dp.toPx() }
    val markerTextWidth = measurer.measure(
        AnnotatedString("000."),
        styles.markerStyle,
        constraints = Constraints(),
    ).size.width.toFloat()
    val markerWidthPx = markerTextWidth + with(density) { 10.dp.toPx() }

    blocks.forEachIndexed { index, block ->
        when (block) {
            is EinkBlock.Heading -> {
                val annotated = einkInline(block.text)
                val style = styles.headingStyles[(block.level - 1).coerceIn(0, 5)]
                val layout = measurer.measure(annotated, style, constraints = Constraints(maxWidth = widthInt))
                textInfo[index] = TextBlockInfo(annotated, style)
                flow.add(
                    FlowBlock(
                        blockIndex = index,
                        keepWithNext = index < blocks.lastIndex,
                        gapBefore = headingGapPx,
                        lines = flowLinesFrom(layout),
                    )
                )
            }
            is EinkBlock.Paragraph -> {
                val annotated = einkInline(block.text)
                val layout = measurer.measure(annotated, styles.bodyStyle, constraints = Constraints(maxWidth = widthInt))
                textInfo[index] = TextBlockInfo(annotated, styles.bodyStyle)
                flow.add(FlowBlock(index, false, gapPx, flowLinesFrom(layout)))
            }
            is EinkBlock.ListItem -> {
                val annotated = einkInline(block.text)
                val textWidth = (widthPx - markerWidthPx).toInt().coerceAtLeast(1)
                val layout = measurer.measure(annotated, styles.bodyStyle, constraints = Constraints(maxWidth = textWidth))
                textInfo[index] = TextBlockInfo(annotated, styles.bodyStyle, marker = block.marker, markerStyle = styles.markerStyle)
                flow.add(FlowBlock(index, false, gapPx, flowLinesFrom(layout)))
            }
            is EinkBlock.Quote -> {
                val annotated = einkInline(block.text)
                val textWidth = (widthPx - quoteBarPx - quoteSpacingPx).toInt().coerceAtLeast(1)
                val layout = measurer.measure(annotated, styles.bodyStyle, constraints = Constraints(maxWidth = textWidth))
                textInfo[index] = TextBlockInfo(annotated, styles.bodyStyle, isQuote = true)
                flow.add(FlowBlock(index, false, gapPx, flowLinesFrom(layout)))
            }
            is EinkBlock.Code -> {
                val annotated = AnnotatedString(block.text)
                val textWidth = (widthPx - 2f * codePadPx).toInt().coerceAtLeast(1)
                val layout = measurer.measure(annotated, styles.codeStyle, constraints = Constraints(maxWidth = textWidth))
                textInfo[index] = TextBlockInfo(annotated, styles.codeStyle, isCode = true)
                flow.add(FlowBlock(index, false, gapPx, flowLinesFrom(layout)))
            }
            EinkBlock.Rule -> {
                flow.add(FlowBlock(index, false, gapPx, listOf(FlowLine(0, 1, rulePx))))
            }
            is EinkBlock.Table -> {
                val table = block.table
                val header = table.header.map { einkInline(it) }
                val rows = table.rows.map { row -> row.map { einkInline(it) } }
                val colCount = table.columnCount
                if (colCount >= 4) {
                    // Wide tables are unreadable as multi-column grids on e-ink: render one card
                    // per row with stacked field labels and values instead.
                    val cardPadH = with(density) { 10.dp.toPx() }
                    val cardPadV = with(density) { 8.dp.toPx() }
                    val labelGapPx = with(density) { 2.dp.toPx() }
                    val fieldGapPx = with(density) { 6.dp.toPx() }
                    val cardGapPx = with(density) { 10.dp.toPx() }
                    val innerWidth = (widthPx - 2f * cardPadH - 2f * tableDividerPx).toInt().coerceAtLeast(1)
                    val lines = ArrayList<FlowLine>()
                    rows.forEachIndexed { rowIdx, row ->
                        var height = 2f * cardPadV + cardGapPx
                        for (col in 0 until colCount) {
                            val labelH = measurer.measure(header[col], styles.tableHeaderStyle, constraints = Constraints(maxWidth = innerWidth)).size.height.toFloat()
                            val valueH = measurer.measure(row[col], styles.tableCellStyle, constraints = Constraints(maxWidth = innerWidth)).size.height.toFloat()
                            height += labelH + labelGapPx + valueH
                            if (col < colCount - 1) height += fieldGapPx
                        }
                        lines.add(FlowLine(rowIdx, rowIdx + 1, height))
                    }
                    tableInfo[index] = TableBlockInfo(
                        header = header,
                        rows = rows,
                        alignments = emptyList(),
                        widthsPx = emptyList(),
                        cellStyle = styles.tableCellStyle,
                        headerStyle = styles.tableHeaderStyle,
                        padH = cardPadH,
                        padV = cardPadV,
                        cardMode = true,
                        cardGapPx = cardGapPx,
                        fieldGapPx = fieldGapPx,
                    )
                    flow.add(
                        FlowBlock(
                            blockIndex = index,
                            keepWithNext = false,
                            gapBefore = gapPx,
                            lines = lines,
                        )
                    )
                } else {
                    val dividerTotal = tableDividerPx * (colCount - 1).coerceAtLeast(0)
                    val cellsWidth = (widthPx - dividerTotal).coerceAtLeast(1f)
                    val minCol = with(density) { 56.dp.toPx() }
                    val wordSplit = Regex("\\s+")
                    val naturals = (0 until colCount).map { col ->
                        var widest = 0f
                        val headerWidth = measurer.measure(header[col], styles.tableHeaderStyle, constraints = Constraints()).size.width.toFloat()
                        widest = maxOf(widest, headerWidth)
                        rows.forEach { row ->
                            val w = measurer.measure(row[col], styles.tableCellStyle, constraints = Constraints()).size.width.toFloat()
                            widest = maxOf(widest, w)
                        }
                        maxOf(widest + 2f * tablePadH, minCol)
                    }
                    val minimums = (0 until colCount).map { col ->
                        var widestWord = 0f
                        fun consider(text: String, style: TextStyle) {
                            text.split(wordSplit).forEach { word ->
                                if (word.isNotEmpty()) {
                                    val w = measurer.measure(AnnotatedString(word), style, constraints = Constraints()).size.width.toFloat()
                                    if (w > widestWord) widestWord = w
                                }
                            }
                        }
                        consider(header[col].text, styles.tableHeaderStyle)
                        rows.forEach { row -> consider(row[col].text, styles.tableCellStyle) }
                        maxOf(widestWord + 2f * tablePadH, minCol)
                    }
                    val widths = EinkPaging.distributeColumnWidths(naturals, minimums, cellsWidth)
                    val headerHeight = (0 until colCount).maxOf { col ->
                        val innerWidth = (widths[col] - 2f * tablePadH).toInt().coerceAtLeast(1)
                        measurer.measure(header[col], styles.tableHeaderStyle, constraints = Constraints(maxWidth = innerWidth))
                            .size.height.toFloat() + 2f * tablePadV
                    }
                    val lines = ArrayList<FlowLine>()
                    lines.add(FlowLine(0, 1, headerHeight))
                    rows.forEachIndexed { rowIdx, row ->
                        val rowHeight = (0 until colCount).maxOf { col ->
                            val innerWidth = (widths[col] - 2f * tablePadH).toInt().coerceAtLeast(1)
                            measurer.measure(row[col], styles.tableCellStyle, constraints = Constraints(maxWidth = innerWidth))
                                .size.height.toFloat() + 2f * tablePadV
                        }
                        lines.add(FlowLine(rowIdx + 1, rowIdx + 2, rowHeight + tableDividerPx))
                    }
                    tableInfo[index] = TableBlockInfo(
                        header = header,
                        rows = rows,
                        alignments = table.alignments,
                        widthsPx = widths,
                        cellStyle = styles.tableCellStyle,
                        headerStyle = styles.tableHeaderStyle,
                        padH = tablePadH,
                        padV = tablePadV,
                    )
                    flow.add(
                        FlowBlock(
                            blockIndex = index,
                            keepWithNext = false,
                            gapBefore = gapPx,
                            lines = lines,
                            repeatLeadingPx = headerHeight,
                        )
                    )
                }
            }
        }
    }
    return MeasuredEinkDoc(blocks, flow, textInfo, tableInfo, markerWidthPx)
}

/** Height of one rendered line for [style], measured with the same text layout that draws the
 *  visible text. This stays in sync with nonlinear font scaling where sp.toDp() drifts. */
@Composable
private fun einkLineHeightDp(style: TextStyle): Dp {
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val layout = remember(style, density, measurer) {
        measurer.measure(
            text = AnnotatedString("Hg"),
            style = style,
            maxLines = 1,
            softWrap = false,
        )
    }
    return with(density) { layout.size.height.toDp() }
}

/** Button text line height at the current font scale. */
@Composable
private fun einkButtonLineHeight(): Dp {
    return einkLineHeightDp(TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium))
}

/** Single-row button height at the current font scale (deterministic for layout budgeting). */
@Composable
fun einkButtonRowHeight(): Dp {
    return maxOf(48.dp, einkButtonLineHeight() + 22.dp)
}

/** Height of a Prev / Page / Next row at the current font scale. */
@Composable
fun einkPaginationRowHeight(): Dp {
    val line = einkButtonLineHeight()
    return maxOf(einkButtonRowHeight(), line * 2 + 18.dp)
}

/** Height of the fixed pagination footer at the current font scale. Deterministic (independent
 *  of page count) so the reading viewport height is known before pagination. */
@Composable
fun einkPaginationFooterHeight(): Dp {
    return einkPaginationRowHeight() + 12.dp
}

/** Height of the e-ink note list footer (New note row + pagination row). */
@Composable
fun einkListFooterHeight(): Dp {
    return einkButtonRowHeight() + einkPaginationRowHeight() + 20.dp
}

/** Fixed note row height at the current font scale: title 1 line + snippet 2 lines + meta 1
 *  line + spacing and padding. Keeps list geometry stable while paginating. */
@Composable
fun einkNoteRowHeight(): Dp {
    val titleLine = einkLineHeightDp(TextStyle(fontSize = 18.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold))
    val snippetLine = einkLineHeightDp(TextStyle(fontSize = 15.sp, lineHeight = 19.sp, fontWeight = FontWeight.Medium))
    val metaLine = einkLineHeightDp(TextStyle(fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.Normal))
    // title (1 line) + 2 dp gap + snippet (2 lines) + 2 dp gap + meta (1 line) + 20 dp card padding
    // + 8 dp safety so glyph descenders never touch the card border.
    return titleLine + snippetLine * 2 + metaLine + 32.dp
}

/** Static pagination footer with visible Prev/Next controls (48 dp+) and a page indicator. */
@Composable
fun EinkPaginationFooter(
    pageIndex: Int,
    pageCount: Int,
    height: Dp,
    prevEnabled: Boolean,
    nextEnabled: Boolean,
    onPrev: () -> Unit,
    onNext: () -> Unit,
    prevTag: String,
    nextTag: String,
    indicatorTag: String,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier.fillMaxWidth().height(height).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.weight(1f).padding(end = 6.dp)) {
            EinkButton(
                text = "Prev",
                onClick = onPrev,
                enabled = prevEnabled,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag(prevTag)
                    .semantics { contentDescription = "Previous page" },
            )
        }
        Text(
            text = if (pageCount > 0) "Page ${pageIndex + 1} of $pageCount" else "No pages",
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            textAlign = TextAlign.Center,
            maxLines = 2,
            modifier = Modifier.weight(1.2f).testTag(indicatorTag),
        )
        Box(Modifier.weight(1f).padding(start = 6.dp)) {
            EinkButton(
                text = "Next",
                onClick = onNext,
                enabled = nextEnabled,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag(nextTag)
                    .semantics { contentDescription = "Next page" },
            )
        }
    }
}

/** Paginated e-ink reading surface. Fits measured markdown lines into fixed pages, renders only
 *  the current page (no scrolling), keeps the reading anchor across reflow, and turns pages with
 *  visible buttons or hardware keys/remotes (Page Up/Down, arrows, Space, Volume keys). */
@Composable
fun EinkReaderPage(
    markdown: String,
    textSizeSp: Int,
    lineSpacingTenths: Int,
    marginDp: Int,
    anchorBlock: Int,
    anchorOffset: Int,
    onAnchorChange: (Int, Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val focusRequester = remember { FocusRequester() }
    val keyHandle = remember { EinkPageKeyHandle() }
    val footerHeight = einkPaginationFooterHeight()

    Box(
        modifier
            .fillMaxSize()
            .focusRequester(focusRequester)
            .focusable()
            .onPreviewKeyEvent { event ->
                val dir = einkPageKeyDirection(event, includeSpace = true)
                if (dir == 0) {
                    false
                } else {
                    if (dir > 0) keyHandle.next?.invoke() else keyHandle.prev?.invoke()
                    true
                }
            },
    ) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val footerHeightPx = with(density) { footerHeight.toPx() }
            val verticalPaddingPx = with(density) { 16.dp.toPx() }
            val marginPx = with(density) { marginDp.dp.toPx() }
            val widthPx = (constraints.maxWidth - 2f * marginPx).coerceAtLeast(1f)
            val heightPx = (constraints.maxHeight - footerHeightPx - verticalPaddingPx).coerceAtLeast(1f)
            val doc = remember(markdown, widthPx, textSizeSp, lineSpacingTenths, density.density, density.fontScale) {
                measureEinkDoc(markdown, measurer, widthPx, density, textSizeSp, lineSpacingTenths)
            }
            val pages = remember(doc, heightPx) { EinkPaging.paginate(doc.flow, heightPx) }
            val pageIndex = EinkPaging.pageForAnchor(pages, anchorBlock, anchorOffset)
            keyHandle.prev = if (pageIndex > 0) {
                { val p = pages[pageIndex - 1]; onAnchorChange(p.anchorBlock, p.anchorOffset) }
            } else null
            keyHandle.next = if (pageIndex < pages.lastIndex) {
                { val p = pages[pageIndex + 1]; onAnchorChange(p.anchorBlock, p.anchorOffset) }
            } else null
            LaunchedEffect(Unit) { runCatching { focusRequester.requestFocus() } }
            Column(Modifier.fillMaxSize()) {
                Box(
                    Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(horizontal = marginDp.dp, vertical = 8.dp)
                        .clipToBounds()
                ) {
                    if (pages.isEmpty()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text(
                                "Nothing to read",
                                fontSize = 18.sp,
                                lineHeight = 26.sp,
                                fontWeight = FontWeight.Medium,
                                color = Color.Black,
                            )
                        }
                    } else {
                        val page = pages[pageIndex.coerceIn(0, pages.lastIndex)]
                        Column(Modifier.fillMaxSize()) {
                            page.items.forEach { item -> RenderPageItem(item, doc) }
                        }
                    }
                }
                EinkPaginationFooter(
                    pageIndex = pageIndex,
                    pageCount = pages.size,
                    height = footerHeight,
                    prevEnabled = pageIndex > 0,
                    nextEnabled = pageIndex < pages.lastIndex,
                    onPrev = { keyHandle.prev?.invoke() },
                    onNext = { keyHandle.next?.invoke() },
                    prevTag = "eink-reader-prev",
                    nextTag = "eink-reader-next",
                    indicatorTag = "eink-reader-page",
                )
            }
        }
    }
}

@Composable
private fun RenderPageItem(item: PageItem, doc: MeasuredEinkDoc) {
    val block = doc.blocks.getOrNull(item.blockIndex) ?: return
    val density = LocalDensity.current
    if (item.gapBefore > 0.5f) {
        Spacer(Modifier.height(with(density) { item.gapBefore.toDp() }))
    }
    when (block) {
        EinkBlock.Rule -> {
            Box(Modifier.fillMaxWidth().height(2.dp).background(Color.Black))
        }
        is EinkBlock.Table -> {
            val info = doc.tableInfo[item.blockIndex] ?: return
            RenderTablePart(info, item)
        }
        else -> {
            val info = doc.textInfo[item.blockIndex] ?: return
            val slice = if (item.start in 0..item.end && item.end <= info.annotated.length) {
                info.annotated.subSequence(item.start, item.end)
            } else {
                info.annotated
            }
            when {
                info.isCode -> {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .border(1.dp, Color.Black, RoundedCornerShape(4.dp))
                            .padding(10.dp)
                    ) {
                        Text(slice, style = info.style, color = Color.Black)
                    }
                }
                info.isQuote -> {
                    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
                        Box(Modifier.width(4.dp).fillMaxHeight().background(Color.Black))
                        Spacer(Modifier.width(12.dp))
                        Text(slice, style = info.style, color = Color.Black, modifier = Modifier.weight(1f))
                    }
                }
                info.marker != null -> {
                    val markerWidthDp = with(density) { doc.markerWidthPx.toDp() }
                    Row(Modifier.fillMaxWidth()) {
                        Text(
                            text = if (item.continuation) "" else info.marker,
                            style = info.markerStyle ?: info.style,
                            color = Color.Black,
                            modifier = Modifier.width(markerWidthDp),
                        )
                        Text(slice, style = info.style, color = Color.Black, modifier = Modifier.weight(1f))
                    }
                }
                else -> {
                    Text(slice, style = info.style, color = Color.Black, modifier = Modifier.fillMaxWidth())
                }
            }
        }
    }
}

@Composable
private fun RenderTablePart(info: TableBlockInfo, item: PageItem) {
    val density = LocalDensity.current
    if (info.cardMode) {
        val rowStart = item.start.coerceIn(0, info.rows.size)
        val rowEndExclusive = item.end.coerceIn(rowStart, info.rows.size)
        val cardGapDp = with(density) { info.cardGapPx.toDp() }
        val fieldGapDp = with(density) { info.fieldGapPx.toDp() }
        Column(Modifier.fillMaxWidth()) {
            for (rowIdx in rowStart until rowEndExclusive) {
                if (rowIdx > rowStart) Spacer(Modifier.height(cardGapDp))
                Column(
                    Modifier
                        .fillMaxWidth()
                        .border(1.dp, Color.Black)
                        .padding(
                            horizontal = with(density) { info.padH.toDp() },
                            vertical = with(density) { info.padV.toDp() },
                        )
                ) {
                    info.header.forEachIndexed { col, label ->
                        if (col > 0) Spacer(Modifier.height(fieldGapDp))
                        Text(label, style = info.headerStyle, color = Color.Black)
                        Spacer(Modifier.height(2.dp))
                        Text(info.rows[rowIdx][col], style = info.cellStyle, color = Color.Black)
                    }
                }
            }
        }
        return
    }
    val rowStart = (item.start - 1).coerceAtLeast(0)
    val rowEndExclusive = (item.end - 1).coerceIn(0, info.rows.size)
    Column(Modifier.fillMaxWidth().border(1.dp, Color.Black)) {
        RenderTableRow(info.header, info.headerStyle, info.alignments, info.widthsPx, info.padH, info.padV, density)
        for (rowIdx in rowStart until rowEndExclusive) {
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            RenderTableRow(info.rows[rowIdx], info.cellStyle, info.alignments, info.widthsPx, info.padH, info.padV, density)
        }
    }
}

@Composable
private fun RenderTableRow(
    cells: List<AnnotatedString>,
    style: TextStyle,
    alignments: List<TableAlignment>,
    widthsPx: List<Float>,
    padH: Float,
    padV: Float,
    density: Density,
) {
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
        cells.forEachIndexed { col, cell ->
            if (col > 0) {
                Box(Modifier.width(1.dp).fillMaxHeight().background(Color.Black))
            }
            val align = when (alignments.getOrElse(col) { TableAlignment.LEFT }) {
                TableAlignment.LEFT -> TextAlign.Start
                TableAlignment.CENTER -> TextAlign.Center
                TableAlignment.RIGHT -> TextAlign.End
            }
            Box(
                Modifier
                    .width(with(density) { widthsPx.getOrElse(col) { 0f }.toDp() })
                    .fillMaxHeight()
                    .padding(
                        horizontal = with(density) { padH.toDp() },
                        vertical = with(density) { padV.toDp() },
                    )
            ) {
                Text(
                    text = cell,
                    style = style,
                    color = Color.Black,
                    textAlign = align,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

/** Full-screen static panel for e-ink reading controls: text size, line spacing, margins. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EinkDisplayPanel(vm: AppViewModel, onClose: () -> Unit) {
    BackHandler(onBack = onClose)
    EinkScreen {
        EinkTopBar(
            title = "Reading display",
            navigation = { EinkButton("Close", onClick = onClose, modifier = Modifier.testTag("display-close")) },
        )
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState(), flingBehavior = NoFlingBehavior)
                .padding(16.dp),
        ) {
            Text(
                "Changes apply to e-ink reading immediately and keep your place in the note.",
                fontSize = 15.sp,
                lineHeight = 22.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Spacer(Modifier.height(14.dp))
            EinkDisplayStepper(
                title = "Text size",
                value = "${vm.readerTextSize} sp",
                decreaseLabel = "Smaller",
                increaseLabel = "Larger",
                decreaseEnabled = vm.readerTextSize > ReaderPrefsLimits.MIN_TEXT_SIZE,
                increaseEnabled = vm.readerTextSize < ReaderPrefsLimits.MAX_TEXT_SIZE,
                onDecrease = { vm.changeReaderTextSize(-1) },
                onIncrease = { vm.changeReaderTextSize(1) },
                decreaseTag = "reader-text-smaller",
                increaseTag = "reader-text-larger",
            )
            Spacer(Modifier.height(12.dp))
            EinkDisplayStepper(
                title = "Line spacing",
                value = formatSpacing(vm.readerLineSpacingTenths),
                decreaseLabel = "Tighter",
                increaseLabel = "Looser",
                decreaseEnabled = vm.readerLineSpacingTenths > ReaderPrefsLimits.MIN_LINE_SPACING_TENTHS,
                increaseEnabled = vm.readerLineSpacingTenths < ReaderPrefsLimits.MAX_LINE_SPACING_TENTHS,
                onDecrease = { vm.changeReaderLineSpacing(-1) },
                onIncrease = { vm.changeReaderLineSpacing(1) },
                decreaseTag = "reader-spacing-tighter",
                increaseTag = "reader-spacing-looser",
            )
            Spacer(Modifier.height(12.dp))
            EinkDisplayStepper(
                title = "Margins",
                value = "${vm.readerMargin} dp",
                decreaseLabel = "Narrower",
                increaseLabel = "Wider",
                decreaseEnabled = vm.readerMargin > ReaderPrefsLimits.MIN_MARGIN,
                increaseEnabled = vm.readerMargin < ReaderPrefsLimits.MAX_MARGIN,
                onDecrease = { vm.changeReaderMargin(-1) },
                onIncrease = { vm.changeReaderMargin(1) },
                decreaseTag = "reader-margin-narrower",
                increaseTag = "reader-margin-wider",
            )
            Spacer(Modifier.height(18.dp))
            Column(
                Modifier
                    .fillMaxWidth()
                    .border(1.dp, Color.Black, RoundedCornerShape(6.dp))
                    .padding(12.dp)
            ) {
                Text("Hardware keys", fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                Spacer(Modifier.height(6.dp))
                Text(
                    "Next page: Page Down, Right/Down arrow, Space, or Volume Down.\n" +
                        "Previous page: Page Up, Left/Up arrow, or Volume Up.",
                    fontSize = 14.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                )
            }
        }
    }
}

private fun formatSpacing(tenths: Int): String = "${tenths / 10}.${tenths % 10}×"

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EinkDisplayStepper(
    title: String,
    value: String,
    decreaseLabel: String,
    increaseLabel: String,
    decreaseEnabled: Boolean,
    increaseEnabled: Boolean,
    onDecrease: () -> Unit,
    onIncrease: () -> Unit,
    decreaseTag: String,
    increaseTag: String,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .border(2.dp, Color.Black, RoundedCornerShape(6.dp))
            .padding(12.dp)
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                title,
                fontSize = 16.sp,
                lineHeight = 22.sp,
                fontWeight = FontWeight.Bold,
                color = Color.Black,
                modifier = Modifier.weight(1f),
            )
            Text(value, fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        }
        Spacer(Modifier.height(8.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            EinkButton(
                text = decreaseLabel,
                onClick = onDecrease,
                enabled = decreaseEnabled,
                modifier = Modifier.testTag(decreaseTag),
            )
            EinkButton(
                text = increaseLabel,
                onClick = onIncrease,
                enabled = increaseEnabled,
                modifier = Modifier.testTag(increaseTag),
            )
        }
    }
}
