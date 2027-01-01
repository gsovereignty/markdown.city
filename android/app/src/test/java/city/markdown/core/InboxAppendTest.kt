package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class InboxAppendTest {
    @Test
    fun normalizesAndAppendsPlainTextWithoutCheckbox() {
        assertNull(InboxAppend.normalize("  \n\t "))
        assertEquals("buy milk and eggs", InboxAppend.normalize("  buy milk\nand eggs  "))
        assertEquals("thing", InboxAppend.appendItem("", "  thing "))
        assertEquals("# inbox\na b", InboxAppend.appendItem("# inbox", "a\n\nb"))
        assertEquals("x\ny", InboxAppend.appendItem("x\n", "y"))
        assertEquals("x\r\nk", InboxAppend.appendItem("x\r\n", "k"))
        assertNull(InboxAppend.appendItem("x", "  \n "))
        val appended = InboxAppend.appendItem("# inbox", "pay rent")!!
        assertEquals("# inbox\npay rent", appended)
        assertFalse(appended.contains("- [ ]"))
    }

    @Test
    fun resolvesTargetTitleThenTagNewestFirst() {
        fun note(id: String, title: String, body: String, tags: List<String> = emptyList(), updated: Long) =
            Note(id, title, body, tags, 1L, updated, false, 1L, 0, "device", "op")
        val tagged = note("tagged", "Shopping", "# Shopping", listOf("inbox"), 50)
        val olderTitled = note("old", "inbox", "# inbox", updated = 10)
        val newerDerived = note("new", "Other", "# Inbox", updated = 30)
        fun deriveTitle(n: Note): String {
            val first = n.body.lines().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
            return first.removePrefix("#").trim()
        }
        val resolve: (List<Note>) -> Note? = { notes -> InboxAppend.resolveInboxTarget(notes) { deriveTitle(it) } }
        assertEquals("new", resolve(listOf(tagged, olderTitled, newerDerived))?.id)
        assertEquals("old", resolve(listOf(tagged, olderTitled))?.id)
        assertEquals("tagged", resolve(listOf(tagged))?.id)
        assertNull(resolve(listOf(note("x", "Other", "plain", listOf("work"), 1))))
    }
}
