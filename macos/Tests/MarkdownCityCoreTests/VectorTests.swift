import XCTest
@testable import MarkdownCityCore

final class VectorTests: XCTestCase {
    static let vectorsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/vectors/vectors.json")

    static let vectors: [String: Any] = {
        let data = try! Data(contentsOf: vectorsURL)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    func testKeysAndBech32() throws {
        let keys = Self.vectors["keys"] as! [[String: Any]]
        for k in keys {
            let priv = Hex.decode(k["priv_hex"] as! String)!
            let pub = Hex.encode(Secp256k1.publicKeyXOnly(priv: priv)!)
            XCTAssertEqual(pub, k["pub_hex"] as! String, "pubkey for \(k["name"]!)")
            let nsec = Bech32.encode(hrp: "nsec", data: priv)
            XCTAssertEqual(nsec, k["nsec"] as! String)
            let npub = Bech32.encode(hrp: "npub", data: Hex.decode(pub)!)
            XCTAssertEqual(npub, k["npub"] as! String)
            let dec = Bech32.decode(nsec)
            XCTAssertEqual(dec?.hrp, "nsec")
            XCTAssertEqual(dec?.data, priv)
        }
    }

    func testNip44ConversationKeys() throws {
        let list = (Self.vectors["nip44"] as! [String: Any])["conversation_key"] as! [[String: Any]]
        for v in list {
            let priv = Hex.decode(v["priv_a"] as! String)!
            let pub = Hex.decode(v["pub_b"] as! String)!
            let ck = try NIP44.conversationKey(privA: priv, pubB: pub)
            XCTAssertEqual(Hex.encode(ck), v["conversation_key"] as! String)
        }
    }

    func testNip44MessageKeys() throws {
        let list = (Self.vectors["nip44"] as! [String: Any])["message_keys"] as! [[String: Any]]
        for v in list {
            let ck = Hex.decode(v["conversation_key"] as! String)!
            let nonce = Hex.decode(v["nonce"] as! String)!
            let mk = try NIP44.messageKeys(conversationKey: ck, nonce: nonce)
            XCTAssertEqual(Hex.encode(mk.chachaKey), v["chacha_key"] as! String)
            XCTAssertEqual(Hex.encode(mk.chachaNonce), v["chacha_nonce"] as! String)
            XCTAssertEqual(Hex.encode(mk.hmacKey), v["hmac_key"] as! String)
        }
    }

    func testPaddingTable() {
        let list = (Self.vectors["nip44"] as! [String: Any])["padding"] as! [[String: Any]]
        for v in list {
            let len = (v["len"] as! NSNumber).intValue
            let padded = (v["padded"] as! NSNumber).intValue
            XCTAssertEqual(NIP44.calcPaddedLen(len), padded, "padding len \(len)")
        }
    }

    func testChaCha20() {
        let list = (Self.vectors["nip44"] as! [String: Any])["chacha20"] as! [[String: Any]]
        for v in list {
            let key = Hex.decode(v["key_hex"] as! String)!
            let nonce = Hex.decode(v["nonce_hex"] as! String)!
            let expected = Hex.decode(v["keystream_hex"] as! String)!
            let stream = ChaCha20.xor(key: key, nonce: nonce, data: [UInt8](repeating: 0, count: expected.count))
            XCTAssertEqual(stream, expected)
        }
    }

    func testNip44EncryptDecryptVectors() throws {
        let list = (Self.vectors["nip44"] as! [String: Any])["encrypt"] as! [[String: Any]]
        XCTAssertGreaterThan(list.count, 10)
        for v in list {
            let pt = v["plaintext"] as! String
            let ck = Hex.decode(v["conversation_key"] as! String)!
            let nonce = Hex.decode(v["nonce"] as! String)!
            let payload = v["payload"] as! String
            let out = try NIP44.encrypt(plaintext: pt, conversationKey: ck, nonce: nonce)
            XCTAssertEqual(out, payload, "encrypt payload mismatch for len \(pt.utf8.count)")
            let dec = try NIP44.decrypt(payload: payload, conversationKey: ck)
            XCTAssertEqual(dec, pt)
        }
    }

    func testNip44TamperDetection() throws {
        let list = (Self.vectors["nip44"] as! [String: Any])["encrypt"] as! [[String: Any]]
        let v = list[3]
        let ck = Hex.decode(v["conversation_key"] as! String)!
        var bytes = Array(Data(base64Encoded: v["payload"] as! String)!)
        bytes[bytes.count - 5] ^= 0x01
        let tampered = Data(bytes).base64EncodedString()
        XCTAssertThrowsError(try NIP44.decrypt(payload: tampered, conversationKey: ck))
    }

    func testEventIds() {
        let list = Self.vectors["event_id"] as! [[String: Any]]
        for v in list {
            let tags = (v["tags"] as! [[String]])
            let ev = NostrEvent(kind: (v["kind"] as! NSNumber).intValue, pubkey: v["pubkey"] as! String, createdAt: (v["created_at"] as! NSNumber).int64Value, tags: tags, content: v["content"] as! String)
            XCTAssertEqual(ev.computeId(), v["id"] as! String)
        }
    }

    func testSchnorrVectors() {
        let list = Self.vectors["schnorr"] as! [[String: Any]]
        for v in list {
            let priv = Hex.decode(v["priv_hex"] as! String)!
            let msg = Hex.decode(v["msg_hex"] as! String)!
            let aux = Hex.decode(v["aux_hex"] as! String)!
            let pub = Hex.decode(v["pub_hex"] as! String)!
            let sig = Secp256k1.schnorrSign(message: msg, priv: priv, aux: aux)
            XCTAssertEqual(Hex.encode(sig!), v["sig_hex"] as! String)
            XCTAssertTrue(Secp256k1.schnorrVerify(signature: sig!, message: msg, pubkeyXOnly: pub))
            var bad = sig!
            bad[10] ^= 0x01
            XCTAssertFalse(Secp256k1.schnorrVerify(signature: bad, message: msg, pubkeyXOnly: pub))
        }
    }

    func testOpOrderVectors() throws {
        let list = Self.vectors["op_order"] as! [[String: Any]]
        for v in list {
            let dataA = try JSONSerialization.data(withJSONObject: v["a"]!, options: [.sortedKeys])
            let dataB = try JSONSerialization.data(withJSONObject: v["b"]!, options: [.sortedKeys])
            let a = try Operation.parse(json: String(data: dataA, encoding: .utf8)!)
            let b = try Operation.parse(json: String(data: dataB, encoding: .utf8)!)
            let winner = Operation.compare(a, b) >= 0 ? "A" : "B"
            XCTAssertEqual(winner, v["winner"] as! String, v["name"] as! String)
        }
    }

    func testReferenceWrapMatchesExactly() throws {
        let ref = Self.vectors["wrap_reference"] as! [String: Any]
        let opDict = ref["op"] as! [String: Any]
        let op = try Operation.parse(json: String(data: try JSONSerialization.data(withJSONObject: opDict, options: [.sortedKeys]), encoding: .utf8)!)
        let identityPriv = Hex.decode(ref["identity_priv_hex"] as! String)!
        let identityPub = ref["identity_pub_hex"] as! String
        let wrapPriv = Hex.decode(ref["wrap_priv_hex"] as! String)!
        let sealRef = ref["seal"] as! [String: Any]
        let wrapRef = ref["wrap"] as! [String: Any]
        let rumorRef = ref["rumor"] as! [String: Any]

        let built = try GiftWrap.buildDeterministicWrap(
            op: op, identityPriv: identityPriv, identityPubHex: identityPub,
            wrapPriv: wrapPriv,
            sealCreatedAt: (sealRef["created_at"] as! NSNumber).int64Value,
            wrapCreatedAt: (wrapRef["created_at"] as! NSNumber).int64Value,
            sealNonce: Hex.decode(ref["seal_nonce_hex"] as! String)!,
            wrapNonce: Hex.decode(ref["wrap_nonce_hex"] as! String)!
        )
        XCTAssertEqual(built.rumor.id!, rumorRef["id"] as! String)
        XCTAssertEqual(built.seal.pubkey, identityPub)
        XCTAssertEqual(sealRef["pubkey"] as! String, identityPub)
        XCTAssertEqual(built.seal.id!, sealRef["id"] as! String)
        XCTAssertEqual(built.seal.content, sealRef["content"] as! String)
        XCTAssertEqual(built.seal.sig!, sealRef["sig"] as! String)
        XCTAssertEqual(built.wrap.id!, wrapRef["id"] as! String)
        XCTAssertEqual(built.wrap.content, wrapRef["content"] as! String)
        XCTAssertEqual(built.wrap.sig!, wrapRef["sig"] as! String)
        XCTAssertEqual(built.wrap.signedJSON(), NostrEvent.parse(json: built.wrap.signedJSON())!.signedJSON())

        // Open the reference wrap produced by nostr-tools
        let refWrapJson = String(data: try JSONSerialization.data(withJSONObject: wrapRef, options: []), encoding: .utf8)!
        let refWrap = NostrEvent.parse(json: refWrapJson)!
        let opened = try GiftWrap.open(wrap: refWrap, identityPriv: identityPriv)
        XCTAssertEqual(opened.op.op, "put")
        XCTAssertEqual(opened.op.title, "Reference Note")
        XCTAssertEqual(opened.op.id, op.id)
        XCTAssertEqual(opened.rumorId, rumorRef["id"] as! String)
    }
}
