import XCTest
import MarkdownCityCore

/// Filter-aware deterministic relay network for discovery/NIP-65 tests.
final class TestRelayNetwork: RelayTransport {
    private let lock = NSLock()
    var failing: Set<String> = []
    var fetchOverride: ((String, String) -> Result<[String], Error>?)? = nil
    private var eventsByRelay: [String: [String]] = [:]
    private var publishedByRelay: [String: [String]] = [:]
    var fetchCalls: [(relay: String, filter: String)] = []

    func seed(_ events: [NostrEvent], on relays: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for relay in relays {
            for ev in events {
                eventsByRelay[relay, default: []].append(ev.signedJSON())
            }
        }
    }

    func published(_ relay: String, kind: Int? = nil) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let all = publishedByRelay[relay] ?? []
        guard let kind = kind else { return all }
        return all.filter { NostrEvent.parse(json: $0)?.kind == kind }
    }

    func publish(eventJson: String, to relayUrl: String) async throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if failing.contains(relayUrl) { throw RelayFailure("connect failed: host unreachable") }
        publishedByRelay[relayUrl, default: []].append(eventJson)
        eventsByRelay[relayUrl, default: []].append(eventJson)
        return NostrEvent.parse(json: eventJson)?.id ?? "ok"
    }

    func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        lock.lock()
        fetchCalls.append((relayUrl, filterJson))
        let override = fetchOverride
        let isFailing = failing.contains(relayUrl)
        let all = eventsByRelay[relayUrl] ?? []
        lock.unlock()
        if let override = override, let result = override(relayUrl, filterJson) {
            return try result.get()
        }
        if isFailing { throw RelayFailure("timeout after 20s") }
        return all.filter { TestRelayNetwork.matches($0, filterJson) }
    }

    private static func matches(_ eventJson: String, _ filterJson: String) -> Bool {
        guard let ev = NostrEvent.parse(json: eventJson),
              let data = filterJson.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if let rawKinds = obj["kinds"] as? [Any] {
            let kinds = Set(rawKinds.compactMap { ($0 as? NSNumber)?.intValue })
            if !kinds.contains(ev.kind) { return false }
        }
        if let authors = obj["authors"] as? [String] {
            if !authors.contains(ev.pubkey) { return false }
        }
        if let ps = obj["#p"] as? [String] {
            let tagged = ev.tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1] }
            if !ps.contains(where: { tagged.contains($0) }) { return false }
        }
        return true
    }
}

final class RelayDiscoveryTests: XCTestCase {
    private final class TestClock {
        var now: Int64
        init(_ value: Int64) { self.now = value }
    }

    private func tmpDir(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "/mc-relay-tests-" + name + "-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func signEvent(priv: [UInt8], kind: Int, createdAt: Int64, tags: [[String]], content: String = "") throws -> NostrEvent {
        let pub = Hex.encode(Secp256k1.publicKeyXOnly(priv: priv)!)
        var ev = NostrEvent(kind: kind, pubkey: pub, createdAt: createdAt, tags: tags, content: content)
        let id = ev.computeId()
        let sig = try XCTUnwrap(Secp256k1.schnorrSign(message: Hex.decode(id)!, priv: priv, aux: GiftWrap.zeroAux))
        ev.id = id
        ev.sig = Hex.encode(sig)
        return ev
    }

    private func monitorEvent(d: String, priv: [UInt8], createdAt: Int64, nips: [String] = ["1", "59"], restrictions: [String] = ["!auth", "!payment"], network: String = "clearnet", rtt: String? = "42") throws -> NostrEvent {
        var tags: [[String]] = [["d", d], ["n", network]]
        for nip in nips { tags.append(["N", nip]) }
        for restriction in restrictions { tags.append(["R", restriction]) }
        if let rtt = rtt { tags.append(["rtt-open", rtt]) }
        return try signEvent(priv: priv, kind: 30166, createdAt: createdAt, tags: tags)
    }

    func testNip65RoundTripSignsAndParsesRoles() throws {
        let priv = SyncEngine.newIdentity()
        let pub = Hex.encode(Secp256k1.publicKeyXOnly(priv: priv)!)
        let entries = [
            RelayEntry(url: "wss://both.example", read: true, write: true),
            RelayEntry(url: "wss://read.example", read: true, write: false),
            RelayEntry(url: "wss://write.example", read: false, write: true),
        ]
        let ev = try Nip65RelayList.makeSignedEvent(entries: entries, identityPriv: priv, identityPubHex: pub, createdAt: 1_766_700_000)
        XCTAssertEqual(ev.kind, 10002)
        XCTAssertEqual(ev.pubkey, pub)
        XCTAssertEqual(ev.tags, [["r", "wss://both.example"], ["r", "wss://read.example", "read"], ["r", "wss://write.example", "write"]])
        XCTAssertTrue(ev.verify())
        XCTAssertEqual(Nip65RelayList.parseEntries(from: ev), entries)
        // Tampering invalidates the signature and is rejected.
        var tampered = ev
        tampered.tags = [["r", "wss://evil.example"]]
        XCTAssertFalse(tampered.verify())
        XCTAssertNil(Nip65RelayList.parseEntries(from: tampered))
    }

    func testRelayTextRolesParsingPersistenceAndErrors() throws {
        let dir = try tmpDir("roles")
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: SyncEngine.newIdentity())
        XCTAssertEqual(engine.relayEntries, RelayDirectory.entries(fromURLs: SyncSettings.defaultRelays))
        try engine.setRelayText("wss://r1.example read\nwss://r2.example write\nwss://r1.example read")
        XCTAssertEqual(engine.relayEntries, [
            RelayEntry(url: "wss://r1.example", read: true, write: false),
            RelayEntry(url: "wss://r2.example", read: false, write: true),
        ])
        XCTAssertEqual(engine.relayText, "wss://r1.example read\nwss://r2.example write")
        XCTAssertEqual(engine.relayURLs, ["wss://r1.example", "wss://r2.example"])
        XCTAssertEqual(try engine.store.getSetting("relays"), JsonUtil.stringArray(["wss://r1.example", "wss://r2.example"]))
        XCTAssertEqual(try engine.store.getSetting(SyncEngine.relayEntriesSettingKey), JsonUtil.stringArray(["wss://r1.example read", "wss://r2.example write"]))
        // Reopen restores roles from relay_entries.
        let reopened = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: engine.identityPriv)
        XCTAssertEqual(reopened.relayEntries, engine.relayEntries)
        XCTAssertEqual(reopened.relayText, engine.relayText)
        // Validation: bad URL, bad role, read-only list rejected without modifying state.
        XCTAssertThrowsError(try engine.setRelayText("not-a-url"))
        XCTAssertThrowsError(try engine.setRelayText("wss://r1.example sideways"))
        XCTAssertThrowsError(try engine.setRelayText("wss://r1.example read"))
        XCTAssertEqual(engine.relayEntries, reopened.relayEntries)
        // Legacy relays without roles load as both roles.
        try engine.store.setSetting("relays", JsonUtil.stringArray(["wss://legacy.example"]))
        try engine.store.setSetting(SyncEngine.relayEntriesSettingKey, JsonUtil.stringArray(["wss://legacy.example read"]))
        let legacy = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: engine.identityPriv)
        XCTAssertEqual(legacy.relayEntries, [RelayEntry(url: "wss://legacy.example", read: true, write: true)])
    }

    func testNip66SelectCandidatesRequiresMultipleFreshMonitorsAndNoRestrictions() throws {
        let m1 = SyncEngine.newIdentity()
        let m2 = SyncEngine.newIdentity()
        let now: Int64 = 1_766_700_000
        let good1 = try monitorEvent(d: "wss://good-candidate.example/", priv: m1, createdAt: now - 60, rtt: "80")
        let good2 = try monitorEvent(d: "wss://good-candidate.example", priv: m2, createdAt: now - 120, rtt: "40")
        let single = try monitorEvent(d: "wss://single.example", priv: m1, createdAt: now - 60)
        let restricted = try monitorEvent(d: "wss://restricted.example", priv: m1, createdAt: now - 60, restrictions: ["auth"])
        let restricted2 = try monitorEvent(d: "wss://restricted.example", priv: m2, createdAt: now - 60, restrictions: ["!auth"])
        let no59 = try monitorEvent(d: "wss://no59.example", priv: m1, createdAt: now - 60, nips: ["1"])
        let no59b = try monitorEvent(d: "wss://no59.example", priv: m2, createdAt: now - 60, nips: ["1"])
        let stale1 = try monitorEvent(d: "wss://stale.example", priv: m1, createdAt: now - 8 * 86400)
        let stale2 = try monitorEvent(d: "wss://stale.example", priv: m2, createdAt: now - 8 * 86400)
        let torch1 = try monitorEvent(d: "wss://tor.example", priv: m1, createdAt: now - 60, network: "tor")
        let torch2 = try monitorEvent(d: "wss://tor.example", priv: m2, createdAt: now - 60, network: "tor")
        let existing1 = try monitorEvent(d: "wss://existing.example", priv: m1, createdAt: now - 60)
        let existing2 = try monitorEvent(d: "wss://existing.example", priv: m2, createdAt: now - 60)
        let events = [good1, good2, single, restricted, restricted2, no59, no59b, stale1, stale2, torch1, torch2, existing1, existing2]
        let config = RelayDiscoveryConfig()
        let candidates = Nip66RelayDiscovery.selectCandidates(from: events, existingRelayKeys: ["wss://existing.example"], nowSeconds: now, config: config)
        XCTAssertEqual(candidates.map { $0.url }, ["wss://good-candidate.example"])
        XCTAssertEqual(candidates.first?.monitorCount, 2)
        XCTAssertEqual(candidates.first?.rttOpenMs, 40)
        // Tampered monitor event is ignored.
        var bad = good1
        bad.content = "tampered"
        XCTAssertTrue(Nip66RelayDiscovery.selectCandidates(from: [bad, good2], existingRelayKeys: [], nowSeconds: now, config: config).isEmpty)
        // Private/local relay URLs are never candidates.
        XCTAssertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://127.0.0.1:7777"))
        XCTAssertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://localhost:7777"))
        XCTAssertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("ws://relay.example"))
        XCTAssertTrue(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://relay.example"))
    }

    func testSyncUsesWriteRelaysForPublishingAndAllRelaysForFetching() async throws {
        let dir = try tmpDir("roles-sync")
        let identity = SyncEngine.newIdentity()
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity)
        try engine.setRelayEntries([
            RelayEntry(url: "wss://read.example", read: true, write: false),
            RelayEntry(url: "wss://write.example", read: false, write: true),
            RelayEntry(url: "wss://both.example", read: true, write: true),
        ])
        _ = try engine.createNote(title: "Roles", body: "body", tags: [])
        let net = TestRelayNetwork()
        let summary = await engine.sync(client: net)
        XCTAssertEqual(summary.published, 2) // note wrap + own mc3 client-state record
        XCTAssertEqual(net.published("wss://read.example", kind: 1059).count, 0)
        XCTAssertEqual(net.published("wss://write.example", kind: 1059).count, 2)
        XCTAssertEqual(net.published("wss://both.example", kind: 1059).count, 2)
        XCTAssertEqual(net.published("wss://read.example", kind: 10002).count, 0)
        XCTAssertEqual(net.published("wss://write.example", kind: 10002).count, 1)
        XCTAssertEqual(net.published("wss://both.example", kind: 10002).count, 1)
        let listJson = net.published("wss://write.example", kind: 10002)[0]
        let list = try XCTUnwrap(NostrEvent.parse(json: listJson))
        XCTAssertTrue(list.verify())
        XCTAssertEqual(list.tags, [
            ["r", "wss://read.example", "read"],
            ["r", "wss://write.example", "write"],
            ["r", "wss://both.example"],
        ])
        for relay in ["wss://read.example", "wss://write.example", "wss://both.example"] {
            XCTAssertTrue(net.fetchCalls.contains { $0.relay == relay && $0.filter.contains("1059") })
        }
        var roles = Dictionary(uniqueKeysWithValues: engine.relayEntries.map { ($0.url, $0.rolesLabel) })
        XCTAssertEqual(roles["wss://read.example"], "inbox")
        XCTAssertEqual(roles["wss://write.example"], "outbox")
        XCTAssertEqual(roles["wss://both.example"], "inbox+outbox")
        roles.removeAll()
    }

    func testNip65PublishesInitialListAndAdoptsNewerRemoteList() async throws {
        let dir = try tmpDir("nip65")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now })
        let relays = ["wss://r1.example", "wss://r2.example"]
        try engine.setRelays(relays)
        XCTAssertTrue(engine.relayListDirty)
        let net = TestRelayNetwork()
        let first = await engine.sync(client: net)
        XCTAssertNil(first.replacedRelays)
        XCTAssertFalse(engine.relayListDirty)
        let published = net.published("wss://r1.example", kind: 10002)
        XCTAssertEqual(published.count, 1)
        let localEvent = try XCTUnwrap(NostrEvent.parse(json: published[0]))
        XCTAssertTrue(localEvent.verify())
        XCTAssertEqual(localEvent.pubkey, engine.identityPubHex)
        XCTAssertEqual(localEvent.tags, [["r", "wss://r1.example"], ["r", "wss://r2.example"]])
        XCTAssertEqual(Nip65RelayList.parseEntries(from: localEvent)?.map { $0.url }, relays)

        // A newer remote kind-10002 from another device sharing the identity is adopted.
        let remoteCreated = localEvent.createdAt + 100
        let remote = try Nip65RelayList.makeSignedEvent(
            entries: [
                RelayEntry(url: "wss://remote-read.example", read: true, write: false),
                RelayEntry(url: "wss://remote-write.example", read: false, write: true),
            ],
            identityPriv: identity,
            identityPubHex: engine.identityPubHex,
            createdAt: remoteCreated
        )
        net.seed([remote], on: relays)
        let adoptedSummary = await engine.sync(client: net)
        XCTAssertEqual(adoptedSummary.published, 0)
        XCTAssertEqual(engine.relayURLs, ["wss://remote-read.example", "wss://remote-write.example"])
        XCTAssertEqual(engine.relayText, "wss://remote-read.example read\nwss://remote-write.example write")
        XCTAssertFalse(engine.relayListDirty)
        XCTAssertEqual(net.published("wss://r1.example", kind: 10002).count, 1)
        let reopened = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now })
        XCTAssertEqual(reopened.relayEntries, engine.relayEntries)

        // A local change newer than the remote list wins and publishes a newer kind-10002.
        clock.now += 500_000
        try engine.setRelayEntries([
            RelayEntry(url: "wss://local-read.example", read: true, write: false),
            RelayEntry(url: "wss://local-write.example", read: false, write: true),
        ])
        let localNet = TestRelayNetwork()
        let localSummary = await engine.sync(client: localNet)
        XCTAssertEqual(localSummary.published, 0)
        XCTAssertEqual(engine.relayURLs, ["wss://local-read.example", "wss://local-write.example"])
        let localPublished = localNet.published("wss://local-write.example", kind: 10002)
        XCTAssertEqual(localPublished.count, 1)
        let newerEvent = try XCTUnwrap(NostrEvent.parse(json: localPublished[0]))
        XCTAssertTrue(newerEvent.verify())
        XCTAssertEqual(newerEvent.tags, [["r", "wss://local-read.example", "read"], ["r", "wss://local-write.example", "write"]])
        XCTAssertGreaterThan(newerEvent.createdAt, remoteCreated)
        XCTAssertFalse(engine.relayListDirty)
    }

    func testNip65ThinRemoteListMergesLocalsAndRepublishes() async throws {
        let dir = try tmpDir("nip65-thin")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now })
        let local = [
            RelayEntry(url: "wss://local1.example"),
            RelayEntry(url: "wss://local2.example"),
            RelayEntry(url: "wss://local3.example"),
            RelayEntry(url: "wss://local4.example"),
        ]
        try engine.setRelayEntries(local)
        let net = TestRelayNetwork()
        _ = await engine.sync(client: net)
        let firstEvent = try XCTUnwrap(net.published("wss://local1.example", kind: 10002).compactMap { NostrEvent.parse(json: $0) }.first)
        let thin = try Nip65RelayList.makeSignedEvent(
            entries: [RelayEntry(url: "wss://remote.example")],
            identityPriv: identity,
            identityPubHex: engine.identityPubHex,
            createdAt: firstEvent.createdAt + 100
        )
        net.seed([thin], on: local.map { $0.url })
        _ = await engine.sync(client: net)
        let expected = ["wss://remote.example", "wss://local1.example", "wss://local2.example", "wss://local3.example", "wss://local4.example"]
        XCTAssertEqual(engine.relayURLs, expected)
        XCTAssertFalse(engine.relayListDirty)
        let merged = try XCTUnwrap(net.published("wss://remote.example", kind: 10002).compactMap { NostrEvent.parse(json: $0) }.max { $0.createdAt < $1.createdAt })
        XCTAssertEqual(merged.tags, expected.map { ["r", $0] })
        XCTAssertEqual(merged.createdAt, thin.createdAt + 1)
    }

    func testRemoteTamperedRelayListIsIgnored() async throws {
        let dir = try tmpDir("nip65-tamper")
        let identity = SyncEngine.newIdentity()
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { 1_766_700_000_000 })
        let relays = ["wss://r1.example", "wss://r2.example"]
        try engine.setRelays(relays)
        let net = TestRelayNetwork()
        _ = await engine.sync(client: net)
        let remote = try Nip65RelayList.makeSignedEvent(
            entries: [RelayEntry(url: "wss://evil.example")],
            identityPriv: identity,
            identityPubHex: engine.identityPubHex,
            createdAt: 1_766_700_100
        )
        var tampered = remote
        tampered.tags = [["r", "wss://evil.example", "write"]]
        net.seed([tampered], on: relays)
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.relayURLs, relays)
    }

    func testTransientFailuresAndNetworkOutageDoNotReplaceRelays() async throws {
        let dir = try tmpDir("hysteresis")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let config = RelayDiscoveryConfig(failureThreshold: 3, minFailureSpanMs: 60 * 60 * 1000, discoveryCooldownMs: 60 * 60 * 1000, minMonitorAgreement: 2, maxReplacementsPerSync: 1)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, discoveryConfig: config)
        let relays = ["wss://good1.example", "wss://good2.example", "wss://bad.example"]
        try engine.setRelays(relays)
        let net = TestRelayNetwork()
        // Single failure: not replaced and not yet discovery-eligible.
        net.failing = ["wss://bad.example"]
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.relayHealthFor("wss://bad.example")?.consecutiveFailures, 1)
        XCTAssertEqual(engine.relayURLs, relays)
        // Success resets the streak.
        net.failing = []
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.relayHealthFor("wss://bad.example")?.consecutiveFailures, 0)
        XCTAssertEqual(engine.relayURLs, relays)

        // Network-wide outage (all relays fail) never counts as relay-specific failure.
        net.failing = Set(relays)
        for _ in 0..<4 {
            clock.now += 20 * 60 * 1000
            _ = await engine.sync(client: net)
        }
        XCTAssertEqual(engine.relayHealthFor("wss://bad.example")?.consecutiveFailures, 0)
        XCTAssertEqual(engine.relayURLs, relays)

        // Partial outage: only 2 of 4 relays unreachable (< required healthy quorum) does not count.
        clock.now += 60 * 60 * 1000
        try engine.setRelays(["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"])
        let partial = TestRelayNetwork()
        partial.failing = ["wss://c.example", "wss://d.example"]
        for _ in 0..<4 {
            clock.now += 20 * 60 * 1000
            _ = await engine.sync(client: partial)
        }
        XCTAssertEqual(engine.relayHealthFor("wss://c.example")?.consecutiveFailures, 0)
        XCTAssertEqual(engine.relayHealthFor("wss://d.example")?.consecutiveFailures, 0)
        XCTAssertEqual(engine.relayURLs, ["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"])
    }

    func testReplacementRequiresRepeatedFailuresAcrossTimeAndHealthyPeers() async throws {
        let dir = try tmpDir("replace")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let config = RelayDiscoveryConfig(failureThreshold: 3, minFailureSpanMs: 60 * 60 * 1000, discoveryCooldownMs: 60 * 60 * 1000, minMonitorAgreement: 2, maxReplacementsPerSync: 1)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, discoveryConfig: config)
        try engine.setRelayEntries([
            RelayEntry(url: "wss://good1.example"),
            RelayEntry(url: "wss://good2.example"),
            RelayEntry(url: "wss://old.example", read: true, write: false),
        ])
        let net = TestRelayNetwork()
        net.failing = ["wss://old.example"]
        let m1 = SyncEngine.newIdentity()
        let m2 = SyncEngine.newIdentity()
        let nowSec = clock.now / 1000
        net.seed([
            try monitorEvent(d: "wss://candidate.example/", priv: m1, createdAt: nowSec - 30, rtt: "25"),
            try monitorEvent(d: "wss://candidate.example", priv: m2, createdAt: nowSec - 40, rtt: "35"),
        ], on: ["wss://good1.example", "wss://good2.example"])
        // Two failures: below threshold, no discovery.
        _ = await engine.sync(client: net)
        clock.now += 10 * 60 * 1000
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.relayHealthFor("wss://old.example")?.consecutiveFailures, 2)
        XCTAssertEqual(engine.relayURLs, ["wss://good1.example", "wss://good2.example", "wss://old.example"])
        // Third failure but span only 20 minutes (< 1 hour): still not replaced.
        clock.now += 10 * 60 * 1000
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.relayHealthFor("wss://old.example")?.consecutiveFailures, 3)
        XCTAssertEqual(engine.relayURLs, ["wss://good1.example", "wss://good2.example", "wss://old.example"])
        XCTAssertFalse(net.fetchCalls.contains { $0.filter.contains("30166") })

        // After the failure span has elapsed, discovery runs, live-probes the candidate and replaces
        // the old relay while preserving its read-only role.
        clock.now += 50 * 60 * 1000
        let summary = await engine.sync(client: net)
        XCTAssertEqual(summary.replacedRelays, [RelayReplacement(old: "wss://old.example", new: "wss://candidate.example")])
        XCTAssertEqual(engine.relayEntries, [
            RelayEntry(url: "wss://good1.example"),
            RelayEntry(url: "wss://good2.example"),
            RelayEntry(url: "wss://candidate.example", read: true, write: false),
        ])
        XCTAssertNil(engine.relayHealthFor("wss://old.example"))
        XCTAssertNotNil(engine.relayHealthFor("wss://candidate.example"))
        XCTAssertTrue(net.fetchCalls.contains { $0.filter.contains("30166") })
        XCTAssertTrue(net.fetchCalls.contains { $0.relay == "wss://candidate.example" && $0.filter.contains("\"limit\":1") })
        // NIP-65 list is republished with the replacement and marked clean.
        XCTAssertFalse(engine.relayListDirty)
        let publishedList = net.published("wss://good1.example", kind: 10002)
        let latest = try XCTUnwrap(NostrEvent.parse(json: publishedList.last!))
        XCTAssertTrue(latest.tags.contains(["r", "wss://candidate.example", "read"]))
        XCTAssertFalse(latest.tags.contains { $0.count >= 2 && $0[1] == "wss://old.example" })
    }

    func testLiveProbeOfOldRelayPreventsRemovalAndResetsHealth() async throws {
        let dir = try tmpDir("probe-old")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let config = RelayDiscoveryConfig(failureThreshold: 3, minFailureSpanMs: 0, discoveryCooldownMs: 0)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, discoveryConfig: config)
        let relays = ["wss://good1.example", "wss://good2.example", "wss://old.example"]
        try engine.setRelays(relays)
        let net = TestRelayNetwork()
        net.failing = ["wss://old.example"]
        for _ in 0..<3 {
            clock.now += 60_000
            _ = await engine.sync(client: net)
        }
        XCTAssertEqual(engine.relayHealthFor("wss://old.example")?.consecutiveFailures, 3)
        // Next sync's live probe succeeds (the sync fetch itself still failed) -> relay kept, health reset.
        net.fetchOverride = { relay, filter in
            if relay == "wss://old.example" && filter.contains("\"limit\":1") { return .success([]) }
            return nil
        }
        let monitorCallsBefore = net.fetchCalls.filter { $0.filter.contains("30166") }.count
        let summary = await engine.sync(client: net)
        XCTAssertNil(summary.replacedRelays)
        XCTAssertEqual(engine.relayURLs, relays)
        XCTAssertEqual(engine.relayHealthFor("wss://old.example")?.consecutiveFailures, 0)
        XCTAssertEqual(net.fetchCalls.filter { $0.filter.contains("30166") }.count, monitorCallsBefore)
    }

    func testDiscoveryCooldownAndNoCandidateKeepsOldRelay() async throws {
        let dir = try tmpDir("cooldown")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let config = RelayDiscoveryConfig(failureThreshold: 2, minFailureSpanMs: 0, discoveryCooldownMs: 60 * 60 * 1000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, discoveryConfig: config)
        let relays = ["wss://good1.example", "wss://good2.example", "wss://old.example"]
        try engine.setRelays(relays)
        let net = TestRelayNetwork()
        net.failing = ["wss://old.example"]
        clock.now += 60_000
        _ = await engine.sync(client: net)
        clock.now += 60_000
        let firstAttempt = await engine.sync(client: net)
        XCTAssertNil(firstAttempt.replacedRelays)
        XCTAssertEqual(engine.relayURLs, relays)
        let monitorCallsAfterFirst = net.fetchCalls.filter { $0.filter.contains("30166") }.count
        XCTAssertGreaterThan(monitorCallsAfterFirst, 0)

        // Seed a valid candidate now, but sync inside the cooldown must not query monitors or replace.
        let m1 = SyncEngine.newIdentity()
        let m2 = SyncEngine.newIdentity()
        let nowSec = clock.now / 1000
        net.seed([
            try monitorEvent(d: "wss://candidate.example", priv: m1, createdAt: nowSec),
            try monitorEvent(d: "wss://candidate.example", priv: m2, createdAt: nowSec),
        ], on: ["wss://good1.example"])
        clock.now += 10 * 60 * 1000
        _ = await engine.sync(client: net)
        XCTAssertEqual(net.fetchCalls.filter { $0.filter.contains("30166") }.count, monitorCallsAfterFirst)
        XCTAssertEqual(engine.relayURLs, relays)

        // After the cooldown expires the same candidate is discovered and adopted.
        clock.now += 60 * 60 * 1000
        let replaced = await engine.sync(client: net)
        XCTAssertEqual(replaced.replacedRelays, [RelayReplacement(old: "wss://old.example", new: "wss://candidate.example")])
        XCTAssertEqual(engine.relayURLs, ["wss://good1.example", "wss://good2.example", "wss://candidate.example"])
    }

    func testDiscoveryRejectsSingleMonitorRestrictedAndUnreachableCandidates() async throws {
        let dir = try tmpDir("candidate-guards")
        let identity = SyncEngine.newIdentity()
        let clock = TestClock(1_766_700_000_000)
        let config = RelayDiscoveryConfig(failureThreshold: 2, minFailureSpanMs: 0, discoveryCooldownMs: 0, minMonitorAgreement: 2)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, discoveryConfig: config)
        let relays = ["wss://good1.example", "wss://good2.example", "wss://old.example"]
        try engine.setRelays(relays)
        let net = TestRelayNetwork()
        net.failing = ["wss://old.example", "wss://dead-candidate.example"]
        let m1 = SyncEngine.newIdentity()
        let m2 = SyncEngine.newIdentity()
        let nowSec = clock.now / 1000
        net.seed([
            try monitorEvent(d: "wss://single.example", priv: m1, createdAt: nowSec),
            try monitorEvent(d: "wss://restricted.example", priv: m1, createdAt: nowSec, restrictions: ["auth"]),
            try monitorEvent(d: "wss://restricted.example", priv: m2, createdAt: nowSec, restrictions: ["!auth"]),
            try monitorEvent(d: "wss://dead-candidate.example", priv: m1, createdAt: nowSec),
            try monitorEvent(d: "wss://dead-candidate.example", priv: m2, createdAt: nowSec),
            try monitorEvent(d: "wss://live-candidate.example", priv: m1, createdAt: nowSec, rtt: "100"),
            try monitorEvent(d: "wss://live-candidate.example", priv: m2, createdAt: nowSec, rtt: "90"),
        ], on: ["wss://good1.example", "wss://good2.example"])
        clock.now += 60_000
        _ = await engine.sync(client: net)
        clock.now += 60_000
        let summary = await engine.sync(client: net)
        XCTAssertEqual(summary.replacedRelays, [RelayReplacement(old: "wss://old.example", new: "wss://live-candidate.example")])
        XCTAssertEqual(engine.relayURLs, ["wss://good1.example", "wss://good2.example", "wss://live-candidate.example"])
    }

    func testSummaryCodableRoundTripsReplacementRecords() throws {
        let status = RelayStatus(relay: "wss://old.example", fetchOk: false, fetchError: "timeout")
        let summary = SyncSummary(
            startedAt: 1,
            finishedAt: 2,
            published: 0,
            pendingRemaining: 0,
            fetchedEvents: 0,
            appliedOps: 0,
            resurrectedTitles: [],
            duplicates: 0,
            invalid: 0,
            relays: [status],
            replacedRelays: [RelayReplacement(old: "wss://old.example", new: "wss://new.example")]
        )
        let data = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(SyncSummary.self, from: data)
        XCTAssertEqual(decoded, summary)
        XCTAssertEqual(decoded.replacedRelays, [RelayReplacement(old: "wss://old.example", new: "wss://new.example")])
        // Legacy JSON without replacedRelays still decodes.
        let legacy = "{\"startedAt\":1,\"finishedAt\":2,\"published\":0,\"pendingRemaining\":0,\"fetchedEvents\":0,\"appliedOps\":0,\"resurrectedTitles\":[],\"duplicates\":0,\"invalid\":0,\"relays\":[]}"
        let old = try JSONDecoder().decode(SyncSummary.self, from: Data(legacy.utf8))
        XCTAssertNil(old.replacedRelays)
    }
}
