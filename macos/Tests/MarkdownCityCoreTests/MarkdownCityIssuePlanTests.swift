import XCTest
@testable import MarkdownCityCore

final class MarkdownSourceTokenTests: XCTestCase {
    func testLosslessRoundTripForDiverseInputs() {
        let samples = [
            "",
            "# Heading\n\nParagraph with **bold**, *italic*, `code`, __strong__, _em_\n",
            "```swift\nlet x = \"**not bold**\"\n```\n",
            "~~~\n# not heading\n~~~\n",
            "line1\r\nline2\r\n",
            "- [ ] task one\n- [x] task two\n  - [ ] nested\n",
            "Escapes: \\*not italic\\* and \\`not code\\`",
            "CJK 标题 **粗体** 与 e\u{301} combining",
            "**unclosed *nested* ``code``",
            "   ### indented heading\n    # four spaces not heading",
        ]
        for source in samples {
            let lines = MarkdownSourceTokenizer.tokenize(source)
            XCTAssertEqual(MarkdownSourceTokenizer.joined(lines), source, "roundtrip failed for \(source.debugDescription)")
        }
    }

    func testHeadingBoldItalicCodeMarkersAndFence() {
        let lines = MarkdownSourceTokenizer.tokenize("## Title **bold** *it* `code`\n```\n**plain**\n```")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].headingLevel, 2)
        XCTAssertEqual(lines[0].tokens.first, MarkdownSourceToken(kind: .mark, text: "##"))
        XCTAssertTrue(lines[0].tokens.contains { $0.kind == .bold && $0.text == "bold" })
        XCTAssertTrue(lines[0].tokens.contains { $0.kind == .italic && $0.text == "it" })
        XCTAssertTrue(lines[0].tokens.contains { $0.kind == .code && $0.text == "code" })
        XCTAssertEqual(lines[1].tokens, [MarkdownSourceToken(kind: .plain, text: "```")])
        XCTAssertEqual(lines[2].tokens, [MarkdownSourceToken(kind: .plain, text: "**plain**")])
        XCTAssertEqual(lines[3].tokens, [MarkdownSourceToken(kind: .plain, text: "```")])
    }

    func testCheckboxTokenAndPreviewMarkers() {
        let lines = MarkdownSourceTokenizer.tokenize("- [ ] buy milk\n- [x] done")
        XCTAssertEqual(lines[0].tokens.first, MarkdownSourceToken(kind: .checkbox, text: "- [ ]"))
        XCTAssertTrue(lines[0].tokens.contains { $0.kind == .plain && $0.text == " buy milk" })
        XCTAssertEqual(lines[1].tokens.first, MarkdownSourceToken(kind: .checkbox, text: "- [x]"))
        XCTAssertEqual(TodoAppend.renderCheckboxMarker("- [ ] task"), "☐")
        XCTAssertEqual(TodoAppend.renderCheckboxMarker("- [x] task"), "☑")
        XCTAssertEqual(TodoAppend.renderCheckboxMarker("- [X] task"), "☑")
        XCTAssertNil(TodoAppend.renderCheckboxMarker("- normal"))
    }
}

final class TodoAppendTests: XCTestCase {
    func testAppendTodoNormalizationAndSeparators() {
        XCTAssertEqual(TodoAppend.appendTodo(body: "", text: "  buy milk  "), "- [ ] buy milk")
        XCTAssertEqual(TodoAppend.appendTodo(body: "# todo", text: "a\n\nb"), "# todo\n- [ ] a b")
        XCTAssertEqual(TodoAppend.appendTodo(body: "x\n", text: "y"), "x\n- [ ] y")
        XCTAssertEqual(TodoAppend.appendTodo(body: "x\r\n", text: "y"), "x\r\n- [ ] y")
        XCTAssertNil(TodoAppend.appendTodo(body: "x", text: "  \n  "))
        var body = "# todo"
        for i in 1...3 {
            body = TodoAppend.appendTodo(body: body, text: "item \(i)")!
        }
        XCTAssertEqual(body, "# todo\n- [ ] item 1\n- [ ] item 2\n- [ ] item 3")
    }

    func testTargetResolutionOrder() {
        func note(_ id: String, _ title: String, _ body: String, tags: [String] = [], updated: Int64) -> Note {
            Note(id: id, title: title, body: body, tags: tags, createdAt: 1, updatedAt: updated)
        }
        let tagged = note("tagged", "Shopping", "# Shopping", tags: ["todo"], updated: 50)
        let olderTitled = note("old", "todo", "# todo", updated: 10)
        let newerDerived = note("new", "Other", "# Todo", updated: 30)
        XCTAssertEqual(TodoAppend.resolveTarget(in: [tagged, olderTitled, newerDerived])?.id, "new")
        XCTAssertEqual(TodoAppend.resolveTarget(in: [tagged, olderTitled])?.id, "old")
        XCTAssertEqual(TodoAppend.resolveTarget(in: [tagged])?.id, "tagged")
        XCTAssertNil(TodoAppend.resolveTarget(in: [note("x", "Other", "plain", tags: ["work"], updated: 1)]))
    }
}

final class InboxAppendTests: XCTestCase {
    func testNormalizeAndAppendPlainText() {
        XCTAssertNil(InboxAppend.normalize("  \n\t "))
        XCTAssertEqual(InboxAppend.normalize("  buy milk\nand eggs  "), "buy milk and eggs")
        XCTAssertEqual(InboxAppend.appendItem(body: "", text: "  thing "), "thing")
        XCTAssertEqual(InboxAppend.appendItem(body: "# inbox", text: "a\n\nb"), "# inbox\na b")
        XCTAssertEqual(InboxAppend.appendItem(body: "x\n", text: "y"), "x\ny")
        XCTAssertEqual(InboxAppend.appendItem(body: "x\r\n", text: "y"), "x\r\ny")
        XCTAssertNil(InboxAppend.appendItem(body: "x", text: "  \n "))
    }

    func testTargetResolutionOrder() {
        func note(_ id: String, _ title: String, _ body: String, tags: [String] = [], updated: Int64) -> Note {
            Note(id: id, title: title, body: body, tags: tags, createdAt: 1, updatedAt: updated)
        }
        let tagged = note("tagged", "Shopping", "# Shopping", tags: ["inbox"], updated: 50)
        let olderTitled = note("old", "inbox", "# inbox", updated: 10)
        let newerDerived = note("new", "Other", "# Inbox", updated: 30)
        XCTAssertEqual(InboxAppend.resolveTarget(in: [tagged, olderTitled, newerDerived])?.id, "new")
        XCTAssertEqual(InboxAppend.resolveTarget(in: [tagged, olderTitled])?.id, "old")
        XCTAssertEqual(InboxAppend.resolveTarget(in: [tagged])?.id, "tagged")
        XCTAssertNil(InboxAppend.resolveTarget(in: [note("x", "Other", "plain", tags: ["work"], updated: 1)]))
    }
}

final class StoreConcurrencyTests: XCTestCase {
    func testConcurrentOperationsAndSettingsStayConsistent() throws {
        let dir = NSTemporaryDirectory() + "/mc-store-lock-\(UUID().uuidString)"
        let store = try SQLiteStore(path: dir + "/db.sqlite")
        let noteId = "11111111-1111-4111-8111-111111111111"
        let lock = NSLock()
        var errors: [String] = []
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            do {
                let op = Operation(
                    op: "put", id: noteId, title: "T\(i)", body: "body-\(i)", tags: ["t"],
                    createdAt: 1000, updatedAt: 1000 + Int64(i), device: "device-a",
                    opId: String(format: "%016llx", i + 1)
                )
                _ = try store.applyOperation(op, rumorId: "rumor-\(i)")
                try store.setSetting("k\(i)", "v\(i)")
                _ = try store.getSetting("k\(i)")
                _ = try store.listNotes()
                _ = try store.outboxPendingCount()
                _ = try store.hasPendingOutbox(noteId: noteId)
            } catch {
                lock.lock(); errors.append("\(error)"); lock.unlock()
            }
        }
        XCTAssertTrue(errors.isEmpty, "store errors: \(errors)")
        XCTAssertEqual(try store.opCount(), 40)
        XCTAssertEqual(try store.getNote(noteId)?.body, "body-39")
        XCTAssertEqual(try store.getSetting("k39"), "v39")
        XCTAssertFalse(try store.hasPendingOutbox(noteId: noteId))
    }
}

final class GatedRelayTransport: RelayTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var gateOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var _publishStarted = false
    private var _fetchCalls = 0

    var publishStarted: Bool { lock.lock(); defer { lock.unlock() }; return _publishStarted }
    var fetchCalls: Int { lock.lock(); defer { lock.unlock() }; return _fetchCalls }

    func openGate() {
        lock.lock()
        gateOpen = true
        let pending = waiters
        waiters = []
        lock.unlock()
        for w in pending { w.resume() }
    }

    private func waitForGate() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if gateOpen {
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }

    func publish(eventJson: String, to relayUrl: String) async throws -> String {
        lock.lock(); _publishStarted = true; lock.unlock()
        await waitForGate()
        return NostrEvent.parse(json: eventJson)?.id ?? "ok"
    }

    func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        lock.lock(); _fetchCalls += 1; lock.unlock()
        await waitForGate()
        return []
    }
}

final class CountingRelayTransport: RelayTransport, @unchecked Sendable {
    private let inner = FakeRelayTransport()
    private let lock = NSLock()
    private var _publishCalls = 0
    private var _fetchCalls = 0

    var publishCalls: Int { lock.lock(); defer { lock.unlock() }; return _publishCalls }
    var fetchCalls: Int { lock.lock(); defer { lock.unlock() }; return _fetchCalls }
    func resetCounts() { lock.lock(); _publishCalls = 0; _fetchCalls = 0; lock.unlock() }

    func publish(eventJson: String, to relayUrl: String) async throws -> String {
        lock.lock(); _publishCalls += 1; lock.unlock()
        return try await inner.publish(eventJson: eventJson, to: relayUrl)
    }

    func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        lock.lock(); _fetchCalls += 1; lock.unlock()
        return try await inner.fetch(filterJson: filterJson, from: relayUrl)
    }
}

final class IssuePlanAppModelTests: XCTestCase {
    private func tempDB(_ name: String) -> String {
        NSTemporaryDirectory() + "/mc-issue-plan-\(name)-\(UUID().uuidString)/markdowncity.sqlite"
    }

    @MainActor
    private func waitFor(_ condition: @escaping @MainActor () -> Bool, timeoutLoops: Int = 1000) async -> Bool {
        for _ in 0..<timeoutLoops {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    @MainActor
    func testDefaultEditModeSettingAndPersistence() throws {
        let db = tempDB("edit-default")
        let model = try AppModel(dbPath: db)
        XCTAssertTrue(model.openNotesInEditMode)
        XCTAssertTrue(model.autoSyncOnClose)
        model.requestNewNote()
        XCTAssertFalse(model.readingMode)
        model.draftBody = "# First"
        model.saveDraft()
        model.requestNewNote()
        model.draftBody = "# Second"
        model.saveDraft()
        let secondId = try XCTUnwrap(model.selectedId)
        let firstId = try XCTUnwrap(model.notes.first { $0.id != secondId }?.id)
        model.requestSelection(firstId)
        XCTAssertFalse(model.readingMode, "opening an existing note defaults to Edit")
        model.requestSelection(secondId)
        XCTAssertFalse(model.readingMode)

        model.setOpenNotesInEditMode(false)
        XCTAssertTrue(model.statusMessage.contains("Reading"))
        model.requestSelection(firstId)
        XCTAssertTrue(model.readingMode, "opting out opens Reading")
        model.requestNewNote()
        XCTAssertFalse(model.readingMode, "new notes always open Edit")

        let reopened = try AppModel(dbPath: db)
        XCTAssertFalse(reopened.openNotesInEditMode)
        XCTAssertTrue(reopened.readingMode, "initial selection follows the persisted setting")
    }

    @MainActor
    func testSaveStateChipDirtyQueuedSyncedAndSyncButton() async throws {
        let model = try AppModel(dbPath: tempDB("save-state"), syncTransport: FakeRelayTransport())
        model.setAutoSyncOnClose(false)
        model.requestNewNote()
        XCTAssertEqual(model.saveState, .none)
        XCTAssertEqual(model.saveStateLabel, "")
        XCTAssertEqual(model.saveButtonTitle, "Saved ✓")
        XCTAssertFalse(model.isDirty)

        model.draftBody = "# Edited"
        XCTAssertEqual(model.saveState, .unsaved)
        XCTAssertEqual(model.saveStateLabel, "Unsaved changes")
        XCTAssertEqual(model.saveButtonTitle, "Save")

        model.saveDraft()
        XCTAssertEqual(model.saveState, .savedQueued)
        model.syncNow()
        let finished = await waitFor { !model.syncing && model.lastSync != nil && model.selectedHasPendingOutbox == false }
        XCTAssertTrue(finished)
        XCTAssertEqual(model.saveState, .savedSynced)
        XCTAssertEqual(model.saveStateLabel, "Saved ✓ · synced")
        XCTAssertEqual(model.saveButtonTitle, "Saved ✓")
    }

    @MainActor
    func testAutoSyncOnCloseOnlyForEditedSessions() async throws {
        // Edited note close auto-syncs and drains the outbox.
        let transport = CountingRelayTransport()
        let model = try AppModel(dbPath: tempDB("auto-on"), syncTransport: transport)
        model.requestNewNote()
        model.draftBody = "# Auto sync"
        model.saveDraft()
        let id = try XCTUnwrap(model.selectedId)
        model.requestSelection(nil)
        let synced = await waitFor { !model.syncing && model.lastSync != nil && model.pendingCount == 0 }
        XCTAssertTrue(synced)
        XCTAssertGreaterThan(transport.fetchCalls, 0)

        // Unedited open/close does not trigger a sync.
        transport.resetCounts()
        model.requestSelection(id)
        model.requestSelection(nil)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(transport.fetchCalls, 0)

        // Discard does not trigger auto-sync.
        model.requestSelection(id)
        model.draftBody = "dirty discard"
        model.requestSelection(nil)
        XCTAssertTrue(model.showUnsavedDialog)
        model.discardAndPerformPending()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(transport.fetchCalls, 0)

        // Save in the dirty guard triggers auto-sync.
        model.requestSelection(id)
        model.draftBody = "dirty save"
        model.requestSelection(nil)
        XCTAssertTrue(model.showUnsavedDialog)
        model.saveAndPerformPending()
        let savedSynced = await waitFor { !model.syncing && transport.fetchCalls > 0 }
        XCTAssertTrue(savedSynced)

        // Setting off keeps sync manual.
        let offTransport = CountingRelayTransport()
        let manual = try AppModel(dbPath: tempDB("auto-off"), syncTransport: offTransport)
        manual.setAutoSyncOnClose(false)
        XCTAssertFalse(manual.autoSyncOnClose)
        manual.requestNewNote()
        manual.draftBody = "# Manual"
        manual.saveDraft()
        manual.requestSelection(nil)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(offTransport.fetchCalls, 0)

        // Delete closes the session and auto-syncs its tombstone.
        let deleteTransport = CountingRelayTransport()
        let deleting = try AppModel(dbPath: tempDB("auto-delete"), syncTransport: deleteTransport)
        deleting.requestNewNote()
        deleting.draftBody = "# Delete me"
        deleting.saveDraft()
        deleting.deleteSelected()
        let deletedSynced = await waitFor { !deleting.syncing && deleting.lastSync != nil && deleting.pendingCount == 0 }
        XCTAssertTrue(deletedSynced)
        XCTAssertGreaterThan(deleteTransport.fetchCalls, 0)
    }

    @MainActor
    func testAutoSyncDeferredWhileSyncInFlight() async throws {
        let gate = GatedRelayTransport()
        let model = try AppModel(dbPath: tempDB("deferred"), syncTransport: gate)
        try model.engine.setRelays(["wss://relay.example"])
        model.requestNewNote()
        model.draftBody = "# Deferred"
        model.saveDraft()
        model.syncNow(client: gate)
        let started = await waitFor { model.syncing && gate.publishStarted }
        XCTAssertTrue(started)
        model.requestSelection(nil) // closes edited note; sync busy -> deferred
        gate.openGate()
        let secondRan = await waitFor { !model.syncing && gate.fetchCalls >= 2 }
        XCTAssertTrue(secondRan, "deferred auto-sync starts after the in-flight sync completes")
        XCTAssertNotNil(model.lastSync)
    }

    @MainActor
    func testEditDuringSyncStaysQueuedAndPublishesNextSync() async throws {
        let gate = GatedRelayTransport()
        let model = try AppModel(dbPath: tempDB("edit-during"), syncTransport: gate)
        try model.engine.setRelays(["wss://relay.example"])
        model.requestNewNote()
        model.draftBody = "# First"
        model.saveDraft()
        model.syncNow(client: gate)
        let started = await waitFor { model.syncing && gate.publishStarted }
        XCTAssertTrue(started)
        // Edit and save while the first sync has already snapshotted the outbox.
        model.draftBody = "# Edited during sync"
        model.saveDraft()
        XCTAssertEqual(model.statusMessage, "Saved ✓ · queued for sync (sync in progress — publishes on next sync)")
        XCTAssertTrue(model.selectedHasPendingOutbox)
        gate.openGate()
        let finished = await waitFor { !model.syncing && model.lastSync != nil }
        XCTAssertTrue(finished)
        XCTAssertTrue(model.statusMessage.contains("1 edit saved during sync queued for next sync"))
        XCTAssertEqual(model.lastSync?.pendingRemaining, 1)
        XCTAssertEqual(model.pendingCount, 1)
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.draftBody, "# Edited during sync")

        // The next sync publishes the saved-during-sync edit.
        let second = FakeRelayTransport()
        model.syncNow(client: second)
        let nextFinished = await waitFor { !model.syncing && model.lastSync?.pendingRemaining == 0 }
        XCTAssertTrue(nextFinished)
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertEqual(model.saveState, .savedSynced)
    }

    @MainActor
    func testInboxCreatesTargetAppendsAndPreservesDirtyDraft() throws {
        let model = try AppModel(dbPath: tempDB("quick-inbox"))
        model.setAutoSyncOnClose(false)
        XCTAssertFalse(model.quickAppendInbox(text: "  \n "))
        XCTAssertEqual(model.statusMessage, "Enter inbox text first.")

        XCTAssertTrue(model.quickAppendInbox(text: "  buy milk\nand eggs  "))
        XCTAssertEqual(model.notes.count, 1)
        let targetId = try XCTUnwrap(model.notes.first?.id)
        XCTAssertEqual(model.notes.first?.title, "inbox")
        XCTAssertEqual(model.notes.first?.body, "# inbox\nbuy milk and eggs")
        XCTAssertEqual(model.pendingCount, 1)
        XCTAssertNil(model.selectedId, "quick inbox does not open the note")
        XCTAssertTrue(model.statusMessage.contains("Added to inbox (inbox, queued for sync)"))

        XCTAssertTrue(model.quickAppendInbox(text: "second item"))
        XCTAssertEqual(model.notes.count, 1)
        XCTAssertEqual(model.notes.first?.body, "# inbox\nbuy milk and eggs\nsecond item")
        XCTAssertEqual(model.pendingCount, 2)

        // Tagged inbox note is used when no note is titled inbox.
        let tagged = try model.engine.createNote(title: "Shopping", body: "# Shopping", tags: ["inbox"])
        _ = try model.engine.createNote(title: "Other", body: "# Other", tags: [])
        model.refresh()
        // Existing titled "inbox" note still wins over a tagged note.
        XCTAssertTrue(model.quickAppendInbox(text: "still inbox"))
        XCTAssertEqual(try model.store.getNote(targetId)?.body.hasSuffix("\nstill inbox"), true)
        XCTAssertFalse(try model.store.getNote(tagged.id)?.body.contains("still inbox") ?? true)

        // With no titled note, the newest tagged inbox note is targeted.
        let model2 = try AppModel(dbPath: tempDB("quick-inbox-tag"))
        model2.setAutoSyncOnClose(false)
        var clock: Int64 = 1_766_700_000_000
        model2.engine.now = { clock }
        let older = try model2.engine.createNote(title: "Shopping", body: "# Shopping", tags: ["inbox"])
        clock += 1000
        let newer = try model2.engine.createNote(title: "Errands", body: "# Errands", tags: ["inbox"])
        model2.refresh()
        XCTAssertTrue(model2.quickAppendInbox(text: "tag target"))
        XCTAssertEqual(try model2.store.getNote(newer.id)?.body, "# Errands\ntag target")
        XCTAssertEqual(try model2.store.getNote(older.id)?.body, "# Shopping")

        // Open dirty target: draft and appended inbox line save together.
        model.requestSelection(targetId)
        XCTAssertFalse(model.readingMode)
        model.draftBody = "my draft body"
        XCTAssertTrue(model.isDirty)
        XCTAssertTrue(model.quickAppendInbox(text: "with draft"))
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.draftBody, "my draft body\nwith draft")
        XCTAssertEqual(try model.store.getNote(targetId)?.body, "my draft body\nwith draft")
    }
}
