package city.markdown.core

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive

data class OutboxEntry(
    val seq: Long,
    val noteId: String,
    val opId: String,
    val wrapEventId: String,
    val wrapJson: String,
    val published: Boolean,
    val createdAt: Long,
)

interface NoteStore {
    fun getSetting(key: String): String?
    fun setSetting(key: String, value: String)
    fun listNotes(): List<Note>
    fun listDeletedNotes(): List<Note>
    fun searchNotes(query: String): List<Note>
    fun getNote(id: String): Note?
    fun opCount(): Int
    fun outboxPendingCount(): Int
    fun hasPendingOutbox(noteId: String): Boolean
    fun applyOperation(op: Operation, rumorId: String): Boolean
    fun allOps(noteId: String): List<Operation>
    fun pendingOutbox(): List<OutboxEntry>
    fun markPublished(wrapEventId: String)
    fun isProcessed(eventId: String): Boolean
    fun markProcessed(eventId: String, at: Long)
    fun storeLocalOperation(op: Operation, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long)
    // mc2 sidecars (note_meta)
    fun applySidecar(sidecar: Sidecar, rumorId: String): Boolean
    fun sidecarFor(noteId: String, contentHash: String): Sidecar?
    fun displaySidecar(noteId: String): Sidecar?
    fun allSidecars(noteId: String): List<Sidecar>
    fun sidecarCount(): Int
    fun latestSidecarGeneratedAt(noteId: String, contentHash: String): Long?
    fun clearProcessedEvents()
    fun storeLocalSidecar(sidecar: Sidecar, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long)
    // mc3 client-state records (client_states)
    fun applyClientState(state: ClientState, rumorId: String): Boolean
    fun clientStateFor(deviceId: String): ClientState?
    fun listClientStates(): List<ClientState>
    fun frontierOps(): Map<String, FrontierEntry>
    fun storeLocalClientState(state: ClientState, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long)
    fun sidecarOpExists(noteId: String, opId: String): Boolean
    fun close()
}

class AndroidSQLiteStore(context: Context, dbName: String?) : SQLiteOpenHelper(context, dbName, null, 3), NoteStore {
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS notes(
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                tags TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0,
                win_ts INTEGER NOT NULL,
                win_rank INTEGER NOT NULL,
                win_device TEXT NOT NULL,
                win_op_id TEXT NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS ops(
                note_id TEXT NOT NULL,
                op_id TEXT NOT NULL,
                rumor_id TEXT NOT NULL UNIQUE,
                op_json TEXT NOT NULL,
                ts INTEGER NOT NULL,
                rank INTEGER NOT NULL,
                device TEXT NOT NULL,
                PRIMARY KEY(note_id, op_id)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS outbox(
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                note_id TEXT NOT NULL,
                op_id TEXT NOT NULL,
                wrap_event_id TEXT NOT NULL UNIQUE,
                wrap_json TEXT NOT NULL,
                published INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS processed_events(
                event_id TEXT PRIMARY KEY,
                received_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS settings(
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(deleted, updated_at DESC)")
        createNoteMeta(db)
        createClientStates(db)
        val sv = ContentValues().apply { put("key", "schema_version"); put("value", "3") }
        db.insertWithOnConflict("settings", null, sv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    private fun createClientStates(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS client_states(
                device_id TEXT PRIMARY KEY,
                rumor_id TEXT NOT NULL UNIQUE,
                platform TEXT NOT NULL,
                version_name TEXT NOT NULL,
                version_code INTEGER NOT NULL,
                git_commit TEXT NOT NULL,
                build_type TEXT NOT NULL,
                capabilities_json TEXT NOT NULL,
                seq INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                last_synced_at INTEGER NOT NULL,
                state_json TEXT NOT NULL,
                received_at INTEGER NOT NULL
            )
        """.trimIndent())
    }

    private fun createNoteMeta(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS note_meta(
                note_id TEXT NOT NULL,
                op_id TEXT NOT NULL,
                rumor_id TEXT NOT NULL UNIQUE,
                content_hash TEXT NOT NULL,
                sidecar_json TEXT NOT NULL,
                generated_at INTEGER NOT NULL,
                device TEXT NOT NULL,
                PRIMARY KEY(note_id, op_id)
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_note_meta_lookup ON note_meta(note_id, content_hash)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) {
            createNoteMeta(db)
        }
        if (oldVersion < 3) {
            createClientStates(db)
            val cv = ContentValues().apply { put("key", "schema_version"); put("value", "3") }
            db.insertWithOnConflict("settings", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
        }
    }

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.enableWriteAheadLogging()
    }

    @Synchronized
    override fun getSetting(key: String): String? {
        readableDatabase.rawQuery("SELECT value FROM settings WHERE key=?", arrayOf(key)).use { c ->
            return if (c.moveToFirst()) c.getString(0) else null
        }
    }

    @Synchronized
    override fun setSetting(key: String, value: String) {
        val cv = ContentValues().apply { put("key", key); put("value", value) }
        writableDatabase.insertWithOnConflict("settings", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    private fun rowToNote(c: Cursor): Note {
        val tagsJson = c.getString(3)
        val tags = try {
            (KJ.parseToJsonElement(tagsJson) as JsonArray).map { (it as JsonPrimitive).content }
        } catch (e: Exception) {
            emptyList()
        }
        return Note(
            id = c.getString(0),
            title = c.getString(1),
            body = c.getString(2),
            tags = tags,
            createdAt = c.getLong(4),
            updatedAt = c.getLong(5),
            deleted = c.getLong(6) != 0L,
            winTs = c.getLong(7),
            winRank = c.getInt(8),
            winDevice = c.getString(9),
            winOpId = c.getString(10),
        )
    }

    private val NOTE_COLS = "id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id"

    @Synchronized
    override fun listNotes(): List<Note> {
        val out = ArrayList<Note>()
        readableDatabase.rawQuery("SELECT $NOTE_COLS FROM notes WHERE deleted=0 ORDER BY updated_at DESC, id ASC", null).use { c ->
            while (c.moveToNext()) out.add(rowToNote(c))
        }
        return out
    }

    @Synchronized
    override fun listDeletedNotes(): List<Note> {
        val out = ArrayList<Note>()
        readableDatabase.rawQuery("SELECT $NOTE_COLS FROM notes WHERE deleted=1 ORDER BY updated_at DESC, id ASC", null).use { c ->
            while (c.moveToNext()) out.add(rowToNote(c))
        }
        return out
    }

    @Synchronized
    override fun searchNotes(query: String): List<Note> {
        val q = query.trim()
        if (q.isEmpty()) return listNotes()
        val needle = q.lowercase()
        // A leading '#' is accepted for tag matching ("#tagged-only" -> tag "tagged-only").
        val tagNeedle = if (needle.startsWith("#")) needle.substring(1) else needle
        // SQLite's lower() only folds ASCII, so queries containing non-ASCII characters fall
        // back to full Unicode case-insensitive substring matching in memory (order preserved).
        if (q.any { it.code > 0x7F }) {
            return listNotes().filter { n ->
                n.title.lowercase().contains(needle) || n.body.lowercase().contains(needle) ||
                    (tagNeedle.isNotEmpty() && n.tags.any { it.lowercase().contains(tagNeedle) })
            }
        }
        val like = "%" + escapeLike(needle) + "%"
        val out = ArrayList<Note>()
        if (tagNeedle.isEmpty()) {
            readableDatabase.rawQuery(
                "SELECT $NOTE_COLS FROM notes WHERE deleted=0 AND (lower(title) LIKE ? ESCAPE '\\' OR lower(body) LIKE ? ESCAPE '\\') ORDER BY updated_at DESC, id ASC",
                arrayOf(like, like)
            ).use { c ->
                while (c.moveToNext()) out.add(rowToNote(c))
            }
        } else {
            val tagLike = "%" + escapeLike(tagNeedle) + "%"
            readableDatabase.rawQuery(
                "SELECT $NOTE_COLS FROM notes WHERE deleted=0 AND (lower(title) LIKE ? ESCAPE '\\' OR lower(body) LIKE ? ESCAPE '\\' OR lower(tags) LIKE ? ESCAPE '\\') ORDER BY updated_at DESC, id ASC",
                arrayOf(like, like, tagLike)
            ).use { c ->
                while (c.moveToNext()) out.add(rowToNote(c))
            }
        }
        return out
    }

    private fun escapeLike(s: String): String = s.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

    @Synchronized
    override fun getNote(id: String): Note? {
        readableDatabase.rawQuery("SELECT $NOTE_COLS FROM notes WHERE id=?", arrayOf(id)).use { c ->
            return if (c.moveToFirst()) rowToNote(c) else null
        }
    }

    @Synchronized
    override fun opCount(): Int {
        readableDatabase.rawQuery("SELECT COUNT(*) FROM ops", null).use { c ->
            return if (c.moveToFirst()) c.getInt(0) else 0
        }
    }

    @Synchronized
    override fun outboxPendingCount(): Int {
        readableDatabase.rawQuery("SELECT COUNT(*) FROM outbox WHERE published=0", null).use { c ->
            return if (c.moveToFirst()) c.getInt(0) else 0
        }
    }

    @Synchronized
    override fun hasPendingOutbox(noteId: String): Boolean {
        readableDatabase.rawQuery("SELECT 1 FROM outbox WHERE note_id=? AND published=0 LIMIT 1", arrayOf(noteId)).use { c ->
            return c.moveToFirst()
        }
    }

    @Synchronized
    override fun applyOperation(op: Operation, rumorId: String): Boolean {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val inserted = applyOperationLocked(db, op, rumorId)
            db.setTransactionSuccessful()
            return inserted
        } finally {
            db.endTransaction()
        }
    }

    private fun applyOperationLocked(db: SQLiteDatabase, op: Operation, rumorId: String): Boolean {
        val cv = ContentValues().apply {
            put("note_id", op.id)
            put("op_id", op.opId)
            put("rumor_id", rumorId)
            put("op_json", op.toJsonString())
            put("ts", op.ts)
            put("rank", op.rank)
            put("device", op.device)
        }
        val rowId = db.insertWithOnConflict("ops", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
        if (rowId == -1L) return false
        recomputeNote(db, op.id)
        return true
    }

    private fun recomputeNote(db: SQLiteDatabase, noteId: String) {
        var winner: Operation? = null
        db.rawQuery("SELECT op_json FROM ops WHERE note_id=? ORDER BY ts DESC, rank DESC, device DESC, op_id DESC LIMIT 1", arrayOf(noteId)).use { c ->
            if (c.moveToFirst()) winner = Operation.parse(c.getString(0))
        }
        val w = winner ?: return
        val existing = getNote(noteId)
        val cv = ContentValues().apply {
            put("id", noteId)
            if (w.op == "delete") {
                put("title", "")
                put("body", "")
                put("tags", "[]")
                put("created_at", w.createdAt ?: existing?.createdAt ?: 0L)
                put("updated_at", w.ts)
                put("deleted", 1)
            } else {
                put("title", w.title ?: "")
                put("body", w.body ?: "")
                put("tags", Json.stringArray(w.tags ?: emptyList()))
                put("created_at", w.createdAt ?: 0L)
                put("updated_at", w.ts)
                put("deleted", 0)
            }
            put("win_ts", w.ts)
            put("win_rank", w.rank)
            put("win_device", w.device)
            put("win_op_id", w.opId)
        }
        db.insertWithOnConflict("notes", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    override fun allOps(noteId: String): List<Operation> {
        val out = ArrayList<Operation>()
        readableDatabase.rawQuery("SELECT op_json FROM ops WHERE note_id=? ORDER BY ts ASC, rank ASC, device ASC, op_id ASC", arrayOf(noteId)).use { c ->
            while (c.moveToNext()) out.add(Operation.parse(c.getString(0)))
        }
        return out
    }

    @Synchronized
    override fun pendingOutbox(): List<OutboxEntry> {
        val out = ArrayList<OutboxEntry>()
        readableDatabase.rawQuery("SELECT seq,note_id,op_id,wrap_event_id,wrap_json,published,created_at FROM outbox WHERE published=0 ORDER BY seq ASC", null).use { c ->
            while (c.moveToNext()) {
                out.add(OutboxEntry(c.getLong(0), c.getString(1), c.getString(2), c.getString(3), c.getString(4), c.getLong(5) != 0L, c.getLong(6)))
            }
        }
        return out
    }

    @Synchronized
    override fun markPublished(wrapEventId: String) {
        val cv = ContentValues().apply { put("published", 1) }
        writableDatabase.update("outbox", cv, "wrap_event_id=?", arrayOf(wrapEventId))
    }

    @Synchronized
    override fun isProcessed(eventId: String): Boolean {
        readableDatabase.rawQuery("SELECT 1 FROM processed_events WHERE event_id=?", arrayOf(eventId)).use { c ->
            return c.moveToFirst()
        }
    }

    @Synchronized
    override fun markProcessed(eventId: String, at: Long) {
        val cv = ContentValues().apply { put("event_id", eventId); put("received_at", at) }
        writableDatabase.insertWithOnConflict("processed_events", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
    }

    @Synchronized
    override fun storeLocalOperation(op: Operation, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        val wrapId = wrap.id ?: throw IllegalArgumentException("wrap without id")
        val db = writableDatabase
        db.beginTransaction()
        try {
            applyOperationLocked(db, op, rumorId)
            val cv = ContentValues().apply {
                put("note_id", op.id)
                put("op_id", op.opId)
                put("wrap_event_id", wrapId)
                put("wrap_json", wrapJson)
                put("published", 0)
                put("created_at", now)
            }
            db.insertWithOnConflict("outbox", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
            val pe = ContentValues().apply { put("event_id", wrapId); put("received_at", now) }
            db.insertWithOnConflict("processed_events", null, pe, SQLiteDatabase.CONFLICT_IGNORE)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    // MARK: mc2 sidecars (note_meta)

    /** Appends a validated sidecar (idempotent). Returns true if newly inserted. Never touches notes/ops. */
    @Synchronized
    override fun applySidecar(sidecar: Sidecar, rumorId: String): Boolean {
        return applySidecarLocked(writableDatabase, sidecar, rumorId)
    }

    private fun applySidecarLocked(db: SQLiteDatabase, sidecar: Sidecar, rumorId: String): Boolean {
        val cv = ContentValues().apply {
            put("note_id", sidecar.id)
            put("op_id", sidecar.opId)
            put("rumor_id", rumorId)
            put("content_hash", sidecar.contentHash)
            put("sidecar_json", sidecar.toJsonString())
            put("generated_at", sidecar.generatedAt)
            put("device", sidecar.device)
        }
        return db.insertWithOnConflict("note_meta", null, cv, SQLiteDatabase.CONFLICT_IGNORE) != -1L
    }

    /** Deterministic LWW winner among stored sidecars matching a note's exact content revision. */
    @Synchronized
    override fun sidecarFor(noteId: String, contentHash: String): Sidecar? {
        readableDatabase.rawQuery(
            "SELECT sidecar_json FROM note_meta WHERE note_id=? AND content_hash=? ORDER BY generated_at DESC, device DESC, op_id DESC LIMIT 1",
            arrayOf(noteId, contentHash),
        ).use { c ->
            if (!c.moveToFirst()) return null
            return Sidecar.parse(c.getString(0))
        }
    }

    /** Sidecar displayed for the current stored note revision (§4.2): none when absent/tombstoned. */
    @Synchronized
    override fun displaySidecar(noteId: String): Sidecar? {
        val note = getNote(noteId) ?: return null
        if (note.deleted) return null
        return sidecarFor(noteId, Sidecar.contentHash(note))
    }

    @Synchronized
    override fun allSidecars(noteId: String): List<Sidecar> {
        val out = ArrayList<Sidecar>()
        readableDatabase.rawQuery(
            "SELECT sidecar_json FROM note_meta WHERE note_id=? ORDER BY generated_at ASC, device ASC, op_id ASC",
            arrayOf(noteId),
        ).use { c ->
            while (c.moveToNext()) out.add(Sidecar.parse(c.getString(0)))
        }
        return out
    }

    @Synchronized
    override fun sidecarCount(): Int {
        readableDatabase.rawQuery("SELECT COUNT(*) FROM note_meta", null).use { c ->
            return if (c.moveToFirst()) c.getInt(0) else 0
        }
    }

    @Synchronized
    override fun latestSidecarGeneratedAt(noteId: String, contentHash: String): Long? {
        readableDatabase.rawQuery(
            "SELECT MAX(generated_at) FROM note_meta WHERE note_id=? AND content_hash=?",
            arrayOf(noteId, contentHash),
        ).use { c ->
            if (!c.moveToFirst() || c.isNull(0)) return null
            return c.getLong(0)
        }
    }

    /** Clears the processed-wrap ledger (mc2 rescan / forward-compat repair). Safe: apply is idempotent. */
    @Synchronized
    override fun clearProcessedEvents() {
        writableDatabase.delete("processed_events", null, null)
    }

    // MARK: mc3 client-state records (client_states)

    @Synchronized
    override fun applyClientState(state: ClientState, rumorId: String): Boolean {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val changed = applyClientStateLocked(db, state, rumorId, System.currentTimeMillis())
            db.setTransactionSuccessful()
            return changed
        } finally {
            db.endTransaction()
        }
    }

    private fun applyClientStateLocked(db: SQLiteDatabase, state: ClientState, rumorId: String, receivedAt: Long): Boolean {
        db.rawQuery("SELECT 1 FROM client_states WHERE rumor_id=?", arrayOf(rumorId)).use { c ->
            if (c.moveToFirst()) return false
        }
        db.rawQuery("SELECT rumor_id, state_json FROM client_states WHERE device_id=?", arrayOf(state.device)).use { c ->
            if (c.moveToFirst()) {
                val existingRumor = c.getString(0)
                val existing = ClientState.parse(c.getString(1))
                if (ClientState.mergeCompare(state, rumorId, existing, existingRumor) <= 0) return false
            }
        }
        val cv = ContentValues().apply {
            put("device_id", state.device)
            put("rumor_id", rumorId)
            put("platform", state.platform)
            put("version_name", state.build.versionName)
            put("version_code", state.build.versionCode)
            put("git_commit", state.build.gitCommit)
            put("build_type", state.build.buildType)
            put("capabilities_json", Json.stringArray(state.capabilities))
            put("seq", state.seq)
            put("updated_at", state.updatedAt)
            put("last_synced_at", state.lastSyncedAt)
            put("state_json", state.toJsonString())
            put("received_at", receivedAt)
        }
        db.insertWithOnConflict("client_states", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
        return true
    }

    @Synchronized
    override fun clientStateFor(deviceId: String): ClientState? {
        readableDatabase.rawQuery("SELECT state_json FROM client_states WHERE device_id=?", arrayOf(deviceId)).use { c ->
            if (!c.moveToFirst()) return null
            return ClientState.parse(c.getString(0))
        }
    }

    @Synchronized
    override fun listClientStates(): List<ClientState> {
        val out = ArrayList<ClientState>()
        readableDatabase.rawQuery("SELECT state_json FROM client_states ORDER BY device_id ASC", null).use { c ->
            while (c.moveToNext()) {
                try { out.add(ClientState.parse(c.getString(0))) } catch (e: Exception) { /* skip corrupt row */ }
            }
        }
        return out
    }

    @Synchronized
    override fun frontierOps(): Map<String, FrontierEntry> {
        val out = LinkedHashMap<String, FrontierEntry>()
        val devices = ArrayList<Pair<String, Long>>()
        readableDatabase.rawQuery("SELECT device, COUNT(*) FROM ops GROUP BY device", null).use { c ->
            while (c.moveToNext()) devices.add(Pair(c.getString(0), c.getLong(1)))
        }
        for ((device, count) in devices) {
            readableDatabase.rawQuery(
                "SELECT ts, rank, device, op_id FROM ops WHERE device=? ORDER BY ts DESC, rank DESC, device DESC, op_id DESC LIMIT 1",
                arrayOf(device),
            ).use { k ->
                if (k.moveToFirst()) {
                    out[device] = FrontierEntry(count, OperationKey(k.getLong(0), k.getInt(1), k.getString(2), k.getString(3)))
                }
            }
        }
        return out
    }

    @Synchronized
    override fun sidecarOpExists(noteId: String, opId: String): Boolean {
        readableDatabase.rawQuery("SELECT 1 FROM note_meta WHERE note_id=? AND op_id=?", arrayOf(noteId, opId)).use { c ->
            return c.moveToFirst()
        }
    }

    /** Atomically stores own client-state record, its wrap outbox row, and marks the wrap processed. */
    @Synchronized
    override fun storeLocalClientState(state: ClientState, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        val wrapId = wrap.id ?: throw IllegalArgumentException("wrap without id")
        val db = writableDatabase
        db.beginTransaction()
        try {
            applyClientStateLocked(db, state, rumorId, now)
            val cv = ContentValues().apply {
                put("note_id", "client:" + state.device)
                put("op_id", "client-state-" + state.seq)
                put("wrap_event_id", wrapId)
                put("wrap_json", wrapJson)
                put("published", 0)
                put("created_at", now)
            }
            db.insertWithOnConflict("outbox", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
            val pe = ContentValues().apply { put("event_id", wrapId); put("received_at", now) }
            db.insertWithOnConflict("processed_events", null, pe, SQLiteDatabase.CONFLICT_IGNORE)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /** Atomically stores a locally generated sidecar, its wrap outbox row, and marks the wrap processed. */
    @Synchronized
    override fun storeLocalSidecar(sidecar: Sidecar, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Long) {
        val wrapId = wrap.id ?: throw IllegalArgumentException("wrap without id")
        val db = writableDatabase
        db.beginTransaction()
        try {
            applySidecarLocked(db, sidecar, rumorId)
            val cv = ContentValues().apply {
                put("note_id", sidecar.id)
                put("op_id", sidecar.opId)
                put("wrap_event_id", wrapId)
                put("wrap_json", wrapJson)
                put("published", 0)
                put("created_at", now)
            }
            db.insertWithOnConflict("outbox", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
            val pe = ContentValues().apply { put("event_id", wrapId); put("received_at", now) }
            db.insertWithOnConflict("processed_events", null, pe, SQLiteDatabase.CONFLICT_IGNORE)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }
}
