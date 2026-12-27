import Foundation
import CSecp256k1

public enum Secp256k1 {
    private static let ctx: OpaquePointer = {
        guard let c = secp256k1_context_create(UInt32(SECP256K1_CONTEXT_SIGN | SECP256K1_CONTEXT_VERIFY)) else {
            fatalError("secp256k1_context_create failed")
        }
        return c
    }()

    public static func isValidPrivateKey(_ priv: [UInt8]) -> Bool {
        guard priv.count == 32 else { return false }
        return priv.withUnsafeBufferPointer { p in secp256k1_ec_seckey_verify(ctx, p.baseAddress!) } == 1
    }

    /// Returns the 32-byte x-only public key.
    public static func publicKeyXOnly(priv: [UInt8]) -> [UInt8]? {
        guard priv.count == 32 else { return nil }
        var pubkey = secp256k1_pubkey()
        let ok = priv.withUnsafeBufferPointer { secp256k1_ec_pubkey_create(ctx, &pubkey, $0.baseAddress!) }
        guard ok == 1 else { return nil }
        var serialized = [UInt8](repeating: 0, count: 65)
        var outlen = 65
        let ok2 = secp256k1_ec_pubkey_serialize(ctx, &serialized, &outlen, &pubkey, UInt32(SECP256K1_EC_UNCOMPRESSED))
        guard ok2 == 1, outlen == 65 else { return nil }
        return Array(serialized[1..<33])
    }

    /// BIP-340 Schnorr sign. aux must be 32 bytes (deterministic if zeroed).
    public static func schnorrSign(message: [UInt8], priv: [UInt8], aux: [UInt8]) -> [UInt8]? {
        guard priv.count == 32, aux.count == 32 else { return nil }
        var msg = message
        if msg.count != 32 { msg = sha256(message) }
        var keypair = secp256k1_keypair()
        let ok = priv.withUnsafeBufferPointer { secp256k1_keypair_create(ctx, &keypair, $0.baseAddress!) }
        guard ok == 1 else { return nil }
        var sig = [UInt8](repeating: 0, count: 64)
        let ok2 = msg.withUnsafeBufferPointer { m in
            aux.withUnsafeBufferPointer { a in
                secp256k1_schnorrsig_sign32(ctx, &sig, m.baseAddress!, &keypair, a.baseAddress!)
            }
        }
        return ok2 == 1 ? sig : nil
    }

    public static func schnorrVerify(signature: [UInt8], message: [UInt8], pubkeyXOnly: [UInt8]) -> Bool {
        guard signature.count == 64, pubkeyXOnly.count == 32, message.count == 32 else { return false }
        var xonly = secp256k1_xonly_pubkey()
        guard pubkeyXOnly.withUnsafeBufferPointer({ secp256k1_xonly_pubkey_parse(ctx, &xonly, $0.baseAddress!) }) == 1 else { return false }
        var sig = signature
        var msg = message
        return sig.withUnsafeMutableBufferPointer { s in
            msg.withUnsafeMutableBufferPointer { m in
                secp256k1_schnorrsig_verify(ctx, s.baseAddress!, m.baseAddress!, 32, &xonly)
            }
        } == 1
    }

    /// ECDH: returns x-coordinate of priv * lift_x(pubXOnly) (32 bytes).
    public static func ecdhX(priv: [UInt8], pubXOnly: [UInt8]) -> [UInt8]? {
        guard priv.count == 32, pubXOnly.count == 32 else { return nil }
        var compressed = [UInt8](repeating: 0, count: 33)
        compressed[0] = 0x02
        compressed.replaceSubrange(1..<33, with: pubXOnly)
        var pubkey = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_parse(ctx, &pubkey, compressed, 33) == 1 else { return nil }
        var out = [UInt8](repeating: 0, count: 32)
        let ok = priv.withUnsafeBufferPointer { secp in
            mc_ecdh_x(ctx, &out, &pubkey, secp.baseAddress!)
        }
        return ok == 1 ? out : nil
    }
}
