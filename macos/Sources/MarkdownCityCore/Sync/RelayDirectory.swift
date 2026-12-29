import Foundation

/// A configured relay with NIP-65 inbox (read) and outbox (write) roles.
public struct RelayEntry: Equatable, Codable {
    public var url: String
    public var read: Bool
    public var write: Bool

    public init(url: String, read: Bool = true, write: Bool = true) {
        self.url = url
        self.read = read
        self.write = write
    }

    /// Canonical one-line spec used by settings and the persisted `relay_entries` setting:
    /// plain URL for both roles, otherwise "URL read" / "URL write".
    public var spec: String {
        if read && write { return url }
        if read { return url + " read" }
        if write { return url + " write" }
        return url
    }

    public var rolesLabel: String {
        if read && write { return "inbox+outbox" }
        if read { return "inbox" }
        if write { return "outbox" }
        return "none"
    }
}

/// Recorded when the dynamic discovery replaces an unusable relay with a verified candidate.
public struct RelayReplacement: Equatable, Codable {
    public var old: String
    public var new: String

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }
}

/// Persisted per-relay sync health used for hysteresis before replacing a relay.
public struct RelayHealth: Equatable, Codable {
    public var url: String
    public var consecutiveFailures: Int
    public var firstFailureAt: Int64?
    public var lastFailureAt: Int64?
    public var lastSuccessAt: Int64?

    public init(url: String, consecutiveFailures: Int = 0, firstFailureAt: Int64? = nil, lastFailureAt: Int64? = nil, lastSuccessAt: Int64? = nil) {
        self.url = url
        self.consecutiveFailures = consecutiveFailures
        self.firstFailureAt = firstFailureAt
        self.lastFailureAt = lastFailureAt
        self.lastSuccessAt = lastSuccessAt
    }

    public var isHealthy: Bool { consecutiveFailures == 0 }
}

/// Conservative thresholds for NIP-66 relay discovery/replacement. Tests inject shorter values.
public struct RelayDiscoveryConfig: Equatable {
    public var failureThreshold: Int
    public var minFailureSpanMs: Int64
    public var discoveryCooldownMs: Int64
    public var maxMonitorAgeSeconds: Int64
    public var minMonitorAgreement: Int
    public var maxReplacementsPerSync: Int

    public init(
        failureThreshold: Int = 3,
        minFailureSpanMs: Int64 = 60 * 60 * 1000,
        discoveryCooldownMs: Int64 = 60 * 60 * 1000,
        maxMonitorAgeSeconds: Int64 = 7 * 24 * 60 * 60,
        minMonitorAgreement: Int = 2,
        maxReplacementsPerSync: Int = 1
    ) {
        self.failureThreshold = failureThreshold
        self.minFailureSpanMs = minFailureSpanMs
        self.discoveryCooldownMs = discoveryCooldownMs
        self.maxMonitorAgeSeconds = maxMonitorAgeSeconds
        self.minMonitorAgreement = minMonitorAgreement
        self.maxReplacementsPerSync = maxReplacementsPerSync
    }

    public static let `default` = RelayDiscoveryConfig()
}

/// Relay URL validation, normalization and role-spec parsing shared by both Apple targets.
public enum RelayDirectory {
    /// A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace.
    public static func isValidRelayURL(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.contains(where: { $0.isWhitespace }) { return false }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = comps.host, !host.isEmpty else { return false }
        if comps.user != nil || comps.password != nil { return false }
        return true
    }

    /// Canonical comparison form: lowercase scheme/host, drop default port and trailing slashes, no fragment.
    public static func normalizeRelayURL(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: s) else { return s.lowercased() }
        let scheme = comps.scheme?.lowercased()
        comps.scheme = scheme
        comps.host = comps.host?.lowercased()
        if let scheme = scheme, let port = comps.port {
            if (scheme == "wss" && port == 443) || (scheme == "ws" && port == 80) {
                comps.port = nil
            }
        }
        var path = comps.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        comps.percentEncodedPath = path
        comps.fragment = nil
        return comps.string ?? s.lowercased()
    }

    /// Parses a relay editor/persistence line such as `wss://relay.example`, `wss://relay.example read`
    /// or `wss://relay.example write`. Throws StoreError.invalid on bad URLs or role tokens.
    public static func parseEntrySpec(_ raw: String) throws -> RelayEntry {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let urlToken = tokens.first else { throw StoreError.invalid("empty relay entry") }
        if !isValidRelayURL(urlToken) {
            throw StoreError.invalid("invalid relay URL: \(urlToken). Expected ws:// or wss:// URLs with a host.")
        }
        var read = false
        var write = false
        let roles = tokens.dropFirst()
        if roles.isEmpty {
            read = true
            write = true
        } else {
            for roleRaw in roles {
                switch roleRaw.lowercased() {
                case "read", "inbox": read = true
                case "write", "outbox": write = true
                case "both", "rw": read = true; write = true
                default:
                    throw StoreError.invalid("invalid relay role: \(roleRaw). Expected read, write or both.")
                }
            }
        }
        return RelayEntry(url: urlToken, read: read, write: write)
    }

    /// Splits editor text on newlines/commas and parses entries, deduping by normalized URL and merging roles.
    public static func parseRelayLines(_ text: String) throws -> [RelayEntry] {
        let chunks = text.split(whereSeparator: { $0 == "\n" || $0 == "," }).map(String.init)
        var entries: [RelayEntry] = []
        var index: [String: Int] = [:]
        var sawAny = false
        for chunk in chunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            sawAny = true
            let entry = try parseEntrySpec(trimmed)
            let key = normalizeRelayURL(entry.url)
            if let i = index[key] {
                entries[i].read = entries[i].read || entry.read
                entries[i].write = entries[i].write || entry.write
            } else {
                index[key] = entries.count
                entries.append(entry)
            }
        }
        if !sawAny {
            throw StoreError.invalid("at least one relay URL is required")
        }
        if !entries.contains(where: { $0.write }) {
            throw StoreError.invalid("at least one write (outbox) relay is required")
        }
        return entries
    }

    /// Validates and dedupes a list of entries (used for settings/remote NIP-65 lists).
    public static func normalizeEntries(_ rawEntries: [RelayEntry]) throws -> [RelayEntry] {
        var cleaned: [RelayEntry] = []
        var index: [String: Int] = [:]
        var invalid: [String] = []
        for raw in rawEntries {
            let url = raw.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty { continue }
            if !isValidRelayURL(url) {
                invalid.append(url)
                continue
            }
            let read = raw.read
            let write = raw.write
            if !read && !write { continue }
            let key = normalizeRelayURL(url)
            if let i = index[key] {
                cleaned[i].read = cleaned[i].read || read
                cleaned[i].write = cleaned[i].write || write
            } else {
                index[key] = cleaned.count
                cleaned.append(RelayEntry(url: url, read: read, write: write))
            }
        }
        if !invalid.isEmpty {
            throw StoreError.invalid("invalid relay URL\(invalid.count > 1 ? "s" : ""): \(invalid.joined(separator: ", ")). Expected ws:// or wss:// URLs with a host.")
        }
        if cleaned.isEmpty {
            throw StoreError.invalid("at least one relay URL is required")
        }
        if !cleaned.contains(where: { $0.write }) {
            throw StoreError.invalid("at least one write (outbox) relay is required")
        }
        return cleaned
    }

    public static func entries(fromURLs urls: [String]) -> [RelayEntry] {
        urls.map { RelayEntry(url: $0, read: true, write: true) }
    }
}

/// NIP-65 relay list metadata (kind 10002).
public enum Nip65RelayList {
    public static let kind = 10002

    public static func tags(for entries: [RelayEntry]) -> [[String]] {
        var tags: [[String]] = []
        for entry in entries {
            if entry.read && entry.write {
                tags.append(["r", entry.url])
            } else if entry.read {
                tags.append(["r", entry.url, "read"])
            } else if entry.write {
                tags.append(["r", entry.url, "write"])
            }
        }
        return tags
    }

    /// Builds and signs a kind-10002 replaceable event with the identity key.
    public static func makeSignedEvent(entries: [RelayEntry], identityPriv: [UInt8], identityPubHex: String, createdAt: Int64) throws -> NostrEvent {
        var event = NostrEvent(kind: kind, pubkey: identityPubHex, createdAt: createdAt, tags: tags(for: entries), content: "")
        let id = event.computeId()
        guard let idBytes = Hex.decode(id),
              let sig = Secp256k1.schnorrSign(message: idBytes, priv: identityPriv, aux: GiftWrap.zeroAux) else {
            throw StoreError.invalid("failed to sign relay list event")
        }
        event.id = id
        event.sig = Hex.encode(sig)
        return event
    }

    /// Validates a kind-10002 event and extracts its relay entries. Returns nil for invalid/empty lists.
    public static func parseEntries(from event: NostrEvent) -> [RelayEntry]? {
        guard event.kind == kind, event.verify() else { return nil }
        var entries: [RelayEntry] = []
        var index: [String: Int] = [:]
        for tag in event.tags {
            guard tag.count >= 2, tag[0] == "r" else { continue }
            let rawURL = tag[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard RelayDirectory.isValidRelayURL(rawURL) else { continue }
            let marker = tag.count >= 3 ? tag[2].lowercased() : ""
            let read: Bool
            let write: Bool
            if marker.isEmpty {
                read = true
                write = true
            } else if marker == "read" {
                read = true
                write = false
            } else if marker == "write" {
                read = false
                write = true
            } else {
                continue
            }
            let key = RelayDirectory.normalizeRelayURL(rawURL)
            if let i = index[key] {
                entries[i].read = entries[i].read || read
                entries[i].write = entries[i].write || write
            } else {
                index[key] = entries.count
                entries.append(RelayEntry(url: rawURL, read: read, write: write))
            }
        }
        guard !entries.isEmpty, entries.contains(where: { $0.write }) else { return nil }
        return entries
    }
}

/// NIP-66 relay discovery event (kind 30166) candidate selection.
public struct RelayDiscoveryCandidate: Equatable {
    public let url: String
    public let monitorCount: Int
    public let latestCreatedAt: Int64
    public let rttOpenMs: Int64?
}

public enum Nip66RelayDiscovery {
    public static let kind = 30166

    private struct MonitorObservation {
        var createdAt: Int64
        var rttOpenMs: Int64?
    }

    private static func tagValues(_ event: NostrEvent, _ name: String) -> [String] {
        event.tags.compactMap { tag in
            guard tag.count >= 2, tag[0] == name else { return nil }
            return tag[1]
        }
    }

    /// True for a public clearnet wss:// relay URL (used to reject local/onion/I2P candidates).
    public static func isPublicClearnetRelayURL(_ raw: String) -> Bool {
        guard RelayDirectory.isValidRelayURL(raw) else { return false }
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "wss",
              let host = comps.host?.lowercased(), !host.isEmpty else { return false }
        if host.contains(":") { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".onion") || host.hasSuffix(".i2p") || host.hasSuffix(".localhost") { return false }
        if host == "0.0.0.0" || host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") { return false }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count == 4, let second = Int(parts[1]), second >= 16 && second <= 31 {
                return false
            }
        }
        return true
    }

    /// Filters monitor events and returns replacement candidates sorted deterministically by
    /// monitor agreement, latency, freshness and URL. Requires fresh signed events from at least
    /// `minMonitorAgreement` distinct monitors, NIP-59/NIP-1 support, clearnet, and no reported
    /// write/auth/payment/pow restriction.
    public static func selectCandidates(
        from events: [NostrEvent],
        existingRelayKeys: Set<String>,
        nowSeconds: Int64,
        config: RelayDiscoveryConfig
    ) -> [RelayDiscoveryCandidate] {
        var observations: [String: [String: MonitorObservation]] = [:]
        var displayURL: [String: String] = [:]
        var disqualified = Set<String>()

        for event in events {
            guard event.kind == kind else { continue }
            guard event.verify() else { continue }
            if event.createdAt > nowSeconds + 300 { continue }
            if nowSeconds - event.createdAt > config.maxMonitorAgeSeconds { continue }
            guard event.pubkey.count == 64, Hex.decode(event.pubkey)?.count == 32 else { continue }
            guard let dTag = event.tags.first(where: { $0.count >= 2 && $0[0] == "d" })?.dropFirst().first else { continue }
            let rawURL = String(dTag).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPublicClearnetRelayURL(rawURL) else { continue }
            let url = RelayDirectory.normalizeRelayURL(rawURL)
            let key = url
            if existingRelayKeys.contains(key) { continue }
            if disqualified.contains(key) { continue }

            let networkTags = tagValues(event, "n").map { $0.lowercased() }
            if !networkTags.isEmpty && !networkTags.contains("clearnet") {
                disqualified.insert(key)
                continue
            }
            let nipTags = Set(tagValues(event, "N"))
            guard nipTags.contains("59"), nipTags.contains("1") else { continue }
            let requirementTags = tagValues(event, "R")
            if requirementTags.contains(where: { !$0.hasPrefix("!") && !$0.isEmpty }) {
                // A monitor reports auth/payment/writes/pow or another restriction: never use it.
                disqualified.insert(key)
                continue
            }
            var rtt: Int64? = nil
            if let rawRtt = tagValues(event, "rtt-open").first, let parsed = Int64(rawRtt), parsed >= 0 {
                rtt = parsed
            }
            let observation = MonitorObservation(createdAt: event.createdAt, rttOpenMs: rtt)
            var perMonitor = observations[key] ?? [:]
            if let prior = perMonitor[event.pubkey] {
                if event.createdAt > prior.createdAt || (event.createdAt == prior.createdAt && (rtt ?? Int64.max) < (prior.rttOpenMs ?? Int64.max)) {
                    perMonitor[event.pubkey] = observation
                }
            } else {
                perMonitor[event.pubkey] = observation
            }
            observations[key] = perMonitor
            if displayURL[key] == nil { displayURL[key] = url }
        }

        var candidates: [RelayDiscoveryCandidate] = []
        for (key, perMonitor) in observations {
            if disqualified.contains(key) { continue }
            let fresh = perMonitor.values.filter { nowSeconds - $0.createdAt <= config.maxMonitorAgeSeconds }
            if fresh.count < max(1, config.minMonitorAgreement) { continue }
            let latest = fresh.map { $0.createdAt }.max() ?? 0
            let rttValues = fresh.compactMap { $0.rttOpenMs }
            candidates.append(RelayDiscoveryCandidate(
                url: displayURL[key] ?? key,
                monitorCount: fresh.count,
                latestCreatedAt: latest,
                rttOpenMs: rttValues.min()
            ))
        }
        candidates.sort { a, b in
            if a.monitorCount != b.monitorCount { return a.monitorCount > b.monitorCount }
            let ar = a.rttOpenMs ?? Int64.max
            let br = b.rttOpenMs ?? Int64.max
            if ar != br { return ar < br }
            if a.latestCreatedAt != b.latestCreatedAt { return a.latestCreatedAt > b.latestCreatedAt }
            return a.url < b.url
        }
        return candidates
    }
}
