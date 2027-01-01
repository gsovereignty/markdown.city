import XCTest
import MarkdownCityCore

final class ClientStateTests: XCTestCase {
    static let vectorsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/vectors/client_state_vectors.json")

    static let vectors: [String: Any] = {
        let data = try! Data(contentsOf: vectorsURL)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    private func tmpDir(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "/mc-clientstate-tests-" + name + "-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(_ name: String) throws -> SQLiteStore {
        try SQLiteStore(path: try tmpDir(name) + "/store.sqlite")
    }

    private func customWrap(
        identityPriv: [UInt8],
        identityPubHex: String,
        tags: [[String]],
        content: String,
        createdAt: Int64 = 1_766_700_000
    ) throws -> NostrEvent {
        let (_, rumorJson) = GiftWrap.makeUnsignedRumor(pubkeyHex: identityPubHex, createdAt: createdAt, tags: tags, content: content)
        let seal = try GiftWrap.makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: createdAt - 100, nonce: Hex.randomBytes(32))
        var wrapPriv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(wrapPriv) { wrapPriv = Hex.randomBytes(32) }
        return try GiftWrap.makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: createdAt - 200, nonce: Hex.randomBytes(32))
    }

    private func objectJSON(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [])
        return String(data: data, encoding: .utf8)!
    }

    private func sampleState(
        device: String = "dev-a",
        seq: Int64 = 1,
        updatedAt: Int64 = 1_766_700_000_000,
        lastSyncedAt: Int64? = nil,
        capabilities: [String] = ["client-state-1", "mc1", "mc2"],
        frontier: ClientFrontier = .empty,
        platform: String = "android",
        build: ClientBuildInfo = ClientBuildInfo(versionName: "0.2.0", versionCode: 20000, gitCommit: "0123456789abcdef0123456789abcdef01234567", buildType: "release")
    ) -> ClientState {
        ClientState(
            device: device,
            platform: platform,
            build: build,
            capabilities: capabilities,
            seq: seq,
            updatedAt: updatedAt,
            lastSyncedAt: lastSyncedAt ?? updatedAt,
            frontier: frontier
        )
    }

    private func publishedSidecarOpIds(_ transport: FakeRelayTransport, relay: String, identity: [UInt8]) -> [String] {
        transport.published(relay).compactMap { raw -> String? in
            guard let ev = NostrEvent.parse(json: raw), ev.kind == 1059 else { return nil }
            guard case .sidecar(let sidecar, _) = (try? GiftWrap.open(wrap: ev, identityPriv: identity)) ?? .unsupported(version: nil) else { return nil }
            return sidecar.opId
        }
    }

    func testClientStateConformanceVectorsCanonicalAndInvalid() throws {
        let canonical = Self.vectors["canonical"] as! [[String: Any]]
        XCTAssertGreaterThanOrEqual(canonical.count, 1)
        for v in canonical {
            let name = v["name"] as! String
            let json = v["json"] as! String
            let parsed = try ClientState.parse(json: json)
            XCTAssertEqual(parsed.toJSONString(), json, "canonical roundtrip \(name)")
            XCTAssertEqual(try ClientState.parse(json: parsed.toJSONString()), parsed, "reparse \(name)")
        }
        let invalid = Self.vectors["invalid"] as! [[String: Any]]
        XCTAssertGreaterThanOrEqual(invalid.count, 15)
        for v in invalid {
            let name = v["name"] as! String
            let json = v["json"] as! String
            XCTAssertThrowsError(try ClientState.parse(json: json), "invalid vector accepted: \(name)") { error in
                XCTAssertTrue(error is ClientStateError, "invalid vector \(name) threw wrong error: \(error)")
            }
        }
        let merge = Self.vectors["merge_order"] as! [[String: Any]]
        for v in merge {
            let a = v["a"] as! [String: Any]
            let b = v["b"] as! [String: Any]
            let sa = try ClientState.parse(json: try objectJSON(a["state"] as! [String: Any]))
            let sb = try ClientState.parse(json: try objectJSON(b["state"] as! [String: Any]))
            let c = ClientState.mergeCompare(sa, aRumorId: a["rumor_id"] as! String, sb, bRumorId: b["rumor_id"] as! String)
            let winner = v["winner"] as! String
            let name = v["name"] as! String
            if winner == "A" {
                XCTAssertGreaterThan(c, 0, "merge \(name)")
            } else {
                XCTAssertLessThan(c, 0, "merge \(name)")
            }
        }
    }

    func testCapabilitiesBuildMetadataAndWrapIngest() throws {
        XCTAssertEqual(ClientState.currentCapabilities, ["client-state-1", "mc1", "mc2"])
        XCTAssertEqual(ClientState.currentCapabilities, ClientState.currentCapabilities.sorted())
        XCTAssertTrue(ClientState.baselineCapabilities.allSatisfy { ClientState.currentCapabilities.contains($0) })
        let build = BuildInfo.current
        XCTAssertFalse(build.versionName.isEmpty)
        XCTAssertGreaterThanOrEqual(build.versionCode, 0)
        XCTAssertNotNil(build.gitCommit.range(of: "^([0-9a-f]{40}|unknown)$", options: .regularExpression))
        XCTAssertTrue(build.buildType == "release" || build.buildType == "debug")
        XCTAssertTrue(["macos", "ios"].contains(BuildInfo.platform))

        let identity = SyncEngine.newIdentity()
        let a = try SyncEngine(store: try makeStore("meta-a"), identityPriv: identity, now: { 1_766_700_000_000 })
        let b = try SyncEngine(store: try makeStore("meta-b"), identityPriv: identity, now: { 1_766_700_000_000 })
        let note = try a.createNote(title: "Groceries", body: "milk", tags: ["todo"])
        let frontier = a.localFrontier()
        XCTAssertEqual(Set(frontier.ops.keys), [a.deviceId])
        XCTAssertEqual(frontier.ops[a.deviceId]?.count, 1)
        XCTAssertEqual(frontier.ops[a.deviceId]?.latestKey.opId, try a.store.getNote(note.id)!.winOpId)

        let state = a.buildOwnClientState(seq: 1, updatedAt: 1_766_700_100_000, lastSyncedAt: 1_766_700_100_000)
        XCTAssertEqual(state.v, 1)
        XCTAssertEqual(state.build, BuildInfo.current)
        XCTAssertEqual(state.capabilities, ClientState.currentCapabilities)
        XCTAssertEqual(state.capabilities.first, "client-state-1")

        let (rumor, rumorJson) = GiftWrap.makeClientStateRumor(state: state, identityPubHex: a.identityPubHex)
        XCTAssertEqual(rumor.kind, 30078)
        XCTAssertEqual(rumor.pubkey, a.identityPubHex)
        XCTAssertEqual(rumor.tags, [["d", "client:" + a.deviceId], ["v", "mc3"]])
        XCTAssertEqual(rumor.content, state.toJSONString())
        XCTAssertEqual(rumorJson, rumor.signedJSON())
        XCTAssertEqual(rumor.createdAt, 1_766_700_100)

        let wrap = try GiftWrap.createClientStateWrap(state: state, identityPriv: identity, identityPubHex: a.identityPubHex, nowMs: 1_766_700_100_000)
        let opened = try GiftWrap.open(wrap: wrap, identityPriv: identity)
        guard case .clientState(let openedState, _) = opened else { return XCTFail("expected clientState") }
        XCTAssertEqual(openedState, state)

        let notesBefore = try b.listNotes()
        XCTAssertEqual(b.ingest(wrap: wrap), .appliedClientState(deviceId: a.deviceId))
        XCTAssertTrue(try b.store.isProcessed(wrap.id!))
        XCTAssertEqual(try b.store.clientState(forDevice: a.deviceId), state)
        XCTAssertEqual(try b.listNotes(), notesBefore)
        XCTAssertEqual(try b.store.opCount(), 0)
        XCTAssertEqual(b.ingest(wrap: wrap), .duplicate)

        // Invalid mc3 (known schema, extra payload field) is rejected and marked processed.
        var badObj = try JSONSerialization.jsonObject(with: Data(state.toJSONString().utf8)) as! [String: Any]
        badObj["extra"] = true
        let badWrap = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "client:" + a.deviceId], ["v", "mc3"]], content: try objectJSON(badObj))
        guard case .invalid = b.ingest(wrap: badWrap) else { return XCTFail("expected invalid extra field") }
        XCTAssertTrue(try b.store.isProcessed(badWrap.id!))
        XCTAssertEqual(try b.store.clientState(forDevice: a.deviceId), state)
        XCTAssertEqual(try b.store.opCount(), 0)

        // Wrong d-tag is known-schema invalid (marked processed).
        let wrongD = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "client:someone-else"], ["v", "mc3"]], content: state.toJSONString())
        guard case .invalid = b.ingest(wrap: wrongD) else { return XCTFail("expected invalid wrong d-tag") }
        XCTAssertTrue(try b.store.isProcessed(wrongD.id!))

        // Unknown version stays deferred and is NOT marked processed.
        let future = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "client:" + a.deviceId], ["v", "mc9"]], content: "{}")
        XCTAssertEqual(b.ingest(wrap: future), .unsupported("mc9"))
        XCTAssertFalse(try b.store.isProcessed(future.id!))
        XCTAssertEqual(try b.listNotes(), notesBefore)
    }

    func testStoreMergeDedupeAndOlderIgnored() throws {
        let store = try makeStore("merge")
        let old = sampleState(seq: 2, updatedAt: 2000)
        let older = sampleState(seq: 1, updatedAt: 9000)
        let tieNewer = sampleState(seq: 2, updatedAt: 3000)
        let sameSeqSameTimeLowerRumor = sampleState(seq: 2, updatedAt: 3000)
        let sameSeqSameTimeHigherRumor = sampleState(seq: 2, updatedAt: 3000)

        XCTAssertTrue(try store.applyClientState(old, rumorId: "bbbb"))
        XCTAssertFalse(try store.applyClientState(old, rumorId: "bbbb"))
        XCTAssertFalse(try store.applyClientState(older, rumorId: "ffff"))
        XCTAssertEqual(try store.clientState(forDevice: "dev-a"), old)
        XCTAssertTrue(try store.applyClientState(tieNewer, rumorId: "aaaa"))
        XCTAssertEqual(try store.clientState(forDevice: "dev-a"), tieNewer)
        XCTAssertFalse(try store.applyClientState(sameSeqSameTimeLowerRumor, rumorId: "0000"))
        XCTAssertEqual(try store.clientState(forDevice: "dev-a"), tieNewer)
        XCTAssertTrue(try store.applyClientState(sameSeqSameTimeHigherRumor, rumorId: "ffff"))
        XCTAssertEqual(try store.clientState(forDevice: "dev-a"), sameSeqSameTimeHigherRumor)
        XCTAssertEqual(try store.listClientStates().count, 1)

        // Invalid mc3 wraps never create roster entries or touch notes.
        let identity = SyncEngine.newIdentity()
        let a = try SyncEngine(store: store, identityPriv: identity, now: { 1_766_700_000_000 })
        let n = try a.createNote(title: "Note", body: "body", tags: [])
        let other = sampleState(device: "dev-b", seq: 1)
        let wrap = try GiftWrap.createClientStateWrap(state: other, identityPriv: identity, identityPubHex: a.identityPubHex, nowMs: 1_766_700_100_000)
        XCTAssertEqual(a.ingest(wrap: wrap), .appliedClientState(deviceId: "dev-b"))
        XCTAssertEqual(try store.clientState(forDevice: "dev-b"), other)
        XCTAssertEqual(try store.getNote(n.id)?.title, "Note")
        XCTAssertEqual(try store.opCount(), 1)
        // Older record for dev-b ignored but marked processed.
        let olderB = sampleState(device: "dev-b", seq: 1, updatedAt: other.updatedAt - 5)
        let olderWrap = try GiftWrap.createClientStateWrap(state: olderB, identityPriv: identity, identityPubHex: a.identityPubHex, nowMs: 1_766_700_200_000)
        XCTAssertEqual(a.ingest(wrap: olderWrap), .duplicate)
        XCTAssertEqual(try store.clientState(forDevice: "dev-b"), other)
    }

    func testPublishCadenceAfterSuccessFailureFrontierBuildAndHeartbeat() async throws {
        var clock: Int64 = 1_766_700_000_000
        let identity = SyncEngine.newIdentity()
        let store = try makeStore("cadence")
        let engine = try SyncEngine(store: store, identityPriv: identity, now: { clock })
        try engine.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n1 = try engine.createNote(title: "First", body: "a", tags: [])
        let pendingNote = try XCTUnwrap(try store.pendingOutbox().first)

        // Failed sync never publishes and never creates an mc3 record.
        transport.setFailing(["wss://relay.example"])
        let failed = await engine.sync(client: transport)
        XCTAssertEqual(failed.published, 0)
        XCTAssertNil(try store.clientState(forDevice: engine.deviceId))
        XCTAssertEqual(try store.pendingOutbox().count, 1)
        XCTAssertFalse(engine.evaluateGate("mc2").allowed)

        // Successful sync publishes pending note wrap + first mc3 record (seq 1).
        transport.setFailing([])
        let first = await engine.sync(client: transport)
        XCTAssertEqual(first.published, 2)
        let own1 = try XCTUnwrap(try store.clientState(forDevice: engine.deviceId))
        XCTAssertEqual(own1.seq, 1)
        XCTAssertEqual(own1.frontier.ops[engine.deviceId]?.count, 1)
        XCTAssertEqual(own1.frontier.ops[engine.deviceId]?.latestKey.opId, try store.getNote(n1.id)!.winOpId)
        XCTAssertEqual(own1.build, BuildInfo.current)
        XCTAssertEqual(own1.capabilities, ClientState.currentCapabilities)
        XCTAssertEqual(own1.updatedAt, 1_766_700_000_000)
        XCTAssertEqual(own1.lastSyncedAt, 1_766_700_000_000)
        XCTAssertEqual(try store.outboxPendingCount(), 0)
        XCTAssertGreaterThanOrEqual(first.relays.first?.publishSuccesses ?? 0, 2)
        let relays = transport.published("wss://relay.example")
        let openedStates = relays.compactMap { raw -> ClientState? in
            guard let ev = NostrEvent.parse(json: raw), ev.kind == 1059 else { return nil }
            guard case .clientState(let s, _) = (try? GiftWrap.open(wrap: ev, identityPriv: identity)) ?? .unsupported(version: nil) else { return nil }
            return s
        }
        XCTAssertTrue(openedStates.contains(own1))
        XCTAssertTrue(relays.contains { NostrEvent.parse(json: $0)?.id == pendingNote.wrapEventId })

        // No change: no republish of mc3 record.
        clock += 60_000
        let second = await engine.sync(client: transport)
        XCTAssertEqual(second.published, 0)
        XCTAssertEqual(try store.clientState(forDevice: engine.deviceId)?.seq, 1)

        // Own frontier advanced: seq increments and new frontier is published.
        clock += 60_000
        _ = try engine.updateNote(id: n1.id, title: "First edited", body: "b", tags: [])
        let third = await engine.sync(client: transport)
        XCTAssertEqual(third.published, 2)
        let own2 = try XCTUnwrap(try store.clientState(forDevice: engine.deviceId))
        XCTAssertEqual(own2.seq, 2)
        XCTAssertEqual(own2.frontier.ops[engine.deviceId]?.count, 2)
        XCTAssertGreaterThan(OperationKey.compare(own2.frontier.ops[engine.deviceId]!.latestKey, own1.frontier.ops[engine.deviceId]!.latestKey), 0)

        // Heartbeat: more than 24h since last record publishes a fresh seq even with no changes.
        clock += ClientState.heartbeatIntervalMs + 1
        let fourth = await engine.sync(client: transport)
        XCTAssertEqual(fourth.published, 1)
        let own3 = try XCTUnwrap(try store.clientState(forDevice: engine.deviceId))
        XCTAssertEqual(own3.seq, 3)
        XCTAssertEqual(own3.lastSyncedAt, clock)

        // Build/capability metadata change triggers publish.
        var changedBuild = own3
        changedBuild.build.versionName = "9.9.9"
        changedBuild.seq = 7
        XCTAssertTrue(try store.applyClientState(changedBuild, rumorId: String(repeating: "f", count: 64)))
        XCTAssertEqual(try store.clientState(forDevice: engine.deviceId)?.build.versionName, "9.9.9")
        clock += 1000
        let fifth = await engine.sync(client: transport)
        XCTAssertEqual(fifth.published, 1)
        let own4 = try XCTUnwrap(try store.clientState(forDevice: engine.deviceId))
        XCTAssertEqual(own4.seq, 8)
        XCTAssertEqual(own4.build, BuildInfo.current)
    }

    func testReadinessCaughtUpStaleForgottenAndMissingRecordRules() {
        let k1 = OperationKey(ts: 1000, rank: 0, device: "dev-a", opId: String(repeating: "a", count: 32))
        let k2 = OperationKey(ts: 2000, rank: 0, device: "dev-a", opId: String(repeating: "b", count: 32))
        let localFrontier = ClientFrontier(ops: ["dev-a": FrontierEntry(count: 1, latestKey: k1)])
        let upFrontier = ClientFrontier(ops: ["dev-a": FrontierEntry(count: 1, latestKey: k1)])
        let now: Int64 = 10_000_000_000
        let ownRecord = sampleState(device: "dev-a", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: upFrontier)
        let oldCapB = sampleState(device: "dev-b", seq: 1, updatedAt: now, lastSyncedAt: now, capabilities: ["client-state-1", "mc1"], frontier: upFrontier)
        let behindB = sampleState(device: "dev-b", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: .empty)
        let lowKeyB = sampleState(device: "dev-b", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: ClientFrontier(ops: ["dev-a": FrontierEntry(count: 1, latestKey: OperationKey(ts: 500, rank: 0, device: "dev-a", opId: String(repeating: "c", count: 32)))]))
        let readyB = sampleState(device: "dev-b", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: upFrontier)

        // Missing record device seen as op author: known but not ready, blocks.
        let missing = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord], authorDevices: ["dev-a", "dev-c"], forgotten: []
        )
        XCTAssertFalse(missing.allowed)
        XCTAssertEqual(missing.blockers.count, 1)
        XCTAssertEqual(missing.blockers[0].deviceId, "dev-c")
        XCTAssertEqual(missing.blockers[0].reasons, [ClientStateRules.reasonMissingRecord])
        let devC = missing.devices.first { $0.deviceId == "dev-c" }!
        XCTAssertFalse(devC.hasRecord)
        XCTAssertFalse(devC.ready)
        XCTAssertTrue(devC.blocked)

        // Old capability (missing mc2) blocks.
        let oldCap = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord, oldCapB], authorDevices: ["dev-a"], forgotten: []
        )
        XCTAssertFalse(oldCap.allowed)
        XCTAssertEqual(oldCap.blockers.first!.reasons, [ClientStateRules.reasonOldCapability])
        XCTAssertTrue(oldCap.blockers.first!.capabilities.contains("mc1") == true)
        XCTAssertFalse(oldCap.blockers.first!.capabilities.contains("mc2") == true)
        XCTAssertNotNil(oldCap.blockers.first!.versionName)
        XCTAssertEqual(ClientStateRules.shortCommit(oldCap.blockers.first!.gitCommit), "0123456")

        // Not caught up: missing author entry, lower count, or older latest key per author.
        for behind in [behindB, lowKeyB] {
            let r = ClientStateRules.evaluate(
                featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
                localFrontier: localFrontier, records: [ownRecord, behind], authorDevices: ["dev-a"], forgotten: []
            )
            XCTAssertFalse(r.allowed)
            XCTAssertEqual(r.blockers.first!.reasons, [ClientStateRules.reasonNotCaughtUp])
            let b = r.devices.first { $0.deviceId == "dev-b" }!
            XCTAssertFalse(b.caughtUp)
            XCTAssertTrue(b.blocked)
        }

        // Fresh sync required even with no device blockers.
        let noFresh = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: false,
            localFrontier: localFrontier, records: [ownRecord], authorDevices: ["dev-a"], forgotten: []
        )
        XCTAssertFalse(noFresh.allowed)
        XCTAssertTrue(noFresh.blockers.isEmpty)
        XCTAssertTrue(ClientStateRules.blockerSummary(noFresh).contains("successful sync"))

        // Unknown feature fails closed.
        let unknown = ClientStateRules.evaluate(
            featureId: "mc9", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord], authorDevices: ["dev-a"], forgotten: []
        )
        XCTAssertFalse(unknown.allowed)
        XCTAssertFalse(unknown.featureKnown)

        // All ready and caught up passes for mc2.
        let ok = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord, readyB], authorDevices: ["dev-a"], forgotten: []
        )
        XCTAssertTrue(ok.allowed)
        XCTAssertTrue(ok.blockers.isEmpty)
        XCTAssertTrue(ok.devices.allSatisfy { $0.ready && $0.caughtUp && !$0.blocked })

        // Stale device still blocks and is flagged stale.
        let staleTime = now - ClientState.staleAfterMs - 1
        let staleB = sampleState(device: "dev-b", seq: 1, updatedAt: staleTime, lastSyncedAt: staleTime, frontier: upFrontier)
        let stale = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord, staleB], authorDevices: ["dev-a"], forgotten: []
        )
        XCTAssertFalse(stale.allowed)
        XCTAssertEqual(stale.blockers.first!.reasons, [ClientStateRules.reasonStale])
        let staleEntry = stale.devices.first { $0.deviceId == "dev-b" }!
        XCTAssertTrue(staleEntry.stale)
        XCTAssertTrue(staleEntry.blocked)

        // Forgotten device is excluded from gate and blockers; roster still shows forgotten.
        let forgotten = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: "dev-a", nowMs: now, freshSync: true,
            localFrontier: localFrontier, records: [ownRecord, staleB], authorDevices: ["dev-a"], forgotten: ["dev-b"]
        )
        XCTAssertTrue(forgotten.allowed)
        XCTAssertTrue(forgotten.blockers.isEmpty)
        let fEntry = forgotten.devices.first { $0.deviceId == "dev-b" }!
        XCTAssertTrue(fEntry.forgotten)
        XCTAssertFalse(fEntry.blocked)
        XCTAssertFalse(fEntry.ready)

        // Account frontier component-wise max and per-author latest key comparison.
        let kBig = OperationKey(ts: 3000, rank: 1, device: "dev-b", opId: String(repeating: "d", count: 32))
        let rec1 = sampleState(device: "dev-a", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: ClientFrontier(ops: ["dev-a": FrontierEntry(count: 3, latestKey: k1)]))
        let rec2 = sampleState(device: "dev-b", seq: 1, updatedAt: now, lastSyncedAt: now, frontier: ClientFrontier(ops: [
            "dev-a": FrontierEntry(count: 1, latestKey: kBig),
            "dev-b": FrontierEntry(count: 1, latestKey: OperationKey(ts: 500, rank: 0, device: "dev-b", opId: String(repeating: "e", count: 32))),
        ]))
        let account = ClientStateRules.accountFrontier(local: localFrontier, records: [rec1, rec2], forgotten: [])
        XCTAssertEqual(account.ops["dev-a"]?.count, 3)
        XCTAssertEqual(account.ops["dev-a"]?.latestKey, kBig)
        XCTAssertEqual(account.ops["dev-b"]?.count, 1)
        let caught = ClientFrontier(ops: [
            "dev-a": FrontierEntry(count: 3, latestKey: kBig),
            "dev-b": FrontierEntry(count: 1, latestKey: OperationKey(ts: 500, rank: 0, device: "dev-b", opId: String(repeating: "e", count: 32))),
        ])
        XCTAssertTrue(ClientStateRules.isCaughtUp(deviceFrontier: caught, accountFrontier: account))
        let behindFrontier = ClientFrontier(ops: [
            "dev-a": FrontierEntry(count: 3, latestKey: k2),
            "dev-b": FrontierEntry(count: 1, latestKey: OperationKey(ts: 500, rank: 0, device: "dev-b", opId: String(repeating: "e", count: 32))),
        ])
        XCTAssertFalse(ClientStateRules.isCaughtUp(deviceFrontier: behindFrontier, accountFrontier: account))

        // Operation order key tie-break: ts, rank, device bytes, op_id bytes.
        XCTAssertGreaterThan(OperationKey.compare(OperationKey(ts: 2, rank: 0, device: "z", opId: "a"), OperationKey(ts: 1, rank: 1, device: "z", opId: "z")), 0)
        XCTAssertGreaterThan(OperationKey.compare(OperationKey(ts: 1, rank: 1, device: "a", opId: "a"), OperationKey(ts: 1, rank: 0, device: "z", opId: "z")), 0)
        XCTAssertGreaterThan(OperationKey.compare(OperationKey(ts: 1, rank: 0, device: "b", opId: "a"), OperationKey(ts: 1, rank: 0, device: "a", opId: "z")), 0)
        XCTAssertGreaterThan(OperationKey.compare(OperationKey(ts: 1, rank: 0, device: "a", opId: "b"), OperationKey(ts: 1, rank: 0, device: "a", opId: "a")), 0)
    }

    func testMc2GateBlocksEnablingPublishAndRevalidatesOnSyncPath() async throws {
        let identity = SyncEngine.newIdentity()
        let aStore = try makeStore("gate-a")
        let bStore = try makeStore("gate-b")
        var clock: Int64 = 1_766_700_000_000
        let a = try SyncEngine(store: aStore, identityPriv: identity, now: { clock })
        let b = try SyncEngine(store: bStore, identityPriv: identity, now: { clock })
        try a.setRelays(["wss://relay.example"])
        try b.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()

        // Before any sync enabling mc2 is blocked with explicit gate details.
        XCTAssertThrowsError(try a.setMetaSharing(true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Cannot enable Note Summary Sidecar sharing"))
            XCTAssertTrue(error.localizedDescription.contains("successful sync"))
        }
        XCTAssertFalse(a.metaSharingEnabled)

        let n = try a.createNote(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        _ = await a.sync(client: transport)
        _ = await b.sync(client: transport)
        XCTAssertTrue(a.evaluateGate("mc2").allowed)
        XCTAssertTrue(b.evaluateGate("mc2").allowed)
        try a.setMetaSharing(true)
        try b.setMetaSharing(true)
        let sidecar = try a.publishSidecar(noteId: n.id, summary: "Summary", keywords: ["milk"], model: "model#1")
        let sidecarEntry = try XCTUnwrap(try aStore.pendingOutbox().first { $0.opId == sidecar.opId })
        let sidecarWrapId = sidecarEntry.wrapEventId

        // An old device appears with valid mc3 but no mc2 capability -> gate blocks enabling/publish.
        let oldDevice = "old-device-11111111"
        let oldState = sampleState(
            device: oldDevice,
            seq: 1,
            updatedAt: clock,
            lastSyncedAt: clock,
            capabilities: ["client-state-1", "mc1"],
            frontier: ClientFrontier(ops: [a.deviceId: FrontierEntry(count: 1, latestKey: OperationKey(ts: 1_766_700_000_000, rank: 0, device: a.deviceId, opId: n.winOpId))])
        )
        let oldWrap = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "client:" + oldDevice], ["v", "mc3"]], content: oldState.toJSONString())
        XCTAssertEqual(a.ingest(wrap: oldWrap), .appliedClientState(deviceId: oldDevice))
        let blockedGate = a.evaluateGate("mc2")
        XCTAssertFalse(blockedGate.allowed)
        let blocker = blockedGate.blockers.first { $0.deviceId == oldDevice }!
        XCTAssertEqual(blocker.reasons, [ClientStateRules.reasonOldCapability])
        XCTAssertEqual(blocker.platform, "android")
        XCTAssertNotNil(blocker.versionName)
        XCTAssertEqual(ClientStateRules.shortCommit(blocker.gitCommit), "0123456")
        XCTAssertEqual(blocker.capabilities, ["client-state-1", "mc1"])
        XCTAssertThrowsError(try a.publishSidecar(noteId: n.id, summary: "Blocked", keywords: ["k"], model: "m")) { error in
            let msg = error.localizedDescription
            XCTAssertTrue(msg.contains("blocked"))
            XCTAssertTrue(msg.contains(String(oldDevice.prefix(8))))
            XCTAssertTrue(msg.contains("old capability"))
        }
        // Enabling another feature-gated action is also blocked after the old device appears.
        XCTAssertThrowsError(try a.setMetaSharing(true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("old capability"))
        }

        // Sync publish path re-checks the gate and refuses to publish the queued sidecar wrap.
        let blockingTransport = FakeRelayTransport()
        let blockedSync = await a.sync(client: blockingTransport)
        XCTAssertEqual(blockedSync.published, 0)
        XCTAssertEqual(try aStore.outboxPendingCount(), 1)
        XCTAssertTrue(try aStore.pendingOutbox().contains { $0.wrapEventId == sidecarWrapId })
        XCTAssertFalse(publishedSidecarOpIds(blockingTransport, relay: "wss://relay.example", identity: identity).contains(sidecar.opId))

        // Forget the stale/old device -> local exclusion lets the gate pass and the pending sidecar publish.
        try a.forgetDevice(oldDevice)
        XCTAssertEqual(a.forgottenDevices(), [oldDevice])
        let afterForget = a.evaluateGate("mc2")
        XCTAssertTrue(afterForget.allowed)
        XCTAssertTrue(afterForget.devices.first { $0.deviceId == oldDevice }?.forgotten == true)
        let unblockedTransport = FakeRelayTransport()
        let unblocked = await a.sync(client: unblockedTransport)
        XCTAssertEqual(unblocked.published, 1)
        XCTAssertEqual(try aStore.outboxPendingCount(), 0)
        XCTAssertTrue(publishedSidecarOpIds(unblockedTransport, relay: "wss://relay.example", identity: identity).contains(sidecar.opId))
        // Trying to forget the current device is rejected.
        XCTAssertThrowsError(try a.forgetDevice(a.deviceId))
    }

    func testRepairMigrationIngestsPreviouslyPoisonedMc3Wrap() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try SyncEngine(store: try makeStore("repair-a"), identityPriv: identity, now: { 1_766_700_000_000 })
        try a.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n = try a.createNote(title: "Groceries", body: "milk", tags: [])
        let noteWrapJson = try XCTUnwrap(try a.store.pendingOutbox().first { $0.noteId == n.id }).wrapJson
        _ = await a.sync(client: transport)
        let ownWrap = try XCTUnwrap(try a.store.clientState(forDevice: a.deviceId))
        let wrap = try GiftWrap.createClientStateWrap(state: ownWrap, identityPriv: identity, identityPubHex: a.identityPubHex, nowMs: 1_766_700_100_000)

        let bStore = try makeStore("repair-b")
        try bStore.markProcessed(wrap.id!, at: 1)
        XCTAssertTrue(try bStore.isProcessed(wrap.id!))
        let b = try SyncEngine(store: bStore, identityPriv: identity, now: { 1_766_700_000_000 })
        XCTAssertFalse(try bStore.isProcessed(wrap.id!))
        XCTAssertEqual(try bStore.getSetting(SyncEngine.clientStateRescanSettingKey), "1")
        XCTAssertNotNil(try bStore.getSetting(SyncEngine.rescanSettingKey))
        let notesBefore = try b.listNotes()
        XCTAssertEqual(b.ingest(wrap: wrap), .appliedClientState(deviceId: a.deviceId))
        XCTAssertEqual(try bStore.clientState(forDevice: a.deviceId), ownWrap)
        XCTAssertEqual(try b.listNotes(), notesBefore)
        XCTAssertEqual(try bStore.opCount(), 0)

        // An mc1 note wrap still ingests normally alongside the mc3 record.
        guard case .applied(let noteId, let op, let resurrected) = b.ingest(wrapJson: noteWrapJson) else {
            return XCTFail("note ingest after repair failed")
        }
        XCTAssertEqual(noteId, n.id)
        XCTAssertEqual(op, "put")
        XCTAssertFalse(resurrected)
        XCTAssertEqual(try b.store.getNote(n.id)?.title, "Groceries")
    }
}
