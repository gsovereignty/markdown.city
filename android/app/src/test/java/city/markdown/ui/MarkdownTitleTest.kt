package city.markdown.ui

import city.markdown.core.Note
import org.junit.Assert.assertEquals
import org.junit.Test

class MarkdownTitleTest {
    private fun note(title: String, body: String) =
        Note("id", title, body, emptyList(), 1L, 1L, false, 1L, 0, "device", "op")

    @Test
    fun derivesHeadingAsTitleAndRemovesItFromSnippet() {
        val body = "# Direction 4\n\n**Data collected:** today\nMore details"
        assertEquals("Direction 4", deriveMarkdownTitle(body))
        assertEquals("**Data collected:** today More details", noteBodySnippet(body))
        assertEquals("Direction 4", noteDisplayTitle(note("stored title", body)))
    }

    @Test
    fun fallsBackToFirstNonEmptyLineWhenNoHeading() {
        val body = "\nFirst line of the note\nsecond line"
        assertEquals("First line of the note", deriveMarkdownTitle(body))
        assertEquals("second line", noteBodySnippet(body))
    }

    @Test
    fun handlesWindowsLineEndingsAndClosingHashes() {
        assertEquals("Heading", deriveMarkdownTitle("Intro\r\n\r\n## Heading ##\r\nbody"))
        assertEquals("Intro body", noteBodySnippet("Intro\r\n\r\n## Heading ##\r\nbody"))
    }

    @Test
    fun emptyBodyFallsBackToStoredTitleOrUntitled() {
        assertEquals("", deriveMarkdownTitle(""))
        assertEquals("", noteBodySnippet(""))
        assertEquals("Stored", noteDisplayTitle(note("Stored", "")))
        assertEquals("(Untitled)", noteDisplayTitle(note("", "")))
    }
}
