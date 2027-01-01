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
    /// Newly applied mc2 sidecars (metadata only; never note ops).
    public var appliedMeta: Int
    /// Newly stored/updated mc3 client-state records (never note ops).
    public var appliedClientStates: Int
    public var relays: [RelayStatus]
    /// Relays replaced by NIP-66 discovery during this sync (old -> new); absent when none.
    public var replacedRelays: [RelayReplacement]? = nil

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
        appliedMeta: Int = 0,
        appliedClientStates: Int = 0,
        relays: [RelayStatus],
        replacedRelays: [RelayReplacement]? = nil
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
        self.appliedMeta = appliedMeta
        self.appliedClientStates = appliedClientStates
        self.relays = relays
        self.replacedRelays = replacedRelays
    }

    private enum CodingKeys: String, CodingKey {
        case startedAt, finishedAt, published, pendingRemaining, fetchedEvents, appliedOps
        case resurrectedTitles, duplicates, invalid, appliedMeta, appliedClientStates, relays, replacedRelays
    }

    /// Backward compatible with pre-mc2 persisted summaries where appliedMeta is absent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        finishedAt = try c.decode(Int64.self, forKey: .finishedAt)
        published = try c.decode(Int.self, forKey: .published)
        pendingRemaining = try c.decode(Int.self, forKey: .pendingRemaining)
        fetchedEvents = try c.decode(Int.self, forKey: .fetchedEvents)
        appliedOps = try c.decode(Int.self, forKey: .appliedOps)
        resurrectedTitles = try c.decode([String].self, forKey: .resurrectedTitles)
        duplicates = try c.decode(Int.self, forKey: .duplicates)
        invalid = try c.decode(Int.self, forKey: .invalid)
        appliedMeta = try c.decodeIfPresent(Int.self, forKey: .appliedMeta) ?? 0
        appliedClientStates = try c.decodeIfPresent(Int.self, forKey: .appliedClientStates) ?? 0
        relays = try c.decode([RelayStatus].self, forKey: .relays)
        replacedRelays = try c.decodeIfPresent([RelayReplacement].self, forKey: .replacedRelays)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(finishedAt, forKey: .finishedAt)
        try c.encode(published, forKey: .published)
        try c.encode(pendingRemaining, forKey: .pendingRemaining)
        try c.encode(fetchedEvents, forKey: .fetchedEvents)
        try c.encode(appliedOps, forKey: .appliedOps)
        try c.encode(resurrectedTitles, forKey: .resurrectedTitles)
        try c.encode(duplicates, forKey: .duplicates)
        try c.encode(invalid, forKey: .invalid)
        try c.encode(appliedMeta, forKey: .appliedMeta)
        try c.encode(appliedClientStates, forKey: .appliedClientStates)
        try c.encode(relays, forKey: .relays)
        try c.encodeIfPresent(replacedRelays, forKey: .replacedRelays)
    }

    /// Number of relays that acknowledged a publish or completed a fetch during this sync.
    public var reachableRelayCount: Int { relays.filter { $0.reachable }.count }
    /// True when every configured relay was unreachable in this sync.
    public var allRelaysFailed: Bool { !relays.isEmpty && reachableRelayCount == 0 }
}

public enum IngestOutcome: Equatable {
    /// `resurrected` is true when an applied put replaced a local tombstone (a newer edit won).
    case applied(noteId: String, op: String, resurrected: Bool)
    /// A valid mc2 sidecar was stored (advisory metadata only; notes unchanged).
    case appliedMeta(noteId: String, opId: String)
    /// A valid mc3 client-state record was stored/updated in the device roster.
    case appliedClientState(deviceId: String)
    case duplicate
    /// A decrypted, authenticated rumor with a missing/unknown v-tag: deferred, NOT marked processed.
    case unsupported(String?)
    case invalid(String)
}

public final class SyncEngine {
    /// Settings key holding the last completed sync summary as JSON (persists across relaunches).
    public static let lastSyncSettingKey = "last_sync"
    public static let relayEntriesSettingKey = "relay_entries"
    public static let relayListDirtyKey = "relay_list_dirty"
    public static let relayListUpdatedAtKey = "relay_list_updated_at"
    public static let relayListPendingEventKey = "relay_list_pending_event"
    public static let relayListLastPublishedAtKey = "relay_list_last_published_at"
    public static let relayListLastSeenAtKey = "relay_list_last_seen_at"
    public static let relayListLastSeenIdKey = "relay_list_last_seen_id"
    public static let mediaServersSettingKey = "media_servers"
    public static let mediaListDirtyKey = "media_list_dirty"
    public static let mediaListUpdatedAtKey = "media_list_updated_at"
    public static let mediaListPendingEventKey = "media_list_pending_event"
    public static let mediaListLastPublishedAtKey = "media_list_last_published_at"
    public static let mediaListLastSeenAtKey = "media_list_last_seen_at"
    public static let mediaListLastSeenIdKey = "media_list_last_seen_id"
    public static let mediaListLastSyncedAtKey = "media_list_last_synced_at"
    public static let relayHealthKey = "relay_health"
    public static let relayDiscoveryLastAtKey = "relay_discovery_last_at"
    /// Explicit opt-in gate for publishing mc2 sidecars (default off).
    public static let metaSharingSettingKey = "share_meta"
    /// One-time mc2 upgrade repair marker (clears processed_events once).
    public static let rescanSettingKey = "mc2_rescan_v1"
    /// One-time mc3 client-state repair marker (clears processed_events once).
    public static let clientStateRescanSettingKey = "client_state_rescan_v1"
    /// Local exclusion list of forgotten device ids (JSON array, settings key).
    public static let forgottenDevicesKey = "forgotten_devices"
    /// Legacy single-device sequence key (migrated per device on first open).
    public static let legacyClientStateSeqKey = "client_state_seq"
    /// Per-device sequence key: client_state_seq:<device-id> (§4.3).
    public static func clientStateSeqKey(for deviceId: String) -> String { "client_state_seq:" + deviceId }

    public let store: SQLiteStore
    public private(set) var identityPriv: [UInt8]
    public let deviceId: String
    public private(set) var relayEntries: [RelayEntry]
    public var relayURLs: [String] { relayEntries.map { $0.url } }
    public let discoveryConfig: RelayDiscoveryConfig
    public let allowLoopbackBlossom: Bool
    public var now: () -> Int64
    private var relayHealth: [String: RelayHealth] = [:]

    public init(
        store: SQLiteStore,
        identityPriv: [UInt8],
        now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        discoveryConfig: RelayDiscoveryConfig = .default,
        allowLoopbackBlossom: Bool = false
    ) throws {
        guard Secp256k1.isValidPrivateKey(identityPriv) else { throw StoreError.invalid("invalid identity private key") }
        self.store = store
        self.identityPriv = identityPriv
        self.now = now
        self.discoveryConfig = discoveryConfig
        self.allowLoopbackBlossom = allowLoopbackBlossom
        if let d = try store.getSetting("device_id"), !d.isEmpty {
            self.deviceId = d
        } else {
            let d = Operation.randomUUID()
            try store.setSetting("device_id", d)
            self.deviceId = d
        }
        // Per-device client-state sequence keys: migrate the legacy host value once.
        let hostSeqKey = SyncEngine.clientStateSeqKey(for: self.deviceId)
        if let legacySeq = try store.getSetting(SyncEngine.legacyClientStateSeqKey),
           try store.getSetting(hostSeqKey) == nil {
            try store.setSetting(hostSeqKey, legacySeq)
        }

        // URLs stay in the legacy `relays` array; optional NIP-65 read/write roles live in `relay_entries`.
        var storedURLs: [String] = []
        var seen = Set<String>()
        if let raw = try store.getSetting("relays"), let data = raw.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
            for r in arr {
                let s = r.trimmingCharacters(in: .whitespacesAndNewlines)
                if RelayDirectory.isValidRelayURL(s) && seen.insert(RelayDirectory.normalizeRelayURL(s)).inserted { storedURLs.append(s) }
            }
        }
        var roleByKey: [String: (read: Bool, write: Bool)] = [:]
        if let rawEntries = try store.getSetting(SyncEngine.relayEntriesSettingKey),
           let data = rawEntries.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
            for spec in arr {
                if let e = try? RelayDirectory.parseEntrySpec(spec) {
                    roleByKey[RelayDirectory.normalizeRelayURL(e.url)] = (e.read, e.write)
                }
            }
        }
        var loadedEntries: [RelayEntry]
        let resetToDefaults: Bool
        if storedURLs.isEmpty {
            loadedEntries = RelayDirectory.entries(fromURLs: SyncSettings.defaultRelays)
            resetToDefaults = true
        } else {
            loadedEntries = storedURLs.map { url in
                let roles = roleByKey[RelayDirectory.normalizeRelayURL(url)] ?? (true, true)
                return RelayEntry(url: url, read: roles.read, write: roles.write)
            }
            if !loadedEntries.contains(where: { $0.write }) {
                loadedEntries = loadedEntries.map { RelayEntry(url: $0.url, read: true, write: true) }
            }
            resetToDefaults = false
        }
        self.relayEntries = loadedEntries
        let sanitized = JsonUtil.stringArray(loadedEntries.map { $0.url })
        let entrySpecs = JsonUtil.stringArray(loadedEntries.map { $0.spec })
        if resetToDefaults {
            try store.setSetting("relays", sanitized)
            try store.setSetting(SyncEngine.relayEntriesSettingKey, entrySpecs)
        } else {
            if try store.getSetting("relays") != sanitized {
                try store.setSetting("relays", sanitized)
            }
            if try store.getSetting(SyncEngine.relayEntriesSettingKey) != entrySpecs {
                try store.setSetting(SyncEngine.relayEntriesSettingKey, entrySpecs)
            }
        }

        // First run, legacy upgrade and relay reset advertise the shared list via NIP-65 on the next sync.
        let existingDirty = try store.getSetting(SyncEngine.relayListDirtyKey)
        if existingDirty == nil || resetToDefaults {
            try store.setSetting(SyncEngine.relayListDirtyKey, "1")
            try store.setSetting(SyncEngine.relayListUpdatedAtKey, "\(now())")
            try store.setSetting(SyncEngine.relayListPendingEventKey, "")
        } else if existingDirty == "1" {
            if (try store.getSetting(SyncEngine.relayListUpdatedAtKey)) == nil {
                try store.setSetting(SyncEngine.relayListUpdatedAtKey, "\(now())")
            }
        }
        loadHealth()

        // mc2 upgrade repair: clear processed wraps once so sidecars poisoned by legacy mc1 clients
        // re-ingest on the next sync (idempotent for notes; see MC2_SIDECAR_SPEC.md §7.1).
        if try store.getSetting(SyncEngine.rescanSettingKey) == nil {
            try store.clearProcessedEvents()
            try store.setSetting(SyncEngine.rescanSettingKey, "1")
        }

        // mc3 upgrade repair: clear processed wraps once more so previously skipped mc3 records
        // (poisoned processed rows from older builds) ingest on the next sync. Idempotent.
        if try store.getSetting(SyncEngine.clientStateRescanSettingKey) == nil {
            try store.clearProcessedEvents()
            try store.setSetting(SyncEngine.clientStateRescanSettingKey, "1")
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

    /// Imports an identity scanned from a pairing QR payload, applying relay hints when present.
    @discardableResult
    public func importIdentity(fromQR raw: String) throws -> IdentityQRContent {
        let content = try IdentityQR.parse(raw)
        identityPriv = content.privKey
        try store.setSetting("identity_nsec", Hex.encode(content.privKey))
        if !content.relays.isEmpty {
            try setRelayEntries(content.relays, markListDirty: true)
        }
        return content
    }

    /// Versioned QR payload for the current identity and configured relay list.
    public func identityQRPayload() -> String {
        IdentityQR.encode(entries: relayEntries, nsec: nsec)
    }

    // MARK: relays

    /// A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace.
    public static func isValidRelayURL(_ raw: String) -> Bool {
        RelayDirectory.isValidRelayURL(raw)
    }

    public static func normalizeRelayURL(_ raw: String) -> String {
        RelayDirectory.normalizeRelayURL(raw)
    }

    public var relayText: String {
        relayEntries.map { $0.spec }.joined(separator: "\n")
    }

    public var relayListDirty: Bool {
        settingString(SyncEngine.relayListDirtyKey) == "1"
    }

    public func relayHealthFor(_ url: String) -> RelayHealth? {
        relayHealth[RelayDirectory.normalizeRelayURL(url)]
    }

    private func persistEntries(_ entries: [RelayEntry]) throws {
        try store.setSetting("relays", JsonUtil.stringArray(entries.map { $0.url }))
        try store.setSetting(SyncEngine.relayEntriesSettingKey, JsonUtil.stringArray(entries.map { $0.spec }))
    }

    private func markRelayListDirty() {
        try? store.setSetting(SyncEngine.relayListDirtyKey, "1")
        try? store.setSetting(SyncEngine.relayListUpdatedAtKey, "\(now())")
        try? store.setSetting(SyncEngine.relayListPendingEventKey, "")
    }

    /// Validates and persists relay entries with inbox/outbox roles.
    public func setRelayEntries(_ rawEntries: [RelayEntry], markListDirty: Bool = true) throws {
        let cleaned = try RelayDirectory.normalizeEntries(rawEntries)
        relayEntries = cleaned
        try persistEntries(cleaned)
        pruneHealth()
        saveHealth()
        if markListDirty { markRelayListDirty() }
    }

    /// Validates and persists the relay list (all entries read+write). Invalid URLs are rejected with
    /// an error instead of being silently dropped, an empty list is rejected, and duplicates are removed.
    public func setRelays(_ urls: [String]) throws {
        var cleaned: [String] = []
        var invalid: [String] = []
        var seen = Set<String>()
        for raw in urls {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            if SyncEngine.isValidRelayURL(s) {
                if seen.insert(RelayDirectory.normalizeRelayURL(s)).inserted { cleaned.append(s) }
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
        try setRelayEntries(RelayDirectory.entries(fromURLs: cleaned), markListDirty: true)
    }

    /// Parses the settings text editor (one relay per line/comma; optional `read`/`write` role suffix).
    public func setRelayText(_ text: String) throws {
        let entries = try RelayDirectory.parseRelayLines(text)
        try setRelayEntries(entries, markListDirty: true)
    }

    // MARK: Blossom media servers (BUD-03 kind 10063)

    public var mediaListDirty: Bool {
        settingString(SyncEngine.mediaListDirtyKey) == "1"
    }

    public var mediaLastSyncedAt: Int64? {
        let value = settingInt(SyncEngine.mediaListLastSyncedAtKey)
        return value > 0 ? value : nil
    }

    public func readMediaServers() -> [String] {
        guard let raw = settingString(SyncEngine.mediaServersSettingKey), !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let arr = obj as? [String] else { return [] }
        return Blossom.normalizeServerList(arr, allowLoopback: allowLoopbackBlossom)
    }

    @discardableResult
    public func setMediaServers(_ servers: [String]) throws -> [String] {
        var cleaned: [String] = []
        for raw in servers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let normalized = Blossom.normalizeServerURL(trimmed, allowLoopback: allowLoopbackBlossom) else {
                throw StoreError.invalid("Invalid Blossom server URL: \(trimmed). Use a secure HTTPS server address (plain HTTP is only accepted for loopback local testing).")
            }
            if !cleaned.contains(normalized) { cleaned.append(normalized) }
            if cleaned.count > Blossom.maxServers {
                throw StoreError.invalid("At most 16 Blossom media servers are supported.")
            }
        }
        let nowMs = now()
        try store.setSetting(SyncEngine.mediaServersSettingKey, JsonUtil.stringArray(cleaned))
        try store.setSetting(SyncEngine.mediaListUpdatedAtKey, "\(nowMs)")
        try store.setSetting(SyncEngine.mediaListPendingEventKey, "")
        if cleaned.isEmpty {
            // Clearing the local list does not publish an empty kind-10063 event; mark the remote
            // list as seen so a stale remote list is not immediately re-imported.
            try store.setSetting(SyncEngine.mediaListDirtyKey, "0")
            let existingSeen = settingInt(SyncEngine.mediaListLastSeenAtKey)
            try store.setSetting(SyncEngine.mediaListLastSeenAtKey, "\(max(existingSeen, nowMs / 1000))")
        } else {
            try store.setSetting(SyncEngine.mediaListDirtyKey, "1")
        }
        return cleaned
    }

    /// Fetch newest kind-10063, reconcile local/remote with thin-list protection, and publish the
    /// local list to write relays on the next explicit Sync.
    private func syncMediaListMetadata(client: RelayTransport, nowMs: Int64) async {
        let entries = relayEntries
        let localList = readMediaServers()
        let filter = "{\"kinds\":[\(Blossom.kindServerList)],\"authors\":[\(JsonUtil.escape(identityPubHex))],\"limit\":5}"
        var rawEvents: [String] = []
        await withTaskGroup(of: [String].self) { group in
            for entry in entries {
                group.addTask {
                    (try? await client.fetch(filterJson: filter, from: entry.url)) ?? []
                }
            }
            for await events in group { rawEvents.append(contentsOf: events) }
        }
        var best: NostrEvent? = nil
        var seenIds = Set<String>()
        for raw in rawEvents {
            guard let ev = NostrEvent.parse(json: raw),
                  ev.kind == Blossom.kindServerList,
                  ev.pubkey == identityPubHex,
                  ev.verify(),
                  let id = ev.id else { continue }
            if !seenIds.insert(id).inserted { continue }
            if let current = best {
                if ev.createdAt > current.createdAt || (ev.createdAt == current.createdAt && id < (current.id ?? "")) {
                    best = ev
                }
            } else {
                best = ev
            }
        }
        var dirty = mediaListDirty
        var lastSeenAt = settingInt(SyncEngine.mediaListLastSeenAtKey)
        var lastSeenId = settingString(SyncEngine.mediaListLastSeenIdKey) ?? ""
        let updatedAtMs = settingInt(SyncEngine.mediaListUpdatedAtKey)
        var currentList = localList
        if let remote = best, let remoteId = remote.id {
            let beats = remote.createdAt > lastSeenAt || (remote.createdAt == lastSeenAt && (lastSeenId.isEmpty || remoteId < lastSeenId))
            if beats {
                let remoteList = Blossom.parseServerListEvent(remote, allowLoopback: allowLoopbackBlossom) ?? []
                let localWins = dirty && updatedAtMs / 1000 >= remote.createdAt
                if localWins {
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                    if let pendingRaw = settingString(SyncEngine.mediaListPendingEventKey), !pendingRaw.isEmpty,
                       let pending = NostrEvent.parse(json: pendingRaw), pending.createdAt <= remote.createdAt {
                        try? store.setSetting(SyncEngine.mediaListPendingEventKey, "")
                    }
                } else if !currentList.isEmpty && remoteList.count < currentList.count {
                    // Thin list never overwrites a fuller one: keep the union in remote priority order
                    // and mark the merged list for publication on this Sync.
                    var merged = remoteList
                    for server in currentList where !merged.contains(server) { merged.append(server) }
                    currentList = Blossom.normalizeServerList(merged, allowLoopback: allowLoopbackBlossom)
                    try? store.setSetting(SyncEngine.mediaServersSettingKey, JsonUtil.stringArray(currentList))
                    try? store.setSetting(SyncEngine.mediaListDirtyKey, "1")
                    try? store.setSetting(SyncEngine.mediaListUpdatedAtKey, "\(nowMs)")
                    try? store.setSetting(SyncEngine.mediaListPendingEventKey, "")
                    dirty = true
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                } else {
                    currentList = remoteList
                    try? store.setSetting(SyncEngine.mediaServersSettingKey, JsonUtil.stringArray(currentList))
                    try? store.setSetting(SyncEngine.mediaListDirtyKey, "0")
                    try? store.setSetting(SyncEngine.mediaListPendingEventKey, "")
                    try? store.setSetting(SyncEngine.mediaListUpdatedAtKey, "\(remote.createdAt * 1000)")
                    dirty = false
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                }
            }
        }
        try? store.setSetting(SyncEngine.mediaListLastSeenAtKey, "\(lastSeenAt)")
        try? store.setSetting(SyncEngine.mediaListLastSeenIdKey, lastSeenId)
        guard dirty else { return }
        if currentList.isEmpty {
            try? store.setSetting(SyncEngine.mediaListDirtyKey, "0")
            try? store.setSetting(SyncEngine.mediaListPendingEventKey, "")
            return
        }
        let lastPublishedAt = settingInt(SyncEngine.mediaListLastPublishedAtKey)
        let nowSec = nowMs / 1000
        var pendingEvent: NostrEvent? = nil
        if let pendingRaw = settingString(SyncEngine.mediaListPendingEventKey), !pendingRaw.isEmpty,
           let ev = NostrEvent.parse(json: pendingRaw),
           let pendingList = Blossom.parseServerListEvent(ev, allowLoopback: allowLoopbackBlossom),
           ev.kind == Blossom.kindServerList,
           ev.pubkey == identityPubHex,
           ev.verify(),
           ev.createdAt > lastSeenAt,
           ev.createdAt > lastPublishedAt,
           pendingList == currentList {
            pendingEvent = ev
        }
        if pendingEvent == nil {
            let createdAt = max(nowSec, max(lastSeenAt, lastPublishedAt) + 1)
            guard let ev = try? Blossom.makeSignedServerListEvent(
                servers: currentList,
                identityPriv: identityPriv,
                identityPubHex: identityPubHex,
                createdAt: createdAt,
                allowLoopback: allowLoopbackBlossom
            ) else { return }
            pendingEvent = ev
            try? store.setSetting(SyncEngine.mediaListPendingEventKey, ev.signedJSON())
        }
        guard let event = pendingEvent, let eventId = event.id else { return }
        let writeRelays = relayEntries.filter { $0.write }.map { $0.url }
        if writeRelays.isEmpty { return }
        let eventJson = event.signedJSON()
        var acked = false
        await withTaskGroup(of: Bool.self) { group in
            for relay in writeRelays {
                group.addTask {
                    (try? await client.publish(eventJson: eventJson, to: relay)) != nil
                }
            }
            for await ok in group { if ok { acked = true } }
        }
        if acked {
            try? store.setSetting(SyncEngine.mediaListDirtyKey, "0")
            try? store.setSetting(SyncEngine.mediaListPendingEventKey, "")
            try? store.setSetting(SyncEngine.mediaListLastPublishedAtKey, "\(event.createdAt)")
            try? store.setSetting(SyncEngine.mediaListLastSeenAtKey, "\(max(lastSeenAt, event.createdAt))")
            try? store.setSetting(SyncEngine.mediaListLastSeenIdKey, eventId)
            try? store.setSetting(SyncEngine.mediaListLastSyncedAtKey, "\(nowMs)")
        }
    }

    private func settingString(_ key: String) -> String? {
        do { return try store.getSetting(key) } catch { return nil }
    }

    private func settingInt(_ key: String) -> Int64 {
        guard let raw = settingString(key) else { return 0 }
        return Int64(raw) ?? 0
    }

    // MARK: health

    private func loadHealth() {
        var loaded: [String: RelayHealth] = [:]
        if let raw = settingString(SyncEngine.relayHealthKey),
           let data = raw.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for obj in arr {
                guard let url = obj["url"] as? String else { continue }
                let key = RelayDirectory.normalizeRelayURL(url)
                let failures = (obj["consecutiveFailures"] as? NSNumber)?.intValue ?? 0
                let first = (obj["firstFailureAt"] as? NSNumber)?.int64Value
                let lastFail = (obj["lastFailureAt"] as? NSNumber)?.int64Value
                let lastOk = (obj["lastSuccessAt"] as? NSNumber)?.int64Value
                loaded[key] = RelayHealth(url: key, consecutiveFailures: failures, firstFailureAt: first, lastFailureAt: lastFail, lastSuccessAt: lastOk)
            }
        }
        relayHealth = loaded
        pruneHealth()
        saveHealth()
    }

    private func pruneHealth() {
        let keys = Set(relayEntries.map { RelayDirectory.normalizeRelayURL($0.url) })
        relayHealth = relayHealth.filter { keys.contains($0.key) }
    }

    private func saveHealth() {
        let keys = Set(relayEntries.map { RelayDirectory.normalizeRelayURL($0.url) })
        let parts = relayHealth.keys.sorted().filter { keys.contains($0) }.compactMap { key -> String? in
            guard let h = relayHealth[key] else { return nil }
            let first = h.firstFailureAt.map(String.init) ?? "null"
            let lastFail = h.lastFailureAt.map(String.init) ?? "null"
            let lastOk = h.lastSuccessAt.map(String.init) ?? "null"
            return "{\"url\":\(JsonUtil.escape(key)),\"consecutiveFailures\":\(h.consecutiveFailures),\"firstFailureAt\":\(first),\"lastFailureAt\":\(lastFail),\"lastSuccessAt\":\(lastOk)}"
        }
        try? store.setSetting(SyncEngine.relayHealthKey, "[" + parts.joined(separator: ",") + "]")
    }

    private func updateRelayHealth(statuses: [RelayStatus], nowMs: Int64) {
        let total = statuses.count
        guard total > 0 else { return }
        let healthyCount = statuses.filter { $0.reachable }.count
        let unreachableCount = total - healthyCount
        let minHealthy: Int
        if total <= 2 {
            minHealthy = 1
        } else if total == 3 {
            minHealthy = 2
        } else {
            minHealthy = max(3, (total * 2 + 2) / 3)
        }
        // Network-wide/partial outages must not count as individual relay failures.
        let countFailures = unreachableCount > 0 && healthyCount >= minHealthy
        for status in statuses {
            let key = RelayDirectory.normalizeRelayURL(status.relay)
            var h = relayHealth[key] ?? RelayHealth(url: key)
            if status.reachable {
                h.consecutiveFailures = 0
                h.firstFailureAt = nil
                h.lastSuccessAt = nowMs
            } else if countFailures {
                if h.consecutiveFailures == 0 { h.firstFailureAt = nowMs }
                h.consecutiveFailures += 1
                h.lastFailureAt = nowMs
            }
            relayHealth[key] = h
        }
        pruneHealth()
        saveHealth()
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
    public func listDeletedNotes() throws -> [Note] { try store.listDeletedNotes() }
    public func searchNotes(_ q: String) throws -> [Note] { try store.searchNotes(q) }

    /// Resurrects a deleted note from a historical `put` version, preserving its `created_at`
    /// and writing a newer winning put attributed to this device (§10.3).
    public func resurrectNote(id: String, sourceOpId: String) throws -> Note {
        guard let existing = try store.getNote(id) else { throw StoreError.invalid("note not found: \(id)") }
        guard existing.deleted else { throw StoreError.invalid("note is not deleted: \(id)") }
        guard let src = try store.op(noteId: id, opId: sourceOpId), src.op == "put" else {
            throw StoreError.invalid("version not found: \(sourceOpId)")
        }
        let winnerTs = max(existing.winTs, try store.maxOpTs(noteId: id))
        let t = max(now(), winnerTs + 1)
        let op = Operation(
            v: 1, op: "put", id: id,
            title: src.title ?? "", body: src.body ?? "", tags: src.tags ?? [],
            createdAt: src.createdAt ?? existing.createdAt, updatedAt: t,
            device: deviceId, opId: Operation.randomOpId()
        )
        try persistLocal(op)
        return try store.getNote(id)!
    }

    // MARK: agent writer (§4, §7, §10)

    private func validateAgentIdentity(agentDeviceId: String, slug: String) throws {
        guard AgentWriteValidation.isValidAgentDeviceId(agentDeviceId) else {
            throw AgentWriteError("agent_invalid", "agent device id must be a lowercase UUID v4")
        }
        guard AgentWriteValidation.isValidSlug(slug) else {
            throw AgentWriteError("agent_invalid", "invalid agent name slug")
        }
        if agentDeviceId == deviceId || (try? store.getSetting("device_id")) == agentDeviceId {
            throw AgentWriteError("agent_invalid", "agent device id must differ from host device id")
        }
    }

    public func agentCapabilities(slug: String) -> [String] {
        ["agent", "agent-name-" + slug, "agent-write-1", "client-state-1", "mc1", "mc2"]
    }

    private func ensureAgentStateLocked(agentDeviceId: String, slug: String, force: Bool) throws -> (seq: Int64, queued: Bool) {
        let caps = agentCapabilities(slug: slug)
        let build = BuildInfo.current
        let platform = ClientState.platformMacOS
        let existing = try store.clientState(forDevice: agentDeviceId)
        let changed = force || existing == nil || existing!.build != build || existing!.capabilities != caps || existing!.platform != platform
        if !changed, let ex = existing { return (ex.seq, false) }
        let key = SyncEngine.clientStateSeqKey(for: agentDeviceId)
        let currentSeq = (try store.getSetting(key)).flatMap { Int64($0) } ?? 0
        let seq = max(max(currentSeq + 1, (existing?.seq ?? 0) + 1), 1)
        let t = max(now(), 1)
        let state = ClientState(
            device: agentDeviceId,
            platform: platform,
            build: build,
            capabilities: caps,
            seq: seq,
            updatedAt: t,
            lastSyncedAt: t,
            frontier: localFrontier()
        )
        let (rumor, _) = GiftWrap.makeClientStateRumor(state: state, identityPubHex: identityPubHex)
        guard let rumorId = rumor.id else { throw AgentWriteError("internal_error", "rumor id failed") }
        let wrap = try GiftWrap.createClientStateWrap(state: state, identityPriv: identityPriv, identityPubHex: identityPubHex, nowMs: t)
        guard let wrapId = wrap.id else { throw AgentWriteError("internal_error", "wrap id failed") }
        _ = try store.applyClientStateLocked(state, rumorId: rumorId, receivedAt: t)
        try store.addOutbox(noteId: "client:" + agentDeviceId, opId: "client-state-\(seq)", wrapEventId: wrapId, wrapJson: wrap.signedJSON(), createdAt: t)
        try store.markProcessed(wrapId, at: t)
        try store.setSetting(key, "\(seq)")
        return (seq, true)
    }

    /// Creates/updates and queues the Agent Device Roster Record if missing, changed, or forced.
    @discardableResult
    public func ensureAgentState(agentDeviceId: String, agentName: String, force: Bool = false) throws -> (seq: Int64, queued: Bool) {
        try validateAgentIdentity(agentDeviceId: agentDeviceId, slug: agentName)
        return try store.withImmediateTransaction {
            try ensureAgentStateLocked(agentDeviceId: agentDeviceId, slug: agentName, force: force)
        }
    }

    /// Atomic checked writer mutation for an Agent Device ID (§7, §10).
    public func agentWrite(
        action: AgentWriteAction,
        agentDeviceId: String,
        agentName: String,
        noteId: String?,
        expectedOpId: String?,
        sourceOpId: String?,
        content: AgentContent?
    ) throws -> AgentWriteResult {
        try validateAgentIdentity(agentDeviceId: agentDeviceId, slug: agentName)
        if let content = content { try AgentWriteValidation.validateContent(content) }
        if action == .delete {
            if content != nil { throw AgentWriteError.invalid("delete request must not include content") }
        } else if content == nil {
            throw AgentWriteError.invalid("content is required")
        }
        if let id = noteId, !AgentWriteValidation.isValidNoteId(id) { throw AgentWriteError.invalid("invalid note_id") }
        if let id = expectedOpId, !AgentWriteValidation.isValidOpId(id) { throw AgentWriteError.invalid("invalid expected_op_id") }
        if let id = sourceOpId, !AgentWriteValidation.isValidOpId(id) { throw AgentWriteError.invalid("invalid source_op_id") }
        switch action {
        case .create:
            if noteId != nil || expectedOpId != nil { throw AgentWriteError.invalid("create must not include note_id or expected_op_id") }
            if sourceOpId != nil { throw AgentWriteError.invalid("create must not include source_op_id") }
        case .append, .update, .restore, .delete:
            if noteId == nil { throw AgentWriteError.invalid("missing note_id") }
            if expectedOpId == nil { throw AgentWriteError.invalid("missing expected_op_id") }
        case .resurrect:
            if noteId == nil { throw AgentWriteError.invalid("missing note_id") }
            if expectedOpId == nil { throw AgentWriteError.invalid("missing expected_op_id") }
            if sourceOpId == nil { throw AgentWriteError.invalid("missing source_op_id") }
        }
        return try store.withImmediateTransaction {
            let tNow = now()
            var newOp: Operation
            var previousRevision: String? = nil
            var resultCreatedAt: Int64
            var resultUpdatedAt: Int64
            if action == .create {
                var newId = Operation.randomUUID()
                while (try? store.getNote(newId)) != nil { newId = Operation.randomUUID() }
                let c = content!
                let ts = max(tNow, 1)
                newOp = Operation(v: 1, op: "put", id: newId, title: c.title, body: c.body, tags: c.tags, createdAt: ts, updatedAt: ts, device: agentDeviceId, opId: Operation.randomOpId())
                resultCreatedAt = ts
                resultUpdatedAt = ts
            } else {
                let id = noteId!
                guard let existing = try store.getNote(id) else {
                    throw AgentWriteError("note_not_found", "note not found: \(id)")
                }
                let existingWinnerTs = max(existing.winTs, try store.maxOpTs(noteId: id))
                if action == .resurrect {
                    if !existing.deleted { throw AgentWriteError("not_deleted", "note is not deleted") }
                    if existing.winOpId != expectedOpId! {
                        throw AgentWriteError.conflict(currentRevision: existing.winOpId.isEmpty ? nil : existing.winOpId, deleted: existing.deleted, updatedAt: existing.updatedAt)
                    }
                    guard let srcId = sourceOpId, let srcOp = try store.op(noteId: id, opId: srcId), srcOp.op == "put" else {
                        throw AgentWriteError("version_not_found", "source put operation not found")
                    }
                    let c = content!
                    if (srcOp.title ?? "") != c.title || (srcOp.body ?? "") != c.body || (srcOp.tags ?? []) != c.tags {
                        throw AgentWriteError("version_not_found", "source operation content does not match")
                    }
                    let ts = max(tNow, existingWinnerTs + 1)
                    let createdAt = srcOp.createdAt ?? ts
                    newOp = Operation(v: 1, op: "put", id: id, title: c.title, body: c.body, tags: c.tags, createdAt: createdAt, updatedAt: ts, device: agentDeviceId, opId: Operation.randomOpId())
                    previousRevision = existing.winOpId
                    resultCreatedAt = createdAt
                    resultUpdatedAt = ts
                } else {
                    if existing.deleted { throw AgentWriteError("note_deleted", "note is deleted: \(id)") }
                    if existing.winOpId != expectedOpId! {
                        throw AgentWriteError.conflict(currentRevision: existing.winOpId.isEmpty ? nil : existing.winOpId, deleted: existing.deleted, updatedAt: existing.updatedAt)
                    }
                    let ts = max(tNow, existingWinnerTs + 1)
                    previousRevision = existing.winOpId
                    if action == .delete {
                        newOp = Operation(v: 1, op: "delete", id: id, deletedAt: ts, device: agentDeviceId, opId: Operation.randomOpId())
                        resultCreatedAt = existing.createdAt
                        resultUpdatedAt = ts
                    } else {
                        let c = content!
                        newOp = Operation(v: 1, op: "put", id: id, title: c.title, body: c.body, tags: c.tags, createdAt: existing.createdAt, updatedAt: ts, device: agentDeviceId, opId: Operation.randomOpId())
                        resultCreatedAt = existing.createdAt
                        resultUpdatedAt = ts
                    }
                }
            }
            let (rumor, _) = GiftWrap.makeRumor(op: newOp, identityPubHex: identityPubHex)
            guard let rumorId = rumor.id else { throw AgentWriteError("internal_error", "rumor id failed") }
            let wrap = try GiftWrap.createWrap(op: newOp, identityPriv: identityPriv, identityPubHex: identityPubHex, nowMs: max(tNow, 1))
            guard let wrapId = wrap.id else { throw AgentWriteError("internal_error", "wrap id failed") }
            let stamp = max(tNow, 1)
            _ = try store.applyOperationLocked(newOp, rumorId: rumorId)
            try store.addOutbox(noteId: newOp.id, opId: newOp.opId, wrapEventId: wrapId, wrapJson: wrap.signedJSON(), createdAt: stamp)
            try store.markProcessed(wrapId, at: stamp)
            let (_, queued) = try ensureAgentStateLocked(agentDeviceId: agentDeviceId, slug: agentName, force: false)
            let projection = try store.getNote(newOp.id)
            return AgentWriteResult(
                noteId: newOp.id,
                opId: newOp.opId,
                opKind: newOp.op,
                previousRevision: previousRevision,
                createdAt: resultCreatedAt,
                updatedAt: resultUpdatedAt,
                deleted: newOp.op == "delete",
                note: newOp.op == "delete" ? nil : projection,
                agentRecordQueued: queued
            )
        }
    }

    // MARK: mc3 client-state roster, readiness and gate

    public func currentCapabilities() -> [String] { ClientState.currentCapabilities }

    public func buildOwnClientState(seq: Int64, updatedAt: Int64? = nil, lastSyncedAt: Int64? = nil, frontier: ClientFrontier? = nil) -> ClientState {
        let stamp = updatedAt ?? now()
        return ClientState(
            device: deviceId,
            platform: BuildInfo.platform,
            build: BuildInfo.current,
            capabilities: currentCapabilities(),
            seq: seq,
            updatedAt: stamp,
            lastSyncedAt: lastSyncedAt ?? stamp,
            frontier: frontier ?? localFrontier()
        )
    }

    /// Local applied-op frontier from the operation log (mc2 sidecars are never in ops).
    public func localFrontier() -> ClientFrontier {
        ClientFrontier(ops: (try? store.frontierOps()) ?? [:])
    }

    public func forgottenDevices() -> Set<String> {
        guard let raw = settingString(SyncEngine.forgottenDevicesKey),
              let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return Set(arr.filter { !$0.isEmpty })
    }

    private func persistForgotten(_ devices: Set<String>) {
        let sorted = devices.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        try? store.setSetting(SyncEngine.forgottenDevicesKey, JsonUtil.stringArray(sorted))
    }

    /// Local exclusion of a stale/old device (does not delete its record or touch notes).
    public func forgetDevice(_ deviceId: String) throws {
        if deviceId == self.deviceId { throw StoreError.invalid("the current device cannot be forgotten") }
        var next = forgottenDevices()
        next.insert(deviceId)
        persistForgotten(next)
    }

    public func unforgetDevice(_ deviceId: String) {
        var next = forgottenDevices()
        next.remove(deviceId)
        persistForgotten(next)
    }

    /// Ingests/merges a validated client-state record into the local roster.
    @discardableResult
    public func mergeClientState(_ state: ClientState, rumorId: String) throws -> Bool {
        try store.applyClientState(state, rumorId: rumorId)
    }

    /// Evaluates the readiness/caught-up gate for a feature id. Fail-closed: requires a fresh
    /// successful sync, and every known non-forgotten device ready and caught up.
    public func evaluateGate(_ featureId: String) -> ClientGateResult {
        let summary = loadLastSync()
        let freshSync = summary?.relays.contains { $0.fetchOk } ?? false
        let local = localFrontier()
        let records = (try? store.listClientStates()) ?? []
        return ClientStateRules.evaluate(
            featureId: featureId,
            ownDeviceId: deviceId,
            nowMs: now(),
            freshSync: freshSync,
            localFrontier: local,
            records: records,
            authorDevices: Set(local.ops.keys),
            forgotten: forgottenDevices()
        )
    }

    public func clientRoster(featureId: String = "mc2") -> ClientGateResult {
        evaluateGate(featureId)
    }

    // MARK: mc2 sidecar publishing gate and local generation

    /// Publication gate (MC2_SIDECAR_SPEC §7.1, CLIENT_STATE_SPEC §3): default off; enabling requires the computed gate.
    public var metaSharingEnabled: Bool {
        (try? store.getSetting(SyncEngine.metaSharingSettingKey)) == "1"
    }

    public func setMetaSharing(_ enabled: Bool) throws {
        if enabled {
            let gate = evaluateGate("mc2")
            if !gate.allowed {
                throw StoreError.invalid("Cannot enable Note Summary Sidecar sharing: " + ClientStateRules.blockerSummary(gate))
            }
        }
        try store.setSetting(SyncEngine.metaSharingSettingKey, enabled ? "1" : "0")
    }

    /// Explicit user-triggered sidecar generation for the current note revision. Normalizes inputs,
    /// stores the sidecar locally and queues exactly one signed wrap for the next sync.
    @discardableResult
    public func publishSidecar(noteId: String, summary: String, keywords: [String], model: String, generatedAt: Int64? = nil) throws -> Sidecar {
        guard metaSharingEnabled else {
            throw StoreError.invalid("Sharing AI summaries is off. Enable it in Settings once the Note Summary Sidecar device gate passes.")
        }
        let gate = evaluateGate("mc2")
        guard gate.allowed else {
            throw StoreError.invalid("AI metadata sharing is blocked: " + ClientStateRules.blockerSummary(gate))
        }
        guard let note = try store.getNote(noteId), !note.deleted else {
            throw StoreError.invalid("note not found: \(noteId)")
        }
        let normSummary = try Sidecar.normalizeSummary(summary)
        let normKeywords = Sidecar.normalizeKeywords(keywords)
        let normModel = try Sidecar.normalizeModel(model)
        let hash = Sidecar.contentHash(for: note)
        var t = generatedAt ?? now()
        if let latest = try store.latestSidecarGeneratedAt(noteId: noteId, contentHash: hash), t <= latest {
            t = latest + 1
        }
        let sidecar = Sidecar(
            id: noteId,
            contentHash: hash,
            summary: normSummary,
            keywords: normKeywords,
            model: normModel,
            generatedAt: t,
            device: deviceId,
            opId: Operation.randomOpId()
        )
        let (rumor, _) = GiftWrap.makeSidecarRumor(sidecar: sidecar, identityPubHex: identityPubHex)
        guard let rumorId = rumor.id else { throw StoreError.invalid("rumor id failed") }
        let stamp = now()
        let wrap = try GiftWrap.createSidecarWrap(sidecar: sidecar, identityPriv: identityPriv, identityPubHex: identityPubHex, nowMs: stamp)
        try store.storeLocalSidecar(sidecar: sidecar, rumorId: rumorId, wrap: wrap, wrapJson: wrap.signedJSON(), now: stamp)
        return sidecar
    }

    /// Manual repair action: clears processed wrap ids so the next sync re-ingests relay history.
    public func rescanHistory() throws {
        try store.clearProcessedEvents()
        try store.setSetting(SyncEngine.rescanSettingKey, "1")
        try store.setSetting(SyncEngine.clientStateRescanSettingKey, "1")
    }

    // MARK: ingest

    public func ingest(wrap: NostrEvent) -> IngestOutcome {
        guard let wid = wrap.id else { return .invalid("event without id") }
        if (try? store.isProcessed(wid)) == true { return .duplicate }
        do {
            let opened = try GiftWrap.open(wrap: wrap, identityPriv: identityPriv)
            switch opened {
            case .unsupported(let version):
                // Deferred: do not poison processed_events so a newer client can still ingest it.
                return .unsupported(version)
            case .operation(let op, let rumorId):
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
            case .sidecar(let sidecar, let rumorId):
                let inserted = try store.applySidecar(sidecar, rumorId: rumorId)
                try? store.markProcessed(wid, at: now())
                if inserted {
                    return .appliedMeta(noteId: sidecar.id, opId: sidecar.opId)
                }
                return .duplicate
            case .clientState(let state, let rumorId):
                let changed = try store.applyClientState(state, rumorId: rumorId)
                try? store.markProcessed(wid, at: now())
                if changed {
                    return .appliedClientState(deviceId: state.device)
                }
                return .duplicate
            }
        } catch {
            // Known-schema but permanently undecryptable/invalid events are marked processed.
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

    private func wrapFilter(limit: Int = 5000) -> String {
        "{\"kinds\":[1059],\"#p\":[\"\(identityPubHex)\"],\"limit\":\(limit)}"
    }

    /// Queries healthy peers for NIP-66 kind-30166 events, live-probes the failed relay and the
    /// candidate, and replaces at most one relay per sync when all safety checks pass.
    private func discoverReplacementIfNeeded(client: RelayTransport, statuses: [RelayStatus], nowMs: Int64) async -> [RelayReplacement] {
        var replacements: [RelayReplacement] = []
        guard discoveryConfig.maxReplacementsPerSync > 0 else { return replacements }
        var statusByKey: [String: RelayStatus] = [:]
        for status in statuses { statusByKey[RelayDirectory.normalizeRelayURL(status.relay)] = status }
        var eligible: [RelayEntry] = []
        for entry in relayEntries {
            let key = RelayDirectory.normalizeRelayURL(entry.url)
            guard let status = statusByKey[key], !status.reachable else { continue }
            guard let h = relayHealth[key],
                  h.consecutiveFailures >= discoveryConfig.failureThreshold,
                  let first = h.firstFailureAt,
                  nowMs - first >= discoveryConfig.minFailureSpanMs else { continue }
            eligible.append(entry)
        }
        guard !eligible.isEmpty else { return replacements }
        if discoveryConfig.discoveryCooldownMs > 0 {
            let last = settingInt(SyncEngine.relayDiscoveryLastAtKey)
            if last > 0 && nowMs - last < discoveryConfig.discoveryCooldownMs { return replacements }
        }
        let healthySources = statuses.filter { $0.reachable }.map { $0.relay }
        let probeFilter = wrapFilter(limit: 1)
        for oldEntry in eligible {
            if replacements.count >= discoveryConfig.maxReplacementsPerSync { break }
            let oldKey = RelayDirectory.normalizeRelayURL(oldEntry.url)
            // Re-probe the old relay first: if it answers now, the failure was transient and it stays.
            do {
                _ = try await client.fetch(filterJson: probeFilter, from: oldEntry.url)
                var h = relayHealth[oldKey] ?? RelayHealth(url: oldKey)
                h.consecutiveFailures = 0
                h.firstFailureAt = nil
                h.lastSuccessAt = nowMs
                relayHealth[oldKey] = h
                saveHealth()
                continue
            } catch {
                // Still unreachable right now; proceed with conservative discovery.
            }
            try? store.setSetting(SyncEngine.relayDiscoveryLastAtKey, "\(nowMs)")
            guard !healthySources.isEmpty else { continue }
            let monitorFilter = "{\"kinds\":[30166],\"#N\":[\"59\"],\"limit\":500}"
            var rawEvents: [String] = []
            await withTaskGroup(of: [String].self) { group in
                for source in healthySources {
                    group.addTask {
                        (try? await client.fetch(filterJson: monitorFilter, from: source)) ?? []
                    }
                }
                for await events in group { rawEvents.append(contentsOf: events) }
            }
            let events = rawEvents.compactMap { NostrEvent.parse(json: $0) }
            let existingKeys = Set(relayEntries.map { RelayDirectory.normalizeRelayURL($0.url) })
            let candidates = Nip66RelayDiscovery.selectCandidates(
                from: events,
                existingRelayKeys: existingKeys,
                nowSeconds: nowMs / 1000,
                config: discoveryConfig
            )
            guard !candidates.isEmpty else { continue }
            for candidate in candidates {
                do {
                    _ = try await client.fetch(filterJson: probeFilter, from: candidate.url)
                } catch {
                    continue
                }
                let newEntry = RelayEntry(url: candidate.url, read: oldEntry.read, write: oldEntry.write)
                guard let idx = relayEntries.firstIndex(where: { RelayDirectory.normalizeRelayURL($0.url) == oldKey }) else { break }
                var updated = relayEntries
                updated[idx] = newEntry
                guard let cleaned = try? RelayDirectory.normalizeEntries(updated) else { break }
                relayEntries = cleaned
                try? persistEntries(cleaned)
                relayHealth.removeValue(forKey: oldKey)
                let newKey = RelayDirectory.normalizeRelayURL(newEntry.url)
                relayHealth[newKey] = RelayHealth(url: newKey, lastSuccessAt: nowMs)
                pruneHealth()
                saveHealth()
                markRelayListDirty()
                try? store.setSetting(SyncEngine.relayDiscoveryLastAtKey, "\(nowMs)")
                replacements.append(RelayReplacement(old: oldEntry.url, new: newEntry.url))
                break
            }
        }
        return replacements
    }

    /// Fetches and reconciles the identity's NIP-65 kind-10002 relay list and publishes local
    /// changes (manual edits, QR hints, discovery replacements) to the write relays.
    private func syncRelayListMetadata(client: RelayTransport, nowMs: Int64) async {
        let entries = relayEntries
        let filter = "{\"kinds\":[10002],\"authors\":[\"\(identityPubHex)\"],\"limit\":5}"
        var rawEvents: [String] = []
        await withTaskGroup(of: [String].self) { group in
            for entry in entries {
                group.addTask {
                    (try? await client.fetch(filterJson: filter, from: entry.url)) ?? []
                }
            }
            for await events in group { rawEvents.append(contentsOf: events) }
        }
        var best: NostrEvent? = nil
        var seenIds = Set<String>()
        for raw in rawEvents {
            guard let ev = NostrEvent.parse(json: raw),
                  ev.kind == Nip65RelayList.kind,
                  ev.pubkey == identityPubHex,
                  ev.verify(),
                  let id = ev.id else { continue }
            if !seenIds.insert(id).inserted { continue }
            if let current = best {
                let currentId = current.id ?? ""
                if ev.createdAt > current.createdAt || (ev.createdAt == current.createdAt && id < currentId) {
                    best = ev
                }
            } else {
                best = ev
            }
        }
        var dirty = relayListDirty
        var lastSeenAt = settingInt(SyncEngine.relayListLastSeenAtKey)
        var lastSeenId = settingString(SyncEngine.relayListLastSeenIdKey) ?? ""
        let updatedAtMs = settingInt(SyncEngine.relayListUpdatedAtKey)
        if let remote = best, let remoteId = remote.id {
            let beats = remote.createdAt > lastSeenAt || (remote.createdAt == lastSeenAt && (lastSeenId.isEmpty || remoteId < lastSeenId))
            if beats, let remoteEntries = Nip65RelayList.parseEntries(from: remote) {
                let localWins = dirty && updatedAtMs / 1000 >= remote.createdAt
                if localWins {
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                    if let pendingRaw = settingString(SyncEngine.relayListPendingEventKey), !pendingRaw.isEmpty,
                       let pending = NostrEvent.parse(json: pendingRaw), pending.createdAt <= remote.createdAt {
                        try? store.setSetting(SyncEngine.relayListPendingEventKey, "")
                    }
                } else if !relayEntries.isEmpty && remoteEntries.count < relayEntries.count {
                    // Thin list never overwrites a fuller one: keep the union in remote priority order
                    // and mark the merged list for publication on this Sync.
                    var merged = remoteEntries
                    var seenKeys = Set(merged.map { RelayDirectory.normalizeRelayURL($0.url) })
                    for entry in relayEntries {
                        let key = RelayDirectory.normalizeRelayURL(entry.url)
                        if seenKeys.insert(key).inserted { merged.append(entry) }
                    }
                    relayEntries = merged
                    try? persistEntries(merged)
                    pruneHealth()
                    saveHealth()
                    try? store.setSetting(SyncEngine.relayListDirtyKey, "1")
                    try? store.setSetting(SyncEngine.relayListUpdatedAtKey, "\(nowMs)")
                    try? store.setSetting(SyncEngine.relayListPendingEventKey, "")
                    dirty = true
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                } else {
                    relayEntries = remoteEntries
                    try? persistEntries(remoteEntries)
                    pruneHealth()
                    saveHealth()
                    dirty = false
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                    try? store.setSetting(SyncEngine.relayListDirtyKey, "0")
                    try? store.setSetting(SyncEngine.relayListPendingEventKey, "")
                    try? store.setSetting(SyncEngine.relayListUpdatedAtKey, "\(remote.createdAt * 1000)")
                }
            }
        }
        try? store.setSetting(SyncEngine.relayListLastSeenAtKey, "\(lastSeenAt)")
        try? store.setSetting(SyncEngine.relayListLastSeenIdKey, lastSeenId)
        guard dirty else { return }
        let lastPublishedAt = settingInt(SyncEngine.relayListLastPublishedAtKey)
        let nowSec = nowMs / 1000
        var pendingEvent: NostrEvent? = nil
        if let raw = settingString(SyncEngine.relayListPendingEventKey), !raw.isEmpty,
           let ev = NostrEvent.parse(json: raw),
           ev.kind == Nip65RelayList.kind,
           ev.pubkey == identityPubHex,
           ev.verify(),
           ev.createdAt > lastSeenAt,
           ev.createdAt > lastPublishedAt,
           ev.tags == Nip65RelayList.tags(for: relayEntries) {
            pendingEvent = ev
        }
        if pendingEvent == nil {
            let createdAt = max(nowSec, max(lastSeenAt, lastPublishedAt) + 1)
            guard let ev = try? Nip65RelayList.makeSignedEvent(entries: relayEntries, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: createdAt) else { return }
            pendingEvent = ev
            try? store.setSetting(SyncEngine.relayListPendingEventKey, ev.signedJSON())
        }
        guard let event = pendingEvent, let eventId = event.id else { return }
        let writeRelays = relayEntries.filter { $0.write }.map { $0.url }
        if writeRelays.isEmpty { return }
        let eventJson = event.signedJSON()
        var acked = false
        await withTaskGroup(of: Bool.self) { group in
            for relay in writeRelays {
                group.addTask {
                    (try? await client.publish(eventJson: eventJson, to: relay)) != nil
                }
            }
            for await ok in group { if ok { acked = true } }
        }
        if acked {
            try? store.setSetting(SyncEngine.relayListDirtyKey, "0")
            try? store.setSetting(SyncEngine.relayListPendingEventKey, "")
            try? store.setSetting(SyncEngine.relayListLastPublishedAtKey, "\(event.createdAt)")
            let newSeenAt = max(lastSeenAt, event.createdAt)
            try? store.setSetting(SyncEngine.relayListLastSeenAtKey, "\(newSeenAt)")
            try? store.setSetting(SyncEngine.relayListLastSeenIdKey, eventId)
        }
    }

    private func frontierAdvanced(prev: ClientFrontier, next: ClientFrontier) -> Bool {
        for (author, entry) in next.ops {
            guard let p = prev.ops[author] else { return true }
            if entry.count > p.count { return true }
            if OperationKey.compare(entry.latestKey, p.latestKey) > 0 { return true }
        }
        return false
    }

    private func cadenceShouldPublish(nowMs: Int64, frontier: ClientFrontier, build: ClientBuildInfo, capabilities: [String]) -> Bool {
        guard let last = try? store.clientState(forDevice: deviceId) else { return true }
        if last.build != build { return true }
        if last.capabilities != capabilities { return true }
        if frontierAdvanced(prev: last.frontier, next: frontier) { return true }
        if nowMs - last.updatedAt > ClientState.heartbeatIntervalMs { return true }
        return false
    }

    /// Publishes this device's mc3 record after a successful sync when the cadence rule fires
    /// (first publish, build/capability change, frontier advanced, or >24h heartbeat).
    private func maybePublishOwnClientState(client: RelayTransport, writeRelays: [String], statuses: inout [RelayStatus], statusIndex: [String: Int]) async -> Int {
        let nowMs = now()
        let frontier = localFrontier()
        let build = BuildInfo.current
        let caps = currentCapabilities()
        guard cadenceShouldPublish(nowMs: nowMs, frontier: frontier, build: build, capabilities: caps) else { return 0 }
        let last = try? store.clientState(forDevice: deviceId)
        let seqKey = SyncEngine.clientStateSeqKey(for: deviceId)
        let seq = max(settingInt(seqKey) + 1, (last?.seq ?? 0) + 1)
        let state = ClientState(
            device: deviceId,
            platform: BuildInfo.platform,
            build: build,
            capabilities: caps,
            seq: seq,
            updatedAt: nowMs,
            lastSyncedAt: nowMs,
            frontier: frontier
        )
        let (rumor, _) = GiftWrap.makeClientStateRumor(state: state, identityPubHex: identityPubHex)
        guard let rumorId = rumor.id else { return 0 }
        guard let wrap = try? GiftWrap.createClientStateWrap(state: state, identityPriv: identityPriv, identityPubHex: identityPubHex, nowMs: nowMs),
              let wrapId = wrap.id else { return 0 }
        let wrapJson = wrap.signedJSON()
        do {
            try store.storeLocalClientState(state, rumorId: rumorId, wrap: wrap, wrapJson: wrapJson, now: nowMs)
            try store.setSetting(seqKey, "\(seq)")
        } catch {
            return 0
        }
        var acked = false
        for relay in writeRelays {
            guard let idx = statusIndex[relay] else { continue }
            statuses[idx].publishAttempts += 1
            do {
                _ = try await client.publish(eventJson: wrapJson, to: relay)
                statuses[idx].publishSuccesses += 1
                acked = true
            } catch {
                if statuses[idx].publishErrors.count < 5 {
                    statuses[idx].publishErrors.append("\(wrapId.prefix(12))…: \(error.localizedDescription)")
                }
            }
        }
        if acked {
            try? store.markPublished(wrapEventId: wrapId)
            return 1
        }
        return 0
    }

    public func sync(client: RelayTransport = RelayClient()) async -> SyncSummary {
        let started = now()
        let entriesSnapshot = relayEntries
        let relays = entriesSnapshot.map { $0.url }
        var statuses = relays.map { RelayStatus(relay: $0) }
        var statusIndex: [String: Int] = [:]
        for (i, r) in relays.enumerated() { statusIndex[r] = i }
        var published = 0
        var duplicates = 0
        var applied = 0
        var appliedMeta = 0
        var appliedClientStates = 0
        var invalid = 0
        var fetchedTotal = 0
        var resurrectedTitles: [String] = []

        // Phase 1: publish pending wraps to the write/outbox relays.
        let writeRelays = entriesSnapshot.filter { $0.write }.map { $0.url }
        let pending = (try? store.pendingOutbox()) ?? []
        // Never publish mc2 sidecars while the computed gate is blocked (or sharing is off).
        let sidecarGateAllowed = metaSharingEnabled && evaluateGate("mc2").allowed
        for entry in pending {
            if (try? store.sidecarOpExists(noteId: entry.noteId, opId: entry.opId)) == true && !sidecarGateAllowed { continue }
            var acked = false
            for relay in writeRelays {
                guard let idx = statusIndex[relay] else { continue }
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

        // Phase 2: fetch wraps addressed to this identity from inbox/read relays plus our own write relays.
        let filter = wrapFilter()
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
            case .appliedMeta:
                appliedMeta += 1
            case .appliedClientState:
                appliedClientStates += 1
            case .duplicate: duplicates += 1
            case .unsupported: break
            case .invalid: invalid += 1
            }
        }
        fetchedTotal = seen.count

        // Successful sync: at least one relay completed the fetch phase. Publish our own mc3
        // record (per cadence) only after that success; never after a failed sync.
        let fetchSucceeded = statuses.contains { $0.fetchOk }
        if fetchSucceeded {
            published += await maybePublishOwnClientState(client: client, writeRelays: writeRelays, statuses: &statuses, statusIndex: statusIndex)
        }

        // Update per-relay health with hysteresis, then discover replacements only for confirmed-unusable relays.
        let healthNow = now()
        updateRelayHealth(statuses: statuses, nowMs: healthNow)
        let replaced = await discoverReplacementIfNeeded(client: client, statuses: statuses, nowMs: healthNow)
        // Reconcile/advertise the shared NIP-65 relay list (includes any discovery replacement).
        await syncRelayListMetadata(client: client, nowMs: now())
        // Reconcile/advertise the shared Blossom media server list (kind 10063).
        await syncMediaListMetadata(client: client, nowMs: now())

        let remaining = (try? store.outboxPendingCount()) ?? 0
        let finished = now()
        let summary = SyncSummary(
            startedAt: started,
            finishedAt: finished,
            published: published,
            pendingRemaining: remaining,
            fetchedEvents: fetchedTotal,
            appliedOps: applied,
            resurrectedTitles: resurrectedTitles,
            duplicates: duplicates,
            invalid: invalid,
            appliedMeta: appliedMeta,
            appliedClientStates: appliedClientStates,
            relays: statuses,
            replacedRelays: replaced.isEmpty ? nil : replaced
        )
        saveLastSync(summary)
        return summary
    }
}
