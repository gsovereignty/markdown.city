package city.markdown.core

/** Shared quick-append todo helper (MC-7). Append format is `- [ ] <text>`. */
object TodoAppend {
    const val PREFIX = "- [ ] "
    const val UNCHECKED = "☐"
    const val CHECKED = "☑"

    /** Normalizes quick-add input: trim, collapse newlines/blank lines to single spaces, reject empty. */
    fun normalize(text: String): String? {
        val unified = text.replace("\r\n", "\n").replace('\r', '\n')
        val joined = unified.split("\n")
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .joinToString(" ")
        val trimmed = joined.trim()
        return trimmed.ifEmpty { null }
    }

    /** Appends one task-list line, using a single newline separator when needed. Returns null for empty input. */
    fun appendTodo(body: String, text: String): String? {
        val normalized = normalize(text) ?: return null
        val line = PREFIX + normalized
        if (body.isEmpty()) return line
        if (body.endsWith("\n")) return body + line
        return body + "\n" + line
    }

    fun hasTodoTitle(storedTitle: String, derivedTitle: String): Boolean =
        storedTitle.trim().equals("todo", ignoreCase = true) || derivedTitle.trim().equals("todo", ignoreCase = true)

    fun hasTodoTag(note: Note): Boolean =
        note.tags.any { it.trim().equals("todo", ignoreCase = true) }

    /** Target resolution: newest note titled todo, else newest note tagged todo, else null (create). */
    fun resolveTodoTarget(notes: List<Note>, deriveTitle: (Note) -> String = { it.title }): Note? {
        val ordered = notes.sortedWith(compareByDescending<Note> { it.updatedAt }.thenBy { it.id })
        ordered.firstOrNull { hasTodoTitle(it.title, deriveTitle(it)) }?.let { return it }
        return ordered.firstOrNull { hasTodoTag(it) }
    }

    /** Converts leading task-list markers for Markdown preview rendering. */
    fun renderCheckboxMarker(text: String): String? {
        val normalized = text.trim()
        if (normalized.startsWith("- [ ]")) return UNCHECKED
        if (normalized.uppercase().startsWith("- [X]")) return CHECKED
        return null
    }
}
