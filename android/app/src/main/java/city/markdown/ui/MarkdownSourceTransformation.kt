package city.markdown.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.ParagraphStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import city.markdown.core.MarkdownSourceLine
import city.markdown.core.MarkdownSourceToken
import city.markdown.core.MarkdownSourceTokenKind
import city.markdown.core.MarkdownSourceTokenizer

/**
 * Style-only [VisualTransformation] for live-styled Markdown source editing (MC-1).
 *
 * Raw Markdown source stays the editable text: the transformation adds [SpanStyle] ranges only
 * and returns [OffsetMapping.Identity], so every character and cursor offset is unchanged.
 * Tokenization and styling are cached for the last source string so selection updates and
 * recomposition do not re-tokenize large notes.
 *
 * Kept isolated in this class so a future Compose upgrade can migrate to TextFieldState +
 * OutputTransformation without touching the screens.
 */
/** Line height for a heading line so wrapped larger heading spans never overlap vertically. */
internal fun markdownHeadingLineHeight(level: Int): TextUnit = when (level) {
    1 -> 36.sp
    2 -> 30.sp
    3 -> 26.sp
    4 -> 24.sp
    else -> 21.sp
}

class MarkdownSourceVisualTransformation(
    private val markerColor: Color = Color.Unspecified,
    private val checkboxColor: Color = Color.Unspecified,
    private val codeBackground: Color? = null,
) : VisualTransformation {
    private var cachedSource: String? = null
    private var cachedLines: List<MarkdownSourceLine>? = null
    private var cachedStyled: AnnotatedString? = null

    override fun filter(text: AnnotatedString): TransformedText {
        val source = text.text
        val styled = if (source == cachedSource && cachedLines != null && cachedStyled != null) {
            cachedStyled!!
        } else {
            val lines = MarkdownSourceTokenizer.tokenize(source)
            val built = buildStyled(source, lines)
            cachedSource = source
            cachedLines = lines
            cachedStyled = built
            built
        }
        return TransformedText(styled, OffsetMapping.Identity)
    }

    private fun buildStyled(source: String, lines: List<MarkdownSourceLine>): AnnotatedString {
        val rawLines = source.split("\n")
        val builder = AnnotatedString.Builder(source.length)
        var fenceChar: Char? = null
        var fenceLength = 0
        for ((index, line) in lines.withIndex()) {
            if (index > 0) builder.append('\n')
            val raw = rawLines.getOrElse(index) { "" }
            val fence = fenceMatch(raw)
            var fencedLine = false
            if (fenceChar != null) {
                fencedLine = true
                if (fence != null && fence.first == fenceChar && fence.second >= fenceLength && fence.third.isBlank()) {
                    fenceChar = null
                    fenceLength = 0
                }
            } else if (fence != null) {
                fenceChar = fence.first
                fenceLength = fence.second
                fencedLine = true
            }
            val lineStart = builder.length
            val heading = line.headingLevel?.let { headingStyle(it) }
            for (token in line.tokens) {
                val style = tokenStyle(token, heading, fencedLine)
                if (style != null) {
                    builder.pushStyle(style)
                    builder.append(token.text)
                    builder.pop()
                } else {
                    builder.append(token.text)
                }
            }
            val level = line.headingLevel
            if (level != null && builder.length > lineStart) {
                builder.addStyle(
                    ParagraphStyle(lineHeight = markdownHeadingLineHeight(level)),
                    lineStart,
                    builder.length,
                )
            }
        }
        val result = builder.toAnnotatedString()
        // Lossless guarantee: never change the visible/cursor-mapped character sequence.
        return if (result.text == source) result else AnnotatedString(source)
    }

    private fun tokenStyle(
        token: MarkdownSourceToken,
        heading: SpanStyle?,
        fencedLine: Boolean,
    ): SpanStyle? {
        val base = heading ?: SpanStyle()
        val extra: SpanStyle = when (token.kind) {
            MarkdownSourceTokenKind.PLAIN ->
                if (fencedLine) SpanStyle(fontFamily = FontFamily.Monospace) else SpanStyle()
            MarkdownSourceTokenKind.BOLD -> SpanStyle(fontWeight = FontWeight.Bold)
            MarkdownSourceTokenKind.ITALIC -> SpanStyle(fontStyle = FontStyle.Italic)
            MarkdownSourceTokenKind.CODE -> SpanStyle(
                fontFamily = FontFamily.Monospace,
                background = codeBackground ?: Color.Unspecified,
            )
            MarkdownSourceTokenKind.MARK ->
                if (markerColor != Color.Unspecified) SpanStyle(color = markerColor) else SpanStyle()
            MarkdownSourceTokenKind.CHECKBOX -> SpanStyle(
                fontWeight = FontWeight.Bold,
                color = if (checkboxColor != Color.Unspecified) checkboxColor else Color.Unspecified,
            )
        }
        val merged = base.merge(extra)
        return if (merged == SpanStyle()) null else merged
    }

    private fun headingStyle(level: Int): SpanStyle {
        val size = when (level) {
            1 -> 28.sp
            2 -> 23.sp
            3 -> 20.sp
            4 -> 18.sp
            else -> 16.sp
        }
        return SpanStyle(fontSize = size, fontWeight = FontWeight.Bold)
    }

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
}
