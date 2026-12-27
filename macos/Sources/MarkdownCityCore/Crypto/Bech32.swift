import Foundation

public enum Bech32 {
    private static let charset: [Character] = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    private static let gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = ((chk & 0x1ffffff) << 5) ^ UInt32(v)
            for i in 0..<5 where ((top >> i) & 1) != 0 {
                chk ^= UInt32(gen[i])
            }
        }
        return chk
    }

    private static func hrpExpand(_ hrp: String) -> [UInt8] {
        let chars = Array(hrp.utf8)
        var out: [UInt8] = chars.map { $0 >> 5 }
        out.append(0)
        out.append(contentsOf: chars.map { $0 & 31 })
        return out
    }

    private static func convertBits(_ data: [UInt8], from: Int, to: Int, pad: Bool) -> [UInt8]? {
        var acc = 0
        var bits = 0
        var ret: [UInt8] = []
        let maxv = (1 << to) - 1
        for value in data {
            let v = Int(value)
            if v < 0 || (v >> from) != 0 { return nil }
            acc = (acc << from) | v
            bits += from
            while bits >= to {
                bits -= to
                ret.append(UInt8((acc >> bits) & maxv))
            }
        }
        if pad {
            if bits > 0 { ret.append(UInt8((acc << (to - bits)) & maxv)) }
        } else if bits >= from || ((acc << (to - bits)) & maxv) != 0 {
            return nil
        }
        return ret
    }

    public static func encode(hrp: String, data: [UInt8]) -> String {
        let five = convertBits(data, from: 8, to: 5, pad: true)!
        var values = hrpExpand(hrp)
        values.append(contentsOf: five)
        values.append(contentsOf: [UInt8](repeating: 0, count: 6))
        let mod = polymod(values) ^ 1
        var checksum: [UInt8] = []
        for i in 0..<6 {
            checksum.append(UInt8((mod >> (5 * (5 - i))) & 31))
        }
        var out = hrp + "1"
        for v in five + checksum { out.append(charset[Int(v)]) }
        return out
    }

    public static func decode(_ bech: String) -> (hrp: String, data: [UInt8])? {
        let lower = bech.lowercased()
        guard lower == bech || bech.uppercased() == bech else { return nil }
        guard let pos = lower.lastIndex(of: "1") else { return nil }
        let hrp = String(lower[lower.startIndex..<pos])
        let dataPart = String(lower[lower.index(after: pos)...])
        guard hrp.count >= 1, dataPart.count >= 6 else { return nil }
        var values: [UInt8] = []
        for c in dataPart {
            guard let idx = charset.firstIndex(of: c) else { return nil }
            values.append(UInt8(idx))
        }
        var check = hrpExpand(hrp)
        check.append(contentsOf: values)
        guard polymod(check) == 1 else { return nil }
        let payload = Array(values.dropLast(6))
        guard let bytes = convertBits(payload, from: 5, to: 8, pad: false) else { return nil }
        return (hrp, bytes)
    }
}
