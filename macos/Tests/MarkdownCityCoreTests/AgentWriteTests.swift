import XCTest
import MarkdownCityCore

final class AgentWriteTests: XCTestCase {
    let agentA = "8b0f2c1e-4a5b-4c6d-8e7f-9a0b1c2d3e4f"
    let agentB = "9c1e3d2f-5b6c-4d7e-9f80-0b1c2d3e4f5a"

    private func tmpDir(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "/mc-agent-tests-" + name + "-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeEngine(_ name: String, identity: [UInt8], now: @escaping () -> Int64 = { 1_766_700_000_000 }) throws -> SyncEngine {
        let store = try SQLiteStore(path: try tmpDir(name) + "/store.sqlite")
        return try SyncEngine(store: store, identityPriv: identity, now: now)
    }

    private func assertWriteError(
        _ expr: @autoclosure () throws -> Any,
        code: String,
        detailsContains: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expr(), file: file, line: line) { error in
            guard let e = error as? AgentWriteError else {
                XCTFail("expected AgentWriteError, got \(error)", file: file, line: line)
                return
            }
            XCTAssertEqual(e.code, code, "message: \(e.message)", file: file, line: line)
            if let needle = detailsContains {
                XCTAssertTrue((e.detailsJSON ?? "").contains(needle), "details: \(e.detailsJSON ?? "nil")", file: file, line: line)
            }
        }
    }

    func testCreateUsesAgentDeviceAndQueuesRosterRecord() throws {
        let identity = SyncEngine.newIdentity()
        let engine = try makeEngine("create", identity: identity)
        let hostDevice = engine.deviceId
        let content = AgentContent(title: "Groceries", body: "# List\n\n- milk", tags: ["todo"])

        let res = try engine.agentWrite(
            action: .create, agentDeviceId: agentA, agentName: "mcode",
            noteId: nil, expectedOpId: nil, sourceOpId: nil, content: content
        )
        XCTAssertEqual(res.opKind, "put")
        XCTAssertNil(res.previousRevision)
        XCTAssertFalse(res.deleted)
        XCTAssertTrue(res.agentRecordQueued)
        XCTAssertEqual(res.createdAt, res.updatedAt)
        XCTAssertEqual(res.note?.winOpId, res.opId)
        XCTAssertEqual(res.note?.title, "Groceries")
        XCTAssertEqual(res.note?.tags, ["todo"])

        let projection = try XCTUnwrap(try engine.store.getNote(res.noteId))
        XCTAssertEqual(projection.winDevice, agentA)
        XCTAssertEqual(projection.winOpId, res.opId)
        XCTAssertEqual(projection.createdAt, res.createdAt)

        // Host device id remains unchanged and host writes stay attributed to host.
        XCTAssertEqual(try engine.store.getSetting("device_id"), hostDevice)
        let hostNote = try engine.createNote(title: "Host note", body: "hi", tags: [])
        XCTAssertEqual(try engine.store.getNote(hostNote.id)?.winDevice, hostDevice)

        // Agent roster record.
        let state = try XCTUnwrap(try engine.store.clientState(forDevice: agentA))
        let caps = ["agent", "agent-name-mcode", "agent-write-1", "client-state-1", "mc1", "mc2"]
        XCTAssertEqual(state.device, agentA)
        XCTAssertEqual(state.platform, "macos")
        XCTAssertEqual(state.build, BuildInfo.current)
        XCTAssertEqual(state.capabilities, caps)
        XCTAssertEqual(state.seq, 1)
        XCTAssertEqual(state.updatedAt, state.lastSyncedAt)
        XCTAssertEqual(try ClientState.parse(json: state.toJSONString()), state)
        XCTAssertEqual(try engine.store.getSetting(SyncEngine.clientStateSeqKey(for: agentA)), "1")
        XCTAssertNil(try engine.store.getSetting(SyncEngine.clientStateSeqKey(for: hostDevice)))

        // Outbox holds both the operation wrap and the agent roster wrap, both decryptable.
        let pending = try engine.store.pendingOutbox()
        XCTAssertEqual(pending.count, 3) // op + roster, then host note op
        let opEntry = try XCTUnwrap(pending.first(where: { $0.noteId == res.noteId && $0.opId == res.opId }))
        let opWrap = try XCTUnwrap(NostrEvent.parse(json: opEntry.wrapJson))
        guard case .operation(let op, _) = try GiftWrap.open(wrap: opWrap, identityPriv: identity) else {
            XCTFail("expected operation wrap")
            return
        }
        XCTAssertEqual(op.device, agentA)
        XCTAssertEqual(op.id, res.noteId)
        XCTAssertEqual(op.opId, res.opId)
        XCTAssertEqual(op.toJSONString(), try Operation.parse(json: op.toJSONString()).toJSONString())

        let rosterEntry = try XCTUnwrap(pending.first(where: { $0.noteId == "client:" + agentA && $0.opId == "client-state-1" }))
        let rosterWrap = try XCTUnwrap(NostrEvent.parse(json: rosterEntry.wrapJson))
        guard case .clientState(let unlocked, _) = try GiftWrap.open(wrap: rosterWrap, identityPriv: identity) else {
            XCTFail("expected client state wrap")
            return
        }
        XCTAssertEqual(unlocked.device, agentA)
        XCTAssertEqual(unlocked.capabilities, caps)
        XCTAssertEqual(unlocked.seq, 1)
        XCTAssertEqual(try ClientState.parse(json: unlocked.toJSONString()), unlocked)
    }

    func testEnsureAgentStateIdempotentAndForceIncrementsPerDeviceSeq() throws {
        var clock: Int64 = 1_766_700_000_000
        let identity = SyncEngine.newIdentity()
        let engine = try makeEngine("ensure", identity: identity, now: { clock })
        clock = 1_766_700_005_000

        let first = try engine.ensureAgentState(agentDeviceId: agentA, agentName: "mcode")
        XCTAssertEqual(first.seq, 1)
        XCTAssertTrue(first.queued)
        let outboxAfterFirst = try engine.store.pendingOutbox().count
        XCTAssertEqual(outboxAfterFirst, 1)

        let second = try engine.ensureAgentState(agentDeviceId: agentA, agentName: "mcode")
        XCTAssertEqual(second.seq, 1)
        XCTAssertFalse(second.queued)
        XCTAssertEqual(try engine.store.pendingOutbox().count, outboxAfterFirst)

        clock = 1_766_700_009_000
        let forced = try engine.ensureAgentState(agentDeviceId: agentA, agentName: "mcode", force: true)
        XCTAssertEqual(forced.seq, 2)
        XCTAssertTrue(forced.queued)
        XCTAssertEqual(try engine.store.pendingOutbox().count, outboxAfterFirst + 1)
        let record = try XCTUnwrap(try engine.store.clientState(forDevice: agentA))
        XCTAssertEqual(record.seq, 2)
        XCTAssertEqual(record.updatedAt, 1_766_700_009_000)
        XCTAssertEqual(try engine.store.getSetting(SyncEngine.clientStateSeqKey(for: agentA)), "2")

        // A second agent gets its own independent sequence.
        let other = try engine.ensureAgentState(agentDeviceId: agentB, agentName: "claude-code")
        XCTAssertEqual(other.seq, 1)
        XCTAssertEqual(try engine.store.getSetting(SyncEngine.clientStateSeqKey(for: agentB)), "1")
        XCTAssertEqual(try engine.store.getSetting(SyncEngine.clientStateSeqKey(for: agentA)), "2")
    }

    func testLegacyClientStateSeqMigratesToHostKey() throws {
        let identity = SyncEngine.newIdentity()
        let dir = try tmpDir("migrate")
        let store = try SQLiteStore(path: dir + "/store.sqlite")
        try store.setSetting("device_id", agentB) // reuse a valid uuid as host id for this test
        try store.setSetting(SyncEngine.legacyClientStateSeqKey, "7")
        let engine = try SyncEngine(store: store, identityPriv: identity)
        XCTAssertEqual(engine.deviceId, agentB)
        let hostKey = SyncEngine.clientStateSeqKey(for: agentB)
        XCTAssertEqual(try store.getSetting(hostKey), "7")

        let res = try engine.ensureAgentState(agentDeviceId: agentA, agentName: "mcode")
        XCTAssertEqual(res.seq, 1)
        XCTAssertEqual(try store.getSetting(hostKey), "7")
        XCTAssertEqual(try store.getSetting(SyncEngine.clientStateSeqKey(for: agentA)), "1")

        // Re-opening does not overwrite an existing host key.
        let reopened = try SyncEngine(store: store, identityPriv: identity)
        XCTAssertEqual(reopened.deviceId, agentB)
        XCTAssertEqual(try store.getSetting(hostKey), "7")
    }

    func testInvalidAgentIdentityAndContentLimits() throws {
        let identity = SyncEngine.newIdentity()
        let engine = try makeEngine("invalid", identity: identity)
        let content = AgentContent(title: "t", body: "b", tags: [])
        let hostId = engine.deviceId

        assertWriteError(
            try engine.agentWrite(action: .create, agentDeviceId: hostId, agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: content),
            code: "agent_invalid"
        )
        assertWriteError(
            try engine.agentWrite(action: .create, agentDeviceId: "not-a-uuid", agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: content),
            code: "agent_invalid"
        )
        assertWriteError(
            try engine.agentWrite(action: .create, agentDeviceId: agentA, agentName: "Bad Slug", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: content),
            code: "agent_invalid"
        )
        assertWriteError(
            try engine.agentWrite(action: .create, agentDeviceId: agentA, agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: AgentContent(title: String(repeating: "a", count: 4097), body: "", tags: [])),
            code: "invalid_arguments"
        )
        assertWriteError(
            try engine.agentWrite(action: .create, agentDeviceId: agentA, agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: AgentContent(title: "", body: "", tags: ["a", "a"])),
            code: "invalid_arguments"
        )
        assertWriteError(
            try engine.agentWrite(action: .delete, agentDeviceId: agentA, agentName: "mcode", noteId: agentB, expectedOpId: "0123456789abcdef", sourceOpId: nil, content: content),
            code: "invalid_arguments"
        )
        XCTAssertEqual(try engine.store.opCount(), 0)
        XCTAssertEqual(try engine.store.pendingOutbox().count, 0)
    }

    func testCASConflictUpdateAndAtomicRollback() throws {
        var clock: Int64 = 1_766_700_000_000
        let identity = SyncEngine.newIdentity()
        let engine = try makeEngine("cas", identity: identity, now: { clock })
        let created = try engine.agentWrite(
            action: .create, agentDeviceId: agentA, agentName: "mcode",
            noteId: nil, expectedOpId: nil, sourceOpId: nil,
            content: AgentContent(title: "Note", body: "v1", tags: [])
        )
        let beforeOps = try engine.store.opCount()
        let beforeOutbox = try engine.store.pendingOutbox().count

        // Stale expected revision -> conflict with details and no DB changes.
        assertWriteError(
            try engine.agentWrite(
                action: .update, agentDeviceId: agentA, agentName: "mcode",
                noteId: created.noteId, expectedOpId: "0000000000000000", sourceOpId: nil,
                content: AgentContent(title: "Note", body: "stale", tags: [])
            ),
            code: "conflict",
            detailsContains: "\"current_revision\":\"\(created.opId)\""
        )
        XCTAssertEqual(try engine.store.opCount(), beforeOps)
        XCTAssertEqual(try engine.store.pendingOutbox().count, beforeOutbox)
        XCTAssertEqual(try engine.store.getNote(created.noteId)?.body, "v1")

        clock = 1_766_700_005_000
        let updated = try engine.agentWrite(
            action: .update, agentDeviceId: agentA, agentName: "mcode",
            noteId: created.noteId, expectedOpId: created.opId, sourceOpId: nil,
            content: AgentContent(title: "Note", body: "v2", tags: ["edited"])
        )
        XCTAssertEqual(updated.previousRevision, created.opId)
        XCTAssertEqual(updated.createdAt, created.createdAt)
        XCTAssertGreaterThan(updated.updatedAt, created.updatedAt)
        XCTAssertFalse(updated.agentRecordQueued)
        XCTAssertEqual(try engine.store.getNote(created.noteId)?.body, "v2")
        XCTAssertEqual(try engine.store.getNote(created.noteId)?.winOpId, updated.opId)
        XCTAssertEqual(try engine.store.pendingOutbox().count, beforeOutbox + 1)

        // Using the old revision again also conflicts.
        assertWriteError(
            try engine.agentWrite(
                action: .update, agentDeviceId: agentA, agentName: "mcode",
                noteId: created.noteId, expectedOpId: created.opId, sourceOpId: nil,
                content: AgentContent(title: "Note", body: "v3", tags: [])
            ),
            code: "conflict",
            detailsContains: "\"current_revision\":\"\(updated.opId)\""
        )
        // Missing note.
        assertWriteError(
            try engine.agentWrite(
                action: .delete, agentDeviceId: agentA, agentName: "mcode",
                noteId: "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10", expectedOpId: updated.opId, sourceOpId: nil, content: nil
            ),
            code: "note_not_found"
        )
    }

    func testDeleteResurrectAndLocalConvergence() throws {
        var clock: Int64 = 1_766_700_000_000
        let identity = SyncEngine.newIdentity()
        let engine = try makeEngine("resurrect", identity: identity, now: { clock })
        let v1 = AgentContent(title: "Plan", body: "first", tags: ["x"])
        let created = try engine.agentWrite(action: .create, agentDeviceId: agentA, agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: v1)
        let firstOpId = created.opId
        clock = 1_766_700_002_000
        let v2 = AgentContent(title: "Plan v2", body: "second", tags: ["x", "y"])
        let updated = try engine.agentWrite(action: .update, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: firstOpId, sourceOpId: nil, content: v2)
        let secondOpId = updated.opId

        clock = 1_766_700_004_000
        let deleted = try engine.agentWrite(action: .delete, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: secondOpId, sourceOpId: nil, content: nil)
        XCTAssertEqual(deleted.opKind, "delete")
        XCTAssertTrue(deleted.deleted)
        XCTAssertNil(deleted.note)
        XCTAssertEqual(deleted.createdAt, created.createdAt)
        XCTAssertEqual(deleted.updatedAt, 1_766_700_004_000)
        let afterDelete = try XCTUnwrap(try engine.store.getNote(created.noteId))
        XCTAssertTrue(afterDelete.deleted)
        XCTAssertEqual(afterDelete.winOpId, deleted.opId)
        XCTAssertEqual(try engine.store.op(noteId: created.noteId, opId: firstOpId)?.body, "first")

        // Live target resurrect -> not_deleted.
        let live = try engine.agentWrite(action: .create, agentDeviceId: agentA, agentName: "mcode", noteId: nil, expectedOpId: nil, sourceOpId: nil, content: AgentContent(title: "Live", body: "x", tags: []))
        assertWriteError(
            try engine.agentWrite(action: .resurrect, agentDeviceId: agentA, agentName: "mcode", noteId: live.noteId, expectedOpId: live.opId, sourceOpId: live.opId, content: AgentContent(title: "Live", body: "x", tags: [])),
            code: "not_deleted"
        )
        // Wrong expected (put instead of delete op) -> conflict.
        assertWriteError(
            try engine.agentWrite(action: .resurrect, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: secondOpId, sourceOpId: firstOpId, content: v1),
            code: "conflict",
            detailsContains: "\"deleted\":true"
        )
        // Delete op is not a restorable put.
        assertWriteError(
            try engine.agentWrite(action: .resurrect, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: deleted.opId, sourceOpId: deleted.opId, content: v1),
            code: "version_not_found"
        )
        // Content hash mismatch against source put.
        assertWriteError(
            try engine.agentWrite(action: .resurrect, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: deleted.opId, sourceOpId: firstOpId, content: v2),
            code: "version_not_found"
        )

        clock = 1_766_700_010_000
        let resurrected = try engine.agentWrite(action: .resurrect, agentDeviceId: agentA, agentName: "mcode", noteId: created.noteId, expectedOpId: deleted.opId, sourceOpId: firstOpId, content: v1)
        XCTAssertEqual(resurrected.opKind, "put")
        XCTAssertFalse(resurrected.deleted)
        XCTAssertEqual(resurrected.previousRevision, deleted.opId)
        XCTAssertEqual(resurrected.createdAt, created.createdAt)
        XCTAssertGreaterThan(resurrected.updatedAt, deleted.updatedAt)
        let projection = try XCTUnwrap(resurrected.note)
        XCTAssertFalse(projection.deleted)
        XCTAssertEqual(projection.title, "Plan")
        XCTAssertEqual(projection.body, "first")
        XCTAssertEqual(projection.winDevice, agentA)
        XCTAssertEqual(projection.winOpId, resurrected.opId)

        // A second engine ingests every outbox wrap and converges with agent attribution.
        let other = try makeEngine("resurrect-peer", identity: identity, now: { 1_766_700_020_000 })
        let wraps = try engine.store.pendingOutbox()
        var appliedOps = 0
        var appliedStates = 0
        for entry in wraps {
            switch other.ingest(wrapJson: entry.wrapJson) {
            case .applied: appliedOps += 1
            case .appliedClientState: appliedStates += 1
            case .duplicate: break
            default: XCTFail("unexpected ingest outcome for \(entry.noteId)")
            }
        }
        XCTAssertEqual(appliedOps, 5) // create, update, delete, live create, resurrect
        XCTAssertGreaterThanOrEqual(appliedStates, 1)
        let peerNote = try XCTUnwrap(try other.store.getNote(created.noteId))
        XCTAssertEqual(peerNote.body, "first")
        XCTAssertFalse(peerNote.deleted)
        XCTAssertEqual(peerNote.winOpId, resurrected.opId)
        let peerState = try XCTUnwrap(try other.store.clientState(forDevice: agentA))
        XCTAssertEqual(peerState.capabilities, ["agent", "agent-name-mcode", "agent-write-1", "client-state-1", "mc1", "mc2"])
        let actor = ClientStateRules.resolveActor(deviceId: agentA, ownDeviceId: other.deviceId, records: try other.store.listClientStates())
        XCTAssertEqual(actor.deviceType, "agent")
        XCTAssertEqual(actor.deviceLabel, "mcode (agent)")
        XCTAssertEqual(actor.agentName, "mcode")
        XCTAssertEqual(actor.build, peerState.build)
    }

    func testGateExcludesAgentDevicesAndResolvesActors() throws {
        let now: Int64 = 1_766_700_000_000
        let host = "11111111-1111-4111-8111-111111111111"
        let human = "22222222-2222-4222-8222-222222222222"
        let unknown = "33333333-3333-4333-8333-333333333333"
        let build = ClientBuildInfo(versionName: "1.0.0", versionCode: 1, gitCommit: "0123456789abcdef0123456789abcdef01234567", buildType: "release")
        let key = OperationKey(ts: 1_766_700_000_000, rank: 0, device: host, opId: "0123456789abcdef")
        let frontier = ClientFrontier(ops: [host: FrontierEntry(count: 1, latestKey: key)])
        let hostState = ClientState(device: host, platform: "macos", build: build, capabilities: ClientState.currentCapabilities, seq: 1, updatedAt: now, lastSyncedAt: now, frontier: frontier)
        let humanState = ClientState(device: human, platform: "android", build: build, capabilities: ClientState.currentCapabilities, seq: 1, updatedAt: now, lastSyncedAt: now, frontier: frontier)
        // Agent record is stale, has no frontier, and deliberately lacks mc2; it still must not block.
        let agentCaps = ["agent", "agent-name-mcode", "agent-write-1", "client-state-1", "mc1"]
        let agentState = ClientState(device: agentA, platform: "macos", build: build, capabilities: agentCaps, seq: 1, updatedAt: now - ClientState.staleAfterMs - 1, lastSyncedAt: now - ClientState.staleAfterMs - 1, frontier: .empty)

        let gate = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: host, nowMs: now, freshSync: true,
            localFrontier: frontier, records: [hostState, humanState, agentState],
            authorDevices: [], forgotten: []
        )
        XCTAssertTrue(gate.allowed)
        XCTAssertTrue(gate.blockers.isEmpty)
        let agentEntry = try XCTUnwrap(gate.devices.first(where: { $0.deviceId == agentA }))
        XCTAssertTrue(agentEntry.isAgent)
        XCTAssertEqual(agentEntry.agentName, "mcode")
        XCTAssertEqual(agentEntry.label, "mcode (agent)")
        XCTAssertFalse(agentEntry.blocked)
        XCTAssertTrue(agentEntry.reasons.isEmpty)
        let humanEntry = try XCTUnwrap(gate.devices.first(where: { $0.deviceId == human }))
        XCTAssertFalse(humanEntry.isAgent)
        XCTAssertFalse(humanEntry.blocked)

        // Forgetting an agent removes its roster row from the gate; label resolution still works.
        let forgottenAgentGate = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: host, nowMs: now, freshSync: true,
            localFrontier: frontier, records: [hostState, humanState, agentState],
            authorDevices: [], forgotten: [agentA]
        )
        XCTAssertTrue(forgottenAgentGate.allowed)
        XCTAssertNil(forgottenAgentGate.devices.first(where: { $0.deviceId == agentA }))
        let forgottenRecords = [hostState, humanState, agentState]
        XCTAssertEqual(ClientStateRules.resolveActor(deviceId: agentA, ownDeviceId: host, records: forgottenRecords).deviceLabel, "mcode (agent)")

        // If a human device lacks a requirement it still blocks.
        let oldHuman = ClientState(device: human, platform: "android", build: build, capabilities: ["client-state-1", "mc1"], seq: 1, updatedAt: now, lastSyncedAt: now, frontier: frontier)
        let blockedGate = ClientStateRules.evaluate(
            featureId: "mc2", ownDeviceId: host, nowMs: now, freshSync: true,
            localFrontier: frontier, records: [hostState, oldHuman, agentState],
            authorDevices: [], forgotten: []
        )
        XCTAssertFalse(blockedGate.allowed)
        XCTAssertEqual(blockedGate.blockers.map { $0.deviceId }, [human])

        let records = [hostState, humanState, agentState]
        let selfActor = ClientStateRules.resolveActor(deviceId: host, ownDeviceId: host, records: records)
        XCTAssertEqual(selfActor.deviceType, "this-device")
        XCTAssertEqual(selfActor.deviceLabel, "This device")
        let humanActor = ClientStateRules.resolveActor(deviceId: human, ownDeviceId: host, records: records)
        XCTAssertEqual(humanActor.deviceType, "device")
        let agentActor = ClientStateRules.resolveActor(deviceId: agentA, ownDeviceId: host, records: records)
        XCTAssertEqual(agentActor.deviceType, "agent")
        XCTAssertEqual(agentActor.deviceLabel, "mcode (agent)")
        XCTAssertEqual(agentActor.agentName, "mcode")
        let unknownActor = ClientStateRules.resolveActor(deviceId: unknown, ownDeviceId: host, records: records)
        XCTAssertEqual(unknownActor.deviceType, "unknown")
        XCTAssertEqual(unknownActor.deviceLabel, String(unknown.prefix(8)))
        let fallbackAgent = ClientState(device: agentB, platform: "macos", build: build, capabilities: ["agent", "client-state-1", "mc1", "mc2"], seq: 1, updatedAt: now, lastSyncedAt: now, frontier: .empty)
        let fallbackActor = ClientStateRules.resolveActor(deviceId: agentB, ownDeviceId: host, records: records + [fallbackAgent])
        XCTAssertEqual(fallbackActor.deviceType, "agent")
        XCTAssertEqual(fallbackActor.deviceLabel, "agent (agent)")
    }

    /// End-to-end local relay flow: two agents write/delete/resurrect on one host; sync
    /// publishes outbox and peer ingests projections, history labels and an open gate.
    func testTwoAgentsSyncThroughRelayAndPeerResolvesHistory() async throws {
        var clock: Int64 = 1_766_700_000_000
        let identity = SyncEngine.newIdentity()
        let engineA = try makeEngine("e2e-a", identity: identity, now: { clock })
        let engineB = try makeEngine("e2e-b", identity: identity, now: { clock })
        try engineA.setRelays(["wss://relay.example"])
        try engineB.setRelays(["wss://relay.example"])
        let transport = FakeRelayTransport()

        let v1 = AgentContent(title: "Shared", body: "first", tags: ["todo"])
        let created = try engineA.agentWrite(
            action: .create, agentDeviceId: agentA, agentName: "mcode",
            noteId: nil, expectedOpId: nil, sourceOpId: nil, content: v1
        )
        clock += 1000
        let v2 = AgentContent(title: "Shared v2", body: "second", tags: ["todo", "edited"])
        let updated = try engineA.agentWrite(
            action: .update, agentDeviceId: agentB, agentName: "claude-code",
            noteId: created.noteId, expectedOpId: created.opId, sourceOpId: nil, content: v2
        )
        clock += 1000
        let deleted = try engineA.agentWrite(
            action: .delete, agentDeviceId: agentA, agentName: "mcode",
            noteId: created.noteId, expectedOpId: updated.opId, sourceOpId: nil, content: nil
        )

        let firstSync = await engineA.sync(client: transport)
        XCTAssertGreaterThanOrEqual(firstSync.published, 4) // create, update, delete + agent roster record(s)
        let peerFirst = await engineB.sync(client: transport)
        XCTAssertEqual(peerFirst.appliedOps, 3)
        XCTAssertGreaterThanOrEqual(peerFirst.appliedClientStates, 1)
        XCTAssertEqual(try engineB.store.opCount(), 3)
        let peerDeleted = try XCTUnwrap(try engineB.store.getNote(created.noteId))
        XCTAssertTrue(peerDeleted.deleted)
        XCTAssertEqual(peerDeleted.winOpId, deleted.opId)
        let peerDeletedList = try engineB.store.listDeletedNotes()
        XCTAssertEqual(peerDeletedList.map { $0.id }, [created.noteId])
        let summary = NoteHistory.deletedSummary(note: peerDeleted, ops: try engineB.store.allOps(noteId: created.noteId))
        XCTAssertEqual(summary.title, "Shared v2")
        XCTAssertEqual(summary.body, "second")
        XCTAssertEqual(summary.tags, ["todo", "edited"])
        XCTAssertEqual(summary.deleteOpId, deleted.opId)
        XCTAssertEqual(summary.lastPutOpId, updated.opId)

        let peerHistory = NoteHistory.entries(from: try engineB.store.allOps(noteId: created.noteId), currentWinOpId: peerDeleted.winOpId)
        XCTAssertEqual(peerHistory.map { $0.action }, ["deleted", "edited", "created"])
        XCTAssertEqual(peerHistory.map { $0.isCurrent }, [true, false, false])
        let peerRecords = try engineB.store.listClientStates()
        let mcodeActor = ClientStateRules.resolveActor(deviceId: agentA, ownDeviceId: engineB.deviceId, records: peerRecords)
        let claudeActor = ClientStateRules.resolveActor(deviceId: agentB, ownDeviceId: engineB.deviceId, records: peerRecords)
        XCTAssertEqual(mcodeActor.deviceLabel, "mcode (agent)")
        XCTAssertEqual(claudeActor.deviceLabel, "claude-code (agent)")
        XCTAssertEqual(peerHistory.first?.device, agentA)
        XCTAssertEqual(peerHistory[1].device, agentB)
        XCTAssertTrue(engineB.evaluateGate("mc2").allowed)

        clock += 1000
        let resurrected = try engineA.agentWrite(
            action: .resurrect, agentDeviceId: agentB, agentName: "claude-code",
            noteId: created.noteId, expectedOpId: deleted.opId, sourceOpId: created.opId, content: v1
        )
        XCTAssertEqual(resurrected.opKind, "put")
        let secondSync = await engineA.sync(client: transport)
        XCTAssertGreaterThanOrEqual(secondSync.published, 1)
        let peerSecond = await engineB.sync(client: transport)
        XCTAssertEqual(peerSecond.appliedOps, 1)
        let peerLive = try XCTUnwrap(try engineB.store.getNote(created.noteId))
        XCTAssertFalse(peerLive.deleted)
        XCTAssertEqual(peerLive.title, "Shared")
        XCTAssertEqual(peerLive.body, "first")
        XCTAssertEqual(peerLive.winOpId, resurrected.opId)
        XCTAssertGreaterThan(peerLive.updatedAt, deleted.updatedAt)
        let finalHistory = NoteHistory.entries(from: try engineB.store.allOps(noteId: created.noteId), currentWinOpId: peerLive.winOpId)
        XCTAssertEqual(finalHistory.count, 4)
        XCTAssertEqual(finalHistory.first?.opId, resurrected.opId)
        XCTAssertEqual(finalHistory.first?.action, "edited")
        XCTAssertEqual(finalHistory.first?.device, agentB)
        XCTAssertTrue(try engineB.store.listDeletedNotes().isEmpty)
        XCTAssertTrue(engineB.evaluateGate("mc2").allowed)
    }
}
