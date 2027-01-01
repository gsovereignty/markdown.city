import XCTest
@testable import MarkdownCityCore

final class PublicDocumentTests: XCTestCase {
    private let noteId = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private let privBytes = [UInt8](repeating: 0x22, count: 32)
    private let pubkey = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    private let body = "# Launch Notes\n\nHello **Nostr**.\n"

    private func makeNote(
        id: String? = nil,
        title: String = "Launch Notes",
        body: String? = nil,
        tags: [String] = ["markdown", "nostr"],
        updatedAt: Int64 = 1_766_700_000_000,
        deleted: Bool = false
    ) -> Note {
        Note(
            id: id ?? noteId,
            title: title,
            body: body ?? self.body,
            tags: tags,
            createdAt: 1_766_700_000_000,
            updatedAt: updatedAt,
            deleted: deleted
        )
    }

    func testDeterministicEventAndNaddrVectors() throws {
        let event = try PublicDocument.buildEvent(
            note: makeNote(),
            identityPriv: privBytes,
            createdAt: 1_766_700_100,
            publishedAt: 1_766_700_000
        )
        XCTAssertEqual(event.kind, 30023)
        XCTAssertEqual(event.pubkey, pubkey)
        XCTAssertEqual(event.createdAt, 1_766_700_100)
        XCTAssertEqual(event.content, body)
        XCTAssertEqual(event.tags, [
            ["d", noteId],
            ["title", "Launch Notes"],
            ["published_at", "1766700000"],
            ["t", "markdown"],
            ["t", "nostr"],
            ["client", "markdown-city"],
        ])
        XCTAssertEqual(event.id, "470c460cb5a3cdb050616222cd8149239fae1cd038c07316d25d448f929be30f")
        XCTAssertEqual(event.sig, "eeb5a20d683a74a650f4870f97bcdfca02d651d9b7824ec43a80b4a685cec64c31c976a636489117ec940b390c5bd3011bf8ac2d96aee4904fbd0ae029f0926f")
        XCTAssertTrue(event.verify())
        XCTAssertEqual(
            PublicDocument.encodeNaddr(
                identifier: noteId,
                pubkeyHex: pubkey,
                kind: 30023,
                relays: ["wss://relay.example"]
            ),
            "naddr1qqjrqe3cveskgdtz94jrjcmz956rvwtx94snzd3495mnqwpkxumnywpex5cx2qgnwaehxw309aex2mrp0yhx27rpd4cxcegzyprx6l72u437tjcf5rgcwza4sq6ysprp0pu6zj2feu3zshcm4cljwqcyqqq823cspx9c2"
        )
        XCTAssertEqual(
            PublicDocument.shareURL(naddr: PublicDocument.encodeNaddr(identifier: noteId, pubkeyHex: pubkey, kind: 30023) ?? ""),
            "https://markdown.city/#/a/" + (PublicDocument.encodeNaddr(identifier: noteId, pubkeyHex: pubkey, kind: 30023) ?? "")
        )
        XCTAssertNil(PublicDocument.encodeNaddr(identifier: "x", pubkeyHex: "abc", kind: 30023))
        XCTAssertNil(PublicDocument.encodeNaddr(identifier: "x", pubkeyHex: pubkey, kind: 30023, relays: ["ws://bad relay"]))
        XCTAssertNil(PublicDocument.encodeNaddr(identifier: "x", pubkeyHex: pubkey, kind: -1))
    }

    func testSanitizesTitlesAndTagsToReaderBounds() throws {
        XCTAssertEqual(PublicDocument.sanitizeTitle("  Hello\n\tWorld\u{07}  "), "Hello World")
        let longTitle = PublicDocument.sanitizeTitle(String(repeating: "é", count: 200))
        XCTAssertLessThanOrEqual(longTitle.utf8.count, 256)
        XCTAssertEqual(longTitle.count, 128)
        XCTAssertEqual(
            PublicDocument.sanitizeTags([
                "  spaced  ",
                "a\u{01}b",
                "",
                String(repeating: "x", count: 60),
                "spaced",
                "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
            ]),
            ["spaced", "ab", String(repeating: "x", count: 48), "one", "two", "three", "four", "five", "six", "seven"]
        )
        let event = try PublicDocument.buildEvent(
            note: makeNote(title: "\u{07}", tags: ["  spaced  ", "a\u{01}b"]),
            identityPriv: privBytes,
            createdAt: 100,
            publishedAt: 90
        )
        XCTAssertEqual(event.tags, [
            ["d", noteId],
            ["published_at", "90"],
            ["t", "spaced"],
            ["t", "ab"],
            ["client", "markdown-city"],
        ])
    }

    func testRejectsInvalidIdOversizedContentAndOversizedEvent() {
        XCTAssertThrowsError(try PublicDocument.buildEvent(
            note: makeNote(id: "Not A Slug"),
            identityPriv: privBytes,
            createdAt: 10,
            publishedAt: 10
        )) { error in
            XCTAssertEqual((error as? PublicDocument.PublishError)?.code, .invalidNote)
        }
        let bigBody = String(repeating: "a", count: PublicDocument.maxContentBytes + 1)
        XCTAssertThrowsError(try PublicDocument.buildEvent(
            note: makeNote(body: bigBody),
            identityPriv: privBytes,
            createdAt: 10,
            publishedAt: 10
        )) { error in
            XCTAssertEqual((error as? PublicDocument.PublishError)?.code, .contentTooLarge)
        }
        let controlBody = String(repeating: "\u{01}", count: 30000)
        XCTAssertThrowsError(try PublicDocument.buildEvent(
            note: makeNote(body: controlBody),
            identityPriv: privBytes,
            createdAt: 10,
            publishedAt: 10
        )) { error in
            XCTAssertEqual((error as? PublicDocument.PublishError)?.code, .eventTooLarge)
        }
    }

    func testPublishToWriteRelaysReturnsNaddrAndHints() async throws {
        let transport = FakeRelayTransport()
        let relays = ["wss://relay-a.example", "wss://relay-b.example"]
        let result = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.createdAt, 1_766_700_100)
        XCTAssertEqual(result.publishedAt, 1_766_700_100)
        XCTAssertEqual(result.relays.map { $0.ok }, [true, true])
        XCTAssertEqual(result.relayHints, relays)
        let expectedNaddr = PublicDocument.encodeNaddr(identifier: noteId, pubkeyHex: pubkey, kind: 30023, relays: relays)
        XCTAssertEqual(result.naddr, expectedNaddr)
        XCTAssertEqual(result.shareURL, "https://markdown.city/#/a/" + (expectedNaddr ?? ""))
        for relay in relays {
            let published = transport.published(relay)
            XCTAssertEqual(published.count, 1)
            let event = try XCTUnwrap(NostrEvent.parse(json: published[0]))
            XCTAssertEqual(event.id, result.eventId)
            XCTAssertEqual(event.pubkey, pubkey)
            XCTAssertTrue(event.verify())
            XCTAssertTrue(event.tags.contains(["d", noteId]))
            XCTAssertTrue(event.tags.contains(["published_at", String(result.publishedAt)]))
        }
    }

    func testRepublishBumpsCreatedAtAndPreservesPublishedAt() async throws {
        let transport = FakeRelayTransport()
        let relay = "wss://relay-a.example"
        let old = try PublicDocument.buildEvent(
            note: makeNote(title: "Old Title", body: "# Old"),
            identityPriv: privBytes,
            createdAt: 1_766_700_200,
            publishedAt: 1_766_000_000
        )
        _ = try await transport.publish(eventJson: old.signedJSON(), to: relay)
        let result = await PublicDocument.publish(
            note: makeNote(title: "New Title", body: "# New"),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.createdAt, 1_766_700_201)
        XCTAssertEqual(result.publishedAt, 1_766_000_000)
        XCTAssertNotEqual(result.eventId, old.id)
        let published = transport.published(relay)
        XCTAssertEqual(published.count, 2)
        let newer = try XCTUnwrap(published.compactMap { NostrEvent.parse(json: $0) }.first { $0.id == result.eventId })
        XCTAssertEqual(newer.createdAt, 1_766_700_201)
        XCTAssertTrue(newer.tags.contains(["published_at", "1766000000"]))
        XCTAssertEqual(newer.content, "# New")
        XCTAssertTrue(newer.verify())
    }

    func testUsesNoteUpdateTimeWhenNewerThanNow() async {
        let transport = FakeRelayTransport()
        let result = await PublicDocument.publish(
            note: makeNote(updatedAt: 1_766_800_000_000),
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.createdAt, 1_766_800_000)
        XCTAssertEqual(result.publishedAt, 1_766_700_100)
    }

    func testPartialSuccessLimitsRelayHintsAndReportsFailures() async {
        let relays = ["wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example", "wss://r5.example"]
        let transport = FakeRelayTransport(failing: ["wss://r2.example"])
        let result = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.relays.map { $0.relay }, relays)
        XCTAssertEqual(result.relays.map { $0.ok }, [true, false, true, true, true])
        XCTAssertEqual(result.relays[1].error, "connect failed: host unreachable")
        XCTAssertEqual(result.relayHints, ["wss://r1.example", "wss://r3.example", "wss://r4.example", "wss://r5.example"])
        let expectedNaddr = PublicDocument.encodeNaddr(
            identifier: noteId,
            pubkeyHex: pubkey,
            kind: 30023,
            relays: result.relayHints
        )
        XCTAssertEqual(result.naddr, expectedNaddr)
    }

    func testFailsCleanlyWhenEveryRelayRejects() async {
        let relays = ["wss://r1.example", "wss://r2.example"]
        let transport = FakeRelayTransport(publishFailing: Set(relays))
        let result = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.code, "publish-failed")
        XCTAssertEqual(result.message, "Couldn't publish to any relay.")
        XCTAssertEqual(result.relays.count, 2)
        XCTAssertTrue(result.relays.allSatisfy { !$0.ok && $0.error == "connect failed: host unreachable" })
        XCTAssertTrue(result.naddr.isEmpty)
    }

    func testRejectsDeletedOversizedInvalidAndNoRelayInputsWithoutPublishing() async {
        let transport = FakeRelayTransport()
        let relay = "wss://relay-a.example"

        let deleted = await PublicDocument.publish(
            note: makeNote(deleted: true),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_000_000_000
        )
        XCTAssertFalse(deleted.ok)
        XCTAssertEqual(deleted.code, "invalid-note")

        let oversized = await PublicDocument.publish(
            note: makeNote(body: String(repeating: "a", count: PublicDocument.maxContentBytes + 1)),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_000_000_000
        )
        XCTAssertFalse(oversized.ok)
        XCTAssertEqual(oversized.code, "content-too-large")

        let invalid = await PublicDocument.publish(
            note: makeNote(id: "bad id"),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_000_000_000
        )
        XCTAssertFalse(invalid.ok)
        XCTAssertEqual(invalid.code, "invalid-note")

        let noRelays = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: [],
            transport: transport,
            nowMs: 1_000_000_000
        )
        XCTAssertFalse(noRelays.ok)
        XCTAssertEqual(noRelays.code, "no-relays")
        XCTAssertTrue(transport.published(relay).isEmpty)
    }

    func testLookupFailureDoesNotPublish() async {
        let relays = ["wss://r1.example", "wss://r2.example"]
        let transport = FakeRelayTransport(failing: Set(relays))
        let result = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.code, "lookup-failed")
        XCTAssertEqual(result.message, "Couldn't check whether this note was already published. Try again.")
        XCTAssertEqual(result.relays.count, 2)
        XCTAssertTrue(result.relays.allSatisfy { !$0.ok })
        for relay in relays { XCTAssertTrue(transport.published(relay).isEmpty) }
    }

    func testUnchangedContentDoesNotPublishAgain() async {
        let transport = FakeRelayTransport()
        let relay = "wss://relay-a.example"
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(first.ok)
        XCTAssertFalse(first.unchanged)
        let callsBefore = transport.published(relay).count
        let second = await PublicDocument.publish(
            note: makeNote(updatedAt: 1_766_700_500_000),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_600_000
        )
        XCTAssertTrue(second.ok)
        XCTAssertTrue(second.unchanged)
        XCTAssertEqual(second.eventId, first.eventId)
        XCTAssertEqual(second.createdAt, first.createdAt)
        XCTAssertEqual(second.publishedAt, first.publishedAt)
        XCTAssertEqual(second.naddr, first.naddr)
        XCTAssertEqual(second.relays, [PublicDocument.RelayOutcome(relay: relay, ok: true, error: nil)])
        XCTAssertEqual(transport.published(relay).count, callsBefore)
    }

    func testUnchangedComparisonIgnoresTransportFields() async throws {
        let transport = FakeRelayTransport()
        let relay = "wss://relay-a.example"
        let old = try PublicDocument.buildEvent(
            note: makeNote(),
            identityPriv: privBytes,
            createdAt: 1_700_000_000,
            publishedAt: 1_600_000_000
        )
        _ = try await transport.publish(eventJson: old.signedJSON(), to: relay)
        let result = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(result.ok)
        XCTAssertTrue(result.unchanged)
        XCTAssertEqual(result.eventId, old.id)
        XCTAssertEqual(result.createdAt, 1_700_000_000)
        XCTAssertEqual(result.publishedAt, 1_600_000_000)
        XCTAssertEqual(transport.published(relay).count, 1)
    }

    func testChangedTagsPublishNewEvent() async {
        let transport = FakeRelayTransport()
        let relay = "wss://relay-a.example"
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(first.ok)
        let changed = await PublicDocument.publish(
            note: makeNote(tags: ["markdown", "nostr", "new-tag"]),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_200_000
        )
        XCTAssertTrue(changed.ok)
        XCTAssertFalse(changed.unchanged)
        XCTAssertNotEqual(changed.eventId, first.eventId)
        XCTAssertGreaterThan(changed.createdAt, first.createdAt)
        XCTAssertEqual(changed.publishedAt, first.publishedAt)
        let stored = transport.published(relay).compactMap { NostrEvent.parse(json: $0) }
        let newer = try? XCTUnwrap(stored.first { $0.id == changed.eventId })
        XCTAssertTrue(newer?.tags.contains(["t", "new-tag"]) ?? false)
    }

    func testRetryFailedRelaysSendsExactEventAndUpdatesHints() async {
        let relays = ["wss://r1.example", "wss://r2.example", "wss://r3.example"]
        let transport = FakeRelayTransport(failing: ["wss://r2.example"])
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.relays.map { $0.ok }, [true, false, true])
        XCTAssertEqual(first.relayHints, ["wss://r1.example", "wss://r3.example"])
        let r1Before = transport.published("wss://r1.example").count
        let r3Before = transport.published("wss://r3.example").count
        transport.setFailing([])
        let retried = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            expectedPubkey: pubkey,
            expectedD: noteId
        )
        XCTAssertTrue(retried.ok)
        XCTAssertFalse(retried.unchanged)
        XCTAssertEqual(retried.eventId, first.eventId)
        XCTAssertEqual(retried.createdAt, first.createdAt)
        XCTAssertEqual(retried.publishedAt, first.publishedAt)
        XCTAssertEqual(retried.eventJson, first.eventJson)
        XCTAssertEqual(retried.relays.map { $0.ok }, [true, true, true])
        XCTAssertEqual(retried.relayHints, ["wss://r1.example", "wss://r3.example", "wss://r2.example"])
        XCTAssertEqual(transport.published("wss://r2.example"), [first.eventJson])
        XCTAssertEqual(transport.published("wss://r1.example").count, r1Before)
        XCTAssertEqual(transport.published("wss://r3.example").count, r3Before)
        XCTAssertEqual(retried.naddr, PublicDocument.encodeNaddr(identifier: noteId, pubkeyHex: pubkey, kind: 30023, relays: retried.relayHints))
    }

    func testRetryStillFailsKeepsGaps() async {
        let relays = ["wss://r1.example", "wss://r2.example"]
        let transport = FakeRelayTransport(failing: ["wss://r2.example"])
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: relays,
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(first.ok)
        let retried = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport
        )
        XCTAssertTrue(retried.ok)
        XCTAssertEqual(retried.eventId, first.eventId)
        XCTAssertEqual(retried.relays.map { $0.ok }, [true, false])
        XCTAssertEqual(retried.relayHints, ["wss://r1.example"])
        XCTAssertEqual(retried.naddr, first.naddr)
    }

    func testRetryRejectsWrongAuthorOrNote() async {
        let relay = "wss://r1.example"
        let transport = FakeRelayTransport()
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: [relay],
            transport: transport,
            nowMs: 1_766_700_100_000
        )
        XCTAssertTrue(first.ok)
        let wrongAuthor = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            expectedPubkey: String(repeating: "00", count: 32)
        )
        XCTAssertFalse(wrongAuthor.ok)
        XCTAssertEqual(wrongAuthor.code, "invalid-note")
        let wrongNote = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            expectedD: "another-note"
        )
        XCTAssertFalse(wrongNote.ok)
        XCTAssertEqual(wrongNote.code, "invalid-note")
        XCTAssertEqual(transport.published(relay).count, 1)
    }
}
