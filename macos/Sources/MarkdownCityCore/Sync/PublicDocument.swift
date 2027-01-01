import Foundation

/// NIP-23 public Markdown documents signed by the app identity key (docs/PUBLIC_DOCUMENTS_SPEC.md).
/// Shared by the macOS and iOS apps; bounds mirror the web reader exactly.
public enum PublicDocument {
    public static let kind = 30023
    public static let maxContentBytes = 48 * 1024
    public static let maxEventJsonBytes = 120_000
    public static let maxTitleBytes = 256
    public static let maxTagCount = 10
    public static let maxTagBytes = 48
    public static let maxDBytes = 128
    public static let maxRelayHints = 4
    public static let clientTag = "markdown-city"
    public static let webOrigin = "https://markdown.city"

    public static func isValidSlug(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil
    }

    public static func shareURL(naddr: String) -> String {
        webOrigin + "/#/a/" + naddr
    }

    /// Whitespace controls become a single space so words stay separated; other control
    /// characters are dropped (the reader rejects controls in title and t tags).
    static func sanitizeText(_ raw: String, maxBytes: Int) -> String {
        var out = ""
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            if value == 0x20 || value == 0x09 || value == 0x0a || value == 0x0b || value == 0x0c || value == 0x0d {
                if !out.isEmpty { pendingSpace = true }
                continue
            }
            if value == 0x7f || value <= 0x1f { continue }
            if pendingSpace {
                out += " "
                pendingSpace = false
            }
            out.unicodeScalars.append(scalar)
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return clampUtf8(trimmed, maxBytes: maxBytes).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clampUtf8(_ value: String, maxBytes: Int) -> String {
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let piece = String(scalar)
            let size = piece.utf8.count
            if used + size > maxBytes { break }
            out += piece
            used += size
        }
        return out
    }

    public static func sanitizeTitle(_ raw: String) -> String {
        sanitizeText(raw, maxBytes: maxTitleBytes)
    }

    public static func sanitizeTags(_ tags: [String]) -> [String] {
        var out: [String] = []
        for raw in tags {
            let cleaned = sanitizeText(raw, maxBytes: maxTagBytes)
            if cleaned.isEmpty { continue }
            if out.contains(cleaned) { continue }
            out.append(cleaned)
            if out.count >= maxTagCount { break }
        }
        return out
    }

    public enum ErrorCode: String {
        case invalidNote = "invalid-note"
        case contentTooLarge = "content-too-large"
        case eventTooLarge = "event-too-large"
        case noRelays = "no-relays"
        case lookupFailed = "lookup-failed"
        case publishFailed = "publish-failed"
    }

    public struct PublishError: Error, LocalizedError, Equatable {
        public let code: ErrorCode
        public let message: String
        public var errorDescription: String? { message }
        public init(code: ErrorCode, message: String) {
            self.code = code
            self.message = message
        }
    }

    public struct RelayOutcome: Equatable, Identifiable, Codable {
        public let relay: String
        public let ok: Bool
        public let error: String?
        public var id: String { relay }

        public init(relay: String, ok: Bool, error: String? = nil) {
            self.relay = relay
            self.ok = ok
            self.error = error
        }
    }

    public struct PublishResult: Equatable {
        public let ok: Bool
        public let unchanged: Bool
        public let eventJson: String
        public let eventId: String
        public let d: String
        public let createdAt: Int64
        public let publishedAt: Int64
        public let naddr: String
        public let relayHints: [String]
        public let relays: [RelayOutcome]
        public let media: [MediaOutcome]
        public let code: String
        public let message: String

        public var shareURL: String {
            naddr.isEmpty ? "" : PublicDocument.shareURL(naddr: naddr)
        }

        public var okRelayCount: Int { relays.filter { $0.ok }.count }

        static func failure(code: ErrorCode, message: String, outcomes: [RelayOutcome] = []) -> PublishResult {
            PublishResult(ok: false, unchanged: false, eventJson: "", eventId: "", d: "", createdAt: 0, publishedAt: 0, naddr: "",
                          relayHints: [], relays: outcomes, media: [], code: code.rawValue, message: message)
        }
    }

    /// Builds and signs the kind-30023 event for a saved note with the app identity key.
    /// The document address (`d`) is the note id, so edits keep the same address and share link.
    public static func buildEvent(
        note: Note,
        identityPriv: [UInt8],
        createdAt: Int64,
        publishedAt: Int64,
        metadata: PublishMetadataInput? = nil,
        allowLoopback: Bool = false
    ) throws -> NostrEvent {
        guard isValidSlug(note.id) else {
            throw PublishError(code: .invalidNote, message: "This note can't be published.")
        }
        guard createdAt >= 0, publishedAt >= 0 else {
            throw PublishError(code: .invalidNote, message: "This note can't be published.")
        }
        guard note.body.utf8.count <= maxContentBytes else {
            throw PublishError(code: .contentTooLarge, message: "This note is too large to publish publicly (limit 48 KiB).")
        }
        guard let pubBytes = Secp256k1.publicKeyXOnly(priv: identityPriv) else {
            throw PublishError(code: .invalidNote, message: "This note can't be published.")
        }
        let clean = try normalizeMetadata(metadata, allowLoopback: allowLoopback)
        var tags: [[String]] = [["d", note.id]]
        let title = sanitizeTitle(note.title)
        if !title.isEmpty { tags.append(["title", title]) }
        if !clean.summary.isEmpty { tags.append(["summary", clean.summary]) }
        if !clean.image.isEmpty { tags.append(["image", clean.image]) }
        tags.append(["published_at", String(publishedAt)])
        if !clean.language.isEmpty {
            tags.append(["L", languageNamespace])
            tags.append(["l", clean.language, languageNamespace])
        }
        for tag in sanitizeTags(note.tags) { tags.append(["t", tag]) }
        let availableRefSlots = max(0, maxTotalTags - tags.count - 1)
        for ref in referenceTagsFromBody(note.body, maxRefs: min(maxReferenceTags, availableRefSlots)) {
            tags.append(ref)
        }
        tags.append(["client", clientTag])
        if tags.count > maxTotalTags {
            throw PublishError(code: .eventTooLarge, message: "The public event has too many tags.")
        }
        var event = NostrEvent(kind: kind, pubkey: Hex.encode(pubBytes), createdAt: createdAt, tags: tags, content: note.body)
        let id = event.computeId()
        guard let idBytes = Hex.decode(id),
              let sig = Secp256k1.schnorrSign(message: idBytes, priv: identityPriv, aux: GiftWrap.zeroAux) else {
            throw PublishError(code: .invalidNote, message: "This note can't be published.")
        }
        event.id = id
        event.sig = Hex.encode(sig)
        guard event.signedJSON().utf8.count <= maxEventJsonBytes else {
            throw PublishError(code: .eventTooLarge, message: "The public event is too large (limit 120,000 bytes).")
        }
        return event
    }

    /// NIP-19 naddr TLV order: identifier, relay hints, author, kind.
    public static func encodeNaddr(identifier: String, pubkeyHex: String, kind: Int, relays: [String] = []) -> String? {
        guard let pubBytes = Hex.decode(pubkeyHex), pubBytes.count == 32 else { return nil }
        guard kind >= 0, kind <= 0xffffffff else { return nil }
        var payload: [UInt8] = []
        func appendTlv(_ type: UInt8, _ value: [UInt8]) -> Bool {
            guard value.count <= 255 else { return false }
            payload.append(type)
            payload.append(UInt8(value.count))
            payload.append(contentsOf: value)
            return true
        }
        guard appendTlv(0, Array(identifier.utf8)) else { return nil }
        for relay in relays {
            let bytes = Array(relay.utf8)
            guard !bytes.isEmpty, bytes.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }) else { return nil }
            guard appendTlv(1, bytes) else { return nil }
        }
        guard appendTlv(2, pubBytes) else { return nil }
        let k = UInt32(truncatingIfNeeded: kind)
        let kindBytes: [UInt8] = [UInt8((k >> 24) & 0xff), UInt8((k >> 16) & 0xff), UInt8((k >> 8) & 0xff), UInt8(k & 0xff)]
        guard appendTlv(3, kindBytes) else { return nil }
        return Bech32.encode(hrp: "naddr", data: payload)
    }

    static func matchesAddress(_ event: NostrEvent, pubkeyHex: String, slug: String) -> Bool {
        guard event.kind == kind, event.pubkey == pubkeyHex else { return false }
        return event.tags.contains { $0.count >= 2 && $0[0] == "d" && $0[1] == slug }
    }

    static func newestEvent(_ events: [NostrEvent]) -> NostrEvent? {
        var best: NostrEvent?
        for event in events {
            guard let current = best else {
                best = event
                continue
            }
            if event.createdAt > current.createdAt {
                best = event
            } else if event.createdAt == current.createdAt && (event.id ?? "") < (current.id ?? "") {
                best = event
            }
        }
        return best
    }

    static func readTag(_ event: NostrEvent, _ name: String) -> String? {
        guard let tag = event.tags.first(where: { $0.first == name }) else { return nil }
        return tag.count >= 2 ? tag[1] : nil
    }

    static func readPublishedAt(_ event: NostrEvent) -> Int64? {
        guard let value = readTag(event, "published_at") else { return nil }
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 1, scalars.count <= 12,
              scalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let parsed = Int64(value), parsed >= 0 else { return nil }
        return parsed
    }

    /// Compares only normalized document content: title, raw body, t tags, and optional metadata.
    static func isUnchanged(
        _ note: Note,
        existing: NostrEvent,
        metadataInput: PublishMetadataInput? = nil,
        allowLoopback: Bool = false
    ) -> Bool {
        guard existing.content == note.body else { return false }
        let existingTitle = sanitizeTitle(readTag(existing, "title") ?? "")
        guard sanitizeTitle(note.title) == existingTitle else { return false }
        let existingTags = sanitizeTags(
            existing.tags.filter { $0.count >= 2 && $0[0] == "t" }.map { $0[1] }
        )
        guard sanitizeTags(note.tags) == existingTags else { return false }
        let metadata = (try? normalizeMetadata(metadataInput, allowLoopback: allowLoopback)) ?? .empty
        let existingSummary = sanitizeSummary(readTag(existing, "summary") ?? "")
        guard metadata.summary == existingSummary else { return false }
        let existingImage = (readTag(existing, "image") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard metadata.image == existingImage else { return false }
        let existingLanguage = readLanguage(existing) ?? ""
        return metadata.language == existingLanguage
    }

    struct LookupOutcome {
        enum Status { case found, none, failed }
        let status: Status
        let event: NostrEvent?
        let foundRelays: [String]
        let outcomes: [RelayOutcome]
    }

    static func fetchExistingDocument(transport: RelayTransport, relays: [String], pubkeyHex: String, slug: String) async -> LookupOutcome {
        let filter = "{\"kinds\":[\(kind)],\"authors\":[\(JsonUtil.escape(pubkeyHex))],\"#d\":[\(JsonUtil.escape(slug))]}"
        var perRelay = [[NostrEvent]](repeating: [], count: relays.count)
        var errors = [String?](repeating: nil, count: relays.count)
        let settled: [(Int, [NostrEvent], String?)] = await withTaskGroup(of: (Int, [NostrEvent], String?).self) { group in
            for (index, relay) in relays.enumerated() {
                group.addTask {
                    do {
                        let raw = try await transport.fetch(filterJson: filter, from: relay)
                        var events: [NostrEvent] = []
                        for text in raw {
                            guard let event = NostrEvent.parse(json: text),
                                  matchesAddress(event, pubkeyHex: pubkeyHex, slug: slug),
                                  event.verify() else { continue }
                            events.append(event)
                        }
                        return (index, events, nil)
                    } catch {
                        return (index, [], error.localizedDescription)
                    }
                }
            }
            var results: [(Int, [NostrEvent], String?)] = []
            for await result in group { results.append(result) }
            return results
        }
        for (index, events, error) in settled where index >= 0 && index < relays.count {
            perRelay[index] = events
            errors[index] = error
        }
        let outcomes = relays.enumerated().map { index, relay in
            RelayOutcome(relay: relay, ok: errors[index] == nil, error: errors[index])
        }
        let answered = errors.enumerated().filter { $0.element == nil }.map { $0.offset }
        if answered.isEmpty {
            return LookupOutcome(status: .failed, event: nil, foundRelays: [], outcomes: outcomes)
        }
        var flat: [NostrEvent] = []
        for index in answered { flat.append(contentsOf: perRelay[index]) }
        guard let winner = newestEvent(flat) else {
            return LookupOutcome(status: .none, event: nil, foundRelays: [], outcomes: outcomes)
        }
        let winnerId = winner.id ?? ""
        var foundRelays: [String] = []
        for index in answered {
            if perRelay[index].contains(where: { ($0.id ?? "") == winnerId }) {
                let relay = relays[index]
                if !foundRelays.contains(relay) { foundRelays.append(relay) }
            }
        }
        return LookupOutcome(status: .found, event: winner, foundRelays: foundRelays, outcomes: outcomes)
    }

    /// Publishes a saved note as a NIP-23 public document signed by the app identity key.
    /// Targets the app's configured write relays. The newest existing event for the same
    /// address is fetched first so created_at strictly increases and published_at is kept.
    /// Identical content returns unchanged without signing or broadcasting a duplicate.
    public static func publish(
        note: Note,
        identityPriv: [UInt8],
        writeRelays: [String],
        transport: RelayTransport,
        nowMs: Int64,
        metadata: PublishMetadataInput? = nil,
        mediaServers: [String] = [],
        http: Blossom.HTTPClient = Blossom.URLSessionHTTPClient(),
        allowLoopback: Bool = false,
        onProgress: PublishProgressHandler? = nil
    ) async -> PublishResult {
        var relays: [String] = []
        for raw in writeRelays {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || relays.contains(trimmed) { continue }
            relays.append(trimmed)
        }
        if note.deleted || !isValidSlug(note.id) {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        if note.body.utf8.count > maxContentBytes {
            return PublishResult.failure(code: .contentTooLarge, message: "This note is too large to publish publicly (limit 48 KiB).")
        }
        if relays.isEmpty {
            return PublishResult.failure(code: .noRelays, message: "No write relays are configured.")
        }
        let normalizedMetadata: PublishMetadata
        do {
            normalizedMetadata = try normalizeMetadata(metadata, allowLoopback: allowLoopback)
        } catch let error as PublishError {
            return PublishResult.failure(code: error.code, message: error.message)
        } catch {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        guard let pubBytes = Secp256k1.publicKeyXOnly(priv: identityPriv) else {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        let pubkeyHex = Hex.encode(pubBytes)
        let lookup = await fetchExistingDocument(transport: transport, relays: relays, pubkeyHex: pubkeyHex, slug: note.id)
        emitProgress(onProgress, .lookupDone(relayCount: lookup.outcomes.count, found: lookup.status == .found))
        if lookup.status == .failed {
            return PublishResult.failure(
                code: .lookupFailed,
                message: "Couldn't check whether this note was already published. Try again.",
                outcomes: lookup.outcomes
            )
        }
        let existing = lookup.event
        let metadataInput = PublishMetadataInput(
            summary: normalizedMetadata.summary,
            image: normalizedMetadata.image,
            language: normalizedMetadata.language
        )
        if let existing = existing, isUnchanged(note, existing: existing, metadataInput: metadataInput, allowLoopback: allowLoopback) {
            let createdAt = existing.createdAt
            let publishedAt = readPublishedAt(existing) ?? max(1, existing.createdAt)
            let relayHints = Array(lookup.foundRelays.prefix(maxRelayHints))
            guard let naddr = encodeNaddr(identifier: note.id, pubkeyHex: pubkeyHex, kind: kind, relays: relayHints),
                  let eventId = existing.id else {
                return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
            }
            return PublishResult(
                ok: true,
                unchanged: true,
                eventJson: existing.signedJSON(),
                eventId: eventId,
                d: note.id,
                createdAt: createdAt,
                publishedAt: publishedAt,
                naddr: naddr,
                relayHints: relayHints,
                relays: relayHints.map { RelayOutcome(relay: $0, ok: true, error: nil) },
                media: [],
                code: "",
                message: ""
            )
        }
        let nowSec = max(1, nowMs / 1000)
        let updatedSec = max(0, note.updatedAt / 1000)
        let baseCreated = max(nowSec, updatedSec)
        let createdAt = existing.map { max(baseCreated, $0.createdAt + 1) } ?? baseCreated
        let publishedAt: Int64
        if let existing = existing {
            publishedAt = readPublishedAt(existing) ?? max(1, existing.createdAt)
        } else {
            publishedAt = nowSec
        }

        let event: NostrEvent
        do {
            event = try buildEvent(
                note: note,
                identityPriv: identityPriv,
                createdAt: createdAt,
                publishedAt: publishedAt,
                metadata: metadataInput,
                allowLoopback: allowLoopback
            )
        } catch let error as PublishError {
            return PublishResult.failure(code: error.code, message: error.message)
        } catch {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }

        let eventJson = event.signedJSON()
        var outcomes = [RelayOutcome?](repeating: nil, count: relays.count)
        let settled: [(Int, RelayOutcome)] = await withTaskGroup(of: (Int, RelayOutcome).self) { group in
            for (index, relay) in relays.enumerated() {
                group.addTask {
                    emitProgress(onProgress, .relay(relay: relay, status: .start, error: nil))
                    do {
                        _ = try await transport.publish(eventJson: eventJson, to: relay)
                        emitProgress(onProgress, .relay(relay: relay, status: .ok, error: nil))
                        return (index, RelayOutcome(relay: relay, ok: true, error: nil))
                    } catch {
                        let message = error.localizedDescription
                        emitProgress(onProgress, .relay(relay: relay, status: .error, error: message))
                        return (index, RelayOutcome(relay: relay, ok: false, error: message))
                    }
                }
            }
            var results: [(Int, RelayOutcome)] = []
            for await result in group { results.append(result) }
            return results
        }
        for (index, outcome) in settled { outcomes[index] = outcome }
        let relayOutcomes = outcomes.compactMap { $0 }
        let acked = relayOutcomes.filter { $0.ok }.map { $0.relay }
        if acked.isEmpty {
            return PublishResult.failure(code: .publishFailed, message: "Couldn't publish to any relay.", outcomes: relayOutcomes)
        }
        let relayHints = Array(acked.prefix(maxRelayHints))
        guard let naddr = encodeNaddr(identifier: note.id, pubkeyHex: pubkeyHex, kind: kind, relays: relayHints),
              let eventId = event.id else {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.", outcomes: relayOutcomes)
        }
        let normalizedServers = Blossom.normalizeServerList(mediaServers, allowLoopback: allowLoopback)
        let refs = mediaRefsForNote(body: note.body, image: normalizedMetadata.image)
        let media = await mirrorAll(
            refs: refs.blossom,
            servers: normalizedServers,
            identityPriv: identityPriv,
            http: http,
            options: Blossom.RequestOptions(allowLoopback: allowLoopback, nowSec: nowSec),
            onProgress: onProgress
        )
        return PublishResult(
            ok: true,
            unchanged: false,
            eventJson: eventJson,
            eventId: eventId,
            d: note.id,
            createdAt: createdAt,
            publishedAt: publishedAt,
            naddr: naddr,
            relayHints: relayHints,
            relays: relayOutcomes,
            media: media,
            code: "",
            message: ""
        )
    }

    /// Retries only the failed relay destinations of a successful publish, resending the exact
    /// signed event JSON. Event identity, timestamps, and document coordinate stay unchanged;
    /// relay hints and naddr are recomputed from the merged acknowledged relay set.
    public static func retry(
        eventJson: String,
        previousRelays: [RelayOutcome],
        transport: RelayTransport,
        expectedPubkey: String? = nil,
        expectedD: String? = nil,
        previousMedia: [MediaOutcome] = [],
        identityPriv: [UInt8]? = nil,
        http: Blossom.HTTPClient = Blossom.URLSessionHTTPClient(),
        allowLoopback: Bool = false,
        onProgress: PublishProgressHandler? = nil
    ) async -> PublishResult {
        guard let event = NostrEvent.parse(json: eventJson),
              let eventId = event.id,
              event.verify(),
              event.kind == kind else {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        if let expectedPubkey = expectedPubkey, event.pubkey != expectedPubkey {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        guard let d = readTag(event, "d"), isValidSlug(d), expectedD == nil || d == expectedD else {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.")
        }
        var merged: [RelayOutcome] = []
        var indexByRelay: [String: Int] = [:]
        var originalAcked: [String] = []
        for outcome in previousRelays {
            let relay = outcome.relay
            if relay.isEmpty || indexByRelay[relay] != nil { continue }
            indexByRelay[relay] = merged.count
            if outcome.ok { originalAcked.append(relay) }
            merged.append(RelayOutcome(relay: relay, ok: outcome.ok, error: outcome.ok ? nil : outcome.error))
        }
        if originalAcked.isEmpty {
            return PublishResult.failure(code: .publishFailed, message: "Couldn't retry this publish.", outcomes: merged)
        }
        let failed = merged.filter { !$0.ok }
        var newlyAcked: [String] = []
        if !failed.isEmpty {
            var retried = [RelayOutcome?](repeating: nil, count: failed.count)
            let settled: [(Int, RelayOutcome)] = await withTaskGroup(of: (Int, RelayOutcome).self) { group in
                for (index, outcome) in failed.enumerated() {
                    group.addTask {
                        emitProgress(onProgress, .relay(relay: outcome.relay, status: .start, error: nil))
                        do {
                            _ = try await transport.publish(eventJson: eventJson, to: outcome.relay)
                            emitProgress(onProgress, .relay(relay: outcome.relay, status: .ok, error: nil))
                            return (index, RelayOutcome(relay: outcome.relay, ok: true, error: nil))
                        } catch {
                            let message = error.localizedDescription
                            emitProgress(onProgress, .relay(relay: outcome.relay, status: .error, error: message))
                            return (index, RelayOutcome(relay: outcome.relay, ok: false, error: message))
                        }
                    }
                }
                var results: [(Int, RelayOutcome)] = []
                for await result in group { results.append(result) }
                return results
            }
            for (index, outcome) in settled { retried[index] = outcome }
            for (index, outcome) in failed.enumerated() {
                guard let updated = retried[index] else { continue }
                if let mergedIndex = indexByRelay[outcome.relay] { merged[mergedIndex] = updated }
                if updated.ok { newlyAcked.append(updated.relay) }
            }
        }
        var hints: [String] = []
        for relay in originalAcked + newlyAcked {
            if hints.contains(relay) { continue }
            hints.append(relay)
            if hints.count >= maxRelayHints { break }
        }
        guard let naddr = encodeNaddr(identifier: d, pubkeyHex: event.pubkey, kind: kind, relays: hints) else {
            return PublishResult.failure(code: .invalidNote, message: "This note can't be published.", outcomes: merged)
        }
        let createdAt = event.createdAt
        let publishedAt = readPublishedAt(event) ?? max(1, createdAt)
        var media = normalizeMediaOutcomes(previousMedia, allowLoopback: allowLoopback)
        let failedMedia = media.filter { !$0.ok }
        if !failedMedia.isEmpty {
            let image = readTag(event, "image") ?? ""
            let refs = mediaRefsForNote(body: event.content, image: image).blossom
            var byHash: [String: Blossom.ImageReference] = [:]
            for ref in refs { byHash[ref.hash] = ref }
            let options = Blossom.RequestOptions(allowLoopback: allowLoopback)
            let updates = await withTaskGroup(of: MediaOutcome.self) { group -> [MediaOutcome] in
                for previous in failedMedia {
                    group.addTask {
                        guard let ref = byHash[previous.sha256] else {
                            let message = "No image source is available to mirror."
                            emitProgress(onProgress, .media(server: previous.server, sha256: previous.sha256, status: .error, url: nil, error: message))
                            return MediaOutcome(server: previous.server, sha256: previous.sha256, ok: false, error: message, url: nil)
                        }
                        guard let priv = identityPriv else {
                            let message = "Signing key unavailable."
                            emitProgress(onProgress, .media(server: previous.server, sha256: previous.sha256, status: .error, url: nil, error: message))
                            return MediaOutcome(server: previous.server, sha256: previous.sha256, ok: false, error: message, url: nil)
                        }
                        return await mirrorOne(
                            server: previous.server,
                            ref: ref,
                            identityPriv: priv,
                            http: http,
                            options: options,
                            onProgress: onProgress
                        )
                    }
                }
                var results: [MediaOutcome] = []
                for await item in group { results.append(item) }
                return results
            }
            var mediaIndex: [String: Int] = [:]
            for (i, item) in media.enumerated() { mediaIndex[item.server + "|" + item.sha256] = i }
            for updated in updates {
                if let at = mediaIndex[updated.server + "|" + updated.sha256] { media[at] = updated }
            }
        }
        return PublishResult(
            ok: true,
            unchanged: false,
            eventJson: eventJson,
            eventId: eventId,
            d: d,
            createdAt: createdAt,
            publishedAt: publishedAt,
            naddr: naddr,
            relayHints: hints,
            relays: merged,
            media: media,
            code: "",
            message: ""
        )
    }
}
