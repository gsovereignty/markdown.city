import Foundation

public enum NIP44Error: Error, LocalizedError {
    case invalidKey, invalidPayload, invalidMAC, invalidPadding

    public var errorDescription: String? {
        switch self {
        case .invalidKey: return "invalid key"
        case .invalidPayload: return "invalid payload"
        case .invalidMAC: return "invalid MAC"
        case .invalidPadding: return "invalid padding"
        }
    }
}

public enum NIP44 {
    public static let versionByte: UInt8 = 2

    public static func conversationKey(privA: [UInt8], pubB: [UInt8]) throws -> [UInt8] {
        guard let sharedX = Secp256k1.ecdhX(priv: privA, pubXOnly: pubB) else { throw NIP44Error.invalidKey }
        return hkdfExtractSHA256(salt: Array("nip44-v2".utf8), ikm: sharedX)
    }

    public static func messageKeys(conversationKey: [UInt8], nonce: [UInt8]) throws -> (chachaKey: [UInt8], chachaNonce: [UInt8], hmacKey: [UInt8]) {
        guard conversationKey.count == 32, nonce.count == 32 else { throw NIP44Error.invalidKey }
        let keys = hkdfExpandSHA256(prk: conversationKey, info: nonce, length: 76)
        return (Array(keys[0..<32]), Array(keys[32..<44]), Array(keys[44..<76]))
    }

    public static func calcPaddedLen(_ len: Int) -> Int {
        precondition(len >= 1)
        if len <= 32 { return 32 }
        var nextPower = 1
        while nextPower < len { nextPower <<= 1 }
        let chunk = nextPower <= 256 ? 32 : nextPower / 8
        return chunk * ((len - 1) / chunk + 1)
    }

    public static func pad(_ plaintext: [UInt8]) -> [UInt8] {
        let len = plaintext.count
        precondition(len >= 1, "plaintext must not be empty")
        var out: [UInt8] = []
        if len >= 65536 {
            out.append(0)
            out.append(0)
            out.append(UInt8((len >> 24) & 0xff))
            out.append(UInt8((len >> 16) & 0xff))
            out.append(UInt8((len >> 8) & 0xff))
            out.append(UInt8(len & 0xff))
        } else {
            out.append(UInt8((len >> 8) & 0xff))
            out.append(UInt8(len & 0xff))
        }
        out.append(contentsOf: plaintext)
        let paddedLen = calcPaddedLen(len)
        out.append(contentsOf: [UInt8](repeating: 0, count: max(0, paddedLen - len)))
        return out
    }

    public static func unpad(_ padded: [UInt8]) throws -> [UInt8] {
        guard padded.count >= 1 else { throw NIP44Error.invalidPadding }
        var unpaddedLen = 0
        var prefixLen = 2
        let firstTwo = (Int(padded[0]) << 8) | Int(padded[1])
        if firstTwo == 0 {
            guard padded.count >= 6 else { throw NIP44Error.invalidPadding }
            let len = (Int(padded[2]) << 24) | (Int(padded[3]) << 16) | (Int(padded[4]) << 8) | Int(padded[5])
            guard len >= 65536 else { throw NIP44Error.invalidPadding }
            unpaddedLen = len
            prefixLen = 6
        } else {
            unpaddedLen = firstTwo
        }
        guard unpaddedLen >= 1 else { throw NIP44Error.invalidPadding }
        guard padded.count == prefixLen + calcPaddedLen(unpaddedLen) else { throw NIP44Error.invalidPadding }
        return Array(padded[prefixLen..<(prefixLen + unpaddedLen)])
    }

    public static func encrypt(plaintext: String, conversationKey: [UInt8], nonce: [UInt8]) throws -> String {
        let padded = pad(Array(plaintext.utf8))
        let keys = try messageKeys(conversationKey: conversationKey, nonce: nonce)
        let ciphertext = ChaCha20.xor(key: keys.chachaKey, nonce: keys.chachaNonce, data: padded)
        var macInput = nonce
        macInput.append(contentsOf: ciphertext)
        let mac = hmacSHA256(key: keys.hmacKey, data: macInput)
        var payload: [UInt8] = [versionByte]
        payload.append(contentsOf: nonce)
        payload.append(contentsOf: ciphertext)
        payload.append(contentsOf: mac)
        return Data(payload).base64EncodedString()
    }

    public static func decrypt(payload: String, conversationKey: [UInt8]) throws -> String {
        guard payload.count >= 132, let data = Data(base64Encoded: payload), data.count >= 99 else {
            throw NIP44Error.invalidPayload
        }
        let bytes = Array(data)
        guard bytes[0] == versionByte else { throw NIP44Error.invalidPayload }
        let nonce = Array(bytes[1..<33])
        let ciphertext = Array(bytes[33..<(bytes.count - 32)])
        let mac = Array(bytes[(bytes.count - 32)...])
        let keys = try messageKeys(conversationKey: conversationKey, nonce: nonce)
        var macInput = nonce
        macInput.append(contentsOf: ciphertext)
        let expected = hmacSHA256(key: keys.hmacKey, data: macInput)
        guard expected == mac else { throw NIP44Error.invalidMAC }
        let padded = ChaCha20.xor(key: keys.chachaKey, nonce: keys.chachaNonce, data: ciphertext)
        return String(decoding: try unpad(padded), as: UTF8.self)
    }
}
