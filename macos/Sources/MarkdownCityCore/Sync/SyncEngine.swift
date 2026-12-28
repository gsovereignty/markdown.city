import Foundation

public enum SyncSettings {
    public static let defaultRelays = ["wss://nostr.middling.mydns.jp", "wss://relay.ditto.pub", "wss://relay.coinos.io", "wss://nostr.data.haus", "wss://relay.satlantis.io", "wss://relay.ru.ac.th", "wss://relay.carlismo.mx", "wss://nostr.hifish.org", "wss://relay.grunq.com", "wss://relay.notoshi.win"]
}

public struct RelayStatus: Equatable, Codable {
    public var relay: String
    public var publishAttempts: Int = 0
    public var publishSuccesses: Int = 0
    public var publishErrors: [String] = []
    public var fetchOk: Bool = false
    public var fetchedEvents: Int = 0
    public var fetchError: String? = nil

    public init(
        relay: String,
        publishAttempts: Int = 0,
        publishSuccesses: Int = 0,
        publishErrors: [String] = [],
        fetchOk: Bool = false,
        fetchedEvents: Int = 0,
        fetchError: String? = nil
    ) {
        self.relay = relay
        self.publishAttempts = publishAttempts
        self.publishSuccesses = publishSuccesses
        self.publishErrors = publishErrors
        self.fetchOk = fetchOk
        self.fetchedEvents = fetchedEvents
        self.fetchError = fetchError
    }

    /// True when the relay acknowledged at least one publish or completed a fetch.
    public var reachable: Bool { fetchOk || publishSuccesses > 0 }
    /// True when any publish or fetch attempt failed on this relay.
    public var hasFailures: Bool { fetchError != nil || !publishErrors.isEmpty }
}

public struct SyncSummary: Equatable, Codable {
    public var startedAt: Int64
    public var finishedAt: Int64
    public var published: Int
    public var pendingRemaining: Int
    public var fetchedEvents: Int
    public var appliedOps: Int
    /// Titles of notes whose tombstone lost to a newer put during this sync (newer edit wins).
    public var resurrectedTitles: [String]
    public var duplicates: Int
    public var invalid: Int
    public var relays: [RelayStatus]

    public init(
        startedAt: Int64,
        finishedAt: Int64,
        published: Int,
        pendingRemaining: Int,
        fetchedEvents: Int,
        appliedOps: Int,
        resurrectedTitles: [String],
        duplicates: Int,
        invalid: Int,
        relays: [RelayStatus]
    ) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.published = published
        self.pendingRemaining = pendingRemaining
        self.fetchedEvents = fetchedEvents
        self.appliedOps = appliedOps
        self.resurrectedTitles = resurrectedTitles
        self.duplicates = duplicates
        self.invalid = invalid
        self.relays = relays
    }

    /// Number of relays that acknowledged a publish or completed a fetch during this sync.
    public var reachableRelayCount: Int { relays.filter { $0.reachable }.count }
    /// True when every configured relay was unreachable in this sync.
    public var allRelaysFailed: Bool { !relays.isEmpty && reachableRelayCount == 0 }
}

public enum IngestOutcome: Equatable {
    /// `resurrected` is true when an applied put replaced a local tombstone (a newer edit won).
    case applied(noteId: String, op: String, resurrected: Bool)
    case duplicate
    case invalid(String)
}

public final class SyncEngine {
    /// Settings key holding the last completed sync summary as JSON (persists across relaunches).
    public static let lastSyncSettingKey = "last_sync"

    public let store: SQLiteStore
    public private(set) var identityPriv: [UInt8]
    public let deviceId: String
    public private(set) var relayURLs: [String]
    public var now: () -> Int64

    public init(store: SQLiteStore, identityPriv: [UInt8], now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) throws {
        guard Secp256k1.isValidPrivateKey(identityPriv) else { throw StoreError.invalid("invalid identity private key") }
        self.store = store
        self.identityPriv = identityPriv
        self.now = now
        if let d = try store.getSetting("device_id"), !d.isEmpty {
            self.deviceId = d
        } else {
            let d = Operation.randomUUID()
            try store.setSetting("device_id", d)
            self.deviceId = d
        }
        var stored: [String] = []
        var seen = Set<String>()
        if let raw = try store.getSetting("relays"), let data = raw.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
            for r in arr {
                let s = r.trimmingCharacters(in: .whitespacesAndNewlines)
                if SyncEngine.isValidRelayURL(s) && seen.insert(s).inserted { stored.append(s) }
            }
        }
        if stored.isEmpty {
            self.relayURLs = SyncSettings.defaultRelays
            try store.setSetting("relays", JsonUtil.stringArray(SyncSettings.defaultRelays))
        } else {
            self.relayURLs = stored
            try store.setSetting("relays", JsonUtil.stringArray(stored))
        }
    }

    // MARK: identity

    public var identityPubHex: String {
        Hex.encode(Secp256k1.publicKeyXOnly(priv: identityPriv)!)
    }

    public var npub: String { Bech32.encode(hrp: "npub", data: Hex.decode(identityPubHex)!) }
    public var nsec: String { Bech32.encode(hrp: "nsec", data: identityPriv) }

    public static func newIdentity() -> [UInt8] {
        var priv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(priv) { priv = Hex.randomBytes(32) }
        return priv
    }

    /// Loads the persisted identity, generating and saving one on first run.
    public static func loadOrCreateIdentity(store: SQLiteStore) throws -> [UInt8] {
        if let hex = try store.getSetting("identity_nsec"), let priv = Hex.decode(hex), Secp256k1.isValidPrivateKey(priv) {
            return priv
        }
        let priv = newIdentity()
        try store.setSetting("identity_nsec", Hex.encode(priv))
        return priv
    }

    /// Validates and parses an identity private key (64-char hex or bech32 nsec).
    public static func parseIdentity(_ source: String) throws -> [UInt8] {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        var priv: [UInt8]? = Hex.decode(trimmed)
        if priv == nil || priv!.count != 32 {
            if let decoded = Bech32.decode(trimmed), decoded.hrp == "nsec", decoded.data.count == 32 {
                priv = decoded.data
            }
        }
        guard let key = priv, Secp256k1.isValidPrivateKey(key) else {
            throw StoreError.invalid("expected a 64-char hex secret key or an nsec1... bech32 key")
        }
        return key
    }

    /// Validates and replaces the identity private key (from hex or bech32 nsec). Persists it.
    public func importIdentity(_ source: String) throws {
        let key = try SyncEngine.parseIdentity(source)
        identityPriv = key
        try store.setSetting("identity_nsec", Hex.encode(key))
    }

    // MARK: relays

    /// A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace.
    public static func isValidRelayURL(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.contains(where: { $0.isWhitespace }) { return false }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = comps.host, !host.isEmpty else { return false }
        return true
    }

    /// Validates and persists the relay list. Invalid URLs are rejected with an error instead of
    /// being silently dropped, an empty list is rejected, and duplicates are removed.
    public func setRelays(_ urls: [String]) throws {
        var cleaned: [String] = []
        var invalid: [String] = []
        var seen = Set<String>()
        for raw in urls {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            if SyncEngine.isValidRelayURL(s) {
                if seen.insert(s).inserted { cleaned.append(s) }
            } else {
                invalid.append(s)
            }
        }
        if !invalid.isEmpty {
            throw StoreError.invalid("invalid relay URL\(invalid.count > 1 ? "s" : ""): \(invalid.joined(separator: ", ")). Expected ws:// or wss:// URLs with a host.")
        }
        if cleaned.isEmpty {
            throw StoreError.invalid("at least one relay URL is required")
        }
        relayURLs = cleaned
        try store.setSetting("relays", JsonUtil.stringArray(cleaned))
    }

    // MARK: local operations

    private func persistLocal(_ op: Operation) throws {
        let (rumor, _) = GiftWrap.makeRumor(op: op, identityPubHex: identityPubHex)
        guard let rumorId = rumor.id else { throw StoreError.invalid("rumor id failed") }
        let t = now()
        let wrap = try GiftWrap.createWrap(op: op, identityPriv: identityPriv, identityPubHex: identityPubHex, nowMs: t)
        guard let wrapId = wrap.id else { throw StoreError.invalid("wrap id failed") }
        _ = wrapId
        try store.storeLocalOperation(op: op, rumorId: rumorId, wrap: wrap, wrapJson: wrap.signedJSON(), now: t)
    }

    public func createNote(title: String, body: String, tags: [String] = []) throws -> Note {
        let t = now()
        let op = Operation(v: 1, op: "put", id: Operation.randomUUID(), title: title, body: body, tags: tags, createdAt: t, updatedAt: t, device: deviceId, opId: Operation.randomOpId())
        try persistLocal(op)
        return try store.getNote(op.id)!
    }

    public func updateNote(id: String, title: String, body: String, tags: [String]) throws -> Note {
        guard let existing = try store.getNote(id), !existing.deleted else { throw StoreError.invalid("note not found: \(id)") }
        let t = max(now(), existing.winTs + 1)
        let op = Operation(v: 1, op: "put", id: id, title: title, body: body, tags: tags, createdAt: existing.createdAt, updatedAt: t, device: deviceId, opId: Operation.randomOpId())
        try persistLocal(op)
        return try store.getNote(id)!
    }

    @discardableResult
    public func deleteNote(id: String) throws -> Bool {
        guard let existing = try store.getNote(id), !existing.deleted else { return false }
        let t = max(now(), existing.winTs + 1)
        let op = Operation(v: 1, op: "delete", id: id, deletedAt: t, device: deviceId, opId: Operation.randomOpId())
        try persistLocal(op)
        return true
    }

    public func listNotes() throws -> [Note] { try store.listNotes() }
    public func searchNotes(_ q: String) throws -> [Note] { try store.searchNotes(q) }

    // MARK: ingest

    public func ingest(wrap: NostrEvent) -> IngestOutcome {
        guard let wid = wrap.id else { return .invalid("event without id") }
        if (try? store.isProcessed(wid)) == true { return .duplicate }
        do {
            let (op, rumorId) = try GiftWrap.open(wrap: wrap, identityPriv: identityPriv)
            let prior = try? store.getNote(op.id)
            let inserted = try store.applyOperation(op, rumorId: rumorId)
            try? store.markProcessed(wid, at: now())
            if inserted {
                var resurrected = false
                if op.op == "put", prior?.deleted == true, let after = try? store.getNote(op.id), !after.deleted {
                    resurrected = true
                }
                return .applied(noteId: op.id, op: op.op, resurrected: resurrected)
            }
            return .duplicate
        } catch {
            // Permanently undecryptable/invalid events addressed to us are marked processed so they are not retried forever.
            try? store.markProcessed(wid, at: now())
            return .invalid(error.localizedDescription)
        }
    }

    public func ingest(wrapJson: String) -> IngestOutcome {
        guard let ev = NostrEvent.parse(json: wrapJson) else { return .invalid("bad event json") }
        return ingest(wrap: ev)
    }

    // MARK: sync

    /// Decodes the persisted last-sync summary, or nil when none exists / the JSON is corrupt.
    public func loadLastSync() -> SyncSummary? {
        guard let raw = try? store.getSetting(SyncEngine.lastSyncSettingKey),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SyncSummary.self, from: data)
    }

    private func saveLastSync(_ summary: SyncSummary) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(summary), let raw = String(data: data, encoding: .utf8) else { return }
        try? store.setSetting(SyncEngine.lastSyncSettingKey, raw)
    }

    public func sync(client: RelayTransport = RelayClient()) async -> SyncSummary {
        let started = now()
        let relays = relayURLs
        var statuses = relays.map { RelayStatus(relay: $0) }
        var statusIndex: [String: Int] = [:]
        for (i, r) in relays.enumerated() { statusIndex[r] = i }
        var published = 0
        var duplicates = 0
        var applied = 0
        var invalid = 0
        var fetchedTotal = 0
        var resurrectedTitles: [String] = []

        // Phase 1: publish pending wraps to every relay.
        let pending = (try? store.pendingOutbox()) ?? []
        for entry in pending {
            var acked = false
            for relay in relays {
                let idx = statusIndex[relay]!
                statuses[idx].publishAttempts += 1
                do {
                    _ = try await client.publish(eventJson: entry.wrapJson, to: relay)
                    statuses[idx].publishSuccesses += 1
                    acked = true
                } catch {
                    if statuses[idx].publishErrors.count < 5 {
                        statuses[idx].publishErrors.append("\(entry.wrapEventId.prefix(12))…: \(error.localizedDescription)")
                    }
                }
            }
            if acked {
                try? store.markPublished(wrapEventId: entry.wrapEventId)
                published += 1
            }
        }

        // Phase 2: fetch all wraps addressed to this identity from every relay concurrently.
        let filter = "{\"kinds\":[1059],\"#p\":[\"\(identityPubHex)\"],\"limit\":5000}"
        var allEvents: [String] = []
        await withTaskGroup(of: (String, [String]?, String?).self) { group in
            for relay in relays {
                group.addTask {
                    do {
                        let evs = try await client.fetch(filterJson: filter, from: relay)
                        return (relay, evs, nil)
                    } catch {
                        return (relay, nil, error.localizedDescription)
                    }
                }
            }
            for await (relay, events, err) in group {
                let idx = statusIndex[relay]!
                if let events = events {
                    statuses[idx].fetchOk = true
                    statuses[idx].fetchedEvents = events.count
                    allEvents.append(contentsOf: events)
                } else {
                    statuses[idx].fetchError = err
                }
            }
        }

        // Dedupe by outer event id across relays and ingest.
        var seen = Set<String>()
        for json in allEvents {
            guard let wrap = NostrEvent.parse(json: json), let wid = wrap.id else { continue }
            if !seen.insert(wid).inserted { continue }
            switch ingest(wrap: wrap) {
            case .applied(let noteId, _, let wasResurrected):
                applied += 1
                if wasResurrected {
                    let title = (try? store.getNote(noteId))?.title ?? ""
                    resurrectedTitles.append(title.isEmpty ? "(Untitled)" : title)
                }
            case .duplicate: duplicates += 1
            case .invalid: invalid += 1
            }
        }
        fetchedTotal = seen.count
        let remaining = (try? store.outboxPendingCount()) ?? 0
        let finished = now()
        let summary = SyncSummary(startedAt: started, finishedAt: finished, published: published, pendingRemaining: remaining, fetchedEvents: fetchedTotal, appliedOps: applied, resurrectedTitles: resurrectedTitles, duplicates: duplicates, invalid: invalid, relays: statuses)
        saveLastSync(summary)
        return summary
    }
}
