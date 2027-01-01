import XCTest
import MarkdownCityCore

final class AppModelTests: XCTestCase {
    private func tempDB(_ name: String) -> String {
        let dir = NSTemporaryDirectory() + "/mc-appmodel-tests-" + name + "-" + UUID().uuidString
        return dir + "/markdowncity.sqlite"
    }

    @MainActor
    private func makeModel(_ name: String, clipboard: @escaping (String) -> Void = { _ in }) throws -> AppModel {
        let model = try AppModel(dbPath: tempDB(name), clipboard: clipboard)
        // Existing tests exercise explicit save/close flows; disable close-triggered auto-sync
        // (which is covered by dedicated tests with an injected transport).
        model.setAutoSyncOnClose(false)
        model.statusMessage = "Ready"
        model.settingsMessage = ""
        return model
    }

    @MainActor
    func testInitCreatesIdentityDefaultsAndEmptyList() throws {
        let model = try makeModel("init")
        XCTAssertTrue(model.notes.isEmpty)
        XCTAssertNil(model.selectedId)
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertEqual(model.statusMessage, "Ready")
        XCTAssertEqual(model.lastSyncedText, "Never")
        XCTAssertEqual(model.pendingText, "0 notes pending")
        XCTAssertEqual(model.engine.relayURLs, SyncSettings.defaultRelays)
        XCTAssertEqual(model.relaysText, SyncSettings.defaultRelays.joined(separator: "\n"))
        XCTAssertTrue(model.engine.npub.hasPrefix("npub1"))
        XCTAssertTrue(model.identityNsec.hasPrefix("nsec1"))
        XCTAssertFalse(model.isDirty)
        XCTAssertFalse(model.hasSyncFailures)
        XCTAssertNil(model.importWarningMessage())
    }

    @MainActor
    func testNewNoteOpensInEditAndSavesDerivedTitle() throws {
        let model = try makeModel("edit")
        model.requestNewNote()
        XCTAssertFalse(model.readingMode)
        XCTAssertNil(model.selectedId)
        XCTAssertTrue(model.isNewNoteDraft)
        XCTAssertTrue(model.hasOpenEditor)
        XCTAssertEqual(model.draftTitle, "")
        XCTAssertEqual(model.draftBody, "")
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertEqual(model.notes.count, 0)
        XCTAssertEqual(model.statusMessage, "New note — not saved yet")
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.saveState, .none)
        XCTAssertEqual(model.saveStateLabel, "")

        // A blank new draft is not persisted and leaves nothing to delete.
        model.saveDraft()
        XCTAssertEqual(model.statusMessage, "Add some text before saving.")
        XCTAssertEqual(model.notes.count, 0)
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertNil(model.selectedId)
        model.deleteSelected()
        XCTAssertEqual(model.statusMessage, "Discarded new note.")
        XCTAssertEqual(model.notes.count, 0)
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertFalse(model.hasOpenEditor)

        model.requestNewNote()
        model.draftBody = "# Hello World\n\nSome **body** text"
        model.draftTags = "alpha, beta ,, "
        XCTAssertTrue(model.isDirty)
        XCTAssertEqual(model.parsedTags, ["alpha", "beta"])

        model.saveDraft()
        XCTAssertFalse(model.isDirty)
        XCTAssertFalse(model.isNewNoteDraft)
        XCTAssertNotNil(model.selectedId)
        XCTAssertEqual(model.draftTitle, "Hello World")
        XCTAssertEqual(model.draftTags, "alpha, beta")
        XCTAssertEqual(model.pendingCount, 1)
        XCTAssertEqual(model.statusMessage, "Saved ✓ (queued for sync)")
        XCTAssertEqual(model.notes.count, 1)
        XCTAssertEqual(model.notes[0].title, "Hello World")
        XCTAssertEqual(model.notes[0].body, "# Hello World\n\nSome **body** text")
        XCTAssertEqual(model.notes[0].tags, ["alpha", "beta"])

        model.saveDraft()
        XCTAssertEqual(model.statusMessage, "No changes to save")
        XCTAssertEqual(model.pendingCount, 1)
    }

    @MainActor
    func testEmptyNoteGuardPreventsClearingExistingNoteAndAllowsDiscardWithoutTombstone() throws {
        let model = try makeModel("empty-guard")
        model.requestNewNote()
        model.draftBody = "# Keep me\n\nbody"
        model.saveDraft()
        let id = try XCTUnwrap(model.selectedId)
        let pendingAfterSave = model.pendingCount

        model.draftBody = "   \n\t"
        model.draftTags = ""
        model.saveDraft()
        XCTAssertEqual(model.statusMessage, "Can't save an empty note. Add text or delete it.")
        XCTAssertTrue(model.isDirty)
        XCTAssertEqual(try model.store.getNote(id)?.body, "# Keep me\n\nbody")
        XCTAssertEqual(model.pendingCount, pendingAfterSave)

        // Discarding an unsaved new draft never writes a tombstone.
        model.requestNewNote()
        XCTAssertTrue(model.showUnsavedDialog)
        model.discardAndPerformPending()
        XCTAssertTrue(model.isNewNoteDraft)
        XCTAssertNil(model.selectedId)
        model.deleteSelected()
        XCTAssertEqual(model.pendingCount, pendingAfterSave)
        XCTAssertEqual(try model.store.getNote(id)?.deleted, false)
    }

    @MainActor
    func testUnsavedChangesCancelDiscardAndSavePaths() throws {
        let model = try makeModel("guard")
        model.requestNewNote()
        XCTAssertNil(model.selectedId)
        model.draftBody = "first note body"
        model.saveDraft()
        let firstId = try XCTUnwrap(model.selectedId)

        model.requestNewNote()
        XCTAssertNil(model.selectedId)
        XCTAssertTrue(model.isNewNoteDraft)
        model.draftBody = "second draft body"
        XCTAssertTrue(model.isDirty)

        // Cancel keeps the draft and selection.
        model.requestSelection(firstId)
        XCTAssertTrue(model.showUnsavedDialog)
        model.cancelPending()
        XCTAssertFalse(model.showUnsavedDialog)
        XCTAssertNil(model.selectedId)
        XCTAssertTrue(model.isNewNoteDraft)
        XCTAssertEqual(model.draftBody, "second draft body")
        XCTAssertTrue(model.isDirty)

        // Save and switch saves the draft first, then switches and opens in default Edit mode.
        model.requestSelection(firstId)
        XCTAssertTrue(model.showUnsavedDialog)
        model.saveAndPerformPending()
        XCTAssertFalse(model.showUnsavedDialog)
        XCTAssertEqual(model.selectedId, firstId)
        XCTAssertEqual(model.draftBody, "first note body")
        XCTAssertFalse(model.readingMode)
        XCTAssertFalse(model.isDirty)
        let second = try XCTUnwrap(model.notes.first { $0.body == "second draft body" })
        let secondId = second.id
        XCTAssertEqual(try model.store.getNote(secondId)?.body, "second draft body")

        // Discard and switch throws away the draft.
        model.requestSelection(secondId)
        model.draftBody = "unsaved junk"
        model.requestSelection(firstId)
        XCTAssertTrue(model.showUnsavedDialog)
        model.discardAndPerformPending()
        XCTAssertEqual(model.selectedId, firstId)
        XCTAssertEqual(model.draftBody, "first note body")
        XCTAssertEqual(try model.store.getNote(secondId)?.body, "second draft body")

        // Dirty guard also covers creating a new note.
        model.draftBody = "dirty edit"
        model.requestNewNote()
        XCTAssertTrue(model.showUnsavedDialog)
        model.discardAndPerformPending()
        XCTAssertEqual(model.notes.count, 2)
        XCTAssertTrue(model.isNewNoteDraft)
        XCTAssertNil(model.selectedId)
        XCTAssertEqual(model.draftBody, "")
        XCTAssertFalse(model.readingMode)
    }

    @MainActor
    func testDeleteQueuesTombstoneAndClearsSelection() throws {
        let model = try makeModel("delete")
        model.requestNewNote()
        model.draftBody = "to be deleted"
        model.saveDraft()
        let id = model.selectedId!
        let pendingBefore = model.pendingCount

        model.deleteSelected()
        XCTAssertNil(model.selectedId)
        XCTAssertEqual(model.draftBody, "")
        XCTAssertEqual(model.notes.count, 0)
        XCTAssertEqual(model.pendingCount, pendingBefore + 1)
        XCTAssertEqual(model.statusMessage, "Deleted (tombstone queued for sync)")
        XCTAssertEqual(try model.store.getNote(id)!.deleted, true)
        XCTAssertEqual(model.pendingText, "\(model.pendingCount) notes pending")

        // Saving against a deleted selection is reported and clears the draft state.
        model.selectedId = id
        model.draftBody = "ghost edit"
        model.saveDraft()
        XCTAssertEqual(model.statusMessage, "The open note was deleted on another device.")
        XCTAssertNil(model.selectedId)
    }

    @MainActor
    func testReconcileReloadsCleanDraftAndKeepsDirtyDraftAfterRemoteUpdate() throws {
        let model = try makeModel("reconcile")
        model.requestNewNote()
        model.draftBody = "# Note\n\nv1"
        model.saveDraft()
        let id = model.selectedId!

        // A second device with the same identity first receives the note, then edits it.
        let remote = try SyncEngine(store: SQLiteStore(path: tempDB("reconcile-remote")), identityPriv: model.engine.identityPriv, now: { Int64(Date().timeIntervalSince1970 * 1000) + 60_000 })
        let localWrap = try XCTUnwrap(model.store.pendingOutbox().last { $0.noteId == id })
        guard case .applied = remote.ingest(wrapJson: localWrap.wrapJson) else { return XCTFail("expected remote apply") }
        let remoteEdit = try remote.updateNote(id: id, title: "Note", body: "# Note\n\nv2 remote", tags: ["remote"])
        let wrap = try XCTUnwrap(remote.store.pendingOutbox().last { $0.opId == remoteEdit.winOpId }).wrapJson
        guard case .applied = model.engine.ingest(wrapJson: wrap) else { return XCTFail("expected applied") }

        // Clean draft: refresh reloads the newer remote version.
        XCTAssertFalse(model.isDirty)
        model.refresh()
        XCTAssertEqual(model.draftBody, "# Note\n\nv2 remote")
        XCTAssertEqual(model.draftTags, "remote")
        XCTAssertEqual(model.notes.first?.tags, ["remote"])

        // Dirty draft: refresh keeps the user's unsaved edit.
        model.draftBody = "local unsaved edit"
        XCTAssertTrue(model.isDirty)
        model.refresh()
        XCTAssertEqual(model.draftBody, "local unsaved edit")

        // Remote delete while the open note is dirty clears selection with a message.
        let remoteDelete = try remote.deleteNote(id: id)
        XCTAssertTrue(remoteDelete)
        let deleteWrap = try remote.store.pendingOutbox().last!.wrapJson
        guard case .applied = model.engine.ingest(wrapJson: deleteWrap) else { return XCTFail("expected applied delete") }
        model.refresh()
        XCTAssertNil(model.selectedId)
        XCTAssertEqual(model.statusMessage, "The open note was deleted on another device.")
        XCTAssertEqual(model.draftBody, "")
    }

    @MainActor
    func testIdentityImportValidationWarningAndClipboard() throws {
        var copied: [String] = []
        let model = try makeModel("identity", clipboard: { copied.append($0) })

        model.copyToPasteboard(model.engine.npub, confirmation: "npub copied to clipboard")
        XCTAssertEqual(copied, [model.engine.npub])
        XCTAssertEqual(model.statusMessage, "npub copied to clipboard")
        XCTAssertEqual(model.settingsMessage, "npub copied to clipboard")

        XCTAssertFalse(model.importIdentity("not-a-key"))
        XCTAssertTrue(model.statusMessage.hasPrefix("Import failed:"))
        XCTAssertFalse(model.identityNsec.isEmpty)

        // Warning text appears once local notes/pending changes exist.
        model.requestNewNote()
        model.draftBody = "body"
        model.saveDraft()
        let warning = try XCTUnwrap(model.importWarningMessage())
        XCTAssertTrue(warning.contains("1 local note and 1 pending change"))
        XCTAssertTrue(warning.contains("remain addressed to the previous identity"))

        let newPriv = SyncEngine.newIdentity()
        let newNsec = Bech32.encode(hrp: "nsec", data: newPriv)
        let oldNpub = model.engine.npub
        XCTAssertTrue(model.importIdentity(newNsec))
        XCTAssertEqual(model.identityNsec, newNsec)
        XCTAssertNotEqual(model.engine.npub, oldNpub)
        XCTAssertTrue(model.statusMessage.hasPrefix("Identity imported:"))
        XCTAssertEqual(model.settingsMessage, model.statusMessage)
        XCTAssertEqual(model.engine.identityPriv, newPriv)

        // Hex key import is accepted as well.
        let hexPriv = Hex.encode(SyncEngine.newIdentity())
        XCTAssertTrue(model.importIdentity(hexPriv))
        XCTAssertEqual(Hex.encode(model.engine.identityPriv), hexPriv)
    }

    @MainActor
    func testRelaySaveValidationResetAndPersistence() throws {
        let db = tempDB("relays")
        let model = try AppModel(dbPath: db)

        model.relaysText = "not a url"
        model.saveRelays()
        XCTAssertTrue(model.settingsMessage.hasPrefix("Relay update failed:"))
        XCTAssertTrue(model.statusMessage.hasPrefix("Relay update failed:"))
        XCTAssertEqual(model.engine.relayURLs, SyncSettings.defaultRelays)

        model.relaysText = "wss://relay.example.com\nws://127.0.0.1:7777\nwss://relay.example.com"
        model.saveRelays()
        XCTAssertEqual(model.settingsMessage, "Relays saved (2)")
        XCTAssertEqual(model.engine.relayURLs, ["wss://relay.example.com", "ws://127.0.0.1:7777"])
        XCTAssertEqual(model.relaysText, "wss://relay.example.com\nws://127.0.0.1:7777")

        // Persisted across a fresh model on the same database.
        let reopened = try AppModel(dbPath: db)
        XCTAssertEqual(reopened.engine.relayURLs, ["wss://relay.example.com", "ws://127.0.0.1:7777"])

        reopened.openSettings()
        XCTAssertTrue(reopened.showSettings)
        XCTAssertEqual(reopened.settingsMessage, "")

        reopened.resetRelays()
        XCTAssertEqual(reopened.engine.relayURLs, SyncSettings.defaultRelays)
        XCTAssertEqual(reopened.settingsMessage, "Relays saved (10)")
        XCTAssertEqual(reopened.relaysText, SyncSettings.defaultRelays.joined(separator: "\n"))
    }

    @MainActor
    func testSummaryFormattingAndSyncFailureFlag() throws {
        let model = try makeModel("summary")
        var statuses = [RelayStatus(relay: "wss://a.example")]
        statuses[0].fetchOk = true
        statuses[0].fetchedEvents = 1
        let ok = SyncSummary(startedAt: 1, finishedAt: 2, published: 2, pendingRemaining: 0, fetchedEvents: 1, appliedOps: 1, resurrectedTitles: [], duplicates: 0, invalid: 0, relays: statuses)
        XCTAssertFalse(ok.allRelaysFailed)
        XCTAssertEqual(model.summaryBase(ok), "Synced: published 2, fetched 1, applied 1, relays 1/1, pending 0")
        XCTAssertEqual(model.summaryMessage(ok), model.summaryBase(ok))

        let failed = SyncSummary(startedAt: 1, finishedAt: 2, published: 0, pendingRemaining: 1, fetchedEvents: 0, appliedOps: 0, resurrectedTitles: [], duplicates: 0, invalid: 0, relays: [RelayStatus(relay: "wss://b.example", fetchError: "timeout")])
        XCTAssertTrue(failed.allRelaysFailed)
        XCTAssertEqual(model.summaryBase(failed), "Sync failed: no relay reachable. Local notes unaffected.")
        model.pendingCount = 1
        XCTAssertEqual(model.pendingText, "1 note pending")

        model.lastSync = failed
        XCTAssertTrue(model.hasSyncFailures)
        XCTAssertEqual(model.lastSyncedText, formatDate(2))

        var resurrected = ok
        resurrected.resurrectedTitles = ["A", "B", "C", "D"]
        XCTAssertTrue(model.summaryMessage(resurrected).hasSuffix("· restored by newer edit: A, B, C (+1 more)"))
    }

    @MainActor
    func testHistoryOpensSelectsRestoresAndCloses() throws {
        let model = try makeModel("history")
        model.requestNewNote()
        model.draftBody = "# V1\n\nbody one"
        model.saveDraft()
        model.draftBody = "# V2\n\nbody two"
        model.saveDraft()

        model.openHistory()
        XCTAssertTrue(model.showHistory)
        XCTAssertEqual(model.historyVersions.count, 2) // create on first save + second save
        XCTAssertEqual(model.historyPreviewOpId, model.historyVersions.first?.opId)
        XCTAssertEqual(model.historyPreview?.body, "# V2\n\nbody two")
        XCTAssertTrue(model.isCurrentHistoryVersion(model.historyVersions[0]))
        XCTAssertFalse(model.isCurrentHistoryVersion(model.historyVersions[1]))

        let older = model.historyVersions[1]
        model.selectHistoryVersion(older.opId)
        XCTAssertEqual(model.historyPreviewOpId, older.opId)
        XCTAssertEqual(model.historyPreview?.body, "# V1\n\nbody one")
        model.selectHistoryVersion("not-a-version")
        XCTAssertEqual(model.historyPreviewOpId, older.opId)

        XCTAssertTrue(model.restoreHistoryVersion(older))
        XCTAssertFalse(model.showHistory)
        XCTAssertNil(model.historyPreviewOpId)
        XCTAssertEqual(model.draftBody, "# V1\n\nbody one")
        XCTAssertEqual(model.draftTitle, "V1")
        XCTAssertTrue(model.readingMode)
        XCTAssertTrue(model.statusMessage.hasPrefix("Restored version from"))
        XCTAssertEqual(model.pendingCount, 3)
        XCTAssertEqual(model.notes.first?.body, "# V1\n\nbody one")

        model.openHistory()
        XCTAssertEqual(model.historyVersions.count, 3)
        XCTAssertEqual(model.historyVersions.first?.body, "# V1\n\nbody one")
        XCTAssertTrue(model.isCurrentHistoryVersion(model.historyVersions.first!))
        model.closeHistory()
        XCTAssertFalse(model.showHistory)
        XCTAssertNil(model.historyPreviewOpId)
    }

    @MainActor
    func testSidecarDisplayMetaSharingToggleAndRescan() async throws {
        let model = try makeModel("sidecar")
        try model.engine.setRelays(["wss://relay.example"])
        model.requestNewNote()
        model.draftBody = "# Groceries\n\n- milk"
        model.saveDraft()
        let noteId = try XCTUnwrap(model.selectedId)
        XCTAssertFalse(model.metaSharingEnabled)
        XCTAssertNil(model.selectedMeta)
        XCTAssertFalse(model.clientGate.allowed)

        // Before a fresh successful sync the computed mc3 gate blocks enabling sharing with blockers.
        model.setMetaSharing(true)
        XCTAssertFalse(model.metaSharingEnabled)
        XCTAssertTrue(model.settingsMessage.contains("Cannot enable Note Summary Sidecar sharing"))
        XCTAssertTrue(model.settingsMessage.contains("successful sync"))
        XCTAssertEqual(model.clientGate.blockers.map { $0.deviceId }, [model.engine.deviceId])

        // A successful sync publishes the own mc3 record and opens the gate.
        let transport = FakeRelayTransport()
        model.syncNow(client: transport)
        for _ in 0..<400 where model.syncing {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(model.syncing)
        XCTAssertTrue(model.clientGate.allowed)
        XCTAssertTrue(model.clientGate.freshSync)
        XCTAssertEqual(model.clientGate.devices.map { $0.deviceId }, [model.engine.deviceId])
        XCTAssertTrue(model.clientGate.devices.first?.ready == true)
        XCTAssertTrue(model.clientGate.devices.first?.caughtUp == true)

        model.setMetaSharing(true)
        XCTAssertTrue(model.metaSharingEnabled)
        XCTAssertTrue(model.settingsMessage.contains("AI metadata sharing enabled"))
        let s = try model.engine.publishSidecar(noteId: noteId, summary: "Milk list", keywords: ["milk"], model: "test#1")
        model.refresh()
        XCTAssertEqual(model.selectedMeta, s)
        XCTAssertEqual(model.selectedMeta?.summary, "Milk list")

        // Sidecar wrap is queued and locally marked processed; rescan clears the ledger.
        let sidecarWrapId = try XCTUnwrap(try model.store.pendingOutbox().first { $0.opId == s.opId }).wrapEventId
        XCTAssertTrue(try model.store.isProcessed(sidecarWrapId))
        try model.engine.rescanHistory()
        XCTAssertFalse(try model.store.isProcessed(sidecarWrapId))

        // Editing the note changes its content hash, so the old sidecar stops displaying.
        model.readingMode = false
        model.draftBody = "# Groceries\n\n- milk\n- eggs"
        model.saveDraft()
        XCTAssertNil(model.selectedMeta)

        model.setMetaSharing(false)
        XCTAssertFalse(model.metaSharingEnabled)
        XCTAssertTrue(model.settingsMessage.contains("AI metadata sharing disabled"))
        XCTAssertThrowsError(try model.engine.publishSidecar(noteId: noteId, summary: "x", keywords: [], model: "m"))
    }

    @MainActor
    func testAgentHistoryDeletedNotesRosterForgetAndResurrect() async throws {
        let model = try makeModel("agent-tooling")
        try model.engine.setRelays(["wss://relay.example"])
        var clock: Int64 = 1_766_700_000_000
        model.engine.now = { clock }
        let mcode = "44444444-4444-4444-8444-444444444444"
        let claude = "55555555-5555-4555-8555-555555555555"

        let liveV1 = try model.engine.agentWrite(
            action: .create, agentDeviceId: mcode, agentName: "mcode",
            noteId: nil, expectedOpId: nil, sourceOpId: nil,
            content: AgentContent(title: "Agent Live", body: "# Agent Live\n\nline one", tags: ["agent"])
        )
        clock += 1000
        _ = try model.engine.agentWrite(
            action: .update, agentDeviceId: claude, agentName: "claude-code",
            noteId: liveV1.noteId, expectedOpId: liveV1.opId, sourceOpId: nil,
            content: AgentContent(title: "Agent Live", body: "# Agent Live\n\nline two", tags: ["agent", "edited"])
        )
        clock += 1000
        let goneV1 = try model.engine.agentWrite(
            action: .create, agentDeviceId: mcode, agentName: "mcode",
            noteId: nil, expectedOpId: nil, sourceOpId: nil,
            content: AgentContent(title: "Agent Gone", body: "# Agent Gone\n\ngone body", tags: ["gone"])
        )
        clock += 1000
        let goneDelete = try model.engine.agentWrite(
            action: .delete, agentDeviceId: mcode, agentName: "mcode",
            noteId: goneV1.noteId, expectedOpId: goneV1.opId, sourceOpId: nil, content: nil
        )
        model.refresh()
        XCTAssertEqual(model.notes.map { $0.id }, [liveV1.noteId])
        XCTAssertEqual(model.deletedNotes.map { $0.noteId }, [goneV1.noteId])
        XCTAssertEqual(model.deletedNotes.first?.title, "Agent Gone")
        XCTAssertEqual(model.deletedNotes.first?.body, "# Agent Gone\n\ngone body")
        XCTAssertEqual(model.deletedNotes.first?.deleteOpId, goneDelete.opId)

        // Fresh successful sync publishes the agent roster records and opens the gate.
        let transport = FakeRelayTransport()
        model.syncNow(client: transport)
        for _ in 0..<400 where model.syncing {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(model.syncing)
        XCTAssertTrue(model.clientGate.allowed)
        XCTAssertEqual(
            model.clientGate.devices.filter { $0.isAgent }.map { $0.label }.sorted(),
            ["claude-code (agent)", "mcode (agent)"]
        )

        // History rows resolve agent actors, action/current state, and exact diff.
        model.openHistory(noteId: liveV1.noteId)
        XCTAssertTrue(model.showHistory)
        XCTAssertEqual(model.historyEntries.map { $0.action }, ["edited", "created"])
        XCTAssertEqual(model.historyEntries.map { $0.isCurrent }, [true, false])
        XCTAssertEqual(model.historyEntries.map { $0.superseded }, [false, true])
        XCTAssertEqual(model.historyActor(for: model.historyEntries[0]).deviceLabel, "claude-code (agent)")
        XCTAssertEqual(model.historyActor(for: model.historyEntries[1]).deviceLabel, "mcode (agent)")
        XCTAssertNotNil(model.historyActor(for: model.historyEntries[0]).build)
        let diff = model.historyDiff(for: model.historyEntries[0])
        XCTAssertEqual(diff.titleBefore, "Agent Live")
        XCTAssertEqual(diff.titleAfter, "Agent Live")
        XCTAssertEqual(diff.tagsBefore, ["agent"])
        XCTAssertEqual(diff.tagsAfter, ["agent", "edited"])
        XCTAssertEqual(diff.body.addedLines, 1)
        XCTAssertEqual(diff.body.removedLines, 1)
        XCTAssertTrue(diff.body.unified.contains("-line one"))
        XCTAssertTrue(diff.body.unified.contains("+line two"))

        // Forgetting the agent excludes it from the gate but history labels still resolve.
        model.forgetDevice(mcode)
        XCTAssertTrue(model.clientGate.allowed)
        XCTAssertNil(model.clientGate.devices.first { $0.deviceId == mcode })
        XCTAssertEqual(model.historyActor(for: model.historyEntries[1]).deviceLabel, "mcode (agent)")

        // Deleted note history is reachable and restoring a put resurrects it.
        model.closeHistory()
        model.openHistory(noteId: goneV1.noteId)
        XCTAssertTrue(model.historyNoteDeleted)
        XCTAssertEqual(model.historyEntries.map { $0.action }, ["deleted", "created"])
        XCTAssertEqual(model.historyActor(for: model.historyEntries[0]).deviceLabel, "mcode (agent)")
        XCTAssertFalse(model.restoreHistoryEntry(model.historyEntries[0]))
        let putEntry = model.historyEntries[1]
        XCTAssertTrue(model.restoreHistoryEntry(putEntry))
        XCTAssertFalse(model.showHistory)
        XCTAssertFalse(try XCTUnwrap(try model.store.getNote(goneV1.noteId)).deleted)
        XCTAssertEqual(model.draftBody, "# Agent Gone\n\ngone body")
        XCTAssertTrue(model.statusMessage.hasPrefix("Restored version from"))
        model.refresh()
        XCTAssertTrue(model.deletedNotes.isEmpty)
        XCTAssertTrue(model.notes.contains { $0.id == goneV1.noteId })
    }
}

