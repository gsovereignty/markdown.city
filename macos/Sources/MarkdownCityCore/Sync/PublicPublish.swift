import Foundation

/// One live publish progress row (relay or media destination) rendered by the native result sheets.
public struct PublishProgressRow: Equatable, Identifiable {
    public enum Status: String, Equatable {
        case pending
        case ok
        case error
    }

    public let id: String
    public let label: String
    public let status: Status
    public let error: String?

    public init(id: String, label: String, status: Status, error: String? = nil) {
        self.id = id
        self.label = label
        self.status = status
        self.error = error
    }
}

/// Richer NIP-23 publish metadata, reference tags, published-vs-local state and diff.
/// Mirrors web/src/core/public/publish.ts and compare.ts for Apple parity.

extension PublicDocument {
    public static let maxSummaryBytes = 300
    public static let maxImageBytes = 2048
    public static let maxTotalTags = 100
    public static let maxReferenceTags = 32
    public static let languageNamespace = "ISO-639-1"

    public struct PublishMetadataInput: Equatable {
        public var summary: String?
        public var image: String?
        public var language: String?

        public init(summary: String? = nil, image: String? = nil, language: String? = nil) {
            self.summary = summary
            self.image = image
            self.language = language
        }
    }

    public struct PublishMetadata: Codable, Equatable {
        public var summary: String
        public var image: String
        public var language: String

        public init(summary: String = "", image: String = "", language: String = "") {
            self.summary = summary
            self.image = image
            self.language = language
        }

        public static let empty = PublishMetadata()
    }

    public static let iso6391Codes: Set<String> = Set(
        "aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu cv cy da de dv dz ee el en eo es et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id ie ig ii ik io is it iu ja jv ka kg ki kj kk kl km kn ko kr ks ku kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl nn no nr nv ny oc oj om or os pa pi pl ps pt qu rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv sw ta te tg th ti tk tl tn to tr ts tt tw ty ug uk ur uz ve vi vo wa wo xh yi yo za zh zu"
            .split(separator: " ").map(String.init)
    )

    public static func isIso6391Language(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 2, bytes.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return false }
        return iso6391Codes.contains(value)
    }

    public static func sanitizeSummary(_ raw: String) -> String {
        sanitizeText(raw, maxBytes: maxSummaryBytes)
    }

    /// Validates and normalizes optional publish metadata (summary, cover image URL, language).
    public static func normalizeMetadata(_ raw: PublishMetadataInput?, allowLoopback: Bool = false) throws -> PublishMetadata {
        guard let raw = raw else { return .empty }
        let summary = sanitizeSummary(raw.summary ?? "")
        var image = ""
        if let rawImage = raw.image {
            let trimmed = rawImage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.utf8.count > maxImageBytes || !Blossom.isAllowedMediaURL(trimmed, allowLoopback: allowLoopback) {
                    throw PublishError(code: .invalidNote, message: "Cover image must be a secure HTTPS image address.")
                }
                image = trimmed
            }
        }
        var language = ""
        if let rawLanguage = raw.language {
            let trimmed = rawLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty {
                guard isIso6391Language(trimmed) else {
                    throw PublishError(code: .invalidNote, message: "Language must be a lowercase two-letter ISO 639-1 code.")
                }
                language = trimmed
            }
        }
        return PublishMetadata(summary: summary, image: image, language: language)
    }

    static func readLanguage(_ event: NostrEvent) -> String? {
        var hasNamespace = false
        var language: String? = nil
        for tag in event.tags {
            if tag.count >= 2 && tag[0] == "L" && tag[1] == languageNamespace {
                hasNamespace = true
            }
            if tag.count >= 3 && tag[0] == "l" && tag[2] == languageNamespace && isIso6391Language(tag[1]) {
                if language == nil { language = tag[1] }
            }
        }
        return hasNamespace ? language : nil
    }

    // MARK: NIP-19 / NIP-27 reference tags

    struct TlvRecord {
        let type: UInt8
        let value: [UInt8]
    }

    static func parseTlv(_ bytes: [UInt8]) -> [TlvRecord]? {
        var records: [TlvRecord] = []
        var offset = 0
        while offset < bytes.count {
            if offset + 2 > bytes.count { return nil }
            let type = bytes[offset]
            let length = Int(bytes[offset + 1])
            offset += 2
            if offset + length > bytes.count { return nil }
            records.append(TlvRecord(type: type, value: Array(bytes[offset..<(offset + length)])))
            offset += length
        }
        return records
    }

    static func printableAscii(_ bytes: [UInt8]) -> String? {
        for b in bytes where b < 0x21 || b > 0x7e { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func uint32BE(_ bytes: [UInt8]) -> Int {
        (Int(bytes[0]) << 24) | (Int(bytes[1]) << 16) | (Int(bytes[2]) << 8) | Int(bytes[3])
    }

    /// Validated NIP-19 relay hint: public clearnet wss, or loopback ws for local testing.
    static func normalizeHintRelay(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil else { return nil }
        if scheme == "wss" {
            return Nip66RelayDiscovery.isPublicClearnetRelayURL(trimmed) ? trimmed : nil
        }
        if scheme == "ws" {
            let loopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
            return loopback ? trimmed : nil
        }
        return nil
    }

    static func referenceTagsFromBody(_ body: String, maxRefs: Int) -> [[String]] {
        if body.isEmpty || maxRefs <= 0 { return [] }
        guard let regex = try? NSRegularExpression(pattern: "nostr:([a-z0-9]{10,2000})", options: [.caseInsensitive]) else {
            return []
        }
        let ns = body as NSString
        let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
        var out: [[String]] = []
        var seen = Set<String>()
        for match in matches {
            if out.count >= maxRefs { break }
            guard match.numberOfRanges > 1 else { continue }
            let code = ns.substring(with: match.range(at: 1)).lowercased()
            if !(code.hasPrefix("npub1") || code.hasPrefix("nprofile1") || code.hasPrefix("note1") || code.hasPrefix("nevent1") || code.hasPrefix("naddr1")) {
                continue
            }
            guard let decoded = Bech32.decode(code) else { continue }
            let hrp = decoded.hrp
            let data = decoded.data
            if hrp == "npub" || hrp == "note" {
                guard data.count == 32 else { continue }
                let hex = Hex.encode(data)
                let key = (hrp == "npub" ? "p:" : "e:") + hex
                if seen.contains(key) { continue }
                seen.insert(key)
                out.append([hrp == "npub" ? "p" : "e", hex])
                continue
            }
            guard hrp == "nprofile" || hrp == "nevent" || hrp == "naddr" else { continue }
            guard let records = parseTlv(data) else { continue }
            var special: [UInt8]? = nil
            var author: [UInt8]? = nil
            var kind: Int? = nil
            var relays: [String] = []
            var badAuthor = false
            var badKind = false
            for record in records {
                switch record.type {
                case 0:
                    if special == nil { special = record.value }
                case 1:
                    if record.value.count > 0 && record.value.count <= 512,
                       let relay = printableAscii(record.value) {
                        relays.append(relay)
                    }
                case 2:
                    if record.value.count != 32 { badAuthor = true }
                    else if author == nil { author = record.value }
                case 3:
                    if record.value.count != 4 { badKind = true }
                    else if kind == nil { kind = uint32BE(record.value) }
                default:
                    break
                }
            }
            if badAuthor || badKind { continue }
            let hint = relays.compactMap { normalizeHintRelay($0) }.first
            if hrp == "nprofile" {
                // NIP-19 nprofile TLV: type 0 is the 32-byte pubkey, type 1 relay hints.
                guard let pubBytes = special ?? author, pubBytes.count == 32 else { continue }
                let pubHex = Hex.encode(pubBytes)
                let key = "p:" + pubHex
                if seen.contains(key) {
                    if let hint = hint,
                       let idx = out.firstIndex(where: { $0.count >= 2 && $0[0] == "p" && $0[1] == pubHex }),
                       out[idx].count == 2 {
                        out[idx].append(hint)
                    }
                    continue
                }
                seen.insert(key)
                out.append(hint.map { ["p", pubHex, $0] } ?? ["p", pubHex])
            } else if hrp == "nevent" {
                guard let special = special, special.count == 32 else { continue }
                let id = Hex.encode(special)
                let key = "e:" + id
                if seen.contains(key) {
                    if let hint = hint,
                       let idx = out.firstIndex(where: { $0.count >= 2 && $0[0] == "e" && $0[1] == id }),
                       out[idx].count == 2 {
                        out[idx].append(hint)
                    }
                    continue
                }
                seen.insert(key)
                out.append(hint.map { ["e", id, $0] } ?? ["e", id])
            } else if hrp == "naddr" {
                guard let special = special, let author = author, let kind = kind else { continue }
                let pubHex = Hex.encode(author)
                let identifier = String(decoding: special, as: UTF8.self)
                if identifier.utf8.count > 256 { continue }
                if identifier.unicodeScalars.contains(where: { $0.value <= 0x1f || $0.value == 0x7f }) { continue }
                let coord = String(kind) + ":" + pubHex + ":" + identifier
                let key = "a:" + coord
                if seen.contains(key) {
                    if let hint = hint,
                       let idx = out.firstIndex(where: { $0.count >= 2 && $0[0] == "a" && $0[1] == coord }),
                       out[idx].count == 2 {
                        out[idx].append(hint)
                    }
                    continue
                }
                seen.insert(key)
                out.append(hint.map { ["a", coord, $0] } ?? ["a", coord])
            }
        }
        return out
    }

    // MARK: publish result media/progress/state types

    public struct MediaOutcome: Codable, Equatable, Identifiable {
        public let server: String
        public let sha256: String
        public let ok: Bool
        public let error: String?
        public let url: String?

        public var id: String { server + "|" + sha256 }

        public init(server: String, sha256: String, ok: Bool, error: String? = nil, url: String? = nil) {
            self.server = server
            self.sha256 = sha256
            self.ok = ok
            self.error = error
            self.url = url
        }
    }

    public enum PublishStageStatus: String, Equatable {
        case start
        case ok
        case error
    }

    public enum PublishProgress: Equatable {
        case lookupDone(relayCount: Int, found: Bool)
        case relay(relay: String, status: PublishStageStatus, error: String?)
        case media(server: String, sha256: String, status: PublishStageStatus, url: String?, error: String?)
    }

    public typealias PublishProgressHandler = (PublishProgress) -> Void

    public struct PublishState: Codable, Equatable {
        public var eventId: String
        public var d: String
        public var createdAt: Int64
        public var publishedAt: Int64
        public var naddr: String
        public var relayHints: [String]
        public var relays: [RelayOutcome]
        public var media: [MediaOutcome]
        public var eventJson: String
        public var title: String
        public var body: String
        public var tags: [String]
        public var metadata: PublishMetadata
        public var publishedLocallyAt: Int64

        public init(
            eventId: String,
            d: String,
            createdAt: Int64,
            publishedAt: Int64,
            naddr: String,
            relayHints: [String],
            relays: [RelayOutcome],
            media: [MediaOutcome] = [],
            eventJson: String,
            title: String,
            body: String,
            tags: [String],
            metadata: PublishMetadata,
            publishedLocallyAt: Int64
        ) {
            self.eventId = eventId
            self.d = d
            self.createdAt = createdAt
            self.publishedAt = publishedAt
            self.naddr = naddr
            self.relayHints = relayHints
            self.relays = relays
            self.media = media
            self.eventJson = eventJson
            self.title = title
            self.body = body
            self.tags = tags
            self.metadata = metadata
            self.publishedLocallyAt = publishedLocallyAt
        }
    }

    // MARK: published-vs-local diff

    public struct DiffLine: Equatable {
        public enum Kind: String, Equatable {
            case same
            case added
            case removed
        }
        public let kind: Kind
        public let text: String

        public init(kind: Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public struct PublishedDiffSummary: Equatable {
        public let changed: Bool
        public let changes: [String]
        public let diff: [DiffLine]
        public let addedLines: Int
        public let removedLines: Int

        public init(changed: Bool, changes: [String], diff: [DiffLine], addedLines: Int, removedLines: Int) {
            self.changed = changed
            self.changes = changes
            self.diff = diff
            self.addedLines = addedLines
            self.removedLines = removedLines
        }
    }

    static let maxDiffLines = 400

    static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        return text.components(separatedBy: "\n")
    }

    /// Line-based LCS diff capped for UI display; oversized bodies fall back to a block diff.
    public static func diffLines(before: String, after: String) -> [DiffLine] {
        let a = splitLines(before)
        let b = splitLines(after)
        if a.count > maxDiffLines || b.count > maxDiffLines {
            return a.map { DiffLine(kind: .removed, text: $0) } + b.map { DiffLine(kind: .added, text: $0) }
        }
        let n = a.count
        let m = b.count
        var table = [[UInt32]](repeating: [UInt32](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        table[i][j] = table[i + 1][j + 1] + 1
                    } else {
                        table[i][j] = max(table[i + 1][j], table[i][j + 1])
                    }
                }
            }
        }
        var out: [DiffLine] = []
        var i = 0
        var j = 0
        while i < n && j < m {
            if a[i] == b[j] {
                out.append(DiffLine(kind: .same, text: a[i]))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                out.append(DiffLine(kind: .removed, text: a[i]))
                i += 1
            } else {
                out.append(DiffLine(kind: .added, text: b[j]))
                j += 1
            }
        }
        while i < n {
            out.append(DiffLine(kind: .removed, text: a[i]))
            i += 1
        }
        while j < m {
            out.append(DiffLine(kind: .added, text: b[j]))
            j += 1
        }
        return out
    }

    // MARK: progress and media mirroring helpers

    static func emitProgress(_ handler: PublishProgressHandler?, _ event: PublishProgress) {
        guard let handler = handler else { return }
        handler(event)
    }

    static func mediaRefsForNote(body: String, image: String) -> Blossom.ExtractedImageReferences {
        Blossom.extractImageReferences(body: body, extraUrls: image.isEmpty ? [] : [image])
    }

    static func mirrorOne(
        server: String,
        ref: Blossom.ImageReference,
        identityPriv: [UInt8],
        http: Blossom.HTTPClient,
        options: Blossom.RequestOptions,
        onProgress: PublishProgressHandler?
    ) async -> MediaOutcome {
        emitProgress(onProgress, .media(server: server, sha256: ref.hash, status: .start, url: nil, error: nil))
        if let present = ref.sources.first(where: { $0.hasPrefix(server + "/") }) {
            emitProgress(onProgress, .media(server: server, sha256: ref.hash, status: .ok, url: present, error: nil))
            return MediaOutcome(server: server, sha256: ref.hash, ok: true, error: nil, url: present)
        }
        do {
            let descriptor = try await Blossom.mirrorBlobToServer(
                serverRaw: server,
                sha256: ref.hash,
                sources: ref.sources,
                identityPriv: identityPriv,
                http: http,
                options: options
            )
            emitProgress(onProgress, .media(server: server, sha256: ref.hash, status: .ok, url: descriptor.url, error: nil))
            return MediaOutcome(server: server, sha256: ref.hash, ok: true, error: nil, url: descriptor.url)
        } catch {
            let message = (error as? Blossom.BlossomError)?.message ?? error.localizedDescription
            emitProgress(onProgress, .media(server: server, sha256: ref.hash, status: .error, url: nil, error: message))
            return MediaOutcome(server: server, sha256: ref.hash, ok: false, error: message, url: nil)
        }
    }

    static func mirrorAll(
        refs: [Blossom.ImageReference],
        servers: [String],
        identityPriv: [UInt8],
        http: Blossom.HTTPClient,
        options: Blossom.RequestOptions,
        onProgress: PublishProgressHandler?
    ) async -> [MediaOutcome] {
        if refs.isEmpty || servers.isEmpty { return [] }
        var tasks: [(String, Blossom.ImageReference)] = []
        for server in servers {
            for ref in refs { tasks.append((server, ref)) }
        }
        var results = [MediaOutcome?](repeating: nil, count: tasks.count)
        await withTaskGroup(of: (Int, MediaOutcome).self) { group in
            for (index, pair) in tasks.enumerated() {
                group.addTask {
                    let outcome = await mirrorOne(
                        server: pair.0,
                        ref: pair.1,
                        identityPriv: identityPriv,
                        http: http,
                        options: options,
                        onProgress: onProgress
                    )
                    return (index, outcome)
                }
            }
            for await (index, outcome) in group {
                if index >= 0 && index < results.count { results[index] = outcome }
            }
        }
        return results.compactMap { $0 }
    }

    static func normalizeMediaOutcomes(_ raw: [MediaOutcome], allowLoopback: Bool) -> [MediaOutcome] {
        var merged: [MediaOutcome] = []
        var seen = Set<String>()
        for outcome in raw {
            guard let server = Blossom.normalizeServerList([outcome.server], allowLoopback: allowLoopback).first,
                  Blossom.isHex64Lowercase(outcome.sha256) else { continue }
            let key = server + "|" + outcome.sha256
            if seen.contains(key) { continue }
            seen.insert(key)
            let ok = outcome.ok
            let error = ok ? nil : (outcome.error ?? "failed")
            let url = (outcome.url?.isEmpty == false) ? outcome.url : nil
            merged.append(MediaOutcome(server: server, sha256: outcome.sha256, ok: ok, error: error, url: url))
        }
        return merged
    }

    /// Compares a local saved note + metadata against the stored last-published snapshot.
    public static func comparePublishedState(
        state: PublishState,
        note: Note,
        metadataInput: PublishMetadataInput? = nil,
        allowLoopback: Bool = false
    ) throws -> PublishedDiffSummary {
        let metadata = try normalizeMetadata(
            metadataInput ?? PublishMetadataInput(summary: state.metadata.summary, image: state.metadata.image, language: state.metadata.language),
            allowLoopback: allowLoopback
        )
        let previous = try normalizeMetadata(
            PublishMetadataInput(summary: state.metadata.summary, image: state.metadata.image, language: state.metadata.language),
            allowLoopback: allowLoopback
        )
        var changes: [String] = []
        if sanitizeTitle(state.title) != sanitizeTitle(note.title) { changes.append("title") }
        if state.body != note.body { changes.append("body") }
        if sanitizeTags(state.tags) != sanitizeTags(note.tags) { changes.append("tags") }
        if previous.summary != metadata.summary { changes.append("summary") }
        if previous.image != metadata.image { changes.append("cover image") }
        if previous.language != metadata.language { changes.append("language") }
        let diff = diffLines(before: state.body, after: note.body)
        var added = 0
        var removed = 0
        for line in diff {
            if line.kind == .added { added += 1 }
            else if line.kind == .removed { removed += 1 }
        }
        return PublishedDiffSummary(changed: !changes.isEmpty, changes: changes, diff: diff, addedLines: added, removedLines: removed)
    }
}
