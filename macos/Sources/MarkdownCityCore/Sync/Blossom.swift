import Foundation

/// NIP-B7 / Blossom protocol helpers shared by the macOS and iOS apps.
/// Mirrors web/src/core/public/blossom.ts (BUD-01/02/03/11/13) for native write-path parity.
public enum Blossom {
    public static let kindServerList = 10063
    public static let authKind = 24242
    public static let maxBlobBytes = 20 * 1024 * 1024
    public static let maxServers = 16
    public static let maxSources = 8
    public static let maxAuthSeconds: Int64 = 3600
    public static let defaultAuthSeconds: Int64 = 300
    public static let maxDescriptorURLBytes = 2048
    public static let allowedImageMimeTypes = ["image/png", "image/jpeg", "image/webp", "image/gif", "image/avif"]

    public static func mimeExtension(_ mime: String) -> String {
        switch mime {
        case "image/png": return ".png"
        case "image/jpeg": return ".jpg"
        case "image/webp": return ".webp"
        case "image/gif": return ".gif"
        case "image/avif": return ".avif"
        default: return ""
        }
    }

    public enum FailureCode: String {
        case invalidServer = "invalid-server"
        case invalidUrl = "invalid-url"
        case invalidType = "invalid-type"
        case tooLarge = "too-large"
        case empty = "empty"
        case unauthorized = "unauthorized"
        case paymentRequired = "payment-required"
        case rateLimited = "rate-limited"
        case unsupported = "unsupported"
        case hashMismatch = "hash-mismatch"
        case network = "network"
        case http = "http"
        case invalidResponse = "invalid-response"
        case notConfigured = "not-configured"
    }

    public struct BlossomError: Error, LocalizedError, Equatable {
        public let code: FailureCode
        public let message: String
        public let status: Int?
        public let reason: String?

        public var errorDescription: String? { message }

        public init(_ code: FailureCode, _ message: String, status: Int? = nil, reason: String? = nil) {
            self.code = code
            self.message = message
            self.status = status
            self.reason = reason
        }
    }

    // MARK: URLs

    private static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h == "127.0.0.1" || h == "[::1]" || h == "::1"
    }

    private static func isPublicClearnetHost(_ host: String) -> Bool {
        if host.isEmpty { return false }
        let h = host.lowercased()
        if h.contains(":") { return false }
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".onion") || h.hasSuffix(".i2p") || h.hasSuffix(".localhost") {
            return false
        }
        if h == "0.0.0.0" || h.hasPrefix("127.") || h.hasPrefix("10.") || h.hasPrefix("192.168.") || h.hasPrefix("169.254.") {
            return false
        }
        if h.hasPrefix("172.") {
            let parts = h.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 4, let second = Int(parts[1]), second >= 16 && second <= 31 {
                return false
            }
        }
        return true
    }

    private static func displayHost(_ host: String) -> String {
        if host.contains(":") && !host.hasPrefix("[") { return "[" + host + "]" }
        return host
    }

    private static func hostWithPort(_ comps: URLComponents) -> String {
        let h = displayHost((comps.host ?? "").lowercased())
        let scheme = (comps.scheme ?? "").lowercased()
        var port = comps.port
        if (scheme == "https" && port == 443) || (scheme == "http" && port == 80) { port = nil }
        if let p = port { return h + ":" + String(p) }
        return h
    }

    private struct ParsedURL {
        let scheme: String
        let host: String
        let port: Int?
        let components: URLComponents
    }

    private static func parseURL(_ trimmed: String) -> ParsedURL? {
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096 else { return nil }
        if trimmed.contains(where: { $0.isWhitespace }) { return nil }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              let hostRaw = comps.host, !hostRaw.isEmpty else { return nil }
        if comps.user != nil || comps.password != nil { return nil }
        return ParsedURL(scheme: scheme, host: hostRaw.lowercased(), port: comps.port, components: comps)
    }

    private static func originString(_ parsed: ParsedURL) -> String {
        var port = parsed.port
        if (parsed.scheme == "https" && port == 443) || (parsed.scheme == "http" && port == 80) { port = nil }
        let host = displayHost(parsed.host)
        if let p = port { return parsed.scheme + "://" + host + ":" + String(p) }
        return parsed.scheme + "://" + host
    }

    /// Validates and canonicalizes a Blossom server root URL (no path, query, fragment, or credentials).
    public static func normalizeServerURL(_ raw: String, allowLoopback: Bool = false) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048 else { return nil }
        if trimmed.contains(where: { $0.isWhitespace }) { return nil }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        if comps.user != nil || comps.password != nil { return nil }
        let path = comps.percentEncodedPath
        if path != "" && path != "/" { return nil }
        if comps.query != nil || comps.fragment != nil { return nil }
        let parsed = ParsedURL(scheme: scheme, host: host, port: comps.port, components: comps)
        if scheme == "https" {
            if isPublicClearnetHost(host) { return originString(parsed) }
            if allowLoopback && isLoopbackHost(host) { return originString(parsed) }
            return nil
        }
        if scheme == "http" {
            if allowLoopback && isLoopbackHost(host) { return originString(parsed) }
            return nil
        }
        return nil
    }

    public static func normalizeServerList(_ values: [String], allowLoopback: Bool = false) -> [String] {
        var out: [String] = []
        for raw in values {
            guard let normalized = normalizeServerURL(raw, allowLoopback: allowLoopback) else { continue }
            if out.contains(normalized) { continue }
            out.append(normalized)
            if out.count >= maxServers { break }
        }
        return out
    }

    public struct HashLocation: Equatable {
        public let hash: String
        public let ext: String
    }

    /// BUD-03 hash discovery: the last 64-hex occurrence in the URL pathname.
    public static func extractHash(_ raw: String) -> HashLocation? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed) else { return nil }
        let path = comps.percentEncodedPath
        guard !path.isEmpty else { return nil }
        let ns = path as NSString
        let regex = try? NSRegularExpression(pattern: "[0-9a-fA-F]{64}")
        let matches = regex?.matches(in: path, range: NSRange(location: 0, length: ns.length)) ?? []
        guard let last = matches.last else { return nil }
        let hash = ns.substring(with: last.range).lowercased()
        let remainder = ns.substring(from: last.range.location + last.range.length)
        let ext: String
        if remainder.range(of: "^\\.[a-z0-9]{1,8}$", options: [.regularExpression, .caseInsensitive]) != nil {
            ext = remainder.lowercased()
        } else {
            ext = ""
        }
        return HashLocation(hash: hash, ext: ext)
    }

    /// Validates an image URL received from untrusted document content for fetching/display.
    public static func isAllowedMediaURL(_ raw: String, allowLoopback: Bool = false) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096 else { return false }
        guard let parsed = parseURL(trimmed) else { return false }
        if parsed.scheme == "https" {
            if isPublicClearnetHost(parsed.host) { return true }
            return allowLoopback && isLoopbackHost(parsed.host)
        }
        if parsed.scheme == "http" { return allowLoopback && isLoopbackHost(parsed.host) }
        return false
    }

    // MARK: MIME

    public static func normalizeImageMime(_ value: String?) -> String? {
        guard let value = value else { return nil }
        let base = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return allowedImageMimeTypes.contains(base) ? base : nil
    }

    /// Sniffs magic bytes for the allowlisted raster image types; SVG and other types return nil.
    public static func detectImageMime(_ bytes: [UInt8]) -> String? {
        if bytes.count < 4 { return nil }
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47
            && bytes[4] == 0x0d && bytes[5] == 0x0a && bytes[6] == 0x1a && bytes[7] == 0x0a {
            return "image/png"
        }
        if bytes.count >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff { return "image/jpeg" }
        if bytes.count >= 6 {
            let head = String(bytes: bytes[0..<6], encoding: .ascii)
            if head == "GIF87a" || head == "GIF89a" { return "image/gif" }
        }
        if bytes.count >= 12 {
            let riff = String(bytes: bytes[0..<4], encoding: .ascii)
            let webp = String(bytes: bytes[8..<12], encoding: .ascii)
            if riff == "RIFF" && webp == "WEBP" { return "image/webp" }
            let ftyp = String(bytes: bytes[4..<8], encoding: .ascii)
            if ftyp == "ftyp" {
                let brand = String(bytes: bytes[8..<12], encoding: .ascii)
                if brand == "avif" || brand == "avis" { return "image/avif" }
            }
        }
        return nil
    }

    public static func validateImageUpload(_ bytes: [UInt8], declaredMime: String) throws -> String {
        if bytes.isEmpty { throw BlossomError(.empty, "The image file is empty.") }
        if bytes.count > maxBlobBytes { throw BlossomError(.tooLarge, "The image is larger than the 20 MiB limit.") }
        guard let declared = normalizeImageMime(declaredMime) else {
            throw BlossomError(.invalidType, "Unsupported image type. Use PNG, JPEG, WebP, GIF, or AVIF.")
        }
        guard let detected = detectImageMime(bytes) else {
            throw BlossomError(.invalidType, "The file content is not a supported image (PNG, JPEG, WebP, GIF, or AVIF).")
        }
        if detected != declared {
            throw BlossomError(.invalidType, "The file content does not match its declared image type.")
        }
        return detected
    }

    // MARK: hex helpers

    static func isHex64Lowercase(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func isHex64(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || ($0 >= 65 && $0 <= 70)
        }
    }

    private static func hexString(_ bytes: [UInt8]) -> String {
        Hex.encode(bytes)
    }

    // MARK: event signing

    private static func signEvent(kind: Int, createdAt: Int64, tags: [[String]], content: String, identityPriv: [UInt8]) throws -> NostrEvent {
        guard let pubBytes = Secp256k1.publicKeyXOnly(priv: identityPriv) else {
            throw BlossomError(.invalidServer, "Signing key unavailable.")
        }
        var event = NostrEvent(kind: kind, pubkey: Hex.encode(pubBytes), createdAt: createdAt, tags: tags, content: content)
        let id = event.computeId()
        guard let idBytes = Hex.decode(id),
              let sig = Secp256k1.schnorrSign(message: idBytes, priv: identityPriv, aux: GiftWrap.zeroAux) else {
            throw BlossomError(.invalidServer, "Signing key unavailable.")
        }
        event.id = id
        event.sig = Hex.encode(sig)
        return event
    }

    // MARK: kind 10063 server list

    public static func makeSignedServerListEvent(
        servers: [String],
        identityPriv: [UInt8],
        identityPubHex: String,
        createdAt: Int64,
        allowLoopback: Bool = false
    ) throws -> NostrEvent {
        let normalized = normalizeServerList(servers, allowLoopback: allowLoopback)
        if normalized.isEmpty { throw BlossomError(.empty, "Add at least one valid Blossom server URL.") }
        if normalized.count != servers.count {
            let validCount = servers.filter { normalizeServerURL($0, allowLoopback: allowLoopback) != nil }.count
            if validCount != servers.count { throw BlossomError(.invalidServer, "One or more Blossom server URLs are invalid.") }
        }
        if createdAt < 0 { throw BlossomError(.invalidServer, "Invalid server list timestamp.") }
        let tags = normalized.map { ["server", $0] }
        return try signEvent(kind: kindServerList, createdAt: createdAt, tags: tags, content: "", identityPriv: identityPriv)
    }

    /// Parses a BUD-03 kind-10063 server list in priority order. Callers still verify event author.
    public static func parseServerListEvent(_ event: NostrEvent, allowLoopback: Bool = false) -> [String]? {
        guard event.kind == kindServerList, event.verify() else { return nil }
        guard event.pubkey.count == 64 else { return nil }
        var out: [String] = []
        for tag in event.tags {
            guard tag.count >= 2, tag[0] == "server" else { continue }
            guard let normalized = normalizeServerURL(tag[1], allowLoopback: allowLoopback) else { continue }
            if out.contains(normalized) { continue }
            out.append(normalized)
            if out.count >= maxServers { break }
        }
        return out
    }

    // MARK: BUD-11 kind 24242 authorization

    public struct AuthOptions {
        public var sha256: String?
        public var server: String?
        public var action: String?
        public var nowSec: Int64?
        public var expirationSec: Int64?
        public var allowLoopback: Bool

        public init(
            sha256: String? = nil,
            server: String? = nil,
            action: String? = nil,
            nowSec: Int64? = nil,
            expirationSec: Int64? = nil,
            allowLoopback: Bool = false
        ) {
            self.sha256 = sha256
            self.server = server
            self.action = action
            self.nowSec = nowSec
            self.expirationSec = expirationSec
            self.allowLoopback = allowLoopback
        }
    }

    private static func defaultNowSec() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }

    public static func makeAuthEvent(identityPriv: [UInt8], options: AuthOptions = AuthOptions()) throws -> NostrEvent {
        let nowSec = max(0, options.nowSec ?? defaultNowSec())
        let requested = options.expirationSec ?? defaultAuthSeconds
        let lifespan = min(max(requested, 1), maxAuthSeconds)
        let trimmedAction = (options.action ?? "upload").trimmingCharacters(in: .whitespacesAndNewlines)
        let action = trimmedAction.isEmpty ? "upload" : trimmedAction
        var tags: [[String]] = [["t", action], ["expiration", String(nowSec + lifespan)]]
        var sha: String? = nil
        if let rawSha = options.sha256 {
            let lowered = rawSha.lowercased()
            guard isHex64Lowercase(lowered) else {
                throw BlossomError(.invalidUrl, "Invalid blob hash for Blossom authorization.")
            }
            sha = lowered
            tags.append(["x", lowered])
        }
        if let rawServer = options.server {
            guard let normalized = normalizeServerURL(rawServer, allowLoopback: options.allowLoopback),
                  let comps = URLComponents(string: normalized) else {
                throw BlossomError(.invalidServer, "Invalid Blossom server URL.")
            }
            tags.append(["server", hostWithPort(comps)])
        }
        let capitalized = action.prefix(1).uppercased() + action.dropFirst()
        let content = sha.map { capitalized + " " + $0 } ?? capitalized
        return try signEvent(kind: authKind, createdAt: nowSec, tags: tags, content: content, identityPriv: identityPriv)
    }

    private static func base64Url(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func makeAuthHeader(identityPriv: [UInt8], options: AuthOptions = AuthOptions()) throws -> String {
        let event = try makeAuthEvent(identityPriv: identityPriv, options: options)
        return "Nostr " + base64Url(Array(event.signedJSON().utf8))
    }

    // MARK: Blob Descriptor

    public struct BlobDescriptor: Equatable, Codable {
        public var url: String
        public var sha256: String
        public var size: Int
        public var type: String
        public var uploaded: Int64

        public init(url: String, sha256: String, size: Int, type: String, uploaded: Int64) {
            self.url = url
            self.sha256 = sha256
            self.size = size
            self.type = type
            self.uploaded = uploaded
        }
    }

    public static func parseBlobDescriptor(_ input: [String: Any], allowLoopback: Bool = false) -> BlobDescriptor? {
        guard let url = input["url"] as? String, !url.isEmpty, url.utf8.count <= maxDescriptorURLBytes else { return nil }
        guard isAllowedMediaURL(url, allowLoopback: allowLoopback) else { return nil }
        guard let sha = input["sha256"] as? String, isHex64Lowercase(sha) else { return nil }
        guard let sizeNum = input["size"] as? NSNumber else { return nil }
        let sizeDouble = sizeNum.doubleValue
        guard sizeDouble == sizeDouble.rounded(), sizeDouble >= 0, sizeDouble <= Double(maxBlobBytes) else { return nil }
        guard let typeRaw = input["type"] as? String, let mime = normalizeImageMime(typeRaw) else { return nil }
        guard let uploadedNum = input["uploaded"] as? NSNumber else { return nil }
        let uploadedDouble = uploadedNum.doubleValue
        guard uploadedDouble == uploadedDouble.rounded(), uploadedDouble >= 0, uploadedDouble <= Double(Int64.max) else { return nil }
        return BlobDescriptor(url: url, sha256: sha, size: Int(sizeDouble), type: mime, uploaded: Int64(uploadedDouble))
    }

    public static func parseBlobDescriptor(json: String, allowLoopback: Bool = false) -> BlobDescriptor? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return parseBlobDescriptor(dict, allowLoopback: allowLoopback)
    }

    // MARK: HTTP abstraction

    public struct HTTPRequest {
        public var method: String
        public var url: String
        public var headers: [String: String]
        public var body: [UInt8]?
        public var timeout: TimeInterval
        public var maxResponseBytes: Int

        public init(
            method: String,
            url: String,
            headers: [String: String] = [:],
            body: [UInt8]? = nil,
            timeout: TimeInterval = 30,
            maxResponseBytes: Int = maxBlobBytes
        ) {
            self.method = method
            self.url = url
            self.headers = headers
            self.body = body
            self.timeout = timeout
            self.maxResponseBytes = maxResponseBytes
        }
    }

    public struct HTTPResponse {
        public var status: Int
        public var headers: [String: String]
        public var body: [UInt8]

        public init(status: Int, headers: [String: String] = [:], body: [UInt8] = []) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        public func header(_ name: String) -> String? {
            let key = name.lowercased()
            if let direct = headers.first(where: { $0.key.lowercased() == key })?.value { return direct }
            return nil
        }

        public var ok: Bool { status >= 200 && status < 300 }

        var trimmedBodyText: String {
            String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public protocol HTTPClient {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse
    }

    /// Production URLSession client. Cookies, caches and credentials are disabled.
    public final class URLSessionHTTPClient: HTTPClient {
        public init() {}

        public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            guard let url = URL(string: request.url) else {
                throw BlossomError(.invalidUrl, "Invalid Blossom URL.")
            }
            var req = URLRequest(url: url)
            req.httpMethod = request.method
            req.timeoutInterval = request.timeout
            req.httpShouldHandleCookies = false
            req.cachePolicy = .reloadIgnoringLocalCacheData
            for (key, value) in request.headers { req.setValue(value, forHTTPHeaderField: key) }
            if let body = request.body { req.httpBody = Data(body) }
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = request.timeout
            config.timeoutIntervalForResource = request.timeout + 5
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: req)
            } catch {
                throw BlossomError(.network, "Could not reach the Blossom server: " + error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else {
                throw BlossomError(.network, "Could not reach the Blossom server.")
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                headers[String(describing: key).lowercased()] = String(describing: value)
            }
            if let declared = headers["content-length"], let length = Int(declared), length > request.maxResponseBytes {
                throw BlossomError(.tooLarge, "The image is larger than the 20 MiB limit.")
            }
            if data.count > request.maxResponseBytes {
                throw BlossomError(.tooLarge, "The image is larger than the 20 MiB limit.")
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: [UInt8](data))
        }
    }

    public struct RequestOptions {
        public var allowLoopback: Bool
        public var nowSec: Int64?
        public var expirationSec: Int64?
        public var timeoutMs: Int64

        public init(
            allowLoopback: Bool = false,
            nowSec: Int64? = nil,
            expirationSec: Int64? = nil,
            timeoutMs: Int64 = 30000
        ) {
            self.allowLoopback = allowLoopback
            self.nowSec = nowSec
            self.expirationSec = expirationSec
            self.timeoutMs = timeoutMs
        }
    }

    private static func httpSend(_ http: HTTPClient, _ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            return try await http.send(request)
        } catch let error as BlossomError {
            throw error
        } catch {
            throw BlossomError(.network, "Could not reach the Blossom server: " + error.localizedDescription)
        }
    }

    // MARK: status/reason helpers

    private static func statusErrorCode(_ status: Int) -> FailureCode {
        switch status {
        case 401, 403: return .unauthorized
        case 402: return .paymentRequired
        case 413: return .tooLarge
        case 415: return .unsupported
        case 429: return .rateLimited
        default: return .http
        }
    }

    private static func reasonText(_ response: HTTPResponse) -> String {
        if let header = response.header("x-reason")?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty {
            return String(header.prefix(200))
        }
        let text = response.trimmedBodyText
        if !text.isEmpty { return String(text.prefix(200)) }
        return ""
    }

    private static func serverError(_ response: HTTPResponse, reason: String, action: String) -> BlossomError {
        let code = statusErrorCode(response.status)
        let detail = reason.isEmpty ? "" : ": " + reason
        return BlossomError(code, "Blossom " + action + " failed (" + String(response.status) + ")" + detail, status: response.status, reason: reason)
    }

    private static func authHeader(
        identityPriv: [UInt8],
        sha256: String,
        server: String,
        action: String,
        options: RequestOptions
    ) throws -> String {
        try makeAuthHeader(identityPriv: identityPriv, options: AuthOptions(
            sha256: sha256,
            server: server,
            action: action,
            nowSec: options.nowSec,
            expirationSec: options.expirationSec,
            allowLoopback: options.allowLoopback
        ))
    }

    // MARK: upload / fetch / mirror

    private static func allowedMethods(from response: HTTPResponse) -> Set<String>? {
        guard let raw = response.header("allow") ?? response.header("access-control-allow-methods") else { return nil }
        var methods = Set<String>()
        for part in raw.split(separator: ",") {
            let token = part.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !token.isEmpty && token.utf8.allSatisfy({ $0 >= 65 && $0 <= 90 }) {
                methods.insert(token)
            }
        }
        return methods.isEmpty ? nil : methods
    }

    /// BUD-01/13: discovers supported methods with an unauthenticated OPTIONS /<sha256> probe.
    private static func discoverAllowedMethods(
        server: String,
        sha256: String,
        http: HTTPClient,
        timeout: TimeInterval
    ) async -> Set<String>? {
        do {
            let response = try await httpSend(http, HTTPRequest(
                method: "OPTIONS",
                url: server + "/" + sha256,
                timeout: min(timeout, 5.0),
                maxResponseBytes: 4096
            ))
            return allowedMethods(from: response)
        } catch {
            return nil
        }
    }

    private static func uploadValidatedImage(
        server: String,
        bytes: [UInt8],
        mime: String,
        sha: String,
        identityPriv: [UInt8],
        http: HTTPClient,
        options: RequestOptions,
        timeout: TimeInterval,
        methods: Set<String>?
    ) async throws -> BlobDescriptor {
        let ext = mimeExtension(mime)
        let auth = try authHeader(identityPriv: identityPriv, sha256: sha, server: server, action: "upload", options: options)
        let headers = ["Authorization": auth, "Content-Type": mime]

        func attempt(_ url: String) async throws -> HTTPResponse {
            try await httpSend(http, HTTPRequest(method: "PUT", url: url, headers: headers, body: bytes, timeout: timeout))
        }

        let canUsePath = methods == nil || methods!.contains("PUT")
        var response: HTTPResponse
        if canUsePath {
            response = try await attempt(server + "/" + sha)
            if response.status == 404 || response.status == 405 || response.status == 501 {
                response = try await attempt(server + "/upload")
            }
        } else {
            response = try await attempt(server + "/upload")
        }
        guard response.ok else {
            throw serverError(response, reason: reasonText(response), action: "upload")
        }
        let text = response.trimmedBodyText
        let descriptor: BlobDescriptor
        if !text.isEmpty {
            guard let parsed = parseBlobDescriptor(json: text, allowLoopback: options.allowLoopback) else {
                throw BlossomError(.invalidResponse, "The Blossom server returned an invalid blob descriptor.")
            }
            descriptor = parsed
        } else {
            let uploaded = max(1, options.nowSec ?? defaultNowSec())
            descriptor = BlobDescriptor(url: server + "/" + sha + ext, sha256: sha, size: bytes.count, type: mime, uploaded: uploaded)
        }
        if descriptor.sha256 != sha {
            throw BlossomError(.hashMismatch, "The Blossom server returned a different blob hash.")
        }
        if descriptor.size != bytes.count {
            throw BlossomError(.invalidResponse, "The Blossom server returned an unexpected blob size.")
        }
        return descriptor
    }

    /// Uploads validated image bytes using OPTIONS capability discovery, BUD-13 PUT /<sha256>, then legacy BUD-02 PUT /upload.
    public static func uploadImageToServer(
        serverRaw: String,
        bytes: [UInt8],
        declaredMime: String,
        identityPriv: [UInt8],
        http: HTTPClient = URLSessionHTTPClient(),
        options: RequestOptions = RequestOptions()
    ) async throws -> BlobDescriptor {
        guard let server = normalizeServerURL(serverRaw, allowLoopback: options.allowLoopback) else {
            throw BlossomError(.invalidServer, "That Blossom server URL isn't valid.")
        }
        let mime = try validateImageUpload(bytes, declaredMime: declaredMime)
        let sha = hexString(sha256(bytes))
        let timeout = TimeInterval(options.timeoutMs) / 1000.0
        let methods = await discoverAllowedMethods(server: server, sha256: sha, http: http, timeout: timeout)
        return try await uploadValidatedImage(
            server: server,
            bytes: bytes,
            mime: mime,
            sha: sha,
            identityPriv: identityPriv,
            http: http,
            options: options,
            timeout: timeout,
            methods: methods
        )
    }

    public struct BlobFetchResult: Equatable {
        public let bytes: [UInt8]
        public let mime: String
        public let url: String
    }

    /// Fetches image bytes over HTTPS (loopback HTTP only when opted in), verifies MIME magic and SHA-256.
    public static func fetchVerifiedBlob(
        url: String,
        expectedSha256: String,
        http: HTTPClient = URLSessionHTTPClient(),
        options: RequestOptions = RequestOptions()
    ) async throws -> BlobFetchResult {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAllowedMediaURL(trimmed, allowLoopback: options.allowLoopback) else {
            throw BlossomError(.invalidUrl, "The image address isn't a secure Blossom URL.")
        }
        let expected = expectedSha256.lowercased()
        guard isHex64Lowercase(expected) else {
            throw BlossomError(.invalidUrl, "Invalid expected blob hash.")
        }
        let timeout = TimeInterval(options.timeoutMs) / 1000.0
        let response = try await httpSend(http, HTTPRequest(
            method: "GET",
            url: trimmed,
            headers: ["Accept": allowedImageMimeTypes.joined(separator: ", ")],
            timeout: timeout,
            maxResponseBytes: maxBlobBytes
        ))
        guard response.ok else {
            throw serverError(response, reason: reasonText(response), action: "download")
        }
        let declaredHeader = response.header("content-type")
        let declaredMime = declaredHeader.flatMap { normalizeImageMime($0) }
        if let declared = declaredHeader, !declared.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, declaredMime == nil {
            throw BlossomError(.invalidType, "The image response has an unsupported content type.")
        }
        let bytes = response.body
        if bytes.isEmpty { throw BlossomError(.empty, "The image response was empty.") }
        guard let detected = detectImageMime(bytes) else {
            throw BlossomError(.invalidType, "The downloaded file is not a supported image.")
        }
        if let declared = declaredMime, declared != detected {
            throw BlossomError(.invalidType, "The image content does not match its declared type.")
        }
        let actual = hexString(sha256(bytes))
        if actual != expected {
            throw BlossomError(.hashMismatch, "The downloaded image failed its SHA-256 integrity check.")
        }
        return BlobFetchResult(bytes: bytes, mime: detected, url: trimmed)
    }

    /// Mirrors a blob using BUD-13 POST /<sha256> with source references, then verified fetch + PUT fallback.
    public static func mirrorBlobToServer(
        serverRaw: String,
        sha256 expectedSha: String,
        sources: [String],
        identityPriv: [UInt8],
        http: HTTPClient = URLSessionHTTPClient(),
        options: RequestOptions = RequestOptions()
    ) async throws -> BlobDescriptor {
        guard let server = normalizeServerURL(serverRaw, allowLoopback: options.allowLoopback) else {
            throw BlossomError(.invalidServer, "That Blossom server URL isn't valid.")
        }
        let expected = expectedSha.lowercased()
        guard isHex64Lowercase(expected) else {
            throw BlossomError(.invalidUrl, "Invalid blob hash for mirroring.")
        }
        let timeout = TimeInterval(options.timeoutMs) / 1000.0
        let auth = try authHeader(identityPriv: identityPriv, sha256: expected, server: server, action: "upload", options: options)
        var validSources: [String] = []
        for source in sources {
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, isAllowedMediaURL(trimmed, allowLoopback: options.allowLoopback) else { continue }
            if validSources.contains(trimmed) { continue }
            validSources.append(trimmed)
            if validSources.count >= maxSources { break }
        }
        let methods = await discoverAllowedMethods(server: server, sha256: expected, http: http, timeout: timeout)
        let canPostMirror = methods == nil || methods!.contains("POST")
        var lastError: BlossomError? = nil
        if !validSources.isEmpty && canPostMirror {
            let bodyText = validSources.joined(separator: "\n") + "\n"
            do {
                let response = try await httpSend(http, HTTPRequest(
                    method: "POST",
                    url: server + "/" + expected,
                    headers: ["Authorization": auth, "Content-Type": "text/plain"],
                    body: Array(bodyText.utf8),
                    timeout: timeout
                ))
                if response.ok {
                    let text = response.trimmedBodyText
                    if !text.isEmpty {
                        guard let descriptor = parseBlobDescriptor(json: text, allowLoopback: options.allowLoopback) else {
                            throw BlossomError(.invalidResponse, "The Blossom server returned an invalid mirror descriptor.")
                        }
                        if descriptor.sha256 == expected { return descriptor }
                        throw BlossomError(.invalidResponse, "The Blossom server returned an invalid mirror descriptor.")
                    }
                    let uploaded = max(1, options.nowSec ?? defaultNowSec())
                    return BlobDescriptor(url: server + "/" + expected, sha256: expected, size: 0, type: "image/png", uploaded: uploaded)
                }
                lastError = serverError(response, reason: reasonText(response), action: "mirror")
            } catch let error as BlossomError {
                lastError = error
            } catch {
                lastError = BlossomError(.network, "Could not reach the Blossom server.")
            }
        }
        for source in validSources {
            do {
                let blob = try await fetchVerifiedBlob(url: source, expectedSha256: expected, http: http, options: options)
                return try await uploadValidatedImage(
                    server: server,
                    bytes: blob.bytes,
                    mime: blob.mime,
                    sha: expected,
                    identityPriv: identityPriv,
                    http: http,
                    options: options,
                    timeout: timeout,
                    methods: methods
                )
            } catch let error as BlossomError {
                lastError = error
            }
        }
        throw lastError ?? BlossomError(.network, "Mirroring requires at least one valid source URL.")
    }

    /// Fetches the newest valid kind-10063 server list for one author from the given relays.
    public static func fetchAuthorBlossomServers(
        transport: RelayTransport,
        relays: [String],
        pubkeyHex: String,
        allowLoopback: Bool = false,
        limit: Int = 5
    ) async -> [String] {
        guard isHex64Lowercase(pubkeyHex), !relays.isEmpty else { return [] }
        let filter = "{\"kinds\":[\(kindServerList)],\"authors\":[\(JsonUtil.escape(pubkeyHex))],\"limit\":\(limit)}"
        var rawEvents: [String] = []
        await withTaskGroup(of: [String].self) { group in
            for relay in relays {
                group.addTask {
                    (try? await transport.fetch(filterJson: filter, from: relay)) ?? []
                }
            }
            for await events in group { rawEvents.append(contentsOf: events) }
        }
        return newestServerList(from: rawEvents, pubkeyHex: pubkeyHex, allowLoopback: allowLoopback)
    }

    private static func newestServerList(from rawEvents: [String], pubkeyHex: String, allowLoopback: Bool) -> [String] {
        var best: NostrEvent? = nil
        var seen = Set<String>()
        for raw in rawEvents {
            guard let event = NostrEvent.parse(json: raw),
                  event.kind == kindServerList,
                  event.pubkey == pubkeyHex,
                  event.verify(),
                  let id = event.id else { continue }
            if !seen.insert(id).inserted { continue }
            if let current = best {
                if event.createdAt > current.createdAt || (event.createdAt == current.createdAt && id < (current.id ?? "")) {
                    best = event
                }
            } else {
                best = event
            }
        }
        guard let winner = best else { return [] }
        return parseServerListEvent(winner, allowLoopback: allowLoopback) ?? []
    }

    // MARK: image references

    public struct ImageReference: Equatable {
        public var hash: String
        public var ext: String
        public var sources: [String]
    }

    public struct ExtractedImageReferences: Equatable {
        public let blossom: [ImageReference]
        public let nonBlossom: [String]
    }

    /// Extracts bounded Markdown image URLs and separates hash-addressed Blossom images from others.
    public static func extractImageReferences(body: String, extraUrls: [String] = []) -> ExtractedImageReferences {
        let maxScanned = 32
        var urls: [String] = []
        func push(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || urls.contains(trimmed) { return }
            if urls.count >= maxScanned { return }
            urls.append(trimmed)
        }
        if let regex = try? NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+(?:\"[^\"]*\"|'[^']*'|\\([^)]*\\)))?\\s*\\)") {
            let ns = body as NSString
            let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                if match.numberOfRanges > 1 {
                    push(ns.substring(with: match.range(at: 1)))
                }
                if urls.count >= maxScanned { break }
            }
        }
        for extra in extraUrls { push(extra) }
        var byHash: [String: ImageReference] = [:]
        var blossom: [ImageReference] = []
        var nonBlossom: [String] = []
        for url in urls {
            if let loc = extractHash(url), isAllowedMediaURL(url, allowLoopback: true) {
                if var existing = byHash[loc.hash] {
                    if !existing.sources.contains(url) { existing.sources.append(url) }
                    if existing.ext.isEmpty && !loc.ext.isEmpty { existing.ext = loc.ext }
                    byHash[loc.hash] = existing
                    if let idx = blossom.firstIndex(where: { $0.hash == loc.hash }) { blossom[idx] = existing }
                } else {
                    let entry = ImageReference(hash: loc.hash, ext: loc.ext, sources: [url])
                    byHash[loc.hash] = entry
                    blossom.append(entry)
                }
            } else {
                nonBlossom.append(url)
            }
        }
        return ExtractedImageReferences(blossom: blossom, nonBlossom: nonBlossom)
    }

    public static func isConfigured(servers: [String], allowLoopback: Bool = false) -> Bool {
        !normalizeServerList(servers, allowLoopback: allowLoopback).isEmpty
    }
}
