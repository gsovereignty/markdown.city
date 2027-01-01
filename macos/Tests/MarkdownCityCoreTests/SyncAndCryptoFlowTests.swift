import XCTest
import MarkdownCityCore

final class SyncAndCryptoFlowTests: XCTestCase {
    func makeEngine(_ dir: String, identity: [UInt8], now: @escaping () -> Int64 = { 1_766_700_000_000 }) throws -> SyncEngine {
        let store = try SQLiteStore(path: "\(dir)/store.sqlite")
        return try SyncEngine(store: store, identityPriv: identity, now: now)
    }

    func tmpDir(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "/mc-tests-" + name + "-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCreateEditDeleteAndWrapRoundtrip() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("crud-a"), identity: identity)
        let b = try makeEngine(try tmpDir("crud-b"), identity: identity)
        XCTAssertNotEqual(a.deviceId, b.deviceId)

        // before sync b has nothing
        XCTAssertEqual(try b.listNotes().count, 0)

        let n = try a.createNote(title: "Groceries", body: "# List\n\n- milk\n- eggs", tags: ["todo", "home"])
        XCTAssertEqual(try a.listNotes().count, 1)
        XCTAssertEqual(try a.store.outboxPendingCount(), 1)

        // take the locally produced wrap and ingest on B
        let pending = try a.store.pendingOutbox()
        XCTAssertEqual(pending.count, 1)
        let outcome = b.ingest(wrapJson: pending[0].wrapJson)
        guard case .applied(let noteId, let op, let resurrected) = outcome else { return XCTFail("expected applied, got \(outcome)") }
        XCTAssertEqual(noteId, n.id)
        XCTAssertEqual(op, "put")
        XCTAssertFalse(resurrected)
        let bn = try b.store.getNote(n.id)!
        XCTAssertEqual(bn.title, "Groceries")
        XCTAssertEqual(bn.body, "# List\n\n- milk\n- eggs")
        XCTAssertEqual(bn.tags, ["todo", "home"])
        XCTAssertEqual(bn.createdAt, n.createdAt)
        XCTAssertEqual(bn.updatedAt, n.updatedAt)

        // duplicate ingest is a no-op
        XCTAssertEqual(b.ingest(wrapJson: pending[0].wrapJson), .duplicate)
        XCTAssertEqual(try b.store.opCount(), 1)

        // edit on B at a later time, ingest on A
        b.now = { 1_766_700_005_000 }
        let edited = try b.updateNote(id: n.id, title: "Groceries v2", body: "updated **body**", tags: ["todo"])
        XCTAssertEqual(edited.updatedAt, 1_766_700_005_000)
        XCTAssertEqual(edited.createdAt, n.createdAt)
        let pendingB = try b.store.pendingOutbox()
        XCTAssertEqual(pendingB.count, 1)
        let out2 = a.ingest(wrapJson: pendingB[0].wrapJson)
        guard case .applied = out2 else { return XCTFail("expected applied") }
        XCTAssertEqual(try a.store.getNote(n.id)!.title, "Groceries v2")

        // delete on A at later time, ingest on B; tombstone survives
        a.now = { 1_766_700_010_000 }
        XCTAssertTrue(try a.deleteNote(id: n.id))
        XCTAssertEqual(try a.listNotes().count, 0)
        XCTAssertEqual(try a.store.getNote(n.id)!.deleted, true)
        let pendingA2 = try a.store.pendingOutbox()
        let delWrap = pendingA2.first { $0.opId != pending[0].opId }!
        let out3 = b.ingest(wrapJson: delWrap.wrapJson)
        guard case .applied(_, let op3, _) = out3 else { return XCTFail("expected applied delete") }
        XCTAssertEqual(op3, "delete")
        XCTAssertEqual(try b.listNotes().count, 0)
        XCTAssertEqual(try b.store.getNote(n.id)!.deleted, true)
        XCTAssertEqual(try b.searchNotes("Groceries").count, 0)

        // older put replayed after delete must not resurrect
        b.ingest(wrapJson: pending[0].wrapJson) // already processed -> duplicate; simulate fresh device C
        let c = try makeEngine(try tmpDir("crud-c"), identity: identity)
        c.ingest(wrapJson: pending[0].wrapJson)
        XCTAssertEqual(try c.listNotes().count, 1)
        c.ingest(wrapJson: pendingB[0].wrapJson) // newer edit replay still put
        XCTAssertEqual(try c.listNotes().count, 1)
        c.ingest(wrapJson: delWrap.wrapJson)
        XCTAssertEqual(try c.listNotes().count, 0)
        // try resurrecting with a stale put (updated_at 2000) directly through the store
        let stale = Operation(op: "put", id: n.id, title: "Zombie", body: "x", tags: [], createdAt: 1000, updatedAt: 2000, device: "zzz", opId: "ffffffffffffffffffffffffffffffff")
        _ = try c.store.applyOperation(stale, rumorId: "stale-rumor-id")
        XCTAssertEqual(try c.listNotes().count, 0)
    }

    func testConcurrentOfflineEditsConvergeDeterministically() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("conv-a"), identity: identity)
        let b = try makeEngine(try tmpDir("conv-b"), identity: identity)
        let n = try a.createNote(title: "Base", body: "base", tags: [])
        let firstWrap = try a.store.pendingOutbox()[0].wrapJson
        XCTAssertEqual(b.ingest(wrapJson: firstWrap), .applied(noteId: n.id, op: "put", resurrected: false))

        // Offline concurrent edits; same timestamp 1_766_700_009_000 on both to force tiebreak
        a.now = { 1_766_700_009_000 }
        b.now = { 1_766_700_009_000 }
        let opA = try a.updateNote(id: n.id, title: "From A", body: "A body", tags: ["a"])
        let opB = try b.updateNote(id: n.id, title: "From B", body: "B body", tags: ["b"])
        XCTAssertEqual(opA.updatedAt, 1_766_700_009_000)
        XCTAssertEqual(opB.updatedAt, 1_766_700_009_000)
        XCTAssertNotEqual(opA.winDevice, opB.winDevice)

        let wrapA = try a.store.pendingOutbox().last!.wrapJson
        let wrapB = try b.store.pendingOutbox().last!.wrapJson
        // A ingests B's edit, B ingests A's edit (opposite order)
        a.ingest(wrapJson: wrapB)
        b.ingest(wrapJson: wrapA)
        let finalA = try a.store.getNote(n.id)!
        let finalB = try b.store.getNote(n.id)!
        XCTAssertEqual(finalA.title, finalB.title)
        XCTAssertEqual(finalA.body, finalB.body)
        XCTAssertEqual(finalA.tags, finalB.tags)
        XCTAssertEqual(finalA.updatedAt, finalB.updatedAt)
        XCTAssertEqual(finalA.winOpId, finalB.winOpId)
        // Expected winner: larger device id (UTF-8 byte compare)
        let expectedOpId = (opA.winTs != opB.winTs) ? (opA.winTs > opB.winTs ? opA.winOpId : opB.winOpId) : ((opA.winDevice == opB.winDevice) ? (opA.winOpId > opB.winOpId ? opA.winOpId : opB.winOpId) : (Array(opA.winDevice.utf8).lexicographicallyPrecedes(Array(opB.winDevice.utf8)) ? opB.winOpId : opA.winOpId))
        XCTAssertEqual(finalA.winOpId, expectedOpId)
        XCTAssertEqual(try a.store.opCount(), 3)
        XCTAssertEqual(try b.store.opCount(), 3)
        // no duplicate notes
        XCTAssertEqual(try a.listNotes().count, 1)
        XCTAssertEqual(try b.listNotes().count, 1)
    }

    func testIngestRejectsTamperedEvents() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("tamper-a"), identity: identity)
        let b = try makeEngine(try tmpDir("tamper-b"), identity: identity)
        _ = try a.createNote(title: "Secret", body: "body", tags: [])
        let wrapJson = try a.store.pendingOutbox()[0].wrapJson
        let wrap = NostrEvent.parse(json: wrapJson)!
        // Tamper content but keep signature -> verify fails
        var bad = wrap
        bad.content = wrap.content.replacingOccurrences(of: "A", with: "B")
        guard case .invalid = b.ingest(wrap: bad) else { return XCTFail("tampered wrap must be rejected") }
        XCTAssertEqual(try b.listNotes().count, 0)

        // A wrap for a different identity must not decrypt for B's different key
        let other = try makeEngine(try tmpDir("tamper-c"), identity: SyncEngine.newIdentity())
        guard case .invalid = other.ingest(wrapJson: wrapJson) else { return XCTFail("other identity must not decrypt") }
    }

    func testSearch() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("search"), identity: identity)
        let n1 = try a.createNote(title: "Alpha Note", body: "apples and oranges", tags: ["fruit"])
        a.now = { 1_766_700_001_000 }
        let n2 = try a.createNote(title: "Beta", body: "banana bread recipe", tags: ["food"])
        XCTAssertEqual(try a.searchNotes("banana").map { $0.id }, [n2.id])
        XCTAssertEqual(try a.searchNotes("ALPHA").map { $0.id }, [n1.id])
        XCTAssertEqual(try a.searchNotes("100%").count, 0)
        XCTAssertEqual(try a.searchNotes("").count, 2)
        // order by updated_at DESC
        XCTAssertEqual(try a.listNotes().map { $0.id }, [n2.id, n1.id])

        // Unicode case-insensitive search (non-ASCII queries use full Unicode lowercasing)
        let n3 = try a.createNote(title: "Café Ünïcode Note", body: "naïve résumé 100% _under_score_", tags: ["tagged-only"])
        XCTAssertEqual(try a.searchNotes("ÜNÏCODE").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("ünïcode").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("CAFÉ").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("NAÏVE").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("_under_").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("100%").map { $0.id }, [n3.id])
        // Search includes tags as well as title and body (SYNC_SPEC §8)
        XCTAssertEqual(try a.searchNotes("tagged-only").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("#tagged-only").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("TAGGED-ONLY").map { $0.id }, [n3.id])
        XCTAssertEqual(try a.searchNotes("#food").map { $0.id }, [n2.id])
        XCTAssertEqual(try a.searchNotes("fruit").map { $0.id }, [n1.id])
        XCTAssertEqual(try a.searchNotes("no-such-tag").count, 0)
        XCTAssertEqual(try a.searchNotes("#").count, 0)
    }

    func testNewerEditOverTombstoneIsReportedAsResurrection() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("res-a"), identity: identity)
        let b = try makeEngine(try tmpDir("res-b"), identity: identity)
        let n = try a.createNote(title: "Revive Me", body: "v1", tags: [])
        let createWrap = try a.store.pendingOutbox()[0].wrapJson
        guard case .applied(_, _, let r0) = b.ingest(wrapJson: createWrap) else { return XCTFail("create ingest") }
        XCTAssertFalse(r0)

        // B deletes at T1; A receives the tombstone
        b.now = { 1_766_700_010_000 }
        XCTAssertTrue(try b.deleteNote(id: n.id))
        let delWrap = try b.store.pendingOutbox().last!.wrapJson
        guard case .applied(_, let opDel, let rDel) = a.ingest(wrapJson: delWrap) else { return XCTFail("delete ingest") }
        XCTAssertEqual(opDel, "delete")
        XCTAssertFalse(rDel)
        XCTAssertEqual(try a.listNotes().count, 0)

        // An offline device (C) still holds the active note and edits it later than the tombstone
        let c = try makeEngine(try tmpDir("res-c"), identity: identity)
        _ = c.ingest(wrapJson: createWrap)
        c.now = { 1_766_700_020_000 }
        _ = try c.updateNote(id: n.id, title: "Revived Title", body: "v2", tags: ["revived"])
        let editWrap = try c.store.pendingOutbox().last!.wrapJson

        // Newer put wins over tombstone: detected and reported as a resurrection
        guard case .applied(let noteId, let opEdit, let resurrected) = b.ingest(wrapJson: editWrap) else { return XCTFail("edit ingest") }
        XCTAssertEqual(noteId, n.id)
        XCTAssertEqual(opEdit, "put")
        XCTAssertTrue(resurrected)
        let after = try b.store.getNote(n.id)!
        XCTAssertFalse(after.deleted)
        XCTAssertEqual(after.title, "Revived Title")
        XCTAssertEqual(try b.listNotes().count, 1)

        // A normal edit over an active note is not a resurrection
        c.now = { 1_766_700_030_000 }
        _ = try c.updateNote(id: n.id, title: "Revived Title 2", body: "v3", tags: ["revived"])
        let editWrap2 = try c.store.pendingOutbox().last!.wrapJson
        guard case .applied(_, let opEdit2, let resurrected2) = b.ingest(wrapJson: editWrap2) else { return XCTFail("second edit ingest") }
        XCTAssertEqual(opEdit2, "put")
        XCTAssertFalse(resurrected2)
    }

    func testRelayValidationAndPersistence() throws {
        let dir = try tmpDir("relays")
        let store = try SQLiteStore(path: dir + "/s.sqlite")
        let engine = try SyncEngine(store: store, identityPriv: SyncEngine.newIdentity())
        XCTAssertEqual(engine.relayURLs, SyncSettings.defaultRelays)
        XCTAssertTrue(SyncEngine.isValidRelayURL("wss://relay.example.com"))
        XCTAssertTrue(SyncEngine.isValidRelayURL("ws://127.0.0.1:7777"))
        XCTAssertFalse(SyncEngine.isValidRelayURL("banana"))
        XCTAssertFalse(SyncEngine.isValidRelayURL("wss://bad url"))
        XCTAssertFalse(SyncEngine.isValidRelayURL("http://relay.example.com"))
        XCTAssertFalse(SyncEngine.isValidRelayURL("wss://"))
        XCTAssertThrowsError(try engine.setRelays(["banana", "wss://bad url"]))
        XCTAssertEqual(engine.relayURLs, SyncSettings.defaultRelays) // unchanged on error
        XCTAssertThrowsError(try engine.setRelays([]))
        XCTAssertThrowsError(try engine.setRelays(["  ", ""]))
        try engine.setRelays(["wss://relay.example.com", "ws://127.0.0.1:7777", "wss://relay.example.com"])
        XCTAssertEqual(engine.relayURLs, ["wss://relay.example.com", "ws://127.0.0.1:7777"])
        // persisted across reopen
        let store2 = try SQLiteStore(path: dir + "/s.sqlite")
        let engine2 = try SyncEngine(store: store2, identityPriv: engine.identityPriv)
        XCTAssertEqual(engine2.relayURLs, ["wss://relay.example.com", "ws://127.0.0.1:7777"])
        // invalid entries left by an older build are sanitized; an unusable list falls back to defaults and persists them
        try store2.setSetting("relays", "[\"banana\",\"wss://bad url\"]")
        let engine3 = try SyncEngine(store: store2, identityPriv: engine.identityPriv)
        XCTAssertEqual(engine3.relayURLs, SyncSettings.defaultRelays)
        XCTAssertEqual(try store2.getSetting("relays"), JsonUtil.stringArray(SyncSettings.defaultRelays))
    }

    func testNoPlaintextLeakInPublishedEvents() throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("leak"), identity: identity)
        let secretTitle = "TITLE-LEAK-CANARY-7f3a9"
        let secretBody = "BODY-LEAK-CANARY-# Heading\n\nsecret token 9d1e2f"
        let secretTag = "TAG-LEAK-CANARY-4b8c"
        let n = try a.createNote(title: secretTitle, body: secretBody, tags: [secretTag])
        a.now = { 1_766_700_099_000 }
        _ = try a.updateNote(id: n.id, title: secretTitle + " edited", body: secretBody + " more", tags: [secretTag, "second"])
        a.now = { 1_766_700_199_000 }
        _ = try a.deleteNote(id: n.id)

        let wraps = try a.store.pendingOutbox()
        XCTAssertEqual(wraps.count, 3)
        for entry in wraps {
            let raw = entry.wrapJson
            let lower = raw.lowercased()
            for canary in [secretTitle, secretBody, secretTag, "CANARY", n.id, a.deviceId, "note:" + n.id, "\"put\"", "\"delete\"", "updated_at", "op_id"] {
                XCTAssertFalse(raw.contains(canary), "leaked canary '\(canary)' in published event: \(raw)")
            }
            // structural check: only kind, pubkey, created_at, tags, content, id, sig top-level keys
            let dict = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
            XCTAssertEqual(Set(dict.keys), Set(["kind", "pubkey", "created_at", "tags", "content", "id", "sig"]))
            XCTAssertEqual(dict["kind"] as? Int, 1059)
            XCTAssertEqual((dict["tags"] as! [[String]]), [["p", a.identityPubHex]])
            XCTAssertNotEqual(dict["pubkey"] as? String, a.identityPubHex)
            XCTAssertFalse(lower.contains(a.identityPubHex) && (dict["pubkey"] as? String == a.identityPubHex))
            let ev = NostrEvent.parse(json: raw)!
            XCTAssertEqual(ev.kind, 1059)
            XCTAssertEqual(ev.tags, [["p", a.identityPubHex]])
            XCTAssertNotEqual(ev.pubkey, a.identityPubHex)
            XCTAssertTrue(ev.verify())
            // content is base64 of 0x02 || ...
            let data = Data(base64Encoded: ev.content)!
            XCTAssertEqual(data[0], 2)
            XCTAssertTrue(labelIsBase64(ev.content))
        }
        // The same wraps decrypt back to the original operations
        let opened = try wraps.map { try GiftWrap.open(wrap: NostrEvent.parse(json: $0.wrapJson)!, identityPriv: identity) }
        let ops: [MarkdownCityCore.Operation] = try opened.map { result in
            guard case .operation(let op, _) = result else { throw StoreError.invalid("expected operation") }
            return op
        }
        XCTAssertEqual(ops[0].title, secretTitle)
        XCTAssertEqual(ops[1].body, secretBody + " more")
        XCTAssertEqual(ops[2].op, "delete")
    }

    private func labelIsBase64(_ s: String) -> Bool {
        s.range(of: "^[A-Za-z0-9+/]+={0,2}$", options: .regularExpression) != nil
    }

    func testIdentityImportExport() throws {
        let dir = try tmpDir("identity")
        let store = try SQLiteStore(path: dir + "/s.sqlite")
        let priv = try SyncEngine.loadOrCreateIdentity(store: store)
        let engine = try SyncEngine(store: store, identityPriv: priv)
        XCTAssertEqual(engine.npub, Bech32.encode(hrp: "npub", data: Hex.decode(engine.identityPubHex)!))
        XCTAssertEqual(engine.nsec, Bech32.encode(hrp: "nsec", data: priv))
        // new store imports nsec
        let store2 = try SQLiteStore(path: dir + "/s2.sqlite")
        let priv2 = try SyncEngine.loadOrCreateIdentity(store: store2)
        let engine2 = try SyncEngine(store: store2, identityPriv: priv2)
        XCTAssertNotEqual(engine2.identityPubHex, engine.identityPubHex)
        try engine2.importIdentity(engine.nsec)
        XCTAssertEqual(engine2.identityPubHex, engine.identityPubHex)
        XCTAssertEqual(engine2.nsec, engine.nsec)
        // persisted
        let priv3 = try SyncEngine.loadOrCreateIdentity(store: store2)
        XCTAssertEqual(Hex.encode(priv3), Hex.encode(priv))
        XCTAssertThrowsError(try engine2.importIdentity("not-a-key"))
        XCTAssertEqual(try SyncEngine.parseIdentity(engine.nsec), priv)
        XCTAssertThrowsError(try SyncEngine.parseIdentity("not-a-key"))
    }

    func testSyncDetailsIdentifyUnreachableRelayAndPersistAcrossReopen() async throws {
        let dir = try tmpDir("sync-details")
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(dir, identity: identity)
        try a.setRelays(["wss://good.example", "wss://bad.example"])
        _ = try a.createNote(title: "Pending Note", body: "hello", tags: ["t"])
        XCTAssertEqual(try a.store.outboxPendingCount(), 1)

        let transport = FakeRelayTransport(failing: ["wss://bad.example"])
        let summary = await a.sync(client: transport)

        XCTAssertEqual(summary.published, 2)
        XCTAssertEqual(summary.pendingRemaining, 0)
        XCTAssertEqual(summary.reachableRelayCount, 1)
        XCTAssertFalse(summary.allRelaysFailed)
        XCTAssertEqual(summary.relays.map { $0.relay }, ["wss://good.example", "wss://bad.example"])

        let good = summary.relays[0]
        XCTAssertTrue(good.reachable)
        XCTAssertFalse(good.hasFailures)
        XCTAssertEqual(good.publishAttempts, 2)
        XCTAssertEqual(good.publishSuccesses, 2)
        XCTAssertTrue(good.fetchOk)

        let bad = summary.relays[1]
        XCTAssertFalse(bad.reachable)
        XCTAssertTrue(bad.hasFailures)
        XCTAssertEqual(bad.publishAttempts, 2)
        XCTAssertEqual(bad.publishSuccesses, 0)
        XCTAssertFalse(bad.publishErrors.isEmpty)
        XCTAssertTrue(bad.publishErrors[0].contains("unreachable"))
        XCTAssertNotNil(bad.fetchError)
        XCTAssertFalse(bad.fetchOk)
        XCTAssertTrue(transport.published("wss://bad.example").isEmpty)
        let goodWraps = transport.published("wss://good.example").filter { NostrEvent.parse(json: $0)?.kind == 1059 }
        XCTAssertEqual(goodWraps.count, 2) // note wrap + own mc3 client-state record
        let goodLists = transport.published("wss://good.example").filter { NostrEvent.parse(json: $0)?.kind == 10002 }
        XCTAssertEqual(goodLists.count, 1)

        // A fresh engine over the same SQLite file (app relaunch) reports the identical status.
        let reopened = try makeEngine(dir, identity: identity)
        let persisted = reopened.loadLastSync()
        XCTAssertEqual(persisted, summary)
        XCTAssertEqual(persisted?.relays[1].relay, "wss://bad.example")
        XCTAssertEqual(persisted?.relays[1].reachable, false)
        XCTAssertEqual(persisted?.relays[1].hasFailures, true)
        XCTAssertEqual(persisted?.relays[1].publishErrors, bad.publishErrors)
        XCTAssertEqual(persisted?.relays[1].fetchError, bad.fetchError)
        XCTAssertEqual(persisted?.finishedAt, summary.finishedAt)
    }

    func testRetryRepublishesUnchangedPendingWraps() async throws {
        let dir = try tmpDir("sync-retry")
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(dir, identity: identity)
        try a.setRelays(["wss://good.example", "wss://bad.example"])
        _ = try a.createNote(title: "Offline Note", body: "queued while offline", tags: [])
        let pendingBefore = try a.store.pendingOutbox()
        XCTAssertEqual(pendingBefore.count, 1)
        let wrapJson = pendingBefore[0].wrapJson
        let wrapId = pendingBefore[0].wrapEventId

        // All relays unreachable: the wrap stays pending and every relay is flagged failed.
        let transport = FakeRelayTransport(failing: ["wss://good.example", "wss://bad.example"])
        let first = await a.sync(client: transport)
        XCTAssertEqual(first.published, 0)
        XCTAssertEqual(first.pendingRemaining, 1)
        XCTAssertTrue(first.allRelaysFailed)
        XCTAssertEqual(first.reachableRelayCount, 0)
        XCTAssertTrue(first.relays.allSatisfy { !$0.reachable && $0.hasFailures })
        XCTAssertEqual(try a.store.pendingOutbox().map { $0.wrapJson }, [wrapJson])
        XCTAssertEqual(try a.store.outboxPendingCount(), 1)

        // Retry once one relay is reachable: the identical signed wrap is republished and the
        // still-unreachable relay is identified in the details.
        transport.setFailing(["wss://bad.example"])
        let retry = await a.sync(client: transport)
        XCTAssertEqual(retry.published, 2)
        XCTAssertEqual(retry.pendingRemaining, 0)
        XCTAssertEqual(retry.reachableRelayCount, 1)
        XCTAssertFalse(retry.allRelaysFailed)
        let goodWraps = transport.published("wss://good.example").filter { NostrEvent.parse(json: $0)?.kind == 1059 }
        XCTAssertEqual(goodWraps.count, 2)
        XCTAssertTrue(goodWraps.contains(wrapJson))
        XCTAssertTrue(transport.published("wss://bad.example").isEmpty)
        XCTAssertEqual(NostrEvent.parse(json: goodWraps.first { $0 == wrapJson }!)?.id, wrapId)
        let goodLists = transport.published("wss://good.example").filter { NostrEvent.parse(json: $0)?.kind == 10002 }
        XCTAssertEqual(goodLists.count, 1)
        XCTAssertEqual(retry.relays.first { $0.relay == "wss://bad.example" }?.reachable, false)
        XCTAssertEqual(retry.relays.first { $0.relay == "wss://bad.example" }?.hasFailures, true)
        XCTAssertEqual(try a.store.outboxPendingCount(), 0)

        // The retry summary persists across reopen.
        XCTAssertEqual(a.loadLastSync(), retry)
        let reopened = try makeEngine(dir, identity: identity)
        XCTAssertEqual(reopened.loadLastSync(), retry)
        XCTAssertEqual(reopened.loadLastSync()?.relays.first { $0.relay == "wss://bad.example" }?.hasFailures, true)

        // A following sync has nothing pending, so no new publishes are sent.
        let clean = await a.sync(client: transport)
        XCTAssertEqual(clean.published, 0)
        XCTAssertEqual(clean.relays.first { $0.relay == "wss://good.example" }?.publishAttempts, 0)
        let allGood = transport.published("wss://good.example")
        XCTAssertEqual(allGood.filter { NostrEvent.parse(json: $0)?.kind == 1059 }.count, 2)
        XCTAssertEqual(allGood.filter { NostrEvent.parse(json: $0)?.kind == 10002 }.count, 1)
    }

    func testLoadLastSyncHandlesMissingAndCorruptData() throws {
        let dir = try tmpDir("sync-corrupt")
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(dir, identity: identity)
        XCTAssertNil(a.loadLastSync())
        try a.store.setSetting(SyncEngine.lastSyncSettingKey, "{not json")
        XCTAssertNil(a.loadLastSync())
        try a.store.setSetting(SyncEngine.lastSyncSettingKey, "{\"startedAt\":1,\"finishedAt\":2,\"relays\":\"oops\"}")
        XCTAssertNil(a.loadLastSync())
    }


    // MARK: mc2 sidecar tests

    private func customWrap(identityPriv: [UInt8], identityPubHex: String, tags: [[String]], content: String, createdAt: Int64 = 1_766_700_000) throws -> NostrEvent {
        let (_, rumorJson) = GiftWrap.makeUnsignedRumor(pubkeyHex: identityPubHex, createdAt: createdAt, tags: tags, content: content)
        let seal = try GiftWrap.makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: createdAt - 100, nonce: Hex.randomBytes(32))
        var wrapPriv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(wrapPriv) { wrapPriv = Hex.randomBytes(32) }
        return try GiftWrap.makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: createdAt - 200, nonce: Hex.randomBytes(32))
    }

    func testSidecarPublishGateNormalizationAndDisplay() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-gate"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let note = try a.createNote(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        _ = await a.sync(client: transport)
        XCTAssertFalse(a.metaSharingEnabled)
        XCTAssertEqual(try a.store.displaySidecar(noteId: note.id), nil)
        XCTAssertThrowsError(try a.publishSidecar(noteId: note.id, summary: "x", keywords: ["k"], model: "m"))
        XCTAssertEqual(try a.store.sidecarCount(), 0)

        try a.setMetaSharing(true)
        XCTAssertTrue(a.metaSharingEnabled)
        let longSummary = "  " + String(repeating: "é", count: 600) + "  "
        let rawKeywords = [" todo ", "todo", "", "   ", "milk", "line\nbreak", String(repeating: "k", count: 60)] + (0..<20).map { "extra\($0)" }
        let s = try a.publishSidecar(noteId: note.id, summary: longSummary, keywords: rawKeywords, model: "  test-model#1  ")
        XCTAssertEqual(s.model, "test-model#1")
        XCTAssertLessThanOrEqual(s.summary.utf8.count, 1024)
        XCTAssertFalse(s.summary.isEmpty)
        XCTAssertEqual(s.contentHash, Sidecar.contentHash(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"]))
        XCTAssertEqual(s.id, note.id)
        XCTAssertEqual(s.device, a.deviceId)
        XCTAssertEqual(s.keywords.count, 12)
        XCTAssertEqual(Array(s.keywords.prefix(5)), ["todo", "milk", "linebreak", String(repeating: "k", count: 48), "extra0"])
        XCTAssertTrue(Sidecar.isValidKeyword(s.keywords[3]))
        XCTAssertEqual(try a.store.sidecarCount(), 1)
        XCTAssertEqual(try a.store.outboxPendingCount(), 1)
        let entry = try XCTUnwrap(try a.store.pendingOutbox().first { $0.opId == s.opId })
        XCTAssertEqual(entry.noteId, note.id)
        XCTAssertEqual(try a.store.displaySidecar(noteId: note.id), s)
        XCTAssertEqual(try a.store.opCount(), 1)
        XCTAssertEqual(try a.store.getNote(note.id)!.title, "Groceries")

        let s2 = try a.publishSidecar(noteId: note.id, summary: "Second summary", keywords: ["k"], model: "m2")
        XCTAssertGreaterThan(s2.generatedAt, s.generatedAt)
        XCTAssertEqual(try a.store.displaySidecar(noteId: note.id), s2)
        XCTAssertEqual(try a.store.allSidecars(noteId: note.id).count, 2)
        XCTAssertNil(try a.store.displaySidecar(noteId: "00000000-0000-4000-8000-000000000000"))
        XCTAssertThrowsError(try a.publishSidecar(noteId: note.id, summary: " \n\t ", keywords: [], model: "m"))
    }

    func testSidecarIngestMergeStaleDeleteAndRestore() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-merge-a"), identity: identity)
        let b = try makeEngine(try tmpDir("mc2-merge-b"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        try b.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n = try a.createNote(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        let createWrap = try a.store.pendingOutbox()[0].wrapJson
        _ = await a.sync(client: transport)
        _ = await b.sync(client: transport)
        XCTAssertEqual(try b.store.getNote(n.id)?.title, "Groceries")
        try a.setMetaSharing(true); try b.setMetaSharing(true)

        a.now = { 1_766_700_050_000 }
        b.now = { 1_766_700_050_000 }
        let sa = try a.publishSidecar(noteId: n.id, summary: "From A", keywords: ["a"], model: "model-a")
        let sb = try b.publishSidecar(noteId: n.id, summary: "From B", keywords: ["b"], model: "model-b")
        XCTAssertEqual(sa.generatedAt, sb.generatedAt)
        let wrapA = try XCTUnwrap(try a.store.pendingOutbox().first { $0.opId == sa.opId }).wrapJson
        let wrapB = try XCTUnwrap(try b.store.pendingOutbox().first { $0.opId == sb.opId }).wrapJson
        guard case .appliedMeta(let metaNoteId, let metaOpId) = b.ingest(wrapJson: wrapA) else { return XCTFail("expected appliedMeta") }
        XCTAssertEqual(metaNoteId, n.id)
        XCTAssertEqual(metaOpId, sa.opId)
        guard case .appliedMeta = a.ingest(wrapJson: wrapB) else { return XCTFail("expected appliedMeta") }
        let expectedWinner = Sidecar.compare(sa, sb) >= 0 ? sa : sb
        XCTAssertEqual(try a.store.displaySidecar(noteId: n.id), expectedWinner)
        XCTAssertEqual(try b.store.displaySidecar(noteId: n.id), expectedWinner)
        XCTAssertEqual(b.ingest(wrapJson: wrapA), .duplicate)
        XCTAssertEqual(try b.store.sidecarCount(), 2)
        XCTAssertEqual(try b.store.opCount(), 1)
        XCTAssertEqual(try b.store.getNote(n.id)!.title, "Groceries")

        b.now = { 1_766_700_060_000 }
        let edited = try b.updateNote(id: n.id, title: "Groceries v2", body: "new body", tags: ["todo"])
        XCTAssertNil(try b.store.displaySidecar(noteId: n.id))
        let editWrap = try XCTUnwrap(try b.store.pendingOutbox().first { $0.opId == edited.winOpId }).wrapJson
        guard case .applied = a.ingest(wrapJson: editWrap) else { return XCTFail("edit ingest") }
        XCTAssertNil(try a.store.displaySidecar(noteId: n.id))
        XCTAssertEqual(try a.store.sidecarCount(), 2)

        let c = try makeEngine(try tmpDir("mc2-merge-c"), identity: identity)
        guard case .applied = c.ingest(wrapJson: createWrap) else { return XCTFail("create c") }
        guard case .applied = c.ingest(wrapJson: editWrap) else { return XCTFail("edit c") }
        guard case .appliedMeta = c.ingest(wrapJson: wrapA) else { return XCTFail("stale sidecar stored") }
        XCTAssertNil(try c.store.displaySidecar(noteId: n.id))
        c.now = { 1_766_700_070_000 }
        _ = try c.updateNote(id: n.id, title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        XCTAssertEqual(try c.store.displaySidecar(noteId: n.id), sa)

        c.now = { 1_766_700_080_000 }
        XCTAssertTrue(try c.deleteNote(id: n.id))
        XCTAssertNil(try c.store.displaySidecar(noteId: n.id))
        XCTAssertEqual(try c.store.sidecarCount(), 1)
        let revived = MarkdownCityCore.Operation(op: "put", id: n.id, title: "Groceries", body: "# List\n\n- milk", tags: ["todo"], createdAt: 1_766_700_000_000, updatedAt: 1_766_700_090_000, device: c.deviceId, opId: Operation.randomOpId())
        _ = try c.store.applyOperation(revived, rumorId: Operation.randomOpId())
        XCTAssertEqual(try c.store.displaySidecar(noteId: n.id), sa)
    }

    func testSidecarSyncPublishesFetchesAndCountsMetadata() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-sync-a"), identity: identity)
        let b = try makeEngine(try tmpDir("mc2-sync-b"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        try b.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n = try a.createNote(title: "Groceries", body: "milk", tags: ["todo"])
        let initial = await a.sync(client: transport)
        XCTAssertEqual(initial.published, 2)
        try a.setMetaSharing(true)
        let s = try a.publishSidecar(noteId: n.id, summary: "Sync summary", keywords: ["milk"], model: "test#1")
        XCTAssertEqual(try a.store.outboxPendingCount(), 1)
        let sumA = await a.sync(client: transport)
        XCTAssertEqual(sumA.published, 1)
        let sumB = await b.sync(client: transport)
        XCTAssertEqual(sumB.appliedOps, 1)
        XCTAssertEqual(sumB.appliedMeta, 1)
        XCTAssertEqual(sumB.appliedClientStates, 1)
        XCTAssertEqual(sumB.published, 1)
        XCTAssertEqual(try b.store.getNote(n.id)!.title, "Groceries")
        XCTAssertEqual(try b.store.displaySidecar(noteId: n.id), s)
        XCTAssertEqual(b.loadLastSync(), sumB)
        XCTAssertEqual(b.loadLastSync()?.appliedMeta, 1)
        let sumB2 = await b.sync(client: transport)
        XCTAssertEqual(sumB2.appliedOps, 0)
        XCTAssertEqual(sumB2.appliedMeta, 0)
        XCTAssertEqual(sumB2.appliedClientStates, 0)
        XCTAssertEqual(sumB2.published, 0)
        XCTAssertEqual(sumB2.duplicates, 4)
    }

    func testUnsupportedVersionDeferredAndRescanRepairsPoisonedSidecar() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-compat-a"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n = try a.createNote(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        let createWrapJson = try a.store.pendingOutbox()[0].wrapJson
        _ = await a.sync(client: transport)
        try a.setMetaSharing(true)
        let s = try a.publishSidecar(noteId: n.id, summary: "Compat summary", keywords: ["compat"], model: "test#1")
        let sidecarWrapJson = try XCTUnwrap(try a.store.pendingOutbox().first { $0.opId == s.opId }).wrapJson
        let sidecarWrap = NostrEvent.parse(json: sidecarWrapJson)!
        let sidecarWrapId = sidecarWrap.id!

        let b = try makeEngine(try tmpDir("mc2-compat-b"), identity: identity)
        let future = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "meta:" + n.id], ["v", "mc9"]], content: "{}")
        guard case .unsupported(let version) = b.ingest(wrap: future) else { return XCTFail("expected unsupported") }
        XCTAssertEqual(version, "mc9")
        XCTAssertFalse(try b.store.isProcessed(future.id!))
        XCTAssertEqual(try b.listNotes().count, 0)
        XCTAssertEqual(try b.store.sidecarCount(), 0)
        let noVersion = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "meta:" + n.id]], content: "{}")
        guard case .unsupported(let nilVersion) = b.ingest(wrap: noVersion) else { return XCTFail("expected unsupported missing version") }
        XCTAssertNil(nilVersion)
        XCTAssertFalse(try b.store.isProcessed(noVersion.id!))
        let wrongD = try customWrap(identityPriv: identity, identityPubHex: a.identityPubHex, tags: [["d", "note:" + n.id], ["v", "mc2"]], content: sidecarJsonFor(noteId: n.id, summary: "Bad tag"))
        guard case .invalid = b.ingest(wrap: wrongD) else { return XCTFail("expected invalid wrong d-tag") }
        XCTAssertTrue(try b.store.isProcessed(wrongD.id!))
        XCTAssertEqual(try b.store.sidecarCount(), 0)

        let dir = try tmpDir("mc2-rescan-migration")
        let store = try SQLiteStore(path: dir + "/store.sqlite")
        try store.setSetting("identity_nsec", Hex.encode(identity))
        let priv = try SyncEngine.loadOrCreateIdentity(store: store)
        try store.markProcessed(sidecarWrapId, at: 1)
        XCTAssertTrue(try store.isProcessed(sidecarWrapId))
        let migrated = try SyncEngine(store: store, identityPriv: priv)
        XCTAssertFalse(try store.isProcessed(sidecarWrapId))
        XCTAssertEqual(try store.getSetting(SyncEngine.rescanSettingKey), "1")
        guard case .applied = migrated.ingest(wrapJson: createWrapJson) else { return XCTFail("note ingest after migration") }
        guard case .appliedMeta = migrated.ingest(wrapJson: sidecarWrapJson) else { return XCTFail("sidecar ingest after migration") }
        XCTAssertEqual(try store.displaySidecar(noteId: n.id)?.summary, "Compat summary")

        let d = try makeEngine(try tmpDir("mc2-rescan-manual"), identity: identity)
        let createOutcome = d.ingest(wrapJson: createWrapJson)
        guard case .applied(let appliedId, let appliedOp, let resurrected) = createOutcome else { return XCTFail("create d") }
        XCTAssertEqual(appliedId, n.id)
        XCTAssertEqual(appliedOp, "put")
        XCTAssertFalse(resurrected)
        try d.store.markProcessed(sidecarWrapId, at: 1)
        try d.rescanHistory()
        XCTAssertFalse(try d.store.isProcessed(sidecarWrapId))
        XCTAssertEqual(d.ingest(wrapJson: createWrapJson), .duplicate)
        XCTAssertEqual(try d.store.getNote(n.id)!.title, "Groceries")
        guard case .appliedMeta = d.ingest(wrapJson: sidecarWrapJson) else { return XCTFail("sidecar ingest after manual rescan") }
        XCTAssertEqual(try d.store.displaySidecar(noteId: n.id)?.summary, "Compat summary")
    }

    func testRescanSyncLeavesNotesIdenticalWithoutResurrection() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-rescan-sync-a"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let n = try a.createNote(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        let createWrap = try a.store.pendingOutbox()[0].wrapJson
        _ = await a.sync(client: transport)
        try a.setMetaSharing(true)
        let s = try a.publishSidecar(noteId: n.id, summary: "Rescan summary", keywords: ["rescan"], model: "test#1")
        let sidecarWrap = try XCTUnwrap(try a.store.pendingOutbox().first { $0.opId == s.opId }).wrapJson
        let sidecarWrapId = NostrEvent.parse(json: sidecarWrap)!.id!
        _ = try await transport.publish(eventJson: sidecarWrap, to: "wss://relay.example")

        let b = try makeEngine(try tmpDir("mc2-rescan-sync-b"), identity: identity)
        try b.setRelays(["wss://relay.example"])
        guard case .applied = b.ingest(wrapJson: createWrap) else { return XCTFail("create ingest") }
        try b.store.markProcessed(sidecarWrapId, at: 1)
        XCTAssertTrue(try b.store.isProcessed(sidecarWrapId))
        let beforeNote = try XCTUnwrap(try b.store.getNote(n.id))

        try b.rescanHistory()
        let summary = await b.sync(client: transport)
        XCTAssertEqual(summary.appliedOps, 0)
        XCTAssertEqual(summary.appliedMeta, 1)
        XCTAssertTrue(summary.resurrectedTitles.isEmpty)
        XCTAssertEqual(summary.invalid, 0)
        XCTAssertEqual(try b.store.getNote(n.id), beforeNote)
        XCTAssertEqual(try b.store.displaySidecar(noteId: n.id)?.summary, "Rescan summary")
        XCTAssertEqual(try b.store.opCount(), 1)
    }

    private func sidecarJsonFor(noteId: String, summary: String) -> String {
        let hash = Sidecar.contentHash(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])
        return Sidecar(id: noteId, contentHash: hash, summary: summary, keywords: ["x"], model: "m#1", generatedAt: 1_766_700_000_000, device: "11111111-2222-4333-8444-555555555555", opId: "aabbccddeeff00112233445566778899").toJSONString()
    }

    func testSidecarNoPlaintextLeakAndIsAdvisory() async throws {
        let identity = SyncEngine.newIdentity()
        let a = try makeEngine(try tmpDir("mc2-leak"), identity: identity)
        try a.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()
        let secretTitle = "TITLE-LEAK-CANARY-mc2"
        let n = try a.createNote(title: secretTitle, body: "body", tags: ["usertag"])
        _ = await a.sync(client: transport)
        try a.setMetaSharing(true)
        let summaryCanary = "SUMMARY-CANARY-77a1"
        let keywordCanary = "KEYWORD-CANARY-88b2"
        let modelCanary = "MODEL-CANARY-99c3"
        let s = try a.publishSidecar(noteId: n.id, summary: "\(summaryCanary) note summary", keywords: [keywordCanary], model: modelCanary)
        let entry = try XCTUnwrap(try a.store.pendingOutbox().first { $0.opId == s.opId })
        let raw = entry.wrapJson
        for canary in [summaryCanary, keywordCanary, modelCanary, secretTitle, n.id, "meta:" + n.id, "\"mc2\"", "\"meta\"", "summary", "keywords"] {
            XCTAssertFalse(raw.contains(canary), "leaked canary '\(canary)' in sidecar wrap: \(raw)")
        }
        let dict = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        XCTAssertEqual(Set(dict.keys), Set(["kind", "pubkey", "created_at", "tags", "content", "id", "sig"]))
        XCTAssertEqual(dict["kind"] as? Int, 1059)
        XCTAssertEqual(dict["tags"] as? [[String]], [["p", a.identityPubHex]])
        let ev = NostrEvent.parse(json: raw)!
        XCTAssertTrue(ev.verify())
        let opened = try GiftWrap.open(wrap: ev, identityPriv: identity)
        guard case .sidecar(let openedSidecar, _) = opened else { return XCTFail("expected sidecar") }
        XCTAssertEqual(openedSidecar, s)
        XCTAssertEqual(try a.store.opCount(), 1)
        let stored = try a.store.getNote(n.id)!
        XCTAssertEqual(stored.title, secretTitle)
        XCTAssertEqual(stored.tags, ["usertag"])
        XCTAssertEqual(try a.store.displaySidecar(noteId: n.id), s)
    }
}

/// Deterministic in-memory relay transport for sync tests.
final class FakeRelayTransport: RelayTransport {
    private let lock = NSLock()
    private var failing: Set<String>
    private var fetchFailing: Set<String>
    private var publishFailing: Set<String>
    private var publishedByRelay: [String: [String]] = [:]
    private var eventsByRelay: [String: [String]] = [:]

    init(failing: Set<String> = [], fetchFailing: Set<String> = [], publishFailing: Set<String> = []) {
        self.failing = failing
        self.fetchFailing = fetchFailing
        self.publishFailing = publishFailing
    }

    func setFailing(_ relays: Set<String>) {
        lock.lock()
        failing = relays
        lock.unlock()
    }

    func setFetchFailing(_ relays: Set<String>) {
        lock.lock()
        fetchFailing = relays
        lock.unlock()
    }

    func setPublishFailing(_ relays: Set<String>) {
        lock.lock()
        publishFailing = relays
        lock.unlock()
    }

    func publish(eventJson: String, to relayUrl: String) async throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if failing.contains(relayUrl) || publishFailing.contains(relayUrl) { throw RelayFailure("connect failed: host unreachable") }
        publishedByRelay[relayUrl, default: []].append(eventJson)
        eventsByRelay[relayUrl, default: []].append(eventJson)
        return NostrEvent.parse(json: eventJson)?.id ?? "ok"
    }

    func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if failing.contains(relayUrl) || fetchFailing.contains(relayUrl) { throw RelayFailure("timeout after 20s") }
        let all = eventsByRelay[relayUrl] ?? []
        if let data = filterJson.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rawKinds = obj["kinds"] as? [Any] {
            let wanted = Set(rawKinds.compactMap { ($0 as? NSNumber)?.intValue })
            return all.filter { raw in
                guard let ev = NostrEvent.parse(json: raw) else { return false }
                return wanted.contains(ev.kind)
            }
        }
        return all
    }

    func published(_ relayUrl: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return publishedByRelay[relayUrl] ?? []
    }
}
