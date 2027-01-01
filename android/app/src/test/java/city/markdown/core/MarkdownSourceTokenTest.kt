package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkdownSourceTokenTest {
    @Test
    fun roundTripsDiverseInputsLosslessly() {
        val samples = listOf(
            "",
            "# Heading\n\nParagraph with **bold**, *italic*, `code`, __strong__, _em_\n",
            "```swift\nlet x = \"**not bold**\"\n```\n",
            "~~~\n# not heading\n~~~\n",
            "line1\r\nline2\r\n",
            "- [ ] task one\n- [x] task two\n  - [ ] nested\n",
            "Escapes: " + "\\" + "*not italic" + "\\" + "* and " + "\\" + "`not code" + "\\" + "`",
            "CJK 标题 **粗体** 与 e\u0301 combining",
            "**unclosed *nested* ``code``",
            "   ### indented heading\n    # four spaces not heading",
        )
        for (source in samples) {
            val lines = MarkdownSourceTokenizer.tokenize(source)
            assertEquals("roundtrip failed for \"" + source + "\"", source, MarkdownSourceTokenizer.joined(lines))
        }
    }

    @Test
    fun tokenizesHeadingsInlineStylesAndFences() {
        val lines = MarkdownSourceTokenizer.tokenize("## Title **bold** *it* `code`\n```\n**plain**\n```")
        assertEquals(4, lines.size)
        assertEquals(2, lines[0].headingLevel)
        assertEquals(MarkdownSourceToken(MarkdownSourceTokenKind.MARK, "##"), lines[0].tokens.first())
        assertTrue(lines[0].tokens.any { it.kind == MarkdownSourceTokenKind.BOLD && it.text == "bold" })
        assertTrue(lines[0].tokens.any { it.kind == MarkdownSourceTokenKind.ITALIC && it.text == "it" })
        assertTrue(lines[0].tokens.any { it.kind == MarkdownSourceTokenKind.CODE && it.text == "code" })
        assertEquals(listOf(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, "```")), lines[1].tokens)
        assertEquals(listOf(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, "**plain**")), lines[2].tokens)
        assertEquals(listOf(MarkdownSourceToken(MarkdownSourceTokenKind.PLAIN, "```")), lines[3].tokens)
    }

    @Test
    fun tokenizesCheckboxMarkersAndPreviewSymbols() {
        val lines = MarkdownSourceTokenizer.tokenize("- [ ] buy milk\n- [x] done")
        assertEquals(MarkdownSourceToken(MarkdownSourceTokenKind.CHECKBOX, "- [ ]"), lines[0].tokens.first())
        assertTrue(lines[0].tokens.any { it.kind == MarkdownSourceTokenKind.PLAIN && it.text == " buy milk" })
        assertEquals(MarkdownSourceToken(MarkdownSourceTokenKind.CHECKBOX, "- [x]"), lines[1].tokens.first())
        assertEquals("☐", TodoAppend.renderCheckboxMarker("- [ ] task"))
        assertEquals("☑", TodoAppend.renderCheckboxMarker("- [x] task"))
        assertEquals("☑", TodoAppend.renderCheckboxMarker("- [X] task"))
        assertEquals(null, TodoAppend.renderCheckboxMarker("- normal"))
    }
}
