package city.markdown.ui

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.unit.sp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class MarkdownHeadingLineHeightTest {
    @Test
    fun headingLineHeightsScaleByLevel() {
        assertEquals(36.sp, markdownHeadingLineHeight(1))
        assertEquals(30.sp, markdownHeadingLineHeight(2))
        assertEquals(26.sp, markdownHeadingLineHeight(3))
        assertEquals(24.sp, markdownHeadingLineHeight(4))
        assertEquals(21.sp, markdownHeadingLineHeight(5))
        assertEquals(21.sp, markdownHeadingLineHeight(6))
    }

    @Test
    fun transformationAppliesParagraphLineHeightToHeadingLinesOnly() {
        val source = "# Long heading\nplain line\n## Second"
        val transformed: TransformedText = MarkdownSourceVisualTransformation().filter(AnnotatedString(source))
        assertEquals(source, transformed.text.text)
        val byStart = transformed.text.paragraphStyles.associateBy { it.start }
        assertEquals(36.sp, byStart.getValue(0).item.lineHeight)
        assertEquals(30.sp, byStart.getValue(26).item.lineHeight)
        assertFalse("plain lines should not receive a heading line height", byStart.containsKey(15))
    }
}
