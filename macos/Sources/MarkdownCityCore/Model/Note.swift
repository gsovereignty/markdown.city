import Foundation

public struct Note: Equatable {
    public var id: String
    public var title: String
    public var body: String
    public var tags: [String]
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deleted: Bool
    public var winTs: Int64
    public var winRank: Int
    public var winDevice: String
    public var winOpId: String

    public init(id: String, title: String, body: String, tags: [String], createdAt: Int64, updatedAt: Int64, deleted: Bool = false, winTs: Int64 = 0, winRank: Int = 0, winDevice: String = "", winOpId: String = "") {
        self.id = id
        self.title = title
        self.body = body
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.winTs = winTs
        self.winRank = winRank
        self.winDevice = winDevice
        self.winOpId = winOpId
    }
}

public enum OperationError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let m): return "invalid operation: \(m)" }
    }
}

/// One immutable saved version of a note, projected from a `put` operation.
public struct NoteVersion: Equatable, Identifiable {
    public var opId: String
    public var timestamp: Int64
    public var title: String
    public var body: String
    public var tags: [String]
    public var device: String
    public var id: String { opId }

    public init(opId: String, timestamp: Int64, title: String, body: String, tags: [String], device: String) {
        self.opId = opId
        self.timestamp = timestamp
        self.title = title
        self.body = body
        self.tags = tags
        self.device = device
    }
}

/// One history row for a note including puts and delete tombstones (Agent Tooling Spec §12.1).
/// `opKind` is `put` or `delete`; `action` is `created`, `edited`, or `deleted`;
/// `superseded` is the inverse of `isCurrent` (only the winning operation is current).
public struct NoteHistoryEntry: Equatable, Identifiable {
    public var opId: String
    public var opKind: String
    public var timestamp: Int64
    public var action: String
    public var title: String
    public var body: String
    public var tags: [String]
    public var device: String
    public var isCurrent: Bool
    public var superseded: Bool
    public var id: String { opId }

    public init(opId: String, opKind: String, timestamp: Int64, action: String, title: String, body: String, tags: [String], device: String, isCurrent: Bool, superseded: Bool) {
        self.opId = opId
        self.opKind = opKind
        self.timestamp = timestamp
        self.action = action
        self.title = title
        self.body = body
        self.tags = tags
        self.device = device
        self.isCurrent = isCurrent
        self.superseded = superseded
    }
}

/// Summary of a tombstoned note for the Deleted notes view (title/body come from its last put).
public struct DeletedNoteSummary: Equatable, Identifiable {
    public var noteId: String
    public var title: String
    public var body: String
    public var tags: [String]
    public var deletedAt: Int64
    public var deleteOpId: String
    public var lastPutOpId: String?
    public var id: String { noteId }

    public init(noteId: String, title: String, body: String, tags: [String], deletedAt: Int64, deleteOpId: String, lastPutOpId: String?) {
        self.noteId = noteId
        self.title = title
        self.body = body
        self.tags = tags
        self.deletedAt = deletedAt
        self.deleteOpId = deleteOpId
        self.lastPutOpId = lastPutOpId
    }
}

/// Builds the note history list (newest first) from the operations store.
public enum NoteHistory {
    /// Builds a Deleted notes row from the tombstoned projection and its operation log.
    public static func deletedSummary(note: Note, ops: [Operation]) -> DeletedNoteSummary {
        let sorted = ops.sorted { Operation.compare($0, $1) < 0 }
        let lastPut = sorted.last(where: { $0.op == "put" })
        return DeletedNoteSummary(
            noteId: note.id,
            title: lastPut?.title ?? "",
            body: lastPut?.body ?? "",
            tags: lastPut?.tags ?? [],
            deletedAt: note.updatedAt,
            deleteOpId: note.winOpId,
            lastPutOpId: lastPut?.opId
        )
    }
    /// Saved put-only snapshots (newest first), retained for restore/preview compatibility.
    public static func versions(from ops: [Operation]) -> [NoteVersion] {
        var seen = Set<String>()
        var puts: [Operation] = []
        for op in ops where op.op == "put" && seen.insert(op.opId).inserted {
            puts.append(op)
        }
        puts.sort { Operation.compare($0, $1) > 0 }
        return puts.map {
            NoteVersion(
                opId: $0.opId,
                timestamp: $0.ts,
                title: $0.title ?? "",
                body: $0.body ?? "",
                tags: $0.tags ?? [],
                device: $0.device
            )
        }
    }

    /// Full history entries (puts and deletes, including superseded/losing operations) newest-first.
    public static func entries(from ops: [Operation], currentWinOpId: String?) -> [NoteHistoryEntry] {
        var seen = Set<String>()
        var unique: [Operation] = []
        for op in ops where seen.insert(op.opId).inserted { unique.append(op) }
        unique.sort { Operation.compare($0, $1) < 0 }
        let firstPutId = unique.first(where: { $0.op == "put" })?.opId
        return unique.reversed().map { op in
            let isPut = op.op == "put"
            let action: String
            if !isPut {
                action = "deleted"
            } else if op.opId == firstPutId {
                action = "created"
            } else {
                action = "edited"
            }
            let isCurrent = currentWinOpId != nil && op.opId == currentWinOpId!
            return NoteHistoryEntry(
                opId: op.opId,
                opKind: op.op,
                timestamp: op.ts,
                action: action,
                title: isPut ? (op.title ?? "") : "",
                body: isPut ? (op.body ?? "") : "",
                tags: isPut ? (op.tags ?? []) : [],
                device: op.device,
                isCurrent: isCurrent,
                superseded: !isCurrent
            )
        }
    }

    /// The entry immediately preceding `opId` in total order (next older revision), if any.
    public static func previousEntry(in entries: [NoteHistoryEntry], opId: String) -> NoteHistoryEntry? {
        guard let idx = entries.firstIndex(where: { $0.opId == opId }) else { return nil }
        return entries.indices.contains(idx + 1) ? entries[idx + 1] : nil
    }
}

/// Line-based unified body diff result (same algorithm/cap as the bridge tool diff).
public struct BodyDiff: Equatable {
    public var unified: String
    public var truncated: Bool
    public var addedLines: Int
    public var removedLines: Int
    public var beforeChars: Int
    public var afterChars: Int
}

/// Deterministic before/after diff between two note revisions (Agent Tooling Spec §12.1).
public struct NoteDiff: Equatable {
    public var titleBefore: String
    public var titleAfter: String
    public var tagsBefore: [String]
    public var tagsAfter: [String]
    public var body: BodyDiff
}

public enum NoteDiffBuilder {
    public static let diffCapBytes = 65536

    private enum Token {
        case equal(String)
        case remove(String)
        case add(String)
    }

    private static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var out: [String] = []
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "\n" || c == "\r" {
                out.append(String(text[start..<i]))
                var next = text.index(after: i)
                if c == "\r" && next < text.endIndex && text[next] == "\n" { next = text.index(after: next) }
                i = next
                start = i
            } else {
                i = text.index(after: i)
            }
        }
        if start < text.endIndex { out.append(String(text[start..<text.endIndex])) }
        return out
    }

    private static func editScript(before: [String], after: [String]) -> [Token] {
        var tokens: [Token] = []
        var prefix = 0
        while prefix < before.count && prefix < after.count && before[prefix] == after[prefix] {
            tokens.append(.equal(before[prefix]))
            prefix += 1
        }
        var beforeEnd = before.count
        var afterEnd = after.count
        var suffix: [String] = []
        while beforeEnd > prefix && afterEnd > prefix && before[beforeEnd - 1] == after[afterEnd - 1] {
            suffix.append(before[beforeEnd - 1])
            beforeEnd -= 1
            afterEnd -= 1
        }
        let a = Array(before[prefix..<beforeEnd])
        let b = Array(after[prefix..<afterEnd])
        let n = a.count
        let m = b.count
        if n == 0 {
            for line in b { tokens.append(.add(line)) }
        } else if m == 0 {
            for line in a { tokens.append(.remove(line)) }
        } else if n * m > 4_000_000 {
            for line in a { tokens.append(.remove(line)) }
            for line in b { tokens.append(.add(line)) }
        } else {
            var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
            var i = 0
            var j = 0
            while i < n && j < m {
                if a[i] == b[j] {
                    tokens.append(.equal(a[i])); i += 1; j += 1
                } else if dp[i + 1][j] >= dp[i][j + 1] {
                    tokens.append(.remove(a[i])); i += 1
                } else {
                    tokens.append(.add(b[j])); j += 1
                }
            }
            while i < n { tokens.append(.remove(a[i])); i += 1 }
            while j < m { tokens.append(.add(b[j])); j += 1 }
        }
        for line in suffix.reversed() { tokens.append(.equal(line)) }
        return tokens
    }

    private static func formatRange(_ start0: Int, _ count: Int) -> String {
        if count == 0 { return "\(start0),0" }
        let beginning = start0 + 1
        return count == 1 ? "\(beginning)" : "\(beginning),\(count)"
    }

    public static func bodyDiff(before: String, after: String) -> BodyDiff {
        let tokens = editScript(before: splitLines(before), after: splitLines(after))
        var changeIndices: [Int] = []
        for idx in tokens.indices {
            if case .equal = tokens[idx] {} else { changeIndices.append(idx) }
        }
        var added = 0
        var removed = 0
        for t in tokens {
            switch t {
            case .add: added += 1
            case .remove: removed += 1
            case .equal: break
            }
        }
        var out: [String] = []
        if let firstChange = changeIndices.first {
            out.append("--- before")
            out.append("+++ after")
            var groups: [(Int, Int)] = []
            var first = firstChange
            var last = firstChange
            for k in 1..<max(1, changeIndices.count) where changeIndices.count > 1 {
                let next = changeIndices[k]
                let between = next - last - 1
                if between <= 6 {
                    last = next
                } else {
                    groups.append((first, last))
                    first = next
                    last = next
                }
            }
            groups.append((first, last))
            for (gFirst, gLast) in groups {
                let start = max(0, gFirst - 3)
                let end = min(tokens.count, gLast + 4)
                var oldBefore = 0
                var newBefore = 0
                if start > 0 {
                    for idx in 0..<start {
                        switch tokens[idx] {
                        case .equal: oldBefore += 1; newBefore += 1
                        case .remove: oldBefore += 1
                        case .add: newBefore += 1
                        }
                    }
                }
                var oldCount = 0
                var newCount = 0
                var hunkLines: [String] = []
                for idx in start..<end {
                    switch tokens[idx] {
                    case .equal(let line): oldCount += 1; newCount += 1; hunkLines.append(" " + line)
                    case .remove(let line): oldCount += 1; hunkLines.append("-" + line)
                    case .add(let line): newCount += 1; hunkLines.append("+" + line)
                    }
                }
                out.append("@@ -\(formatRange(oldBefore, oldCount)) +\(formatRange(newBefore, newCount)) @@")
                out.append(contentsOf: hunkLines)
            }
        }
        let full = out.joined(separator: "\n")
        let fullBytes = Array(full.utf8)
        let truncated = fullBytes.count > diffCapBytes
        var unified = full
        if truncated {
            var sb = ""
            var used = 0
            for scalar in full.unicodeScalars {
                let piece = String(scalar)
                let size = piece.utf8.count
                if used + size > diffCapBytes { break }
                sb.append(piece)
                used += size
            }
            unified = sb
        }
        return BodyDiff(
            unified: unified,
            truncated: truncated,
            addedLines: added,
            removedLines: removed,
            beforeChars: before.unicodeScalars.count,
            afterChars: after.unicodeScalars.count
        )
    }

    public static func diff(
        beforeTitle: String, beforeBody: String, beforeTags: [String],
        afterTitle: String, afterBody: String, afterTags: [String]
    ) -> NoteDiff {
        NoteDiff(
            titleBefore: beforeTitle, titleAfter: afterTitle,
            tagsBefore: beforeTags, tagsAfter: afterTags,
            body: bodyDiff(before: beforeBody, after: afterBody)
        )
    }
}

public struct Operation: Equatable {
    public var v: Int
    public var op: String // "put" | "delete"
    public var id: String
    public var title: String?
    public var body: String?
    public var tags: [String]?
    public var createdAt: Int64?
    public var updatedAt: Int64?
    public var deletedAt: Int64?
    public var device: String
    public var opId: String

    public init(v: Int = 1, op: String, id: String, title: String? = nil, body: String? = nil, tags: [String]? = nil, createdAt: Int64? = nil, updatedAt: Int64? = nil, deletedAt: Int64? = nil, device: String, opId: String) {
        self.v = v
        self.op = op
        self.id = id
        self.title = title
        self.body = body
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.device = device
        self.opId = opId
    }

    public var ts: Int64 { op == "put" ? (updatedAt ?? 0) : (deletedAt ?? 0) }
    public var rank: Int { op == "delete" ? 1 : 0 }

    public static func isGreater(_ a: Operation, _ b: Operation) -> Bool {
        compare(a, b) > 0
    }

    public static func compare(_ a: Operation, _ b: Operation) -> Int {
        if a.ts != b.ts { return a.ts < b.ts ? -1 : 1 }
        if a.rank != b.rank { return a.rank < b.rank ? -1 : 1 }
        let ad = Array(a.device.utf8), bd = Array(b.device.utf8)
        if ad != bd { return ad.lexicographicallyPrecedes(bd) ? -1 : 1 }
        let ao = Array(a.opId.utf8), bo = Array(b.opId.utf8)
        if ao != bo { return ao.lexicographicallyPrecedes(bo) ? -1 : 1 }
        return 0
    }

    /// Canonical compact JSON in fixed field order (SYNC_SPEC section 4):
    /// put: v, op, id, title, body, tags, created_at, updated_at, device, op_id
    /// delete: v, op, id, deleted_at, device, op_id
    public func toJSONString() -> String {
        if op == "put" {
            return "{\"v\":\(v),\"op\":\"put\",\"id\":\(JsonUtil.escape(id)),\"title\":\(JsonUtil.escape(title ?? "")),\"body\":\(JsonUtil.escape(body ?? "")),\"tags\":\(JsonUtil.stringArray(tags ?? [])),\"created_at\":\(createdAt ?? 0),\"updated_at\":\(updatedAt ?? 0),\"device\":\(JsonUtil.escape(device)),\"op_id\":\(JsonUtil.escape(opId))}"
        } else {
            return "{\"v\":\(v),\"op\":\"delete\",\"id\":\(JsonUtil.escape(id)),\"deleted_at\":\(deletedAt ?? 0),\"device\":\(JsonUtil.escape(device)),\"op_id\":\(JsonUtil.escape(opId))}"
        }
    }

    public static func parse(json: String) throws -> Operation {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            throw OperationError.invalid("not a JSON object")
        }
        func str(_ k: String) -> String? { dict[k] as? String }
        func int(_ k: String) -> Int64? {
            if let n = dict[k] as? NSNumber { return n.int64Value }
            return nil
        }
        guard let v = int("v"), v == 1 else { throw OperationError.invalid("bad v") }
        guard let op = str("op"), op == "put" || op == "delete" else { throw OperationError.invalid("bad op") }
        guard let id = str("id"), isValidNoteId(id) else { throw OperationError.invalid("bad id") }
        guard let device = str("device"), !device.isEmpty, device.count <= 64 else { throw OperationError.invalid("bad device") }
        guard let opId = str("op_id"), isValidOpId(opId) else { throw OperationError.invalid("bad op_id") }
        if op == "put" {
            guard let title = str("title"), let body = str("body") else { throw OperationError.invalid("missing title/body") }
            guard let tagObjs = dict["tags"] as? [Any] else { throw OperationError.invalid("missing tags") }
            var tags: [String] = []
            for t in tagObjs {
                guard let ts = t as? String else { throw OperationError.invalid("bad tag") }
                tags.append(ts)
            }
            guard let createdAt = int("created_at"), let updatedAt = int("updated_at"), createdAt > 0, updatedAt > 0 else { throw OperationError.invalid("bad timestamps") }
            return Operation(v: 1, op: "put", id: id, title: title, body: body, tags: tags, createdAt: createdAt, updatedAt: updatedAt, device: device, opId: opId)
        } else {
            guard let deletedAt = int("deleted_at"), deletedAt > 0 else { throw OperationError.invalid("bad deleted_at") }
            return Operation(v: 1, op: "delete", id: id, deletedAt: deletedAt, device: device, opId: opId)
        }
    }

    public static func isValidNoteId(_ id: String) -> Bool {
        let pattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    public static func isValidOpId(_ id: String) -> Bool {
        let pattern = "^[0-9a-f]{16,64}$"
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    public static func randomUUID() -> String {
        var b = Hex.randomBytes(16)
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        let h = Hex.encode(b)
        let s = Array(h)
        return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" + String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32])
    }

    public static func randomOpId() -> String {
        Hex.encode(Hex.randomBytes(16))
    }
}
