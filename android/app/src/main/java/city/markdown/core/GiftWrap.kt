package city.markdown.core

class WireException(message: String) : Exception(message)

/** Result of decrypting/authenticating a wrap. Unknown versions are deferred without poisoning. */
sealed class OpenedWrap {
    data class OpenedOperation(val op: Operation, val rumorId: String) : OpenedWrap()
    data class OpenedSidecar(val sidecar: Sidecar, val rumorId: String) : OpenedWrap()
    data class OpenedClientState(val state: ClientState, val rumorId: String) : OpenedWrap()
    data class Unsupported(val version: String?) : OpenedWrap()
}

object GiftWrap {
    const val RUMOR_KIND = 30078
    const val SEAL_KIND = 13
    const val WRAP_KIND = 1059
    const val WIRE_VERSION = "mc1"
    const val SIDECAR_WIRE_VERSION = "mc2"
    const val CLIENT_STATE_WIRE_VERSION = "mc3"
    val ZERO_AUX = ByteArray(32)

    /** Builds an unsigned NIP-78 rumor event + its canonical JSON for any mc version. */
    fun makeUnsignedRumor(pubkeyHex: String, createdAt: Long, tags: List<List<String>>, content: String): Pair<NostrEvent, String> {
        val event = NostrEvent(RUMOR_KIND, pubkeyHex, createdAt, tags, content)
        val id = event.computeId()
        val withId = event.copy(id = id)
        val json = "{\"kind\":$RUMOR_KIND,\"pubkey\":${Json.escape(pubkeyHex)},\"created_at\":$createdAt,\"tags\":${Json.tags(tags)},\"content\":${Json.escape(content)},\"id\":${Json.escape(id)}}"
        return Pair(withId, json)
    }

    fun makeRumor(op: Operation, identityPubHex: String): Pair<NostrEvent, String> =
        makeUnsignedRumor(identityPubHex, op.ts / 1000, listOf(listOf("d", "note:" + op.id), listOf("v", WIRE_VERSION)), op.toJsonString())

    /** mc2 sidecar rumor: d-tag meta:<note-id>, v-tag mc2, created_at floor(generated_at / 1000). */
    fun makeSidecarRumor(sidecar: Sidecar, identityPubHex: String): Pair<NostrEvent, String> =
        makeUnsignedRumor(
            identityPubHex,
            sidecar.generatedAt / 1000,
            listOf(listOf("d", "meta:" + sidecar.id), listOf("v", SIDECAR_WIRE_VERSION)),
            sidecar.toJsonString(),
        )

    /** mc3 client-state rumor: d-tag client:<device-id>, v-tag mc3, created_at floor(updated_at / 1000). */
    fun makeClientStateRumor(state: ClientState, identityPubHex: String): Pair<NostrEvent, String> =
        makeUnsignedRumor(
            identityPubHex,
            state.updatedAt / 1000,
            listOf(listOf("d", "client:" + state.device), listOf("v", CLIENT_STATE_WIRE_VERSION)),
            state.toJsonString(),
        )

    /**
     * NIP-59 seal: pubkey equals the sender/rumor identity pubkey, signed by the identity key,
     * and encrypted to the identity key (self-addressed sync).
     */
    fun makeSeal(rumorJson: String, identityPriv: ByteArray, identityPubHex: String, createdAt: Long, nonce: ByteArray): NostrEvent {
        val identityPub = Hex.decode(identityPubHex) ?: throw WireException("bad identity pubkey")
        if (identityPub.size != 32) throw WireException("bad identity pubkey")
        val ck = Nip44.conversationKey(identityPriv, identityPub)
        val content = Nip44.encrypt(rumorJson, ck, nonce)
        var seal = NostrEvent(SEAL_KIND, identityPubHex, createdAt, emptyList(), content)
        val id = seal.computeId()
        val sig = Crypto.schnorrSign(Hex.decode(id)!!, identityPriv, ZERO_AUX)
        seal = seal.copy(id = id, sig = Hex.encode(sig))
        return seal
    }

    fun makeWrap(sealJson: String, identityPubHex: String, wrapPriv: ByteArray, createdAt: Long, nonce: ByteArray): NostrEvent {
        val wrapPub = Crypto.pubkeyXOnly(wrapPriv)
        val identityPub = Hex.decode(identityPubHex) ?: throw WireException("bad identity pubkey")
        if (identityPub.size != 32) throw WireException("bad identity pubkey")
        val ck = Nip44.conversationKey(wrapPriv, identityPub)
        val content = Nip44.encrypt(sealJson, ck, nonce)
        var wrap = NostrEvent(WRAP_KIND, Hex.encode(wrapPub), createdAt, listOf(listOf("p", identityPubHex)), content)
        val id = wrap.computeId()
        val sig = Crypto.schnorrSign(Hex.decode(id)!!, wrapPriv, ZERO_AUX)
        wrap = wrap.copy(id = id, sig = Hex.encode(sig))
        return wrap
    }

    fun randomCreatedAt(nowMs: Long): Long {
        val nowSec = nowMs / 1000
        val back = (60..172800).random().toLong()
        return maxOf(0L, nowSec - back)
    }

    data class DeterministicWrap(val rumor: NostrEvent, val seal: NostrEvent, val wrap: NostrEvent)

    fun buildDeterministicWrap(
        op: Operation,
        identityPriv: ByteArray,
        identityPubHex: String,
        wrapPriv: ByteArray,
        sealCreatedAt: Long,
        wrapCreatedAt: Long,
        sealNonce: ByteArray,
        wrapNonce: ByteArray,
    ): DeterministicWrap {
        val (rumor, rumorJson) = makeRumor(op, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, sealCreatedAt, sealNonce)
        val wrap = makeWrap(seal.signedJson(), identityPubHex, wrapPriv, wrapCreatedAt, wrapNonce)
        return DeterministicWrap(rumor, seal, wrap)
    }

    /** Production wrap with a fresh ephemeral wrap key, fresh nonces and randomized timestamps. */
    fun createWrap(op: Operation, identityPriv: ByteArray, identityPubHex: String, nowMs: Long): NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while (!Crypto.isValidPrivateKey(wrapPriv)) wrapPriv = Hex.randomBytes(32)
        val (_, rumorJson) = makeRumor(op, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, randomCreatedAt(nowMs), Hex.randomBytes(32))
        return makeWrap(seal.signedJson(), identityPubHex, wrapPriv, randomCreatedAt(nowMs), Hex.randomBytes(32))
    }

    /** Deterministic mc2 sidecar wrap (used for tests against mc2.sidecar_reference). */
    fun buildDeterministicSidecarWrap(
        sidecar: Sidecar,
        identityPriv: ByteArray,
        identityPubHex: String,
        wrapPriv: ByteArray,
        sealCreatedAt: Long,
        wrapCreatedAt: Long,
        sealNonce: ByteArray,
        wrapNonce: ByteArray,
    ): DeterministicWrap {
        val (rumor, rumorJson) = makeSidecarRumor(sidecar, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, sealCreatedAt, sealNonce)
        val wrap = makeWrap(seal.signedJson(), identityPubHex, wrapPriv, wrapCreatedAt, wrapNonce)
        return DeterministicWrap(rumor, seal, wrap)
    }

    /** Production mc2 sidecar wrap with a fresh ephemeral wrap key, fresh nonces and randomized timestamps. */
    fun createSidecarWrap(sidecar: Sidecar, identityPriv: ByteArray, identityPubHex: String, nowMs: Long): NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while (!Crypto.isValidPrivateKey(wrapPriv)) wrapPriv = Hex.randomBytes(32)
        val (_, rumorJson) = makeSidecarRumor(sidecar, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, randomCreatedAt(nowMs), Hex.randomBytes(32))
        return makeWrap(seal.signedJson(), identityPubHex, wrapPriv, randomCreatedAt(nowMs), Hex.randomBytes(32))
    }

    /** Deterministic mc3 client-state wrap (used for conformance tests). */
    fun buildDeterministicClientStateWrap(
        state: ClientState,
        identityPriv: ByteArray,
        identityPubHex: String,
        wrapPriv: ByteArray,
        sealCreatedAt: Long,
        wrapCreatedAt: Long,
        sealNonce: ByteArray,
        wrapNonce: ByteArray,
    ): DeterministicWrap {
        val (rumor, rumorJson) = makeClientStateRumor(state, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, sealCreatedAt, sealNonce)
        val wrap = makeWrap(seal.signedJson(), identityPubHex, wrapPriv, wrapCreatedAt, wrapNonce)
        return DeterministicWrap(rumor, seal, wrap)
    }

    /** Production mc3 client-state wrap with fresh ephemeral key, nonces and randomized timestamps. */
    fun createClientStateWrap(state: ClientState, identityPriv: ByteArray, identityPubHex: String, nowMs: Long): NostrEvent {
        var wrapPriv = Hex.randomBytes(32)
        while (!Crypto.isValidPrivateKey(wrapPriv)) wrapPriv = Hex.randomBytes(32)
        val (_, rumorJson) = makeClientStateRumor(state, identityPubHex)
        val seal = makeSeal(rumorJson, identityPriv, identityPubHex, randomCreatedAt(nowMs), Hex.randomBytes(32))
        return makeWrap(seal.signedJson(), identityPubHex, wrapPriv, randomCreatedAt(nowMs), Hex.randomBytes(32))
    }

    /**
     * Decrypts and validates a wrap addressed to the identity key.
     * NIP-59 authentication: wrap (ephemeral key) -> seal (signed by identity key, pubkey == identity) -> rumor (pubkey == identity).
     */
    fun open(wrap: NostrEvent, identityPriv: ByteArray): OpenedWrap {
        if (wrap.kind != WRAP_KIND) throw WireException("wrap kind")
        if (!wrap.verify()) throw WireException("wrap id/signature")
        if (wrap.tags.size != 1 || wrap.tags[0].size != 2 || wrap.tags[0][0] != "p") throw WireException("wrap tags")
        val identityPub = Crypto.pubkeyXOnly(identityPriv)
        val identityPubHex = Hex.encode(identityPub)
        if (wrap.tags[0][1] != identityPubHex) throw WireException("wrap recipient != identity")
        val wrapPub = Hex.decode(wrap.pubkey) ?: throw WireException("wrap pubkey")
        if (wrapPub.size != 32) throw WireException("wrap pubkey")
        val wrapCk = Nip44.conversationKey(identityPriv, wrapPub)
        val sealJson = Nip44.decrypt(wrap.content, wrapCk)
        val seal = NostrEvent.parse(sealJson) ?: throw WireException("seal json")
        if (seal.kind != SEAL_KIND) throw WireException("seal kind")
        if (seal.tags.isNotEmpty()) throw WireException("seal tags")
        if (!seal.verify()) throw WireException("seal id/signature")
        if (seal.pubkey != identityPubHex) throw WireException("seal pubkey != identity")
        val sealCk = Nip44.conversationKey(identityPriv, identityPub)
        val rumorJson = Nip44.decrypt(seal.content, sealCk)
        val rumor = NostrEvent.parse(rumorJson) ?: throw WireException("rumor json")
        if (rumor.kind != RUMOR_KIND) throw WireException("rumor kind")
        val expectedId = rumor.id ?: throw WireException("rumor id")
        if (rumor.computeId() != expectedId) throw WireException("rumor id")
        if (rumor.pubkey != identityPubHex) throw WireException("rumor pubkey != identity")
        val versionTags = rumor.tags.filter { it.size == 2 && it[0] == "v" }.map { it[1] }
        if (versionTags.contains(WIRE_VERSION)) {
            val op = try {
                Operation.parse(rumor.content)
            } catch (e: Exception) {
                throw WireException("op: ${e.message}")
            }
            if (!rumor.tags.any { it == listOf("d", "note:" + op.id) }) throw WireException("rumor d tag")
            if (!rumor.tags.any { it == listOf("v", WIRE_VERSION) }) throw WireException("rumor v tag")
            return OpenedWrap.OpenedOperation(op, expectedId)
        }
        if (versionTags.contains(SIDECAR_WIRE_VERSION)) {
            val sidecar = try {
                Sidecar.parse(rumor.content)
            } catch (e: Exception) {
                throw WireException("sidecar: ${e.message}")
            }
            if (rumor.tags.size != 2 ||
                !rumor.tags.contains(listOf("d", "meta:" + sidecar.id)) ||
                !rumor.tags.contains(listOf("v", SIDECAR_WIRE_VERSION))
            ) {
                throw WireException("rumor tags")
            }
            return OpenedWrap.OpenedSidecar(sidecar, expectedId)
        }
        if (versionTags.contains(CLIENT_STATE_WIRE_VERSION)) {
            val state = try {
                ClientState.parse(rumor.content)
            } catch (e: Exception) {
                throw WireException("client-state: ${e.message}")
            }
            if (rumor.tags.size != 2 ||
                rumor.tags[0] != listOf("d", "client:" + state.device) ||
                rumor.tags[1] != listOf("v", CLIENT_STATE_WIRE_VERSION)
            ) {
                throw WireException("rumor tags")
            }
            return OpenedWrap.OpenedClientState(state, expectedId)
        }
        return OpenedWrap.Unsupported(versionTags.firstOrNull())
    }
}
