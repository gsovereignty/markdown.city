package city.markdown.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Test

class MarkdownTableTest {
    @Test
    fun parsesPipeTableFromImportedNoteAndStopsAtBlankLine() {
        val lines = listOf(
            "| Time | Action | Owner | Success signal |",
            "|---|---|---|---|",
            "| Before join | One-line promise | Founder | Visitor can decide |",
            "| Day 0 | Welcome message | Greeter/bot | % completing first action |",
            "",
            "Following paragraph",
        )
        val parsed = MarkdownTables.parseAt(lines, 0)
        assertNotNull(parsed)
        val table = parsed!!.table
        assertEquals(listOf("Time", "Action", "Owner", "Success signal"), table.header)
        assertEquals(List(4) { TableAlignment.LEFT }, table.alignments)
        assertEquals(2, table.rows.size)
        assertEquals(listOf("Day 0", "Welcome message", "Greeter/bot", "% completing first action"), table.rows[1])
        assertEquals(4, parsed.nextIndex)
    }

    @Test
    fun parsesAlignmentRowAndNormalisesShortAndLongRows() {
        val lines = listOf(
            "| Left | Center | Right |",
            "|:---|:---:|---:|",
            "| a | **bold** | 1 |",
            "| b | c | d | ignored |",
        )
        val table = MarkdownTables.parseAt(lines, 0)!!.table
        assertEquals(listOf(TableAlignment.LEFT, TableAlignment.CENTER, TableAlignment.RIGHT), table.alignments)
        assertEquals(2, table.rows.size)
        assertEquals(listOf("a", "**bold**", "1"), table.rows[0])
        assertEquals(listOf("b", "c", "d"), table.rows[1])
    }

    @Test
    fun splitRowHandlesOuterPipesEscapedPipesAndEmptyCells() {
        assertEquals(listOf("a", "b"), MarkdownTables.splitRow("| a | b |"))
        assertEquals(listOf("a", "b"), MarkdownTables.splitRow("a | b"))
        assertEquals(listOf("a | b", "c"), MarkdownTables.splitRow("| a \\| b | c |"))
        assertEquals(listOf("a", "", "c"), MarkdownTables.splitRow("| a || c |"))
        assertEquals(listOf("a", "b |"), MarkdownTables.splitRow("| a | b \\|"))
        assertEquals(listOf("active-30d", "1,609"), MarkdownTables.splitRow("| active-30d | 1,609 |"))
    }

    @Test
    fun rejectsNonTablesAndMissingDelimiter() {
        assertNull(MarkdownTables.parseAt(listOf("plain text"), 0))
        assertNull(MarkdownTables.parseAt(listOf("a | b"), 0))
        assertNull(MarkdownTables.parseAt(listOf("| a | b |", "---"), 0))
        assertNull(MarkdownTables.parseAt(listOf("| a | b |", "| --- |"), 0))
        assertNull(MarkdownTables.parseAt(listOf("| a | b |", "| --- | nope |"), 0))
        assertNull(MarkdownTables.parseAt(listOf("| a | b |", "|---|---|"), 1))
    }

    @Test
    fun parsesEmptyTableAndRespectsStartOffset() {
        val lines = listOf(
            "Intro",
            "| Col |",
            "|---|",
            "| value |",
        )
        assertNull(MarkdownTables.parseAt(lines, 0))
        val parsed = MarkdownTables.parseAt(lines, 1)!!
        assertEquals(listOf("Col"), parsed.table.header)
        assertEquals(listOf(listOf("value")), parsed.table.rows)
        assertEquals(4, parsed.nextIndex)
    }

    @Test
    fun tableEndsAtOtherBlockStarts() {
        val lines = listOf(
            "| H1 | H2 |",
            "|---|---|",
            "| a | b |",
            "## Next heading",
            "| c | d |",
        )
        val parsed = MarkdownTables.parseAt(lines, 0)!!
        assertEquals(1, parsed.table.rows.size)
        assertEquals(3, parsed.nextIndex)
    }
}
