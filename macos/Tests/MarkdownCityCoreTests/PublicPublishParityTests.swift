import XCTest
@testable import MarkdownCityCore

final class TestClockBox {
    var now: Int64
    init(_ value: Int64) { self.now = value }
}

final class BoolBox {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

final class ProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PublicDocument.PublishProgress] = []
    func append(_ progress: PublicDocument.PublishProgress) {
        lock.lock()
        items.append(progress)
        lock.unlock()
    }
    var all: [PublicDocument.PublishProgress] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class DeferredPublishTransport: RelayTransport {
    private let lock = NSLock()
    private var started: [String] = []
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    let inner = FakeRelayTransport()

    func publish(eventJson: String, to relayUrl: String) async throws -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            started.append(relayUrl)
            waiters[relayUrl] = continuation
            lock.unlock()
        }
        return try await inner.publish(eventJson: eventJson, to: relayUrl)
    }

    func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        try await inner.fetch(filterJson: filterJson, from: relayUrl)
    }

    func hasStarted(_ relay: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return started.contains(relay)
    }

    func release(_ relay: String) {
        lock.lock()
        let continuation = waiters.removeValue(forKey: relay)
        lock.unlock()
        continuation?.resume()
    }
}

final class PublicPublishParityTests: XCTestCase {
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

    private func tempDir(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "/mc-publish-parity-" + name + "-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func tlv(_ records: [(UInt8, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = []
        for (type, value) in records {
            out.append(type)
            out.append(UInt8(value.count))
            out.append(contentsOf: value)
        }
        return out
    }

    private func descriptorJSON(server: String, hash: String) -> String {
        "{\"url\":\"" + server + "/" + hash + ".png\",\"sha256\":\"" + hash + "\",\"size\":" + String(BlossomTests.png.count) + ",\"type\":\"image/png\",\"uploaded\":1766700000}"
    }

    // MARK: metadata, language, references

    func testMetadataLanguageTagsAndReferenceTags() throws {
        let pubBytes = Hex.decode(pubkey)!
        let noteHex = String(repeating: "11", count: 32)
        let npub = Bech32.encode(hrp: "npub", data: pubBytes)
        let noteCode = Bech32.encode(hrp: "note", data: Hex.decode(noteHex)!)
        let nevent = Bech32.encode(hrp: "nevent", data: tlv([
            (0, Hex.decode(String(repeating: "22", count: 32))!),
            (1, Array("wss://hint.example".utf8)),
            (2, pubBytes),
            (3, [0, 0, 0, 1]),
        ]))
        let nprofile = Bech32.encode(hrp: "nprofile", data: tlv([
            (0, pubBytes),
            (1, Array("wss://profile.example".utf8)),
        ]))
        let naddr = try XCTUnwrap(PublicDocument.encodeNaddr(identifier: "doc-1", pubkeyHex: pubkey, kind: 30023, relays: ["wss://doc.example"]))
        let refBody = [
            "# References",
            "",
            "nostr:" + npub,
            "nostr:" + npub,
            "nostr:" + nprofile,
            "nostr:" + noteCode,
            "nostr:" + nevent,
            "nostr:" + naddr,
            "nostr:npub1notavalidentity",
            "not a reference",
        ].joined(separator: "\n")
        let hash = String(repeating: "aa", count: 32)
        let metadata = PublicDocument.PublishMetadataInput(
            summary: "  A short summary \n ",
            image: "https://cdn.example/" + hash + ".png",
            language: "fr"
        )
        let event = try PublicDocument.buildEvent(
            note: makeNote(body: refBody),
            identityPriv: privBytes,
            createdAt: 1000,
            publishedAt: 900,
            metadata: metadata
        )
        XCTAssertTrue(event.tags.contains(["summary", "A short summary"]))
        XCTAssertTrue(event.tags.contains(["image", "https://cdn.example/" + hash + ".png"]))
        XCTAssertTrue(event.tags.contains(["L", "ISO-639-1"]))
        XCTAssertTrue(event.tags.contains(["l", "fr", "ISO-639-1"]))
        XCTAssertFalse(event.tags.contains(["language", "fr"]))
        XCTAssertEqual(event.tags.filter { $0.first == "p" }, [["p", pubkey, "wss://profile.example"]])
        XCTAssertTrue(event.tags.contains(["e", noteHex]))
        XCTAssertTrue(event.tags.contains(["e", String(repeating: "22", count: 32), "wss://hint.example"]))
        XCTAssertTrue(event.tags.contains(["a", "30023:" + pubkey + ":doc-1", "wss://doc.example"]))
        XCTAssertEqual(event.tags.filter { $0.first == "e" }.count, 2)
        XCTAssertEqual(event.tags.filter { $0.first == "a" }.count, 1)
        XCTAssertTrue(event.verify())
    }

    func testMetadataOmittedClampedAndValidated() throws {
        let plain = try PublicDocument.buildEvent(note: makeNote(), identityPriv: privBytes, createdAt: 100, publishedAt: 90)
        XCTAssertFalse(plain.tags.contains { ["summary", "image", "L", "l"].contains($0.first ?? "") })
        let longSummary = String(repeating: "é", count: 200)
        let clamped = try PublicDocument.buildEvent(
            note: makeNote(),
            identityPriv: privBytes,
            createdAt: 100,
            publishedAt: 90,
            metadata: PublicDocument.PublishMetadataInput(summary: longSummary, image: "", language: "en")
        )
        let summaryTag = clamped.tags.first { $0.first == "summary" }
        XCTAssertEqual(summaryTag?.last, String(repeating: "é", count: 150))
        XCTAssertLessThanOrEqual(summaryTag?.last?.utf8.count ?? 0, 300)
        XCTAssertTrue(clamped.tags.contains(["l", "en", "ISO-639-1"]))
        for image in ["http://cdn.example/" + String(repeating: "aa", count: 32) + ".png", "https://user:pass@cdn.example/a.png", "javascript:alert(1)"] {
            XCTAssertThrowsError(try PublicDocument.normalizeMetadata(PublicDocument.PublishMetadataInput(image: image))) { error in
                XCTAssertEqual((error as? PublicDocument.PublishError)?.code, .invalidNote)
            }
        }
        for language in ["eng", "1a", "english", "en-US"] {
            XCTAssertThrowsError(try PublicDocument.normalizeMetadata(PublicDocument.PublishMetadataInput(language: language))) { error in
                XCTAssertEqual((error as? PublicDocument.PublishError)?.code, .invalidNote)
            }
        }
        XCTAssertEqual(try PublicDocument.normalizeMetadata(nil), .empty)
        XCTAssertEqual(try PublicDocument.normalizeMetadata(PublicDocument.PublishMetadataInput(summary: " s ", image: "", language: "")), PublicDocument.PublishMetadata(summary: "s", image: "", language: ""))
    }

    func testReferenceBoundsAndMalformedReferencesIgnored() throws {
        let manyTags = (0..<10).map { "topic" + String($0) }
        var lines = ["# Many"]
        for i in 0..<60 {
            if let naddr = PublicDocument.encodeNaddr(identifier: "ref-" + String(i), pubkeyHex: pubkey, kind: 30023, relays: []) {
                lines.append("nostr:" + naddr)
            }
        }
        let event = try PublicDocument.buildEvent(
            note: makeNote(body: lines.joined(separator: "\n"), tags: manyTags),
            identityPriv: privBytes,
            createdAt: 100,
            publishedAt: 90,
            metadata: PublicDocument.PublishMetadataInput(summary: "s", image: "https://cdn.example/" + String(repeating: "bb", count: 32) + ".png", language: "en")
        )
        XCTAssertLessThanOrEqual(event.tags.count, 100)
        let aCount = event.tags.filter { $0.first == "a" }.count
        XCTAssertLessThanOrEqual(aCount, PublicDocument.maxReferenceTags)
        XCTAssertGreaterThan(aCount, 10)
        let malformed = ["nostr:note1invalid", "nostr:npub1" + String(repeating: "q", count: 100), "nostr:nevent1bad", "nostr:naddr1bad"].joined(separator: " ")
        let noRefs = try PublicDocument.buildEvent(note: makeNote(body: malformed), identityPriv: privBytes, createdAt: 100, publishedAt: 90)
        XCTAssertEqual(noRefs.tags.filter { ["p", "e", "a"].contains($0.first ?? "") }, [])
    }

    func testMetadataChangesAreRealChangesForIdempotence() throws {
        let hash = String(repeating: "aa", count: 32)
        let meta = PublicDocument.PublishMetadataInput(summary: "One", image: "https://cdn.example/" + hash + ".png", language: "en")
        let event = try PublicDocument.buildEvent(note: makeNote(), identityPriv: privBytes, createdAt: 100, publishedAt: 90, metadata: meta)
        XCTAssertTrue(PublicDocument.isUnchanged(makeNote(), existing: event, metadataInput: meta))
        XCTAssertFalse(PublicDocument.isUnchanged(makeNote(), existing: event, metadataInput: PublicDocument.PublishMetadataInput(summary: "Two", image: meta.image, language: "en")))
        XCTAssertFalse(PublicDocument.isUnchanged(makeNote(), existing: event, metadataInput: PublicDocument.PublishMetadataInput(summary: "One", image: "", language: "en")))
        XCTAssertFalse(PublicDocument.isUnchanged(makeNote(), existing: event, metadataInput: PublicDocument.PublishMetadataInput(summary: "One", image: meta.image, language: "fr")))
        XCTAssertFalse(PublicDocument.isUnchanged(makeNote(), existing: event))
        let noMeta = try PublicDocument.buildEvent(note: makeNote(), identityPriv: privBytes, createdAt: 100, publishedAt: 90)
        XCTAssertTrue(PublicDocument.isUnchanged(makeNote(), existing: noMeta))
        XCTAssertTrue(PublicDocument.isUnchanged(makeNote(), existing: noMeta, metadataInput: PublicDocument.PublishMetadataInput(summary: "", image: "", language: "")))
    }

    // MARK: media mirroring and progress

    func testPublishMirrorsMediaReportsProgressAndSkipsSourceServer() async throws {
        let transport = FakeRelayTransport()
        let hash = BlossomTests.pngHash
        let source = BlossomTests.pngURL
        let http = FakeBlossomHTTP { request in
            if request.method == "POST" && request.url == "https://mirror.example/" + hash {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: "https://mirror.example", hash: hash).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let collector = ProgressCollector()
        let note = makeNote(body: "# Pic\n\n![pic](" + source + ")\n")
        let result = await PublicDocument.publish(
            note: note,
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            metadata: PublicDocument.PublishMetadataInput(summary: "Summary", language: "en"),
            mediaServers: ["https://origin.example", "https://mirror.example"],
            http: http,
            allowLoopback: false,
            onProgress: { collector.append($0) }
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.media.count, 2)
        XCTAssertEqual(result.media[0], PublicDocument.MediaOutcome(server: "https://origin.example", sha256: hash, ok: true, error: nil, url: source))
        XCTAssertEqual(result.media[1], PublicDocument.MediaOutcome(server: "https://mirror.example", sha256: hash, ok: true, error: nil, url: "https://mirror.example/" + hash + ".png"))
        XCTAssertEqual(http.calls.map { $0.method }, ["OPTIONS", "POST"])
        XCTAssertEqual(http.calls[1].url, "https://mirror.example/" + hash)
        XCTAssertEqual(String(decoding: http.calls[1].body ?? [], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), source)
        let progress = collector.all
        XCTAssertTrue(progress.contains { entry in
            if case .media(let server, _, let status, _, _) = entry { return server == "https://origin.example" && status == .start }
            return false
        })
        XCTAssertTrue(progress.contains { entry in
            if case .media(let server, _, let status, _, _) = entry { return server == "https://mirror.example" && status == .ok }
            return false
        })
        let event = try XCTUnwrap(transport.published("wss://relay-a.example").compactMap { NostrEvent.parse(json: $0) }.first)
        XCTAssertTrue(event.tags.contains(["summary", "Summary"]))
        XCTAssertTrue(event.tags.contains(["l", "en", "ISO-639-1"]))
    }

    func testPublishKeepsRelaySuccessWhenMediaMirrorFails() async throws {
        let transport = FakeRelayTransport()
        let hash = BlossomTests.pngHash
        let source = BlossomTests.pngURL
        let http = FakeBlossomHTTP { request in
            if request.method == "POST" {
                return Blossom.HTTPResponse(status: 500, headers: ["X-Reason": "maintenance"], body: Array("server busy".utf8))
            }
            if request.method == "GET" && request.url == source {
                return Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: BlossomTests.png)
            }
            return Blossom.HTTPResponse(status: 500, headers: ["X-Reason": "maintenance"], body: Array("disk full".utf8))
        }
        let note = makeNote(body: "# Pic\n\n![pic](" + source + ")\n")
        let result = await PublicDocument.publish(
            note: note,
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            mediaServers: ["https://mirror.example"],
            http: http
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.relays, [PublicDocument.RelayOutcome(relay: "wss://relay-a.example", ok: true, error: nil)])
        XCTAssertEqual(result.media.count, 1)
        XCTAssertFalse(result.media[0].ok)
        XCTAssertNil(result.media[0].url)
        XCTAssertTrue(result.media[0].error?.contains("maintenance") ?? false)
        XCTAssertEqual(result.media[0].sha256, hash)
    }

    func testRetryMirrorsFailedMediaKeepingExactEvent() async throws {
        let transport = FakeRelayTransport()
        let hash = BlossomTests.pngHash
        let source = BlossomTests.pngURL
        let failMirror = BoolBox(true)
        let http = FakeBlossomHTTP { request in
            if request.method == "POST" {
                if failMirror.value {
                    return Blossom.HTTPResponse(status: 503, headers: ["X-Reason": "later"], body: Array("busy".utf8))
                }
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: "https://mirror.example", hash: hash).utf8))
            }
            if request.method == "GET" && request.url == source {
                return Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: BlossomTests.png)
            }
            if request.method == "PUT" {
                return Blossom.HTTPResponse(status: 500, headers: ["X-Reason": "later"], body: Array("busy".utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let note = makeNote(body: "# Pic\n\n![pic](" + source + ")\n")
        let first = await PublicDocument.publish(
            note: note,
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example", "wss://relay-b.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            mediaServers: ["https://origin.example", "https://mirror.example"],
            http: http
        )
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.media.filter { !$0.ok }.count, 1)
        let callsBefore = http.calls.count
        failMirror.value = false
        let retried = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            expectedPubkey: pubkey,
            expectedD: noteId,
            previousMedia: first.media,
            identityPriv: privBytes,
            http: http,
            allowLoopback: false
        )
        XCTAssertTrue(retried.ok)
        XCTAssertEqual(retried.eventId, first.eventId)
        XCTAssertEqual(retried.eventJson, first.eventJson)
        XCTAssertEqual(retried.createdAt, first.createdAt)
        XCTAssertEqual(retried.publishedAt, first.publishedAt)
        XCTAssertEqual(retried.relays, first.relays)
        XCTAssertTrue(retried.media.allSatisfy { $0.ok })
        XCTAssertEqual(retried.media.first { $0.server == "https://mirror.example" }?.url, "https://mirror.example/" + hash + ".png")
        let newCalls = http.calls.dropFirst(callsBefore)
        XCTAssertEqual(newCalls.map { $0.method }, ["OPTIONS", "POST"])
        XCTAssertEqual(newCalls.map { $0.url }, ["https://mirror.example/" + hash, "https://mirror.example/" + hash])
    }

    func testMediaRetrySigningUnavailableAndNonBlossomIgnored() async throws {
        let transport = FakeRelayTransport()
        let hash = BlossomTests.pngHash
        let source = BlossomTests.pngURL
        let http = FakeBlossomHTTP { _ in Blossom.HTTPResponse(status: 404) }
        let nonBlossom = await PublicDocument.publish(
            note: makeNote(body: "![bad](https://tracker.example/pixel.png)"),
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            mediaServers: ["https://mirror.example"],
            http: http
        )
        XCTAssertTrue(nonBlossom.ok)
        XCTAssertEqual(nonBlossom.media, [])
        XCTAssertEqual(http.calls.count, 0)
        let noServers = await PublicDocument.publish(
            note: makeNote(body: "![pic](" + source + ")"),
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            mediaServers: [],
            http: http
        )
        XCTAssertTrue(noServers.ok)
        XCTAssertEqual(noServers.media, [])
        XCTAssertEqual(http.calls.count, 0)
        let first = await PublicDocument.publish(
            note: makeNote(id: "0f8fad5b-d9cb-469f-a165-70867728950f", body: "![pic](" + source + ")"),
            identityPriv: privBytes,
            writeRelays: ["wss://relay-a.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            mediaServers: ["https://origin.example"],
            http: http
        )
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.media.count, 1)
        let failed = PublicDocument.MediaOutcome(server: "https://origin.example", sha256: hash, ok: false, error: "busy", url: nil)
        let retried = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            previousMedia: [failed],
            identityPriv: nil,
            http: http
        )
        XCTAssertTrue(retried.ok)
        XCTAssertEqual(retried.media.first?.ok, false)
        XCTAssertEqual(retried.media.first?.error, "Signing key unavailable.")
        XCTAssertNil(retried.media.first?.url)
    }

    func testLiveProgressReportsErrorsAndRetryOnlyFailedRelays() async throws {
        let transport = FakeRelayTransport(failing: ["wss://r2.example"])
        let firstCollector = ProgressCollector()
        let first = await PublicDocument.publish(
            note: makeNote(),
            identityPriv: privBytes,
            writeRelays: ["wss://r1.example", "wss://r2.example"],
            transport: transport,
            nowMs: 1_766_700_100_000,
            onProgress: { firstCollector.append($0) }
        )
        XCTAssertTrue(first.ok)
        let firstProgress = firstCollector.all
        XCTAssertTrue(firstProgress.contains { if case .relay(let relay, let status, _) = $0 { return relay == "wss://r2.example" && status == .error }; return false })
        XCTAssertTrue(firstProgress.contains { if case .lookupDone(let count, let found) = $0 { return count == 2 && !found }; return false })
        transport.setFailing([])
        let retryCollector = ProgressCollector()
        let retried = await PublicDocument.retry(
            eventJson: first.eventJson,
            previousRelays: first.relays,
            transport: transport,
            onProgress: { retryCollector.append($0) }
        )
        XCTAssertTrue(retried.ok)
        let retryProgress = retryCollector.all
        XCTAssertEqual(retryProgress.count, 2)
        XCTAssertTrue(retryProgress.contains { if case .relay(let relay, let status, _) = $0 { return relay == "wss://r2.example" && status == .start }; return false })
        XCTAssertTrue(retryProgress.contains { if case .relay(let relay, let status, _) = $0 { return relay == "wss://r2.example" && status == .ok }; return false })
        XCTAssertFalse(retryProgress.contains { if case .relay(let relay, _, _) = $0 { return relay == "wss://r1.example" }; return false })
    }

    func testLiveProgressCompletionOrdering() async throws {
        let transport = DeferredPublishTransport()
        let collector = ProgressCollector()
        let task = Task {
            await PublicDocument.publish(
                note: self.makeNote(),
                identityPriv: self.privBytes,
                writeRelays: ["wss://r1.example", "wss://r2.example"],
                transport: transport,
                nowMs: 1_766_700_100_000,
                onProgress: { collector.append($0) }
            )
        }
        for _ in 0..<200 {
            if transport.hasStarted("wss://r1.example") && transport.hasStarted("wss://r2.example") { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(transport.hasStarted("wss://r1.example"))
        XCTAssertTrue(transport.hasStarted("wss://r2.example"))
        let before = collector.all
        XCTAssertTrue(before.contains { if case .relay(let relay, let status, _) = $0 { return remoteStatus(relay, status) == "wss://r1.example:start" }; return false })
        XCTAssertTrue(before.contains { if case .relay(let relay, let status, _) = $0 { return remoteStatus(relay, status) == "wss://r2.example:start" }; return false })
        transport.release("wss://r2.example")
        for _ in 0..<200 {
            if let last = collector.all.last, case .relay(let relay, let status, _) = last, relay == "wss://r2.example", status == .ok { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        if let last = collector.all.last, case .relay(let relay, let status, _) = last {
            XCTAssertEqual(relay, "wss://r2.example")
            XCTAssertEqual(status, .ok)
        } else {
            XCTFail("expected r2 completion progress")
        }
        transport.release("wss://r1.example")
        let result = await task.value
        XCTAssertTrue(result.ok)
        if let last = collector.all.last, case .relay(let relay, let status, _) = last {
            XCTAssertEqual(relay, "wss://r1.example")
            XCTAssertEqual(status, .ok)
        } else {
            XCTFail("expected r1 completion progress")
        }
    }

    private func remoteStatus(_ relay: String, _ status: PublicDocument.PublishStageStatus) -> String {
        relay + ":" + status.rawValue
    }

    // MARK: published-vs-local compare

    func testDiffLinesAndComparePublishedState() throws {
        let diff = PublicDocument.diffLines(before: "a\nb\nc", after: "a\nB\nc\nd")
        XCTAssertEqual(diff.filter { $0.kind == .same }.map { $0.text }, ["a", "c"])
        XCTAssertTrue(diff.contains(PublicDocument.DiffLine(kind: .removed, text: "b")))
        XCTAssertTrue(diff.contains(PublicDocument.DiffLine(kind: .added, text: "B")))
        XCTAssertTrue(diff.contains(PublicDocument.DiffLine(kind: .added, text: "d")))
        XCTAssertEqual(diff.count, 5)
        XCTAssertEqual(PublicDocument.diffLines(before: "", after: ""), [])
        XCTAssertEqual(PublicDocument.diffLines(before: "", after: "x"), [PublicDocument.DiffLine(kind: .added, text: "x")])
        XCTAssertEqual(PublicDocument.diffLines(before: "x", after: ""), [PublicDocument.DiffLine(kind: .removed, text: "x")])
        let bigA = (0..<401).map { "a" + String($0) }.joined(separator: "\n")
        let bigB = (0..<401).map { "b" + String($0) }.joined(separator: "\n")
        let bigDiff = PublicDocument.diffLines(before: bigA, after: bigB)
        XCTAssertEqual(bigDiff.count, 802)
        XCTAssertTrue(bigDiff.allSatisfy { $0.kind == .removed || $0.kind == .added })

        let state = PublicDocument.PublishState(
            eventId: String(repeating: "a", count: 64),
            d: noteId,
            createdAt: 1000,
            publishedAt: 900,
            naddr: "naddr1test",
            relayHints: ["wss://relay.example"],
            relays: [PublicDocument.RelayOutcome(relay: "wss://relay.example", ok: true, error: nil)],
            media: [],
            eventJson: "{}",
            title: "Launch Notes",
            body: body,
            tags: ["markdown", "nostr"],
            metadata: PublicDocument.PublishMetadata(summary: "A summary", image: "", language: "en"),
            publishedLocallyAt: 1_000_000
        )
        let note = makeNote()
        let same = try PublicDocument.comparePublishedState(state: state, note: note)
        XCTAssertFalse(same.changed)
        XCTAssertEqual(same.changes, [])
        XCTAssertEqual(same.addedLines, 0)
        XCTAssertEqual(same.removedLines, 0)
        XCTAssertFalse(try PublicDocument.comparePublishedState(state: state, note: makeNote(title: "  Launch\tNotes  ")).changed)
        XCTAssertFalse(try PublicDocument.comparePublishedState(state: state, note: makeNote(tags: ["  markdown  ", "nostr", "nostr"])).changed)
        let bodyChanged = try PublicDocument.comparePublishedState(state: state, note: makeNote(body: body + "New line\n"))
        XCTAssertTrue(bodyChanged.changed)
        XCTAssertEqual(bodyChanged.changes, ["body"])
        XCTAssertEqual(bodyChanged.addedLines, 1)
        XCTAssertEqual(bodyChanged.removedLines, 0)
        let all = try PublicDocument.comparePublishedState(
            state: state,
            note: makeNote(title: "Renamed", tags: ["other"]),
            metadataInput: PublicDocument.PublishMetadataInput(summary: "New summary", image: "https://cdn.example/" + String(repeating: "ab", count: 32) + ".png", language: "fr")
        )
        XCTAssertTrue(all.changed)
        XCTAssertEqual(all.changes, ["title", "tags", "summary", "cover image", "language"])
        var emptyState = state
        emptyState.metadata = .empty
        XCTAssertFalse(try PublicDocument.comparePublishedState(state: emptyState, note: note, metadataInput: PublicDocument.PublishMetadataInput(summary: "", image: "", language: "" )).changed)
    }

    // MARK: SyncEngine kind 10063

    func testSyncPublishesMediaListAndStaysClean() async throws {
        let dir = try tempDir("media-publish")
        let identity = SyncEngine.newIdentity()
        let clock = TestClockBox(1_700_000_000_000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now })
        try engine.setRelayEntries([RelayEntry(url: "wss://relay.test")])
        try engine.setMediaServers(["https://b.example", "https://a.example"])
        XCTAssertTrue(engine.mediaListDirty)
        let net = TestRelayNetwork()
        _ = await engine.sync(client: net)
        let events = net.published("wss://relay.test", kind: 10063)
        XCTAssertEqual(events.count, 1)
        let event = try XCTUnwrap(NostrEvent.parse(json: events[0]))
        XCTAssertEqual(event.tags, [["server", "https://b.example"], ["server", "https://a.example"]])
        XCTAssertEqual(event.content, "")
        XCTAssertFalse(engine.mediaListDirty)
        XCTAssertEqual(engine.mediaLastSyncedAt, 1_700_000_000_000)
        _ = await engine.sync(client: net)
        XCTAssertEqual(net.published("wss://relay.test", kind: 10063).count, 1)
    }

    func testSyncMediaListClearingDoesNotPublishOrReimportStaleRemote() async throws {
        let dir = try tempDir("media-clear")
        let identity = SyncEngine.newIdentity()
        let clock = TestClockBox(1_700_000_000_000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, allowLoopbackBlossom: true)
        try engine.setRelayEntries([RelayEntry(url: "wss://relay.test")])
        let stale = try Blossom.makeSignedServerListEvent(
            servers: ["https://stale.example"],
            identityPriv: identity,
            identityPubHex: engine.identityPubHex,
            createdAt: 100,
            allowLoopback: true
        )
        let net = TestRelayNetwork()
        net.seed([stale], on: ["wss://relay.test"])
        try engine.setMediaServers([])
        XCTAssertFalse(engine.mediaListDirty)
        _ = await engine.sync(client: net)
        XCTAssertEqual(engine.readMediaServers(), [])
        XCTAssertEqual(net.published("wss://relay.test", kind: 10063).count, 0)
    }

    func testSyncMediaListThinRemoteMergedAndRepublished() async throws {
        let dir = try tempDir("media-thin")
        let identity = SyncEngine.newIdentity()
        let clock = TestClockBox(1_700_000_000_000)
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: identity, now: { clock.now }, allowLoopbackBlossom: true)
        try engine.setRelayEntries([RelayEntry(url: "wss://relay.test")])
        let local = ["https://local1.example", "https://local2.example", "https://local3.example", "https://local4.example"]
        try engine.setMediaServers(local)
        let thin = try Blossom.makeSignedServerListEvent(
            servers: ["https://remote.example"],
            identityPriv: identity,
            identityPubHex: engine.identityPubHex,
            createdAt: 1_700_000_100,
            allowLoopback: true
        )
        let net = TestRelayNetwork()
        net.seed([thin], on: ["wss://relay.test"])
        _ = await engine.sync(client: net)
        let expected = ["https://remote.example"] + local
        XCTAssertEqual(engine.readMediaServers(), expected)
        XCTAssertFalse(engine.mediaListDirty)
        let published = net.published("wss://relay.test", kind: 10063).compactMap { NostrEvent.parse(json: $0) }
        let latest = try XCTUnwrap(published.max { $0.createdAt < $1.createdAt })
        XCTAssertEqual(latest.tags, expected.map { ["server", $0] })
        XCTAssertEqual(latest.createdAt, 1_700_000_101)
    }

    func testSyncMediaListAdoptsRemoteAndLocalDirtyWins() async throws {
        let dirA = try tempDir("media-adopt")
        let identity = SyncEngine.newIdentity()
        let clock = TestClockBox(1_700_000_000_000)
        let engineA = try SyncEngine(store: try SQLiteStore(path: dirA + "/s.sqlite"), identityPriv: identity, now: { clock.now }, allowLoopbackBlossom: true)
        try engineA.setRelayEntries([RelayEntry(url: "wss://relay.test")])
        let remote = try Blossom.makeSignedServerListEvent(
            servers: ["https://x.example", "https://y.example"],
            identityPriv: identity,
            identityPubHex: engineA.identityPubHex,
            createdAt: 1_700_000_000,
            allowLoopback: true
        )
        let net = TestRelayNetwork()
        net.seed([remote], on: ["wss://relay.test"])
        _ = await engineA.sync(client: net)
        XCTAssertEqual(engineA.readMediaServers(), ["https://x.example", "https://y.example"])
        XCTAssertFalse(engineA.mediaListDirty)

        clock.now += 5000
        try engineA.setMediaServers(["https://z.example", "https://x.example"])
        _ = await engineA.sync(client: net)
        XCTAssertEqual(engineA.readMediaServers(), ["https://z.example", "https://x.example"])
        XCTAssertFalse(engineA.mediaListDirty)
        let published = net.published("wss://relay.test", kind: 10063).compactMap { NostrEvent.parse(json: $0) }
        let latest = try XCTUnwrap(published.max { $0.createdAt < $1.createdAt })
        XCTAssertEqual(latest.tags, [["server", "https://z.example"], ["server", "https://x.example"]])

        let dirB = try tempDir("media-local-wins")
        let clockB = TestClockBox(1_700_000_000_000)
        let engineB = try SyncEngine(store: try SQLiteStore(path: dirB + "/s.sqlite"), identityPriv: identity, now: { clockB.now }, allowLoopbackBlossom: true)
        try engineB.setRelayEntries([RelayEntry(url: "wss://relay.test")])
        let oldRemote = try Blossom.makeSignedServerListEvent(
            servers: ["https://old.example"],
            identityPriv: identity,
            identityPubHex: engineB.identityPubHex,
            createdAt: 1_600_000_000,
            allowLoopback: true
        )
        let netB = TestRelayNetwork()
        netB.seed([oldRemote], on: ["wss://relay.test"])
        try engineB.setMediaServers(["https://new.example"])
        _ = await engineB.sync(client: netB)
        XCTAssertEqual(engineB.readMediaServers(), ["https://new.example"])
        XCTAssertFalse(engineB.mediaListDirty)
        let latestB = try XCTUnwrap(netB.published("wss://relay.test", kind: 10063).compactMap { NostrEvent.parse(json: $0) }.max { $0.createdAt < $1.createdAt })
        XCTAssertEqual(latestB.tags, [["server", "https://new.example"]])
    }

    func testSetMediaServersValidationAndBounds() throws {
        let dir = try tempDir("media-validate")
        let engine = try SyncEngine(store: try SQLiteStore(path: dir + "/s.sqlite"), identityPriv: SyncEngine.newIdentity())
        XCTAssertThrowsError(try engine.setMediaServers(["http://blossom.example"])) { error in
            XCTAssertTrue(error.localizedDescription.contains("Invalid Blossom server URL"))
        }
        let seventeen = (0..<17).map { "https://s" + String($0) + ".example" }
        XCTAssertThrowsError(try engine.setMediaServers(seventeen)) { error in
            XCTAssertTrue(error.localizedDescription.contains("At most 16"))
        }
        XCTAssertEqual(try engine.setMediaServers(["https://ok.example", "https://ok.example"]), ["https://ok.example"])
        XCTAssertEqual(engine.readMediaServers(), ["https://ok.example"])
    }

    // MARK: AppModel

    @MainActor
    private func makeModel(
        _ name: String,
        transport: RelayTransport? = nil,
        http: Blossom.HTTPClient? = nil,
        nowMs: @escaping () -> Int64 = { 1_766_700_100_000 }
    ) throws -> AppModel {
        let dbPath = NSTemporaryDirectory() + "/mc-publish-parity-model-" + name + "-" + UUID().uuidString + "/markdowncity.sqlite"
        return try AppModel(dbPath: dbPath, publicPublishTransport: transport, blossomHTTP: http, nowMs: nowMs)
    }

    @MainActor
    private func waitForPublish(_ model: AppModel) async {
        for _ in 0..<400 {
            if model.publishResult != nil && !model.publishingPublicNote { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    func testAppModelPublishMetadataStateCompareAndReload() async throws {
        let transport = FakeRelayTransport()
        let model = try makeModel("state", transport: transport, nowMs: { 1_766_700_100_000 })
        model.requestNewNote()
        let id = try XCTUnwrap(model.selectedId)
        let originalBody = "# State\n\nBody text.\n"
        model.draftBody = originalBody
        model.draftTags = "tag"
        model.saveDraft()
        model.requestPublishPublic()
        XCTAssertTrue(model.showPublishConfirm)
        model.publishSummary = "  Summary  "
        model.publishCoverImage = "https://cdn.example/" + BlossomTests.pngHash + ".png"
        model.publishLanguage = "en"
        XCTAssertEqual(model.publishMetadataError, "")
        XCTAssertTrue(model.publishConfirmMessage.contains("No Blossom media servers are configured"))
        model.confirmPublishPublic()
        XCTAssertFalse(model.showPublishConfirm)
        await waitForPublish(model)
        let result = try XCTUnwrap(model.publishResult)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(model.getPublishMetadata(noteId: id), PublicDocument.PublishMetadata(summary: "Summary", image: "https://cdn.example/" + BlossomTests.pngHash + ".png", language: "en"))
        let state = try XCTUnwrap(model.getPublishState(noteId: id))
        XCTAssertEqual(state.eventId, result.eventId)
        XCTAssertEqual(state.d, id)
        XCTAssertEqual(state.body, originalBody)
        XCTAssertEqual(state.tags, ["tag"])
        XCTAssertEqual(state.metadata.summary, "Summary")
        XCTAssertEqual(state.metadata.language, "en")
        XCTAssertEqual(state.publishedLocallyAt, 1_766_700_100_000)
        XCTAssertEqual(state.eventJson, result.eventJson)
        XCTAssertEqual(model.publishState?.eventId, result.eventId)
        let published = try XCTUnwrap(transport.published(model.publishWriteRelays[0]).compactMap { NostrEvent.parse(json: $0) }.last)
        XCTAssertTrue(published.tags.contains(["summary", "Summary"]))
        XCTAssertTrue(published.tags.contains(["image", "https://cdn.example/" + BlossomTests.pngHash + ".png"]))
        XCTAssertTrue(published.tags.contains(["L", "ISO-639-1"]))
        XCTAssertTrue(published.tags.contains(["l", "en", "ISO-639-1"]))
        XCTAssertEqual(model.statusMessage, "Published publicly — copy the share link.")

        model.draftBody = "# State\n\nChanged body.\n"
        model.saveDraft()
        let comparison = try XCTUnwrap(model.publishComparison)
        XCTAssertTrue(comparison.changed)
        XCTAssertTrue(comparison.changes.contains("body"))
        XCTAssertTrue(comparison.diff.contains { $0.kind == .added && $0.text == "Changed body." })
        XCTAssertNotNil(model.publishStateShareURL)
        model.loadPublishedVersionIntoDraft()
        XCTAssertEqual(model.draftBody, originalBody)
        XCTAssertEqual(model.draftTags, "tag")
        XCTAssertFalse(model.showPublishConfirm)
        XCTAssertFalse(model.showPublishResult)
        XCTAssertEqual(model.statusMessage, "Loaded published version into the editor (not saved).")
    }

    @MainActor
    func testAppModelPublishConfirmMessageListsMediaDestinations() async throws {
        let model = try makeModel("confirm", transport: FakeRelayTransport())
        model.requestNewNote()
        model.draftBody = "# Pic\n\n![pic](" + BlossomTests.pngURL + ")\n\n![bad](https://tracker.example/pixel.png)"
        model.saveDraft()
        model.mediaServersDraft = ["https://blossom.example"]
        model.saveMediaServers()
        model.requestPublishPublic()
        let message = model.publishConfirmMessage
        XCTAssertTrue(message.contains("Media will be copied to: https://blossom.example"))
        XCTAssertTrue(message.contains("tracker.example/pixel.png"))
        XCTAssertEqual(model.publishImageReferences.blossom.count, 1)
        XCTAssertEqual(model.publishImageReferences.nonBlossom, ["https://tracker.example/pixel.png"])
    }

    @MainActor
    func testAppModelUploadsValidatedImageAndHandlesMissingServers() async throws {
        let hash = BlossomTests.pngHash
        let http = FakeBlossomHTTP { request in
            if request.method == "PUT" && request.url == "https://blossom.example/" + hash {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: "https://blossom.example", hash: hash).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let model = try makeModel("upload", http: http)
        model.requestNewNote()
        model.draftBody = "Intro"
        model.saveDraft()
        let missing = await model.uploadEditorImage(data: BlossomTests.png, filename: "pic.png")
        XCTAssertFalse(missing)
        XCTAssertTrue(model.statusMessage.contains("No Blossom media servers"))
        model.mediaServersDraft = ["https://blossom.example"]
        model.saveMediaServers()
        let ok = await model.uploadEditorImage(data: BlossomTests.png, filename: "pic.png")
        XCTAssertTrue(ok)
        XCTAssertTrue(model.draftBody.contains("![pic](https://blossom.example/" + hash + ".png)"))
        XCTAssertFalse(model.uploadingImage)
        XCTAssertTrue(model.statusMessage.contains("Image uploaded to https://blossom.example"))
        let invalid = await model.uploadEditorImage(data: Array("<svg></svg>".utf8), filename: "bad.svg")
        XCTAssertFalse(invalid)
        XCTAssertTrue(model.statusMessage.contains("not a supported image"))
    }

    @MainActor
    func testAppModelUploadFallsBackToSecondServer() async throws {
        let hash = BlossomTests.pngHash
        let http = FakeBlossomHTTP { request in
            if request.url.contains("fail.example") {
                return Blossom.HTTPResponse(status: 500, headers: ["X-Reason": "maintenance"], body: Array("down".utf8))
            }
            if request.method == "PUT" && request.url == "https://blossom.example/" + hash {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: "https://blossom.example", hash: hash).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let model = try makeModel("upload-fallback", http: http)
        model.requestNewNote()
        model.draftBody = "Intro"
        model.saveDraft()
        model.mediaServersDraft = ["https://fail.example", "https://blossom.example"]
        model.saveMediaServers()
        let ok = await model.uploadEditorImage(data: BlossomTests.png, filename: "pic.png")
        XCTAssertTrue(ok)
        XCTAssertTrue(model.statusMessage.contains("Image uploaded to https://blossom.example"))
        XCTAssertTrue(model.draftBody.contains("![pic](https://blossom.example/" + hash + ".png)"))
    }

    @MainActor
    func testAppModelMediaServerDraftOperationsAndPersistence() throws {
        let model = try makeModel("media-settings")
        model.openSettings()
        XCTAssertTrue(model.showSettings)
        XCTAssertTrue(model.mediaServers.isEmpty)
        XCTAssertTrue(model.mediaServersDraft.isEmpty)
        model.mediaServerInput = "http://blossom.example"
        XCTAssertFalse(model.addMediaServerFromInput())
        XCTAssertTrue(model.settingsMessage.contains("Invalid Blossom server URL"))
        XCTAssertTrue(model.mediaServersDraft.isEmpty)
        model.mediaServerInput = "https://z.example/"
        XCTAssertTrue(model.addMediaServerFromInput())
        XCTAssertEqual(model.mediaServersDraft, ["https://z.example"])
        XCTAssertEqual(model.mediaServerInput, "")
        model.mediaServerInput = "https://a.example"
        XCTAssertTrue(model.addMediaServerFromInput())
        XCTAssertTrue(model.addMediaServerFromInput() == false)
        model.mediaServerInput = "https://a.example"
        XCTAssertTrue(model.addMediaServerFromInput())
        model.moveMediaServer(from: 0, to: 1)
        XCTAssertEqual(model.mediaServersDraft, ["https://a.example", "https://z.example"])
        model.removeMediaServer(at: 0)
        XCTAssertEqual(model.mediaServersDraft, ["https://z.example"])
        model.saveMediaServers()
        XCTAssertEqual(model.mediaServers, ["https://z.example"])
        XCTAssertEqual(model.mediaServersDraft, ["https://z.example"])
        XCTAssertTrue(model.mediaListDirty)
        XCTAssertTrue(model.settingsMessage.contains("Media servers saved (1)"))
        model.mediaServersDraft = []
        model.saveMediaServers()
        XCTAssertTrue(model.mediaServers.isEmpty)
        XCTAssertFalse(model.mediaListDirty)
        XCTAssertEqual(model.settingsMessage, "Media servers cleared.")
        model.reloadMediaServersDraft()
        XCTAssertTrue(model.mediaServersDraft.isEmpty)
    }
}
