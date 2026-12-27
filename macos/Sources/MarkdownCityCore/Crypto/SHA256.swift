import Foundation
import CryptoKit

public func sha256(_ data: [UInt8]) -> [UInt8] {
    Array(SHA256.hash(data: Data(data)))
}

public func sha256(_ data: Data) -> [UInt8] {
    Array(SHA256.hash(data: data))
}

public func hmacSHA256(key: [UInt8], data: [UInt8]) -> [UInt8] {
    let k = SymmetricKey(data: Data(key))
    let mac = HMAC<SHA256>.authenticationCode(for: Data(data), using: k)
    return Array(mac)
}

public func hkdfExtractSHA256(salt: [UInt8], ikm: [UInt8]) -> [UInt8] {
    hmacSHA256(key: salt, data: ikm)
}

public func hkdfExpandSHA256(prk: [UInt8], info: [UInt8], length: Int) -> [UInt8] {
    let key = SymmetricKey(data: Data(prk))
    var okm = [UInt8]()
    var t: [UInt8] = []
    var counter: UInt8 = 1
    while okm.count < length {
        var input = t
        input.append(contentsOf: info)
        input.append(counter)
        t = Array(HMAC<SHA256>.authenticationCode(for: Data(input), using: key))
        okm.append(contentsOf: t)
        counter &+= 1
    }
    return Array(okm.prefix(length))
}
