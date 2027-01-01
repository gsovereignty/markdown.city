package city.markdown.core

/** Local-only comparison between a note and its last published snapshot (mirrors web compare.ts). */
object PublicCompare {
    data class DiffLine(val kind: String, val text: String)

    data class PublishedDiffSummary(
        val changed: Boolean,
        val changes: List<String>,
        val diff: List<DiffLine>,
        val addedLines: Int,
        val removedLines: Int,
    )

    const val MAX_DIFF_LINES = 400

    private fun splitLines(text: String): List<String> = if (text.isEmpty()) emptyList() else text.split("\n")

    /** Line-based LCS diff capped for UI display; oversized bodies fall back to a block diff. */
    fun diffLines(before: String, after: String): List<DiffLine> {
        val a = splitLines(before)
        val b = splitLines(after)
        if (a.size > MAX_DIFF_LINES || b.size > MAX_DIFF_LINES) {
            val out = ArrayList<DiffLine>(a.size + b.size)
            for (text in a) out.add(DiffLine("removed", text))
            for (text in b) out.add(DiffLine("added", text))
            return out
        }
        val n = a.size
        val m = b.size
        val table = Array(n + 1) { IntArray(m + 1) }
        for (i in n - 1 downTo 0) {
            for (j in m - 1 downTo 0) {
                table[i][j] = if (a[i] == b[j]) table[i + 1][j + 1] + 1 else maxOf(table[i + 1][j], table[i][j + 1])
            }
        }
        val out = ArrayList<DiffLine>()
        var i = 0
        var j = 0
        while (i < n && j < m) {
            if (a[i] == b[j]) {
                out.add(DiffLine("same", a[i]))
                i++
                j++
            } else if (table[i + 1][j] >= table[i][j + 1]) {
                out.add(DiffLine("removed", a[i]))
                i++
            } else {
                out.add(DiffLine("added", b[j]))
                j++
            }
        }
        while (i < n) {
            out.add(DiffLine("removed", a[i]))
            i++
        }
        while (j < m) {
            out.add(DiffLine("added", b[j]))
            j++
        }
        return out
    }

    /** Compares a local saved note + metadata against the stored last-published snapshot. */
    fun comparePublishedState(
        state: PublicPublishState,
        noteTitle: String,
        noteBody: String,
        noteTags: List<String>,
        metadataInput: PublicDocument.PublishMetadataInput? = null,
        allowLoopback: Boolean = false,
    ): PublishedDiffSummary {
        val metadata = if (metadataInput != null) {
            PublicDocument.normalizePublishMetadata(metadataInput, allowLoopback)
        } else {
            PublicDocument.normalizePublishMetadata(
                PublicDocument.PublishMetadataInput(state.metadata.summary, state.metadata.image, state.metadata.language),
                allowLoopback,
            )
        }
        val changes = ArrayList<String>()
        if (PublicDocument.sanitizeTitle(state.title) != PublicDocument.sanitizeTitle(noteTitle)) changes.add("title")
        if (state.body != noteBody) changes.add("body")
        if (PublicDocument.sanitizeTags(state.tags) != PublicDocument.sanitizeTags(noteTags)) changes.add("tags")
        val previous = PublicDocument.normalizePublishMetadata(
            PublicDocument.PublishMetadataInput(state.metadata.summary, state.metadata.image, state.metadata.language),
            allowLoopback,
        )
        if (PublicDocument.sanitizeSummary(previous.summary) != metadata.summary) changes.add("summary")
        if (previous.image != metadata.image) changes.add("cover image")
        if (previous.language != metadata.language) changes.add("language")
        val diff = diffLines(state.body, noteBody)
        var added = 0
        var removed = 0
        for (line in diff) {
            if (line.kind == "added") added++
            else if (line.kind == "removed") removed++
        }
        return PublishedDiffSummary(
            changed = changes.isNotEmpty(),
            changes = changes,
            diff = diff,
            addedLines = added,
            removedLines = removed,
        )
    }
}
