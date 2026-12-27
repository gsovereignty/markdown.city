package city.markdown.core

/** In-memory NoteStore implementing the same conflict rule as the SQLite store (for JVM-side tests). */
class TestStore : NoteStore {
    private val settings = LinkedHashMap<String, String>()
    private val ops = LinkedHashMap<String, Operation>() // key = noteId + "|" + opId
    private val rumorIds = HashSet<String>()
    private val notes = LinkedHashMap<String, Note>()
    private val outbox = ArrayList<OutboxEntry>()
    private val processed = HashSet<String>()
    private var seq = 0L

    override fun getSetting(key: String): String? = settings[key]
    override fun setSetting(key: String, value: String) { settings[key] = value }

    private fun sorted(includeDeleted: Boolean): List<Note> =
        notes.values.filter { includeDeleted || !it.deleted }.sortedWith(compareByDescending<Note> { it.updatedAt }.thenBy { it.id })

    override fun listNotes(): List<Note> = sorted(false)

    override fun searchNotes(query: String): List<Note> {
        val needle = query.trim().lowercase()
        if (needle.isEmpty()) return listNotes()
        // A leading '#' is accepted for tag matching ("#tagged-only" -> tag "tagged-only").
        val tagNeedle = if (needle.startsWith("#")) needle.substring(1) else needle
        return sorted(false).filter { n ->
            n.title.lowercase().contains(needle) || n.body.lowercase().contains(needle) ||
                (tagNeedle.isNotEmpty() && n.tags.any { it.lowercase().contains(tagNeedle) })
        }
    }

    override fun getNote(id: String): Note? = notes[id]
    override fun opCount(): Int = ops.size
    override fun outboxPendingCount(): Int = outbox.count { !it.published }

    override fun applyOperation(op: Operation, rumorId: String): Boolean {
        val key = op.id + "|" + op.opId
        if (ops.containsKey(key) || rumorIds.contains(rumorId)) return false
        ops[key] = op
        rumorIds.add(rumorId)
        recompute(op.id)
        return true
    }

    private fun recompute(noteId: String) {
        val winner = ops.values.filter { it.id == noteId }.maxWithOrNull { a, b -> Operation.compare(a, b) } ?: return
        val existing = notes[noteId]
        notes[noteId] = if (winner.op == "delete") {
            Note(noteId, "", "", emptyList(), winner.createdAt ?: existing?.createdAt ?: 0L, winner.ts, true, winner.ts, winner.rank, winner.device, winner.opId)
        } else {
            Note(noteId, winner.title ?: "", winner.body ?: "", winner.tags ?: emptyList(), winner.createdAt ?: 0L, winner.ts, false, winner.ts, winner.rank, winner.device, winner.opId)
        }
    }

    override fun allOps(noteId: String): List<Operation> =
        ops.values.filter { it.id == noteId }.sortedWith { a, b -> Operation.compare(a, b) }

    override fun pendingOutbox(): List<OutboxEntry> = outbox.filter { !it.published }

    override fun markPublished(wrapEventId: String) {
        for (i in outbox.indices) if (outbox[i].wrapEventId == wrapEventId) outbox[i] = outbox[i].copy(published = true)
    }

    override fun isProcessed(eventId: String): Boolean = processed.contains(eventId)

    override fun markProcessed(eventId: String, at: Long) { processed.add(eventId) }

    override fun storeLocalOperation(op: Operation, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        applyOperation(op, rumorId)
        val wid = wrap.id!!
        outbox.add(OutboxEntry(seq++, op.id, op.opId, wid, wrapJson, false, now))
        processed.add(wid)
    }

    fun lastOutbox(): OutboxEntry = outbox.last()
    fun allOutbox(): List<OutboxEntry> = outbox.toList()
    override fun close() {}
}
