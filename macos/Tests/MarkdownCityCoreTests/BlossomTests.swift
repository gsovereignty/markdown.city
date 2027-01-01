import XCTest
@testable import MarkdownCityCore

/// Deterministic in-memory HTTP client for Blossom protocol tests.
final class FakeBlossomHTTP: Blossom.HTTPClient {
    struct Call {
        let method: String
        let url: String
        let headers: [String: String]
        let body: [UInt8]?
    }

    private let lock = NSLock()
    private var storedCalls: [Call] = []
    private var handler: (Blossom.HTTPRequest) throws -> Blossom.HTTPResponse

    init(handler: @escaping (Blossom.HTTPRequest) throws -> Blossom.HTTPResponse) {
        self.handler = handler
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return storedCalls
    }

    func setHandler(_ new: @escaping (Blossom.HTTPRequest) throws -> Blossom.HTTPResponse) {
        lock.lock()
        handler = new
        lock.unlock()
    }

    func send(_ request: Blossom.HTTPRequest) async throws -> Blossom.HTTPResponse {
        lock.lock()
        storedCalls.append(Call(method: request.method, url: request.url, headers: request.headers, body: request.body))
        let fn = handler
        lock.unlock()
        return try fn(request)
    }
}

final class BlossomTests: XCTestCase {
    static let privBytes = [UInt8](repeating: 0x22, count: 32)
    static let pubkey = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    static let png: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4]
    static let pngHash = Hex.encode(sha256(png))
    static let pngURL = "https://origin.example/" + pngHash + ".png"

    func descriptorJSON(server: String, hash: String = BlossomTests.pngHash) -> String {
        "{\"url\":\"" + server + "/" + hash + ".png\",\"sha256\":\"" + hash + "\",\"size\":" + String(BlossomTests.png.count) + ",\"type\":\"image/png\",\"uploaded\":1766700000}"
    }

    func testServerURLValidationNormalizationAndCaps() {
        XCTAssertEqual(Blossom.normalizeServerURL("HTTPS://Blossom.Band/"), "https://blossom.band")
        XCTAssertEqual(Blossom.normalizeServerURL("  https://blossom.band:443/ "), "https://blossom.band")
        XCTAssertEqual(Blossom.normalizeServerURL("https://cdn.example:8443"), "https://cdn.example:8443")
        XCTAssertNil(Blossom.normalizeServerURL("http://blossom.band"))
        XCTAssertNil(Blossom.normalizeServerURL("https://blossom.band/path"))
        XCTAssertNil(Blossom.normalizeServerURL("https://blossom.band?x=1"))
        XCTAssertNil(Blossom.normalizeServerURL("https://blossom.band#frag"))
        XCTAssertNil(Blossom.normalizeServerURL("https://user:pass@blossom.band"))
        XCTAssertNil(Blossom.normalizeServerURL("https://127.0.0.1:9000"))
        XCTAssertNil(Blossom.normalizeServerURL("http://127.0.0.1:9000"))
        XCTAssertEqual(Blossom.normalizeServerURL("http://127.0.0.1:9000", allowLoopback: true), "http://127.0.0.1:9000")
        XCTAssertEqual(Blossom.normalizeServerURL("https://localhost:9000", allowLoopback: true), "https://localhost:9000")
        XCTAssertNil(Blossom.normalizeServerURL("https://localhost:9000"))
        XCTAssertNil(Blossom.normalizeServerURL(""))
        XCTAssertNil(Blossom.normalizeServerURL("https://" + String(repeating: "a", count: 3000)))
        let many = (0..<20).map { "https://s" + String($0) + ".example" }
        let list = Blossom.normalizeServerList(many, allowLoopback: false)
        XCTAssertEqual(list.count, Blossom.maxServers)
        XCTAssertEqual(Blossom.normalizeServerList(["https://b.example", "https://a.example", "https://b.example"]), ["https://b.example", "https://a.example"])
        XCTAssertFalse(Blossom.isConfigured(servers: []))
        XCTAssertFalse(Blossom.isConfigured(servers: ["http://127.0.0.1:9000"]))
        XCTAssertTrue(Blossom.isConfigured(servers: ["http://127.0.0.1:9000"], allowLoopback: true))
        XCTAssertTrue(Blossom.isConfigured(servers: ["https://blossom.band"]))
    }

    func testHashExtractionMediaURLValidationAndMimeDetection() {
        let hashA = String(repeating: "aa", count: 32)
        let hashB = String(repeating: "bb", count: 32)
        XCTAssertEqual(Blossom.extractHash("https://cdn.example/" + hashA + ".png")?.hash, hashA)
        XCTAssertEqual(Blossom.extractHash("https://cdn.example/" + hashA + ".png")?.ext, ".png")
        XCTAssertEqual(Blossom.extractHash("https://cdn.example/" + hashA + "/" + hashB + ".webp")?.hash, hashB)
        XCTAssertEqual(Blossom.extractHash("https://cdn.example/" + hashA)?.ext, "")
        XCTAssertNil(Blossom.extractHash("https://cdn.example/pixel.png"))
        XCTAssertNil(Blossom.extractHash("not a url"))
        XCTAssertTrue(Blossom.isAllowedMediaURL("https://cdn.example/" + hashA + ".png"))
        XCTAssertFalse(Blossom.isAllowedMediaURL("http://cdn.example/" + hashA + ".png"))
        XCTAssertTrue(Blossom.isAllowedMediaURL("http://127.0.0.1:9000/" + hashA + ".png", allowLoopback: true))
        XCTAssertFalse(Blossom.isAllowedMediaURL("https://user@cdn.example/a.png"))
        XCTAssertFalse(Blossom.isAllowedMediaURL("https://192.168.1.2/a.png"))
        XCTAssertFalse(Blossom.isAllowedMediaURL("javascript:alert(1)"))
        XCTAssertEqual(Blossom.detectImageMime([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 1]), "image/png")
        XCTAssertEqual(Blossom.detectImageMime([0xff, 0xd8, 0xff, 0xe0, 0, 1]), "image/jpeg")
        XCTAssertEqual(Blossom.detectImageMime(Array("GIF89a1234".utf8)), "image/gif")
        XCTAssertEqual(Blossom.detectImageMime(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8)), "image/webp")
        XCTAssertEqual(Blossom.detectImageMime([0, 0, 0, 24] + Array("ftyp".utf8) + Array("avif".utf8)), "image/avif")
        XCTAssertNil(Blossom.detectImageMime(Array("<svg xmlns=\"x\"></svg>".utf8)))
        XCTAssertNil(Blossom.normalizeImageMime("image/svg+xml"))
        XCTAssertEqual(Blossom.normalizeImageMime("Image/PNG; charset=binary"), "image/png")
        XCTAssertThrowsError(try Blossom.validateImageUpload([], declaredMime: "image/png")) { error in
            XCTAssertEqual((error as? Blossom.BlossomError)?.code, .empty)
        }
        XCTAssertThrowsError(try Blossom.validateImageUpload(BlossomTests.png, declaredMime: "image/jpeg")) { error in
            XCTAssertEqual((error as? Blossom.BlossomError)?.code, .invalidType)
        }
        XCTAssertThrowsError(try Blossom.validateImageUpload(BlossomTests.png, declaredMime: "image/svg+xml")) { error in
            XCTAssertEqual((error as? Blossom.BlossomError)?.code, .invalidType)
        }
        XCTAssertEqual(try? Blossom.validateImageUpload(BlossomTests.png, declaredMime: "image/png"), "image/png")
    }

    func testKind10063DeterministicVectorAndParsing() throws {
        let event = try Blossom.makeSignedServerListEvent(
            servers: ["https://blossom.band", "https://cdn.nostrcheck.me"],
            identityPriv: BlossomTests.privBytes,
            identityPubHex: BlossomTests.pubkey,
            createdAt: 1_766_700_100,
            allowLoopback: true
        )
        XCTAssertEqual(event.kind, 10063)
        XCTAssertEqual(event.pubkey, BlossomTests.pubkey)
        XCTAssertEqual(event.tags, [["server", "https://blossom.band"], ["server", "https://cdn.nostrcheck.me"]])
        XCTAssertEqual(event.content, "")
        XCTAssertEqual(event.id, "88b953a99ad60ca34431701051c6959925caf4214d5bd8138501cad6f7374ae0")
        XCTAssertEqual(event.sig, "8482e85f7b093e677333e38ed53f616e0e7d039fc686be4b37abc418dc85df71c564a1b5679dfa451f3cbf5a2d3130d18c4cf19118962a556004eafbe2f3ce4f")
        XCTAssertTrue(event.verify())
        XCTAssertEqual(Blossom.parseServerListEvent(event), ["https://blossom.band", "https://cdn.nostrcheck.me"])
        var tampered = event
        tampered.content = "changed"
        XCTAssertNil(Blossom.parseServerListEvent(tampered))
        var wrongKind = event
        wrongKind.kind = 1
        XCTAssertNil(Blossom.parseServerListEvent(wrongKind))
        let deduped = try Blossom.makeSignedServerListEvent(
            servers: ["https://b.example", "https://a.example", "https://b.example"],
            identityPriv: BlossomTests.privBytes,
            identityPubHex: BlossomTests.pubkey,
            createdAt: 100,
            allowLoopback: true
        )
        XCTAssertEqual(Blossom.parseServerListEvent(deduped), ["https://b.example", "https://a.example"])
        XCTAssertThrowsError(try Blossom.makeSignedServerListEvent(servers: [], identityPriv: BlossomTests.privBytes, identityPubHex: BlossomTests.pubkey, createdAt: 100))
        XCTAssertThrowsError(try Blossom.makeSignedServerListEvent(servers: ["http://blossom.band"], identityPriv: BlossomTests.privBytes, identityPubHex: BlossomTests.pubkey, createdAt: 100))
        XCTAssertThrowsError(try Blossom.makeSignedServerListEvent(servers: ["https://blossom.band"], identityPriv: BlossomTests.privBytes, identityPubHex: BlossomTests.pubkey, createdAt: -1))
    }

    func testKind24242DeterministicVectorAndHeader() throws {
        let options = Blossom.AuthOptions(
            sha256: String(repeating: "ab", count: 32),
            server: "https://blossom.band",
            action: "upload",
            nowSec: 1_766_700_000,
            expirationSec: 300,
            allowLoopback: true
        )
        let event = try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: options)
        XCTAssertEqual(event.kind, 24242)
        XCTAssertEqual(event.createdAt, 1_766_700_000)
        XCTAssertEqual(event.tags, [
            ["t", "upload"],
            ["expiration", "1766700300"],
            ["x", String(repeating: "ab", count: 32)],
            ["server", "blossom.band"],
        ])
        XCTAssertEqual(event.content, "Upload " + String(repeating: "ab", count: 32))
        XCTAssertEqual(event.id, "b3b080a3113993e254ae2de836d81c9ec7613da1c6c0a9088bacae62a8208f23")
        XCTAssertEqual(event.sig, "f373b3bfeb29a048c5822388e49d9bd539e47a9e514ad79bb00f1451b94816c8412839a169c1e32f1a73eb0883c4a03573ebd8bfab0d2ee30588dc5fda002f6b")
        XCTAssertTrue(event.verify())
        let header = try Blossom.makeAuthHeader(identityPriv: BlossomTests.privBytes, options: options)
        XCTAssertTrue(header.hasPrefix("Nostr "))
        let encoded = String(header.dropFirst("Nostr ".count))
        XCTAssertFalse(encoded.contains("+") || encoded.contains("/") || encoded.contains("="))
        let padded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        let decoded = String(decoding: Data(base64Encoded: padded) ?? Data(), as: UTF8.self)
        let parsed = NostrEvent.parse(json: decoded)
        XCTAssertEqual(parsed?.id, event.id)
        XCTAssertEqual(parsed?.tags, event.tags)
        XCTAssertEqual(parsed?.content, event.content)
        let long = try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: Blossom.AuthOptions(nowSec: 1000, expirationSec: 999_999))
        XCTAssertTrue(long.tags.contains(["expiration", "4600"]))
        let short = try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: Blossom.AuthOptions(nowSec: 1000, expirationSec: 0))
        XCTAssertTrue(short.tags.contains(["expiration", "1001"]))
        let plain = try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: Blossom.AuthOptions(nowSec: 10))
        XCTAssertEqual(plain.tags, [["t", "upload"], ["expiration", "310"]])
        XCTAssertEqual(plain.content, "Upload")
        XCTAssertThrowsError(try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: Blossom.AuthOptions(sha256: String(repeating: "zz", count: 32))))
        XCTAssertThrowsError(try Blossom.makeAuthEvent(identityPriv: BlossomTests.privBytes, options: Blossom.AuthOptions(server: "ftp://blossom.band")))
    }

    func testBlobDescriptorParsing() {
        let hash = String(repeating: "ab", count: 32)
        let base: [String: Any] = [
            "url": "https://blossom.band/" + hash + ".png",
            "sha256": hash,
            "size": 12,
            "type": "image/png",
            "uploaded": 100,
        ]
        XCTAssertEqual(Blossom.parseBlobDescriptor(base), Blossom.BlobDescriptor(url: "https://blossom.band/" + hash + ".png", sha256: hash, size: 12, type: "image/png", uploaded: 100))
        var bad = base; bad["type"] = "image/svg+xml"
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["url"] = "http://blossom.band/" + hash + ".png"
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["url"] = "https://user@blossom.band/" + hash + ".png"
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["sha256"] = "not-hex"
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["size"] = -1
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["size"] = Blossom.maxBlobBytes + 1
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["uploaded"] = -1
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        bad = base; bad["url"] = "https://cdn.example/" + String(repeating: "x", count: 3000) + ".png"
        XCTAssertNil(Blossom.parseBlobDescriptor(bad))
        XCTAssertNil(Blossom.parseBlobDescriptor(json: "not json"))
        XCTAssertNotNil(Blossom.parseBlobDescriptor(json: descriptorJSON(server: "https://blossom.band")))
    }

    func testUploadUsesBUD13AndFallsBackToLegacyUpload() async throws {
        let server = "https://blossom.band"
        let sha = BlossomTests.pngHash
        let http = FakeBlossomHTTP { request in
            if request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Array(self.descriptorJSON(server: server).utf8))
            }
            return Blossom.HTTPResponse(status: 404, body: Array("no".utf8))
        }
        let descriptor = try await Blossom.uploadImageToServer(
            serverRaw: server,
            bytes: BlossomTests.png,
            declaredMime: "image/png",
            identityPriv: BlossomTests.privBytes,
            http: http,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(descriptor.sha256, sha)
        XCTAssertEqual(http.calls.map { $0.method }, ["OPTIONS", "PUT"])
        XCTAssertEqual(http.calls[0].url, server + "/" + sha)
        XCTAssertEqual(http.calls[1].url, server + "/" + sha)
        XCTAssertTrue(http.calls[1].headers["Authorization"]?.hasPrefix("Nostr ") ?? false)
        XCTAssertEqual(http.calls[1].headers["Content-Type"], "image/png")
        XCTAssertEqual(http.calls[1].body, BlossomTests.png)

        let legacy = FakeBlossomHTTP { request in
            if request.url == server + "/upload" { return Blossom.HTTPResponse(status: 200) }
            return Blossom.HTTPResponse(status: 404)
        }
        let synthesized = try await Blossom.uploadImageToServer(
            serverRaw: server,
            bytes: BlossomTests.png,
            declaredMime: "image/png",
            identityPriv: BlossomTests.privBytes,
            http: legacy,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(legacy.calls.map { $0.method }, ["OPTIONS", "PUT", "PUT"])
        XCTAssertEqual(legacy.calls.map { $0.url }, [server + "/" + sha, server + "/" + sha, server + "/upload"])
        XCTAssertEqual(synthesized, Blossom.BlobDescriptor(url: server + "/" + sha + ".png", sha256: sha, size: BlossomTests.png.count, type: "image/png", uploaded: 1_766_700_000))
    }

    func testOptionsCapabilityDiscoveryChoosesSupportedPath() async throws {
        let server = "https://blossom.band"
        let sha = BlossomTests.pngHash
        let uploadOnly = FakeBlossomHTTP { request in
            if request.method == "OPTIONS" && request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 200, headers: ["Allow": "GET, HEAD, OPTIONS"])
            }
            if request.method == "PUT" && request.url == server + "/upload" {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: server).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        _ = try await Blossom.uploadImageToServer(
            serverRaw: server,
            bytes: BlossomTests.png,
            declaredMime: "image/png",
            identityPriv: BlossomTests.privBytes,
            http: uploadOnly,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(uploadOnly.calls.map { $0.method }, ["OPTIONS", "PUT"])
        XCTAssertEqual(uploadOnly.calls.map { $0.url }, [server + "/" + sha, server + "/upload"])

        let mirror = "https://mirror.example"
        let source = BlossomTests.pngURL
        let putOnlyMirror = FakeBlossomHTTP { request in
            if request.method == "OPTIONS" && request.url == mirror + "/" + sha {
                return Blossom.HTTPResponse(status: 204, headers: ["Access-Control-Allow-Methods": "GET, HEAD, PUT, OPTIONS"])
            }
            if request.method == "GET" && request.url == source {
                return Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: BlossomTests.png)
            }
            if request.method == "PUT" && request.url == mirror + "/" + sha {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: mirror).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        _ = try await Blossom.mirrorBlobToServer(
            serverRaw: mirror,
            sha256: sha,
            sources: [source],
            identityPriv: BlossomTests.privBytes,
            http: putOnlyMirror,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(putOnlyMirror.calls.map { $0.method }, ["OPTIONS", "GET", "PUT"])
        XCTAssertEqual(putOnlyMirror.calls.map { $0.url }, [mirror + "/" + sha, source, mirror + "/" + sha])

        let flaky = FakeBlossomHTTP { request in
            if request.method == "OPTIONS" { throw Blossom.BlossomError(.network, "offline") }
            if request.method == "PUT" && request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: server).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        _ = try await Blossom.uploadImageToServer(
            serverRaw: server,
            bytes: BlossomTests.png,
            declaredMime: "image/png",
            identityPriv: BlossomTests.privBytes,
            http: flaky,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(flaky.calls.map { $0.method }, ["OPTIONS", "PUT"])
        XCTAssertEqual(flaky.calls.map { $0.url }, [server + "/" + sha, server + "/" + sha])
    }

    func testUploadMapsStatusFailuresAndHashMismatch() async throws {
        let cases: [(Int, String)] = [(401, "unauthorized"), (402, "payment-required"), (413, "too-large"), (415, "unsupported"), (429, "rate-limited"), (500, "http")]
        for (status, code) in cases {
            let http = FakeBlossomHTTP { _ in
                Blossom.HTTPResponse(status: status, headers: ["X-Reason": "policy denied"], body: Array("body".utf8))
            }
            do {
                _ = try await Blossom.uploadImageToServer(
                    serverRaw: "https://blossom.band",
                    bytes: BlossomTests.png,
                    declaredMime: "image/png",
                    identityPriv: BlossomTests.privBytes,
                    http: http
                )
                XCTFail("expected failure for status \(status)")
            } catch let error as Blossom.BlossomError {
                XCTAssertEqual(error.code.rawValue, code)
                XCTAssertEqual(error.status, status)
                XCTAssertTrue(error.message.contains("policy denied"))
            }
        }
        let badHash = String(repeating: "cd", count: 32)
        let mismatch = FakeBlossomHTTP { _ in
            Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: "https://blossom.band", hash: badHash).utf8))
        }
        do {
            _ = try await Blossom.uploadImageToServer(
                serverRaw: "https://blossom.band",
                bytes: BlossomTests.png,
                declaredMime: "image/png",
                identityPriv: BlossomTests.privBytes,
                http: mismatch
            )
            XCTFail("expected hash mismatch")
        } catch let error as Blossom.BlossomError {
            XCTAssertEqual(error.code, .hashMismatch)
        }
    }

    func testVerifiedFetchChecksHashMimeAndURLOptions() async throws {
        let sha = BlossomTests.pngHash
        let url = "https://cdn.example/" + sha + ".png"
        let http = FakeBlossomHTTP { _ in
            Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/png", "Content-Length": String(BlossomTests.png.count)], body: BlossomTests.png)
        }
        let result = try await Blossom.fetchVerifiedBlob(url: url, expectedSha256: sha, http: http)
        XCTAssertEqual(result.mime, "image/png")
        XCTAssertEqual(result.bytes, BlossomTests.png)
        XCTAssertEqual(http.calls[0].headers["Accept"], Blossom.allowedImageMimeTypes.joined(separator: ", "))
        let wrong = FakeBlossomHTTP { _ in Blossom.HTTPResponse(status: 200, body: BlossomTests.png) }
        do {
            _ = try await Blossom.fetchVerifiedBlob(url: url, expectedSha256: String(repeating: "cd", count: 32), http: wrong)
            XCTFail("expected hash mismatch")
        } catch let error as Blossom.BlossomError {
            XCTAssertEqual(error.code, .hashMismatch)
        }
        let svgBytes = Array("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        let svg = FakeBlossomHTTP { _ in Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/svg+xml"], body: svgBytes) }
        do {
            _ = try await Blossom.fetchVerifiedBlob(url: url, expectedSha256: sha, http: svg)
            XCTFail("expected invalid type")
        } catch let error as Blossom.BlossomError {
            XCTAssertEqual(error.code, .invalidType)
        }
        let plain = FakeBlossomHTTP { _ in Blossom.HTTPResponse(status: 200, body: BlossomTests.png) }
        do {
            _ = try await Blossom.fetchVerifiedBlob(url: "http://cdn.example/" + sha + ".png", expectedSha256: sha, http: plain)
            XCTFail("expected invalid url")
        } catch let error as Blossom.BlossomError {
            XCTAssertEqual(error.code, .invalidUrl)
        }
        let loop = try await Blossom.fetchVerifiedBlob(
            url: "http://127.0.0.1:9000/" + sha + ".png",
            expectedSha256: sha,
            http: plain,
            options: Blossom.RequestOptions(allowLoopback: true)
        )
        XCTAssertEqual(loop.mime, "image/png")
    }

    func testMirrorUsesBUD13AndFallsBackToVerifiedFetchPlusPut() async throws {
        let server = "https://mirror.example"
        let sha = BlossomTests.pngHash
        let source = BlossomTests.pngURL
        let http = FakeBlossomHTTP { request in
            if request.method == "POST" && request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: server).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let descriptor = try await Blossom.mirrorBlobToServer(
            serverRaw: server,
            sha256: sha,
            sources: [source],
            identityPriv: BlossomTests.privBytes,
            http: http,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(descriptor.url, server + "/" + sha + ".png")
        XCTAssertEqual(http.calls.map { $0.method }, ["OPTIONS", "POST"])
        XCTAssertEqual(http.calls[1].url, server + "/" + sha)
        XCTAssertEqual(String(decoding: http.calls[1].body ?? [], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), source)
        XCTAssertTrue(http.calls[1].headers["Authorization"]?.hasPrefix("Nostr ") ?? false)

        let fallback = FakeBlossomHTTP { request in
            if request.method == "POST" && request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 405, body: Array("unsupported".utf8))
            }
            if request.method == "GET" && request.url == source {
                return Blossom.HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: BlossomTests.png)
            }
            if request.method == "PUT" && request.url == server + "/" + sha {
                return Blossom.HTTPResponse(status: 200, body: Array(self.descriptorJSON(server: server).utf8))
            }
            return Blossom.HTTPResponse(status: 404)
        }
        let mirrored = try await Blossom.mirrorBlobToServer(
            serverRaw: server,
            sha256: sha,
            sources: [source],
            identityPriv: BlossomTests.privBytes,
            http: fallback,
            options: Blossom.RequestOptions(allowLoopback: true, nowSec: 1_766_700_000)
        )
        XCTAssertEqual(mirrored.sha256, sha)
        XCTAssertEqual(fallback.calls.map { $0.method }, ["OPTIONS", "POST", "GET", "PUT"])
    }

    func testAuthorServerDiscoveryAndImageReferenceExtraction() async throws {
        let transport = TestRelayNetwork()
        let old = try Blossom.makeSignedServerListEvent(servers: ["https://old.example"], identityPriv: BlossomTests.privBytes, identityPubHex: BlossomTests.pubkey, createdAt: 100, allowLoopback: true)
        let newest = try Blossom.makeSignedServerListEvent(servers: ["https://new.example", "https://second.example"], identityPriv: BlossomTests.privBytes, identityPubHex: BlossomTests.pubkey, createdAt: 200, allowLoopback: true)
        var tampered = newest
        tampered.content = "x"
        transport.seed([old, tampered], on: ["wss://a.example"])
        transport.seed([newest], on: ["wss://b.example"])
        let servers = await Blossom.fetchAuthorBlossomServers(transport: transport, relays: ["wss://a.example", "wss://b.example"], pubkeyHex: BlossomTests.pubkey)
        XCTAssertEqual(servers, ["https://new.example", "https://second.example"])
        let empty = await Blossom.fetchAuthorBlossomServers(transport: transport, relays: [], pubkeyHex: BlossomTests.pubkey)
        XCTAssertEqual(empty, [])

        let hashA = String(repeating: "aa", count: 32)
        let hashB = String(repeating: "bb", count: 32)
        let body = [
            "![one](https://cdn.example/" + hashA + ".png)",
            "![two](https://other.example/" + hashA + ".webp)",
            "![three](https://tracker.example/pixel.png)",
            "![four](https://cdn.example/" + hashB + ")",
            "![dup](https://cdn.example/" + hashA + ".png)",
        ].joined(separator: "\n\n")
        let refs = Blossom.extractImageReferences(body: body, extraUrls: ["https://cover.example/" + hashB + ".jpg"])
        XCTAssertEqual(refs.blossom.map { $0.hash }, [hashA, hashB])
        XCTAssertEqual(refs.blossom[0].sources, ["https://cdn.example/" + hashA + ".png", "https://other.example/" + hashA + ".webp"])
        XCTAssertEqual(refs.blossom[0].ext, ".png")
        XCTAssertEqual(refs.blossom[1].sources, ["https://cdn.example/" + hashB, "https://cover.example/" + hashB + ".jpg"])
        XCTAssertEqual(refs.nonBlossom, ["https://tracker.example/pixel.png"])
    }
}
