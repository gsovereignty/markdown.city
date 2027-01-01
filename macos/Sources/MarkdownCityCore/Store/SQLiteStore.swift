import Foundation
import SQLite3

public enum StoreError: Error, LocalizedError {
    case sqlite(String), invalid(String)
    public var errorDescription: String? {
        switch self {
        case .sqlite(let m): return "sqlite error: \(m)"
        case .invalid(let m): return "store error: \(m)"
        }
    }
}

public struct OutboxEntry: Equatable {
    public var seq: Int64
    public var noteId: String
    public var opId: String
    public var wrapEventId: String
    public var wrapJson: String
    public var published: Bool
    public var createdAt: Int64
}

public final class SQLiteStore {
    private var db: OpaquePointer?
    public let path: String
    /// Guards the single sqlite3 connection. Recursive so nested public calls and transactions
    /// (e.g. applyOperation -> recomputeNote -> getNote) work while SyncEngine runs off the main actor.
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        if sqlite3_open(path, &db) != SQLITE_OK {
            let msg = db != nil ? String(cString: sqlite3_errmsg(db)) : "open failed"
            throw StoreError.sqlite(msg)
        }
        try exec("PRAGMA busy_timeout=5000;")
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA foreign_keys=ON;")
        try migrate()
    }

    deinit {
        if let db = db { sqlite3_close(db) }
    }

    private func migrate() throws {
        try exec("""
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
        );
        CREATE TABLE IF NOT EXISTS ops(
            note_id TEXT NOT NULL,
            op_id TEXT NOT NULL,
            rumor_id TEXT NOT NULL UNIQUE,
            op_json TEXT NOT NULL,
            ts INTEGER NOT NULL,
            rank INTEGER NOT NULL,
            device TEXT NOT NULL,
            PRIMARY KEY(note_id, op_id)
        );
        CREATE TABLE IF NOT EXISTS outbox(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            note_id TEXT NOT NULL,
            op_id TEXT NOT NULL,
            wrap_event_id TEXT NOT NULL UNIQUE,
            wrap_json TEXT NOT NULL,
            published INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS processed_events(
            event_id TEXT PRIMARY KEY,
            received_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS settings(
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS note_meta(
            note_id TEXT NOT NULL,
            op_id TEXT NOT NULL,
            rumor_id TEXT NOT NULL UNIQUE,
            content_hash TEXT NOT NULL,
            sidecar_json TEXT NOT NULL,
            generated_at INTEGER NOT NULL,
            device TEXT NOT NULL,
            PRIMARY KEY(note_id, op_id)
        );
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
        );
        CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(deleted, updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_processed ON processed_events(event_id);
        CREATE INDEX IF NOT EXISTS idx_note_meta_lookup ON note_meta(note_id, content_hash);
        """)
        // Bump schema_version on first creation / migration to mc2 note_meta + mc3 client_states
        if (try getSetting("schema_version")) != "3" {
            try setSetting("schema_version", "3")
        }
    }

    private func errMsg() -> String { db != nil ? String(cString: sqlite3_errmsg(db)) : "no db" }

    /// Runs `body` inside one BEGIN IMMEDIATE transaction, rolling back on any thrown error.
    public func withImmediateTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try exec("COMMIT;")
            return result
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func exec(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw StoreError.sqlite(errMsg())
        }
    }

    private func prepare(_ sql: String, _ binds: [Any?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sqlite(errMsg()) }
        let s = stmt!
        for (i, v) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case nil: sqlite3_bind_null(s, idx)
            case let x as String: sqlite3_bind_text(s, idx, x, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case let x as Int: sqlite3_bind_int64(s, idx, Int64(x))
            case let x as Int64: sqlite3_bind_int64(s, idx, x)
            default: throw StoreError.invalid("unsupported bind type")
            }
        }
        return s
    }

    private func columnText(_ s: OpaquePointer, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(s, i) else { return "" }
        return String(cString: c)
    }

    private func finalize(_ s: OpaquePointer) { sqlite3_finalize(s) }

    // MARK: settings

    public func getSetting(_ key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT value FROM settings WHERE key=?", [key])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return columnText(s, 0) }
        return nil
    }

    public func setSetting(_ key: String, _ value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
    }

    // MARK: notes projection

    private func rowToNote(_ s: OpaquePointer) -> Note {
        let tagsJson = columnText(s, 3)
        let tags = (try? JSONSerialization.jsonObject(with: Data(tagsJson.utf8))) as? [String] ?? []
        return Note(
            id: columnText(s, 0),
            title: columnText(s, 1),
            body: columnText(s, 2),
            tags: tags,
            createdAt: sqlite3_column_int64(s, 4),
            updatedAt: sqlite3_column_int64(s, 5),
            deleted: sqlite3_column_int64(s, 6) != 0,
            winTs: sqlite3_column_int64(s, 7),
            winRank: Int(sqlite3_column_int64(s, 8)),
            winDevice: columnText(s, 9),
            winOpId: columnText(s, 10)
        )
    }

    public func listNotes() throws -> [Note] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id FROM notes WHERE deleted=0 ORDER BY updated_at DESC, id ASC", [])
        defer { finalize(s) }
        var out: [Note] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(rowToNote(s)) }
        return out
    }

    public func listDeletedNotes() throws -> [Note] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id FROM notes WHERE deleted=1 ORDER BY updated_at DESC, id ASC", [])
        defer { finalize(s) }
        var out: [Note] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(rowToNote(s)) }
        return out
    }

    public func searchNotes(_ query: String) throws -> [Note] {
        lock.lock()
        defer { lock.unlock() }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return try listNotes() }
        let needle = q.lowercased()
        // A leading '#' is accepted for tag matching ("#tagged-only" -> tag "tagged-only").
        let tagNeedle = needle.hasPrefix("#") ? String(needle.dropFirst()) : needle
        // SQLite's lower() only folds ASCII, so queries containing non-ASCII characters fall
        // back to full Unicode case-insensitive substring matching in memory (preserving order).
        if q.unicodeScalars.contains(where: { $0.value > 0x7F }) {
            return try listNotes().filter { n in
                n.title.lowercased().contains(needle) || n.body.lowercased().contains(needle)
                    || (!tagNeedle.isEmpty && n.tags.contains { $0.lowercased().contains(tagNeedle) })
            }
        }
        let like = "%" + escapeLike(needle) + "%"
        let cols = "id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id"
        let s: OpaquePointer
        if tagNeedle.isEmpty {
            s = try prepare("SELECT \(cols) FROM notes WHERE deleted=0 AND (lower(title) LIKE ? ESCAPE '\\' OR lower(body) LIKE ? ESCAPE '\\') ORDER BY updated_at DESC, id ASC", [like, like])
        } else {
            let tagLike = "%" + escapeLike(tagNeedle) + "%"
            s = try prepare("SELECT \(cols) FROM notes WHERE deleted=0 AND (lower(title) LIKE ? ESCAPE '\\' OR lower(body) LIKE ? ESCAPE '\\' OR lower(tags) LIKE ? ESCAPE '\\') ORDER BY updated_at DESC, id ASC", [like, like, tagLike])
        }
        defer { finalize(s) }
        var out: [Note] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(rowToNote(s)) }
        return out
    }

    private func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }

    public func getNote(_ id: String) throws -> Note? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id FROM notes WHERE id=?", [id])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return rowToNote(s) }
        return nil
    }

    public func opCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT COUNT(*) FROM ops", [])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return Int(sqlite3_column_int64(s, 0)) }
        return 0
    }

    public func outboxPendingCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT COUNT(*) FROM outbox WHERE published=0", [])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return Int(sqlite3_column_int64(s, 0)) }
        return 0
    }

    /// True when a note has an unpublished (queued) local operation in the outbox.
    public func hasPendingOutbox(noteId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT 1 FROM outbox WHERE note_id=? AND published=0 LIMIT 1", [noteId])
        defer { finalize(s) }
        return sqlite3_step(s) == SQLITE_ROW
    }

    // MARK: operations / conflict resolution

    /// Appends an operation (idempotent) and recomputes the note projection from the total order. Returns true if newly inserted.
    @discardableResult
    public func applyOperation(_ op: Operation, rumorId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            let inserted = try applyOperationLocked(op, rumorId: rumorId)
            try exec("COMMIT;")
            return inserted
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    func applyOperationLocked(_ op: Operation, rumorId: String) throws -> Bool {
        let ins = try prepare("INSERT OR IGNORE INTO ops(note_id,op_id,rumor_id,op_json,ts,rank,device) VALUES(?,?,?,?,?,?,?)", [op.id, op.opId, rumorId, op.toJSONString(), op.ts, op.rank, op.device])
        defer { finalize(ins) }
        guard sqlite3_step(ins) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
        let inserted = sqlite3_changes(db) > 0
        if inserted {
            try recomputeNote(op.id)
        }
        return inserted
    }

    private func recomputeNote(_ noteId: String) throws {
        // Total order: ts DESC, rank DESC, device DESC (binary UTF-8 collation), op_id DESC
        let s = try prepare("SELECT op_json FROM ops WHERE note_id=? ORDER BY ts DESC, rank DESC, device DESC, op_id DESC LIMIT 1", [noteId])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return }
        let winner = try Operation.parse(json: columnText(s, 0))
        let existing = try getNote(noteId)
        if winner.op == "delete" {
            let up = try prepare("INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) VALUES(?,?,?,?,?,?,1,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title='',body='',tags='[]',updated_at=excluded.updated_at,deleted=1,win_ts=excluded.win_ts,win_rank=excluded.win_rank,win_device=excluded.win_device,win_op_id=excluded.win_op_id", [noteId, "", "", "[]", Int64(winner.createdAt ?? existing?.createdAt ?? 0), winner.ts, winner.ts, winner.rank, winner.device, winner.opId])
            defer { finalize(up) }
            guard sqlite3_step(up) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
        } else {
            let tagsJson = JsonUtil.stringArray(winner.tags ?? [])
            let createdAt = winner.createdAt ?? 0
            let up = try prepare("INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) VALUES(?,?,?,?,?,?,0,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,body=excluded.body,tags=excluded.tags,created_at=excluded.created_at,updated_at=excluded.updated_at,deleted=0,win_ts=excluded.win_ts,win_rank=excluded.win_rank,win_device=excluded.win_device,win_op_id=excluded.win_op_id", [noteId, winner.title ?? "", winner.body ?? "", tagsJson, createdAt, winner.ts, winner.ts, winner.rank, winner.device, winner.opId])
            defer { finalize(up) }
            guard sqlite3_step(up) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
        }
    }

    public func allOps(noteId: String) throws -> [Operation] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT op_json FROM ops WHERE note_id=? ORDER BY ts ASC, rank ASC, device ASC, op_id ASC", [noteId])
        defer { finalize(s) }
        var out: [Operation] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(try Operation.parse(json: columnText(s, 0))) }
        return out
    }

    public func maxOpTs(noteId: String) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT COALESCE(MAX(ts), 0) FROM ops WHERE note_id=?", [noteId])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return sqlite3_column_int64(s, 0) }
        return 0
    }

    public func op(noteId: String, opId: String) throws -> Operation? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT op_json FROM ops WHERE note_id=? AND op_id=?", [noteId, opId])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return try Operation.parse(json: columnText(s, 0))
    }

    // MARK: outbox and processed events

    public func addOutbox(noteId: String, opId: String, wrapEventId: String, wrapJson: String, createdAt: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("INSERT OR IGNORE INTO outbox(note_id,op_id,wrap_event_id,wrap_json,published,created_at) VALUES(?,?,?,?,0,?)", [noteId, opId, wrapEventId, wrapJson, createdAt])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
    }

    public func pendingOutbox() throws -> [OutboxEntry] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT seq,note_id,op_id,wrap_event_id,wrap_json,published,created_at FROM outbox WHERE published=0 ORDER BY seq ASC", [])
        defer { finalize(s) }
        var out: [OutboxEntry] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(OutboxEntry(seq: sqlite3_column_int64(s, 0), noteId: columnText(s, 1), opId: columnText(s, 2), wrapEventId: columnText(s, 3), wrapJson: columnText(s, 4), published: sqlite3_column_int64(s, 5) != 0, createdAt: sqlite3_column_int64(s, 6)))
        }
        return out
    }

    public func markPublished(wrapEventId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("UPDATE outbox SET published=1 WHERE wrap_event_id=?", [wrapEventId])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
    }

    public func isProcessed(_ eventId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT 1 FROM processed_events WHERE event_id=?", [eventId])
        defer { finalize(s) }
        return sqlite3_step(s) == SQLITE_ROW
    }

    public func markProcessed(_ eventId: String, at: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("INSERT OR IGNORE INTO processed_events(event_id,received_at) VALUES(?,?)", [eventId, at])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
    }

    /// Atomically stores a locally created operation, its wrap outbox row, and marks the wrap event processed.
    public func storeLocalOperation(op: Operation, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let wrapId = wrap.id else { throw StoreError.invalid("wrap without id") }
        try exec("BEGIN IMMEDIATE;")
        do {
            _ = try applyOperationLocked(op, rumorId: rumorId)
            try addOutbox(noteId: op.id, opId: op.opId, wrapEventId: wrapId, wrapJson: wrapJson, createdAt: now)
            try markProcessed(wrapId, at: now)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    // MARK: mc2 sidecars (note_meta)

    /// Appends a validated sidecar (idempotent). Returns true if newly inserted. Never touches notes/ops.
    @discardableResult
    public func applySidecar(_ sidecar: Sidecar, rumorId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let ins = try prepare("INSERT OR IGNORE INTO note_meta(note_id,op_id,rumor_id,content_hash,sidecar_json,generated_at,device) VALUES(?,?,?,?,?,?,?)", [sidecar.id, sidecar.opId, rumorId, sidecar.contentHash, sidecar.toJSONString(), sidecar.generatedAt, sidecar.device])
        defer { finalize(ins) }
        guard sqlite3_step(ins) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
        return sqlite3_changes(db) > 0
    }

    /// Deterministic LWW winner among stored sidecars matching a note's exact content revision.
    public func sidecar(for noteId: String, contentHash: String) throws -> Sidecar? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT sidecar_json FROM note_meta WHERE note_id=? AND content_hash=? ORDER BY generated_at DESC, device DESC, op_id DESC LIMIT 1", [noteId, contentHash])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return try Sidecar.parse(json: columnText(s, 0))
    }

    /// Sidecar displayed for the current stored note revision (§4.2): none when absent/tombstoned.
    public func displaySidecar(noteId: String) throws -> Sidecar? {
        lock.lock()
        defer { lock.unlock() }
        guard let note = try getNote(noteId), !note.deleted else { return nil }
        return try sidecar(for: noteId, contentHash: Sidecar.contentHash(for: note))
    }

    public func allSidecars(noteId: String) throws -> [Sidecar] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT sidecar_json FROM note_meta WHERE note_id=? ORDER BY generated_at ASC, device ASC, op_id ASC", [noteId])
        defer { finalize(s) }
        var out: [Sidecar] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(try Sidecar.parse(json: columnText(s, 0))) }
        return out
    }

    public func sidecarCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT COUNT(*) FROM note_meta", [])
        defer { finalize(s) }
        if sqlite3_step(s) == SQLITE_ROW { return Int(sqlite3_column_int64(s, 0)) }
        return 0
    }

    public func latestSidecarGeneratedAt(noteId: String, contentHash: String) throws -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT MAX(generated_at) FROM note_meta WHERE note_id=? AND content_hash=?", [noteId, contentHash])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(s, 0)
    }

    /// Clears the processed-wrap ledger (mc2 rescan / forward-compat repair). Safe: apply is idempotent.
    public func clearProcessedEvents() throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("DELETE FROM processed_events;")
    }

    // MARK: mc3 client-state records (client_states)

    @discardableResult
    public func applyClientState(_ state: ClientState, rumorId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            let changed = try applyClientStateLocked(state, rumorId: rumorId, receivedAt: Int64(Date().timeIntervalSince1970 * 1000))
            try exec("COMMIT;")
            return changed
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    func applyClientStateLocked(_ state: ClientState, rumorId: String, receivedAt: Int64) throws -> Bool {
        let dup = try prepare("SELECT 1 FROM client_states WHERE rumor_id=?", [rumorId])
        let dupRow = sqlite3_step(dup) == SQLITE_ROW
        finalize(dup)
        if dupRow { return false }
        let existingStmt = try prepare("SELECT rumor_id, state_json FROM client_states WHERE device_id=?", [state.device])
        var hasExisting = false
        var existingRumor = ""
        var existingState: ClientState? = nil
        if sqlite3_step(existingStmt) == SQLITE_ROW {
            hasExisting = true
            existingRumor = columnText(existingStmt, 0)
            existingState = try ClientState.parse(json: columnText(existingStmt, 1))
        }
        finalize(existingStmt)
        if hasExisting, let existing = existingState,
           ClientState.mergeCompare(state, aRumorId: rumorId, existing, bRumorId: existingRumor) <= 0 {
            return false
        }
        let capsJson = JsonUtil.stringArray(state.capabilities)
        let up = try prepare("INSERT INTO client_states(device_id,rumor_id,platform,version_name,version_code,git_commit,build_type,capabilities_json,seq,updated_at,last_synced_at,state_json,received_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(device_id) DO UPDATE SET rumor_id=excluded.rumor_id,platform=excluded.platform,version_name=excluded.version_name,version_code=excluded.version_code,git_commit=excluded.git_commit,build_type=excluded.build_type,capabilities_json=excluded.capabilities_json,seq=excluded.seq,updated_at=excluded.updated_at,last_synced_at=excluded.last_synced_at,state_json=excluded.state_json,received_at=excluded.received_at", [state.device, rumorId, state.platform, state.build.versionName, state.build.versionCode, state.build.gitCommit, state.build.buildType, capsJson, state.seq, state.updatedAt, state.lastSyncedAt, state.toJSONString(), receivedAt])
        defer { finalize(up) }
        guard sqlite3_step(up) == SQLITE_DONE else { throw StoreError.sqlite(errMsg()) }
        return true
    }

    public func clientState(forDevice deviceId: String) throws -> ClientState? {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT state_json FROM client_states WHERE device_id=?", [deviceId])
        defer { finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return try ClientState.parse(json: columnText(s, 0))
    }

    public func listClientStates() throws -> [ClientState] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT state_json FROM client_states ORDER BY device_id ASC", [])
        defer { finalize(s) }
        var out: [ClientState] = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let state = try? ClientState.parse(json: columnText(s, 0)) { out.append(state) }
        }
        return out
    }

    public func frontierOps() throws -> [String: FrontierEntry] {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT device, COUNT(*) FROM ops GROUP BY device", [])
        var devices: [(String, Int64)] = []
        while sqlite3_step(s) == SQLITE_ROW {
            devices.append((columnText(s, 0), sqlite3_column_int64(s, 1)))
        }
        finalize(s)
        var out: [String: FrontierEntry] = [:]
        for (device, count) in devices {
            let k = try prepare("SELECT ts, rank, device, op_id FROM ops WHERE device=? ORDER BY ts DESC, rank DESC, device DESC, op_id DESC LIMIT 1", [device])
            if sqlite3_step(k) == SQLITE_ROW {
                out[device] = FrontierEntry(count: count, latestKey: OperationKey(ts: sqlite3_column_int64(k, 0), rank: Int(sqlite3_column_int64(k, 1)), device: columnText(k, 2), opId: columnText(k, 3)))
            }
            finalize(k)
        }
        return out
    }

    public func sidecarOpExists(noteId: String, opId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let s = try prepare("SELECT 1 FROM note_meta WHERE note_id=? AND op_id=?", [noteId, opId])
        defer { finalize(s) }
        return sqlite3_step(s) == SQLITE_ROW
    }

    /// Atomically stores own client-state record, its wrap outbox row, and marks the wrap processed.
    public func storeLocalClientState(_ state: ClientState, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let wrapId = wrap.id else { throw StoreError.invalid("wrap without id") }
        try exec("BEGIN IMMEDIATE;")
        do {
            _ = try applyClientStateLocked(state, rumorId: rumorId, receivedAt: now)
            try addOutbox(noteId: "client:" + state.device, opId: "client-state-\(state.seq)", wrapEventId: wrapId, wrapJson: wrapJson, createdAt: now)
            try markProcessed(wrapId, at: now)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    /// Atomically stores a locally generated sidecar, its wrap outbox row, and marks the wrap processed.
    public func storeLocalSidecar(sidecar: Sidecar, rumorId: String, wrap: NostrEvent, wrapJson: String, now: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let wrapId = wrap.id else { throw StoreError.invalid("wrap without id") }
        try exec("BEGIN IMMEDIATE;")
        do {
            _ = try applySidecar(sidecar, rumorId: rumorId)
            try addOutbox(noteId: sidecar.id, opId: sidecar.opId, wrapEventId: wrapId, wrapJson: wrapJson, createdAt: now)
            try markProcessed(wrapId, at: now)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }
}
