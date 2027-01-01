package city.markdown.core

/** In-memory NoteStore implementing the same conflict rule as the SQLite store (for JVM-side tests). */
class TestStore : NoteStore {
    private val settings = LinkedHashMap<String, String>()
    private val ops = LinkedHashMap<String, Operation>() // key = noteId + "|" + opId
    private val rumorIds = HashSet<String>()
    private val notes = LinkedHashMap<String, Note>()
    private val outbox = ArrayList<OutboxEntry>()
    private val processed = HashSet<String>()
    private val sidecars = ArrayList<Pair<Sidecar, String>>() // (sidecar, rumorId)
    private val clientStates = LinkedHashMap<String, Pair<ClientState, String>>() // deviceId -> (state, rumorId)
    private var seq = 0L

    override fun getSetting(key: String): String? = settings[key]
    override fun setSetting(key: String, value: String) { settings[key] = value }

    private fun sorted(includeDeleted: Boolean): List<Note> =
        notes.values.filter { includeDeleted || !it.deleted }.sortedWith(compareByDescending<Note> { it.updatedAt }.thenBy { it.id })

    override fun listNotes(): List<Note> = sorted(false)

    override fun listDeletedNotes(): List<Note> =
        notes.values.filter { it.deleted }.sortedWith(compareByDescending<Note> { it.updatedAt }.thenBy { it.id })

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
    override fun hasPendingOutbox(noteId: String): Boolean = outbox.any { it.noteId == noteId && !it.published }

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

    override fun applySidecar(sidecar: Sidecar, rumorId: String): Boolean {
        if (sidecars.any { it.second == rumorId || (it.first.id == sidecar.id && it.first.opId == sidecar.opId) }) return false
        sidecars.add(Pair(sidecar, rumorId))
        return true
    }

    override fun sidecarFor(noteId: String, contentHash: String): Sidecar? =
        sidecars.map { it.first }.filter { it.id == noteId && it.contentHash == contentHash }
            .maxWithOrNull { a, b -> Sidecar.compare(a, b) }

    override fun displaySidecar(noteId: String): Sidecar? {
        val note = getNote(noteId) ?: return null
        if (note.deleted) return null
        return sidecarFor(noteId, Sidecar.contentHash(note))
    }

    override fun allSidecars(noteId: String): List<Sidecar> =
        sidecars.map { it.first }.filter { it.id == noteId }.sortedWith { a, b -> Sidecar.compare(a, b) }

    override fun sidecarCount(): Int = sidecars.size

    override fun latestSidecarGeneratedAt(noteId: String, contentHash: String): Long? =
        sidecars.map { it.first }.filter { it.id == noteId && it.contentHash == contentHash }.maxOfOrNull { it.generatedAt }

    override fun clearProcessedEvents() { processed.clear() }

    override fun storeLocalSidecar(sidecar: Sidecar, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        applySidecar(sidecar, rumorId)
        val wid = wrap.id!!
        outbox.add(OutboxEntry(seq++, sidecar.id, sidecar.opId, wid, wrapJson, false, now))
        processed.add(wid)
    }

    override fun applyClientState(state: ClientState, rumorId: String): Boolean {
        if (clientStates.values.any { it.second == rumorId }) return false
        val existing = clientStates[state.device]
        if (existing != null && ClientState.mergeCompare(state, rumorId, existing.first, existing.second) <= 0) return false
        clientStates[state.device] = Pair(state, rumorId)
        return true
    }

    override fun clientStateFor(deviceId: String): ClientState? = clientStates[deviceId]?.first

    override fun listClientStates(): List<ClientState> =
        clientStates.values.map { it.first }.sortedBy { it.device }

    override fun frontierOps(): Map<String, FrontierEntry> {
        val out = LinkedHashMap<String, FrontierEntry>()
        val byDevice = ops.values.groupBy { it.device }
        for ((device, list) in byDevice) {
            val latest = list.maxWithOrNull { a, b -> Operation.compare(a, b) } ?: continue
            out[device] = FrontierEntry(list.size.toLong(), OperationKey.of(latest))
        }
        return out
    }

    override fun sidecarOpExists(noteId: String, opId: String): Boolean =
        sidecars.any { it.first.id == noteId && it.first.opId == opId }

    override fun storeLocalClientState(state: ClientState, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        applyClientState(state, rumorId)
        val wid = wrap.id!!
        outbox.add(OutboxEntry(seq++, "client:" + state.device, "client-state-" + state.seq, wid, wrapJson, false, now))
        processed.add(wid)
    }

    fun lastOutbox(): OutboxEntry = outbox.last()
    fun allOutbox(): List<OutboxEntry> = outbox.toList()
    fun processedCount(): Int = processed.size
    override fun close() {}
}
