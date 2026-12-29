import Foundation
import CoreFoundation

public enum SidecarError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let m): return "invalid sidecar: \(m)" }
    }
}

/// mc2 sidecar object (docs/MC2_SIDECAR_SPEC.md §3): encrypted summary + keywords for one exact
/// content revision of a note. Advisory derived data; never part of note conflict resolution.
public struct Sidecar: Equatable {
    public var v: Int
    public var op: String
    public var id: String
    public var contentHash: String
    public var summary: String
    public var keywords: [String]
    public var model: String
    public var generatedAt: Int64
    public var device: String
    public var opId: String

    public init(
        v: Int = 2,
        op: String = "meta",
        id: String,
        contentHash: String,
        summary: String,
        keywords: [String],
        model: String,
        generatedAt: Int64,
        device: String,
        opId: String
    ) {
        self.v = v
        self.op = op
        self.id = id
        self.contentHash = contentHash
        self.summary = summary
        self.keywords = keywords
        self.model = model
        self.generatedAt = generatedAt
        self.device = device
        self.opId = opId
    }

    // MARK: content hash (§3.1)

    /// SHA-256 hex of the compact JSON array [title, body, tags] of the winning mc1 put op.
    public static func contentHash(title: String, body: String, tags: [String]) -> String {
        let json = "[" + JsonUtil.escape(title) + "," + JsonUtil.escape(body) + "," + JsonUtil.stringArray(tags) + "]"
        return Hex.encode(sha256(Array(json.utf8)))
    }

    public static func contentHash(for note: Note) -> String {
        contentHash(title: note.title, body: note.body, tags: note.tags)
    }

    // MARK: merge order (§4.3)

    /// Total order key (generated_at, device, op_id); greater wins. Byte-wise UTF-8 ties.
    public static func compare(_ a: Sidecar, _ b: Sidecar) -> Int {
        if a.generatedAt != b.generatedAt { return a.generatedAt < b.generatedAt ? -1 : 1 }
        let ad = Array(a.device.utf8), bd = Array(b.device.utf8)
        if ad != bd { return ad.lexicographicallyPrecedes(bd) ? -1 : 1 }
        let ao = Array(a.opId.utf8), bo = Array(b.opId.utf8)
        if ao != bo { return ao.lexicographicallyPrecedes(bo) ? -1 : 1 }
        return 0
    }

    public static func isGreater(_ a: Sidecar, _ b: Sidecar) -> Bool {
        compare(a, b) > 0
    }

    // MARK: serialization (§3 fixed field order)

    public func toJSONString() -> String {
        return "{\"v\":\(v),\"op\":\"meta\",\"id\":\(JsonUtil.escape(id)),\"content_hash\":\(JsonUtil.escape(contentHash)),\"summary\":\(JsonUtil.escape(summary)),\"keywords\":\(JsonUtil.stringArray(keywords)),\"model\":\(JsonUtil.escape(model)),\"generated_at\":\(generatedAt),\"device\":\(JsonUtil.escape(device)),\"op_id\":\(JsonUtil.escape(opId))}"
    }

    // MARK: validation (§3, §3.3)

    public static func parse(json: String) throws -> Sidecar {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            throw SidecarError.invalid("not a JSON object")
        }
        let expected: Set<String> = ["v", "op", "id", "content_hash", "summary", "keywords", "model", "generated_at", "device", "op_id"]
        guard Set(dict.keys) == expected else { throw SidecarError.invalid("fields") }
        func str(_ k: String) throws -> String {
            guard let s = dict[k] as? String else { throw SidecarError.invalid("bad \(k)") }
            return s
        }
        let v = try integer(dict["v"], "v")
        guard v == 2 else { throw SidecarError.invalid("bad v") }
        let op = try str("op")
        guard op == "meta" else { throw SidecarError.invalid("bad op") }
        let id = try str("id")
        guard Operation.isValidNoteId(id) else { throw SidecarError.invalid("bad id") }
        let contentHash = try str("content_hash")
        guard isValidContentHash(contentHash) else { throw SidecarError.invalid("bad content_hash") }
        let summary = try str("summary")
        guard isValidSummary(summary) else { throw SidecarError.invalid("bad summary") }
        guard let rawKeywords = dict["keywords"] as? [Any] else { throw SidecarError.invalid("bad keywords") }
        var keywords: [String] = []
        for item in rawKeywords {
            guard let k = item as? String, isValidKeyword(k) else { throw SidecarError.invalid("bad keyword") }
            keywords.append(k)
        }
        guard keywords.count <= 12 else { throw SidecarError.invalid("too many keywords") }
        guard Set(keywords.map { Data($0.utf8) }).count == keywords.count else {
            throw SidecarError.invalid("duplicate keywords")
        }
        let model = try str("model")
        guard isValidModel(model) else { throw SidecarError.invalid("bad model") }
        let generatedAt = try integer(dict["generated_at"], "generated_at")
        guard generatedAt > 0 else { throw SidecarError.invalid("bad generated_at") }
        let device = try str("device")
        guard !device.isEmpty, device.count <= 64 else { throw SidecarError.invalid("bad device") }
        let opId = try str("op_id")
        guard Operation.isValidOpId(opId) else { throw SidecarError.invalid("bad op_id") }
        return Sidecar(v: 2, op: "meta", id: id, contentHash: contentHash, summary: summary, keywords: keywords, model: model, generatedAt: generatedAt, device: device, opId: opId)
    }

    private static func integer(_ value: Any?, _ name: String) throws -> Int64 {
        guard let n = value as? NSNumber else { throw SidecarError.invalid("bad \(name)") }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { throw SidecarError.invalid("bad \(name)") }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), d >= -9_007_199_254_740_992, d <= 9_007_199_254_740_992 else {
            throw SidecarError.invalid("bad \(name)")
        }
        return n.int64Value
    }

    public static func isValidContentHash(_ s: String) -> Bool {
        s.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private static func hasControl(_ s: String, allowNewlineTab: Bool) -> Bool {
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x7F { return true }
            if v <= 0x1F {
                if allowNewlineTab && (v == 0x0A || v == 0x09) { continue }
                return true
            }
        }
        return false
    }

    public static func isValidSummary(_ s: String) -> Bool {
        let bytes = s.utf8.count
        return bytes >= 1 && bytes <= 1024 && !hasControl(s, allowNewlineTab: true)
    }

    public static func isValidKeyword(_ s: String) -> Bool {
        let bytes = s.utf8.count
        guard bytes >= 1 && bytes <= 48 else { return false }
        if s != s.trimmingCharacters(in: .whitespacesAndNewlines) { return false }
        return !hasControl(s, allowNewlineTab: false)
    }

    public static func isValidModel(_ s: String) -> Bool {
        let bytes = s.utf8.count
        return bytes >= 1 && bytes <= 128 && !hasControl(s, allowNewlineTab: false)
    }

    // MARK: generator normalization (§3.3: generators MUST normalize)

    private static func truncateUTF8(_ s: String, maxBytes: Int) -> String {
        var out = ""
        var count = 0
        for scalar in s.unicodeScalars {
            let n = String(scalar).utf8.count
            if count + n > maxBytes { break }
            out.unicodeScalars.append(scalar)
            count += n
        }
        return out
    }

    private static func stripControls(_ s: String, keepNewlineTab: Bool) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x7F { continue }
            if v <= 0x1F {
                if keepNewlineTab && (v == 0x0A || v == 0x09) {
                    out.unicodeScalars.append(scalar)
                } else if v == 0x0D {
                    // normalize CR to newline when newlines are allowed; otherwise drop
                    if keepNewlineTab { out.unicodeScalars.append("\n") }
                }
                continue
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    public static func normalizeSummary(_ raw: String) throws -> String {
        let cleaned = stripControls(raw, keepNewlineTab: true).trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = truncateUTF8(cleaned, maxBytes: 1024)
        guard isValidSummary(truncated) else { throw SidecarError.invalid("summary is empty") }
        return truncated
    }

    public static func normalizeKeywords(_ raw: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<Data>()
        for item in raw {
            var k = stripControls(item, keepNewlineTab: false).trimmingCharacters(in: .whitespacesAndNewlines)
            if k.isEmpty { continue }
            k = truncateUTF8(k, maxBytes: 48).trimmingCharacters(in: .whitespacesAndNewlines)
            if k.isEmpty { continue }
            let key = Data(k.utf8)
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(k)
            if out.count == 12 { break }
        }
        return out
    }

    public static func normalizeModel(_ raw: String) throws -> String {
        let cleaned = stripControls(raw, keepNewlineTab: false).trimmingCharacters(in: .whitespacesAndNewlines)
        let model = truncateUTF8(cleaned, maxBytes: 128)
        guard isValidModel(model) else { throw SidecarError.invalid("model is empty") }
        return model
    }
}
