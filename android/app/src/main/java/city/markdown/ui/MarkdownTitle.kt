package city.markdown.ui

import city.markdown.core.Note

/** Derives a display title from markdown content: first heading, else the first non-empty line. */
fun deriveMarkdownTitle(body: String): String {
    val lines = normalizeLines(body).split("\n")
    val idx = titleLineIndex(lines)
    if (idx < 0) return ""
    return headingText(lines[idx]) ?: lines[idx].trim()
}

/** Title shown for a body + stored title pair: markdown heading first, then the stored title, then "(Untitled)". */
fun versionDisplayTitle(body: String, storedTitle: String): String =
    deriveMarkdownTitle(body).ifEmpty { storedTitle.ifEmpty { "(Untitled)" } }

/** Title shown in lists: markdown heading first, then the stored title, then "(Untitled)". */
fun noteDisplayTitle(note: Note): String = versionDisplayTitle(note.body, note.title)

/** Remaining body text for list snippets, with the line used as the title removed. */
fun noteBodySnippet(body: String): String {
    val lines = normalizeLines(body).split("\n")
    val idx = titleLineIndex(lines)
    return lines.filterIndexed { i, line -> i != idx && line.isNotBlank() }
        .joinToString(" ") { it.trim() }
}

private fun normalizeLines(body: String): String = body.replace("\r\n", "\n").replace('\r', '\n')

private fun titleLineIndex(lines: List<String>): Int {
    for ((i, line) in lines.withIndex()) {
        if (headingText(line) != null) return i
    }
    return lines.indexOfFirst { it.isNotBlank() }
}

private fun headingText(line: String): String? {
    var hashes = 0
    while (hashes < line.length && line[hashes] == '#') hashes++
    if (hashes !in 1..6) return null
    if (hashes >= line.length || !line[hashes].isWhitespace()) return null
    var text = line.substring(hashes).trim()
    while (text.endsWith("#")) {
        text = text.dropLast(1).trimEnd()
    }
    return text.ifEmpty { null }
}
