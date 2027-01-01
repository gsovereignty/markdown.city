package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TodoAppendTest {
    @Test
    fun normalizesAndAppendsWithSingleSeparator() {
        assertEquals("- [ ] buy milk", TodoAppend.appendTodo("", "  buy milk  "))
        assertEquals("# todo\n- [ ] a b", TodoAppend.appendTodo("# todo", "a\n\nb"))
        assertEquals("x\n- [ ] y", TodoAppend.appendTodo("x\n", "y"))
        assertEquals("x\r\n- [ ] y", TodoAppend.appendTodo("x\r\n", "y"))
        assertNull(TodoAppend.appendTodo("x", "  \n  "))
        var body = "# todo"
        for (i in 1..3) body = TodoAppend.appendTodo(body, "item $i")!!
        assertEquals("# todo\n- [ ] item 1\n- [ ] item 2\n- [ ] item 3", body)
    }

    @Test
    fun resolvesTargetTitleThenTagNewestFirst() {
        fun note(id: String, title: String, body: String, tags: List<String> = emptyList(), updated: Long) =
            Note(id, title, body, tags, 1L, updated, false, 1L, 0, "device", "op")
        val tagged = note("tagged", "Shopping", "# Shopping", listOf("todo"), 50)
        val olderTitled = note("old", "todo", "# todo", updated = 10)
        val newerDerived = note("new", "Other", "# Todo", updated = 30)
        fun deriveTitle(n: Note): String {
            val first = n.body.lines().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
            return first.removePrefix("#").trim()
        }
        val resolve: (List<Note>) -> Note? = { notes -> TodoAppend.resolveTodoTarget(notes) { deriveTitle(it) } }
        assertEquals("new", resolve(listOf(tagged, olderTitled, newerDerived))?.id)
        assertEquals("old", resolve(listOf(tagged, olderTitled))?.id)
        assertEquals("tagged", resolve(listOf(tagged))?.id)
        assertNull(resolve(listOf(note("x", "Other", "plain", listOf("work"), 1))))
    }
}
