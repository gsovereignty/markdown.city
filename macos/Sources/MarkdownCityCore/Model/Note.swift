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

/// Builds the note history list (newest first) from the operations store.
public enum NoteHistory {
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
