package city.markdown.core

/** Shared quick-append inbox helper. Appends plain text (no checkbox) to the inbox note. */
object InboxAppend {
    const val HEADING = "# inbox"
    const val NOTE_TITLE = "inbox"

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

    /** Appends one plain-text line, using a single newline separator when needed. Returns null for empty input. */
    fun appendItem(body: String, text: String): String? {
        val normalized = normalize(text) ?: return null
        if (body.isEmpty()) return normalized
        if (body.endsWith("\n")) return body + normalized
        return body + "\n" + normalized
    }

    fun hasInboxTitle(storedTitle: String, derivedTitle: String): Boolean =
        storedTitle.trim().equals("inbox", ignoreCase = true) || derivedTitle.trim().equals("inbox", ignoreCase = true)

    fun hasInboxTag(note: Note): Boolean =
        note.tags.any { it.trim().equals("inbox", ignoreCase = true) }

    /** Target resolution: newest note titled inbox, else newest note tagged inbox, else null (create). */
    fun resolveInboxTarget(notes: List<Note>, deriveTitle: (Note) -> String = { it.title }): Note? {
        val ordered = notes.sortedWith(compareByDescending<Note> { it.updatedAt }.thenBy { it.id })
        ordered.firstOrNull { hasInboxTitle(it.title, deriveTitle(it)) }?.let { return it }
        return ordered.firstOrNull { hasInboxTag(it) }
    }
}
