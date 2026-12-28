import XCTest
@testable import MarkdownCityCore

final class NoteHistoryTests: XCTestCase {
    private let noteId = "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10"

    private func put(_ opId: String, _ ts: Int64, _ device: String, _ title: String, _ body: String, _ tags: [String]) -> MarkdownCityCore.Operation {
        MarkdownCityCore.Operation(
            op: "put",
            id: noteId,
            title: title,
            body: body,
            tags: tags,
            createdAt: 1_766_700_000_000,
            updatedAt: ts,
            device: device,
            opId: opId
        )
    }

    func testVersionsAreNewestFirstExcludeDeletesAndDeduplicate() {
        let ops = [
            put("0000000000000001", 1_000, "device-a", "One", "body one", ["a"]),
            put("0000000000000002", 2_000, "device-a", "Two", "body two", ["a", "b"]),
            MarkdownCityCore.Operation(op: "delete", id: noteId, deletedAt: 2_500, device: "device-b", opId: "0000000000000003"),
            put("0000000000000002", 2_000, "device-a", "Two", "body two", ["a", "b"]),
            put("0000000000000004", 3_000, "device-b", "Four", "body four", []),
        ]
        let versions = NoteHistory.versions(from: ops)
        XCTAssertEqual(versions.map { $0.body }, ["body four", "body two", "body one"])
        XCTAssertEqual(versions.map { $0.opId }, ["0000000000000004", "0000000000000002", "0000000000000001"])
        XCTAssertEqual(versions[0].timestamp, 3_000)
        XCTAssertEqual(versions[1].tags, ["a", "b"])
        XCTAssertEqual(versions[0].device, "device-b")
    }

    func testRestoringAnOlderVersionCreatesANewWinningEdit() throws {
        let dir = NSTemporaryDirectory() + "/mc-tests-history-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let store = try SQLiteStore(path: dir + "/store.sqlite")
        let identity = SyncEngine.newIdentity()
        var now: Int64 = 1_766_700_000_000
        let engine = try SyncEngine(store: store, identityPriv: identity, now: { now })
        let n = try engine.createNote(title: "Title", body: "v1 body", tags: ["one"])
        now += 1_000
        _ = try engine.updateNote(id: n.id, title: "Title 2", body: "v2 body", tags: ["two"])
        now += 1_000
        _ = try engine.updateNote(id: n.id, title: "Title 3", body: "v3 body", tags: ["three"])

        let versions = NoteHistory.versions(from: try store.allOps(noteId: n.id))
        XCTAssertEqual(versions.map { $0.body }, ["v3 body", "v2 body", "v1 body"])
        let older = versions.last!

        now += 1_000
        let restored = try engine.updateNote(id: n.id, title: older.title, body: older.body, tags: older.tags)
        XCTAssertEqual(restored.body, "v1 body")
        XCTAssertEqual(restored.title, "Title")
        XCTAssertEqual(restored.tags, ["one"])
        XCTAssertEqual(restored.updatedAt, now)

        let after = NoteHistory.versions(from: try store.allOps(noteId: n.id))
        XCTAssertEqual(after.count, 4)
        XCTAssertEqual(after[0].body, "v1 body")
        XCTAssertEqual(after[1].body, "v3 body")
        XCTAssertEqual(try store.opCount(), 4)
        XCTAssertEqual(try store.outboxPendingCount(), 4)
        XCTAssertEqual(after[0].opId, restored.winOpId)
    }
}
