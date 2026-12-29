import Foundation

public struct IdentityQRContent: Equatable {
    public let nsec: String
    public let privKey: [UInt8]
    public let relays: [RelayEntry]

    public init(nsec: String, privKey: [UInt8], relays: [RelayEntry]) {
        self.nsec = nsec
        self.privKey = privKey
        self.relays = relays
    }
}

/// Versioned pairing QR payload carried between Markdown City devices.
/// Format: markdowncity://pair/v1?nsec=<percent-encoded nsec>&relay=<percent-encoded entry spec>[&relay=...]
/// The parser also accepts raw nsec/hex keys, nostr:nsec1... and other URIs containing nsec=.
public enum IdentityQR {
    public static let maxRelaysInQR = 10

    /// True when the input looks like a pairing URI/query payload rather than a raw nsec/hex key.
    public static func looksLikePairingPayload(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("markdowncity:") || lower.hasPrefix("nostr:") || lower.contains("nsec=")
    }

    private static func isUnreserved(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 46 || b == 95 || b == 126
    }

    private static func percentEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if isUnreserved(b) {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    private static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    private static func percentDecode(_ s: String) -> String {
        let bytes = Array(s.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 37, i + 2 < bytes.count, let hi = hexValue(bytes[i + 1]), let lo = hexValue(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
            } else if b == 43 {
                out.append(32) // '+' as space for query-style payloads
                i += 1
            } else {
                out.append(b)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func encode(entries: [RelayEntry], nsec: String) -> String {
        var parts = ["nsec=" + percentEncode(nsec)]
        for entry in entries.prefix(maxRelaysInQR) {
            parts.append("relay=" + percentEncode(entry.spec))
        }
        return "markdowncity://pair/v1?" + parts.joined(separator: "&")
    }

    public static func parse(_ raw: String) throws -> IdentityQRContent {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate: String? = nil
        var relaySpecs: [String] = []
        let lower = trimmed.lowercased()
        var query: Substring? = nil
        if lower.hasPrefix("markdowncity:") || lower.hasPrefix("nostr:") {
            if let qIndex = trimmed.firstIndex(of: "?") {
                query = trimmed[trimmed.index(after: qIndex)...]
            } else if lower.hasPrefix("nostr:") {
                candidate = String(trimmed.dropFirst("nostr:".count))
            }
        } else if lower.contains("nsec=") {
            // Bare query-style payloads such as "nsec=...&relay=..." are accepted too.
            query = trimmed[...]
        }
        if let query = query {
            for part in query.split(separator: "&", omittingEmptySubsequences: true) {
                let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { continue }
                let key = String(kv[0]).lowercased()
                let value = percentDecode(String(kv[1]))
                if key == "nsec" {
                    candidate = value
                } else if key == "relay" {
                    relaySpecs.append(value)
                }
            }
        }

        var key: [UInt8]? = nil
        if let candidate = candidate {
            key = try SyncEngine.parseIdentity(candidate)
        } else if let direct = try? SyncEngine.parseIdentity(trimmed) {
            key = direct
        } else if let range = trimmed.range(of: "nsec1[02-9ac-hj-np-z]+", options: [.regularExpression, .caseInsensitive]) {
            let token = String(trimmed[range])
            key = try? SyncEngine.parseIdentity(token)
        }
        guard let priv = key, Secp256k1.isValidPrivateKey(priv) else {
            throw StoreError.invalid("QR code does not contain a valid nsec identity key")
        }
        let nsec = Bech32.encode(hrp: "nsec", data: priv)
        var entries: [RelayEntry] = []
        var index: [String: Int] = [:]
        for spec in relaySpecs {
            guard let entry = try? RelayDirectory.parseEntrySpec(spec) else { continue }
            let k = RelayDirectory.normalizeRelayURL(entry.url)
            if let i = index[k] {
                entries[i].read = entries[i].read || entry.read
                entries[i].write = entries[i].write || entry.write
            } else {
                index[k] = entries.count
                entries.append(entry)
            }
        }
        if !entries.isEmpty && !entries.contains(where: { $0.write }) {
            // Keep usable read/write entries only; a read-only QR relay list is not useful for pairing.
            entries = []
        }
        return IdentityQRContent(nsec: nsec, privKey: priv, relays: entries)
    }
}
