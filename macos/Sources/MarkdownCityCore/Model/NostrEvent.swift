import Foundation

public struct NostrEvent: Equatable {
    public var kind: Int
    public var pubkey: String
    public var createdAt: Int64
    public var tags: [[String]]
    public var content: String
    public var id: String?
    public var sig: String?

    public init(kind: Int, pubkey: String, createdAt: Int64, tags: [[String]], content: String, id: String? = nil, sig: String? = nil) {
        self.kind = kind
        self.pubkey = pubkey
        self.createdAt = createdAt
        self.tags = tags
        self.content = content
        self.id = id
        self.sig = sig
    }

    /// NIP-01 canonical serialization for hashing: [0,pubkey,created_at,kind,tags,content]
    public func canonicalSerialization() -> String {
        "[0,\(JsonUtil.escape(pubkey)),\(createdAt),\(kind),\(JsonUtil.tags(tags)),\(JsonUtil.escape(content))]"
    }

    public func computeId() -> String {
        Hex.encode(sha256(Array(canonicalSerialization().utf8)))
    }

    /// Compact JSON in field order kind, pubkey, created_at, tags, content, id, sig.
    public func signedJSON() -> String {
        var s = "{\"kind\":\(kind),\"pubkey\":\(JsonUtil.escape(pubkey)),\"created_at\":\(createdAt),\"tags\":\(JsonUtil.tags(tags)),\"content\":\(JsonUtil.escape(content))"
        if let id = id { s += ",\"id\":\(JsonUtil.escape(id))" }
        if let sig = sig { s += ",\"sig\":\(JsonUtil.escape(sig))" }
        s += "}"
        return s
    }

    public func verify() -> Bool {
        guard let id = id, let sigHex = sig, let sigBytes = Hex.decode(sigHex), sigBytes.count == 64,
              let pubBytes = Hex.decode(pubkey), pubBytes.count == 32,
              let idBytes = Hex.decode(id), idBytes.count == 32 else { return false }
        guard computeId() == id else { return false }
        return Secp256k1.schnorrVerify(signature: sigBytes, message: idBytes, pubkeyXOnly: pubBytes)
    }

    public static func parse(json: String) -> NostrEvent? {
        guard let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data), let d = obj as? [String: Any] else { return nil }
        guard let kind = (d["kind"] as? NSNumber)?.intValue,
              let pubkey = d["pubkey"] as? String,
              let createdAt = (d["created_at"] as? NSNumber)?.int64Value,
              let rawTags = d["tags"] as? [Any],
              let content = d["content"] as? String else { return nil }
        var tags: [[String]] = []
        for rt in rawTags {
            guard let arr = rt as? [Any] else { return nil }
            var row: [String] = []
            for x in arr { guard let s = x as? String else { return nil }; row.append(s) }
            tags.append(row)
        }
        return NostrEvent(kind: kind, pubkey: pubkey, createdAt: createdAt, tags: tags, content: content, id: d["id"] as? String, sig: d["sig"] as? String)
    }

    public static func parse(jsonData: Data) -> NostrEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData), let d = obj as? [String: Any],
              let kind = (d["kind"] as? NSNumber)?.intValue,
              let pubkey = d["pubkey"] as? String,
              let createdAt = (d["created_at"] as? NSNumber)?.int64Value,
              let rawTags = d["tags"] as? [Any],
              let content = d["content"] as? String else { return nil }
        var tags: [[String]] = []
        for rt in rawTags {
            guard let arr = rt as? [Any] else { return nil }
            var row: [String] = []
            for x in arr { guard let s = x as? String else { return nil }; row.append(s) }
            tags.append(row)
        }
        return NostrEvent(kind: kind, pubkey: pubkey, createdAt: createdAt, tags: tags, content: content, id: d["id"] as? String, sig: d["sig"] as? String)
    }
}
