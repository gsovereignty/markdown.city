package city.markdown.ui

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkdownInlineTest {
    private fun AnnotatedString.spanText(range: AnnotatedString.Range<SpanStyle>): String =
        text.substring(range.start, range.end)

    @Test
    fun linksRenderLabelWithUnderlineStyle() {
        val out = inlineMarkdown("See [Example](https://example.com) now")
        assertEquals("See Example now", out.text)
        assertTrue(out.spanStyles.any { it.item.textDecoration == TextDecoration.Underline && out.spanText(it) == "Example" })
    }

    @Test
    fun underscoreItalicAndBoldStyles() {
        val out = inlineMarkdown("_under_ and __strong__ and *it* and **bold**")
        assertEquals("under and strong and it and bold", out.text)
        val italic = out.spanStyles.filter { it.item.fontStyle == FontStyle.Italic }.map { out.spanText(it) }
        assertEquals(listOf("under", "it"), italic)
        val bold = out.spanStyles.filter { it.item.fontWeight == FontWeight.Bold }.map { out.spanText(it) }
        assertEquals(listOf("strong", "bold"), bold)
    }

    @Test
    fun codeStrikeAndUnicode() {
        val out = inlineMarkdown("~~gone~~ `code` café 🚀")
        assertEquals("gone code café 🚀", out.text)
        assertTrue(out.spanStyles.any { it.item.textDecoration == TextDecoration.LineThrough && out.spanText(it) == "gone" })
        assertTrue(out.spanStyles.any { it.item.fontFamily != null && out.spanText(it) == "code" })
    }

    @Test
    fun plainTextWithoutMarkupIsUnchanged() {
        val out = inlineMarkdown("plain 🚀 text")
        assertEquals("plain 🚀 text", out.text)
        assertTrue(out.spanStyles.isEmpty())
        assertNotNull(out)
    }
}
