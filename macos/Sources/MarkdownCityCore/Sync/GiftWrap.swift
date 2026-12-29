import Foundation

public enum WireError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let m): return "wire error: \(m)" }
    }
}

public enum GiftWrap {
    public static let rumorKind = 30078
    public static let sealKind = 13
    public static let wrapKind = 1059
    public static let wireVersion = "mc1"
    public static let sidecarWireVersion = "mc2"
    public static let clientStateWireVersion = "mc3"
    public static let zeroAux = [UInt8](repeating: 0, count: 32)

    /// Builds an unsigned NIP-78 rumor event + its canonical JSON for any mc version.
    public static func makeUnsignedRumor(pubkeyHex: String, createdAt: Int64, tags: [[String]], content: String) -> (event: NostrEvent, json: String) {
        var r = NostrEvent(kind: rumorKind, pubkey: pubkeyHex, createdAt: createdAt, tags: tags, content: content)
        let id = r.computeId()
        r.id = id
        let json = "{\"kind\":\(rumorKind),\"pubkey\":\(JsonUtil.escape(pubkeyHex)),\"created_at\":\(createdAt),\"tags\":\(JsonUtil.tags(tags)),\"content\":\(JsonUtil.escape(content)),\"id\":\(JsonUtil.escape(id))}"
        return (r, json)
    }

    public static func rumorJSON(op: Operation, identityPubHex: String, rumorId: String) -> String {
        let tags = [[ "d", "note:" + op.id ], ["v", wireVersion]]
        return "{\"kind\":\(rumorKind),\"pubkey\":\(JsonUtil.escape(identityPubHex)),\"created_at\":\(op.ts / 1000),\"tags\":\(JsonUtil.tags(tags)),\"content\":\(JsonUtil.escape(op.toJSONString())),\"id\":\(JsonUtil.escape(rumorId))}"
    }

    public static func makeRumor(op: Operation, identityPubHex: String) -> (event: NostrEvent, json: String) {
        makeUnsignedRumor(pubkeyHex: identityPubHex, createdAt: op.ts / 1000, tags: [["d", "note:" + op.id], ["v", wireVersion]], content: op.toJSONString())
    }

    /// mc2 sidecar rumor: d-tag meta:<note-id>, v-tag mc2, created_at floor(generated_at / 1000).
    public static func makeSidecarRumor(sidecar: Sidecar, identityPubHex: String) -> (event: NostrEvent, json: String) {
        makeUnsignedRumor(
            pubkeyHex: identityPubHex,
            createdAt: sidecar.generatedAt / 1000,
            tags: [["d", "meta:" + sidecar.id], ["v", sidecarWireVersion]],
            content: sidecar.toJSONString()
        )
    }

    /// mc3 client-state rumor: d-tag client:<device-id>, v-tag mc3, created_at floor(updated_at / 1000).
    public static func makeClientStateRumor(state: ClientState, identityPubHex: String) -> (event: NostrEvent, json: String) {
        makeUnsignedRumor(
            pubkeyHex: identityPubHex,
            createdAt: state.updatedAt / 1000,
            tags: [["d", "client:" + state.device], ["v", clientStateWireVersion]],
            content: state.toJSONString()
        )
    }

    /// NIP-59 seal: pubkey equals the sender/rumor identity pubkey, signed by the identity key,
    /// and encrypted to the identity key (self-addressed sync).
    public static func makeSeal(rumorJson: String, identityPriv: [UInt8], identityPubHex: String, createdAt: Int64, nonce: [UInt8]) throws -> NostrEvent {
        guard let identityPub = Hex.decode(identityPubHex), identityPub.count == 32 else { throw WireError.invalid("bad identity pubkey") }
        let ck = try NIP44.conversationKey(privA: identityPriv, pubB: identityPub)
        let content = try NIP44.encrypt(plaintext: rumorJson, conversationKey: ck, nonce: nonce)
        var seal = NostrEvent(kind: sealKind, pubkey: identityPubHex, createdAt: createdAt, tags: [], content: content)
        let id = seal.computeId()
        guard let idBytes = Hex.decode(id), let sig = Secp256k1.schnorrSign(message: idBytes, priv: identityPriv, aux: zeroAux) else { throw WireError.invalid("sign failed") }
        seal.id = id
        seal.sig = Hex.encode(sig)
        return seal
    }

    public static func makeWrap(sealJson: String, identityPubHex: String, wrapPriv: [UInt8], createdAt: Int64, nonce: [UInt8]) throws -> NostrEvent {
        guard let wrapPub = Secp256k1.publicKeyXOnly(priv: wrapPriv), let identityPub = Hex.decode(identityPubHex), identityPub.count == 32 else { throw WireError.invalid("bad keys") }
        let ck = try NIP44.conversationKey(privA: wrapPriv, pubB: identityPub)
        let content = try NIP44.encrypt(plaintext: sealJson, conversationKey: ck, nonce: nonce)
        var wrap = NostrEvent(kind: wrapKind, pubkey: Hex.encode(wrapPub), createdAt: createdAt, tags: [["p", identityPubHex]], content: content)
        let id = wrap.computeId()
        guard let idBytes = Hex.decode(id), let sig = Secp256k1.schnorrSign(message: idBytes, priv: wrapPriv, aux: zeroAux) else { throw WireError.invalid("sign failed") }
        wrap.id = id
        wrap.sig = Hex.encode(sig)
        return wrap
    }

    public static func randomCreatedAt(nowMs: Int64) -> Int64 {
        let nowSec = nowMs / 1000
        let back = Int64.random(in: 60...172800)
        return max(0, nowSec - back)
    }

    /// Deterministic construction (used for tests against wrap_reference): caller supplies wrap key, timestamps, nonces.
    public static func buildDeterministicWrap(op: Operation, identityPriv: [UInt8], identityPubHex: String, wrapPriv: [UInt8], sealCreatedAt: Int64, wrapCreatedAt: Int64, sealNonce: [UInt8], wrapNonce: [UInt8]) throws -> (rumor: NostrEvent, seal: NostrEvent, wrap: NostrEvent) {
        let (rumor, rumorJson) = makeRumor(op: op, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: sealCreatedAt, nonce: sealNonce)
        let wrap = try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: wrapCreatedAt, nonce: wrapNonce)
        return (rumor, seal, wrap)
    }

    /// Production wrap with a fresh ephemeral wrap key, fresh nonces and randomized timestamps.
    public static func createWrap(op: Operation, identityPriv: [UInt8], identityPubHex: String, nowMs: Int64) throws -> NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(wrapPriv) { wrapPriv = Hex.randomBytes(32) }
        let (_, rumorJson) = makeRumor(op: op, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
        let wrap = try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
        return wrap
    }

    /// Deterministic mc2 sidecar wrap (used for tests against mc2.sidecar_reference).
    public static func buildDeterministicSidecarWrap(sidecar: Sidecar, identityPriv: [UInt8], identityPubHex: String, wrapPriv: [UInt8], sealCreatedAt: Int64, wrapCreatedAt: Int64, sealNonce: [UInt8], wrapNonce: [UInt8]) throws -> (rumor: NostrEvent, seal: NostrEvent, wrap: NostrEvent) {
        let (rumor, rumorJson) = makeSidecarRumor(sidecar: sidecar, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: sealCreatedAt, nonce: sealNonce)
        let wrap = try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: wrapCreatedAt, nonce: wrapNonce)
        return (rumor, seal, wrap)
    }

    /// Production mc2 sidecar wrap with a fresh ephemeral wrap key, fresh nonces and randomized timestamps.
    public static func createSidecarWrap(sidecar: Sidecar, identityPriv: [UInt8], identityPubHex: String, nowMs: Int64) throws -> NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(wrapPriv) { wrapPriv = Hex.randomBytes(32) }
        let (_, rumorJson) = makeSidecarRumor(sidecar: sidecar, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
        return try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
    }

    /// Deterministic mc3 client-state wrap (used for conformance tests).
    public static func buildDeterministicClientStateWrap(state: ClientState, identityPriv: [UInt8], identityPubHex: String, wrapPriv: [UInt8], sealCreatedAt: Int64, wrapCreatedAt: Int64, sealNonce: [UInt8], wrapNonce: [UInt8]) throws -> (rumor: NostrEvent, seal: NostrEvent, wrap: NostrEvent) {
        let (rumor, rumorJson) = makeClientStateRumor(state: state, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: sealCreatedAt, nonce: sealNonce)
        let wrap = try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: wrapCreatedAt, nonce: wrapNonce)
        return (rumor, seal, wrap)
    }

    /// Production mc3 client-state wrap with fresh ephemeral key, nonces and randomized timestamps.
    public static func createClientStateWrap(state: ClientState, identityPriv: [UInt8], identityPubHex: String, nowMs: Int64) throws -> NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while !Secp256k1.isValidPrivateKey(wrapPriv) { wrapPriv = Hex.randomBytes(32) }
        let (_, rumorJson) = makeClientStateRumor(state: state, identityPubHex: identityPubHex)
        let seal = try makeSeal(rumorJson: rumorJson, identityPriv: identityPriv, identityPubHex: identityPubHex, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
        return try makeWrap(sealJson: seal.signedJSON(), identityPubHex: identityPubHex, wrapPriv: wrapPriv, createdAt: randomCreatedAt(nowMs: nowMs), nonce: Hex.randomBytes(32))
    }

    /// Decrypts and authenticates a wrap addressed to the identity key, then dispatches on the rumour v-tag.
    /// NIP-59 authentication: wrap (ephemeral key) -> seal (signed by identity key, pubkey == identity) -> rumor (pubkey == identity).
    /// Unknown/missing v-tags return `.unsupported` so callers can defer them without poisoning processed_events.
    public static func open(wrap: NostrEvent, identityPriv: [UInt8]) throws -> OpenedWrap {
        guard wrap.kind == wrapKind else { throw WireError.invalid("wrap kind") }
        guard wrap.verify() else { throw WireError.invalid("wrap id/signature") }
        guard wrap.tags.count == 1, wrap.tags[0].count == 2, wrap.tags[0][0] == "p" else { throw WireError.invalid("wrap tags") }
        guard let identityPub = Secp256k1.publicKeyXOnly(priv: identityPriv) else { throw WireError.invalid("identity key") }
        let identityPubHex = Hex.encode(identityPub)
        guard wrap.tags[0][1] == identityPubHex else { throw WireError.invalid("wrap recipient != identity") }
        guard let wrapPub = Hex.decode(wrap.pubkey), wrapPub.count == 32 else { throw WireError.invalid("wrap pubkey") }
        let wrapCk = try NIP44.conversationKey(privA: identityPriv, pubB: wrapPub)
        let sealJson = try NIP44.decrypt(payload: wrap.content, conversationKey: wrapCk)
        guard let seal = NostrEvent.parse(json: sealJson) else { throw WireError.invalid("seal json") }
        guard seal.kind == sealKind else { throw WireError.invalid("seal kind") }
        guard seal.tags.isEmpty else { throw WireError.invalid("seal tags") }
        guard seal.verify() else { throw WireError.invalid("seal id/signature") }
        guard seal.pubkey == identityPubHex else { throw WireError.invalid("seal pubkey != identity") }
        let sealCk = try NIP44.conversationKey(privA: identityPriv, pubB: identityPub)
        let rumorJson = try NIP44.decrypt(payload: seal.content, conversationKey: sealCk)
        guard let rumor = NostrEvent.parse(json: rumorJson) else { throw WireError.invalid("rumor json") }
        guard rumor.kind == rumorKind else { throw WireError.invalid("rumor kind") }
        guard let expectedId = rumor.id, rumor.computeId() == expectedId else { throw WireError.invalid("rumor id") }
        guard rumor.pubkey == identityPubHex else { throw WireError.invalid("rumor pubkey != identity") }
        let versionTags = rumor.tags.filter { $0.count == 2 && $0[0] == "v" }.map { $0[1] }
        if versionTags.contains(wireVersion) {
            let op = try Operation.parse(json: rumor.content)
            guard rumor.tags.contains(["d", "note:" + op.id]) else { throw WireError.invalid("rumor d tag") }
            guard rumor.tags.contains(["v", wireVersion]) else { throw WireError.invalid("rumor v tag") }
            return .operation(op: op, rumorId: expectedId)
        }
        if versionTags.contains(sidecarWireVersion) {
            let sidecar = try Sidecar.parse(json: rumor.content)
            guard rumor.tags.count == 2,
                  rumor.tags.contains(["d", "meta:" + sidecar.id]),
                  rumor.tags.contains(["v", sidecarWireVersion]) else {
                throw WireError.invalid("rumor tags")
            }
            return .sidecar(sidecar: sidecar, rumorId: expectedId)
        }
        if versionTags.contains(clientStateWireVersion) {
            let state = try ClientState.parse(json: rumor.content)
            guard rumor.tags.count == 2,
                  rumor.tags[0] == ["d", "client:" + state.device],
                  rumor.tags[1] == ["v", clientStateWireVersion] else {
                throw WireError.invalid("rumor tags")
            }
            return .clientState(state: state, rumorId: expectedId)
        }
        return .unsupported(version: versionTags.first)
    }
}

/// Result of decrypting/authenticating a wrap. Unknown versions are deferred without poisoning.
public enum OpenedWrap: Equatable {
    case operation(op: Operation, rumorId: String)
    case sidecar(sidecar: Sidecar, rumorId: String)
    case clientState(state: ClientState, rumorId: String)
    case unsupported(version: String?)
}
