package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.security.MessageDigest

class VectorTest {
    private val vectors: JsonObject by lazy {
        val candidates = listOf(
            System.getenv("MC_VECTORS"),
            "../../shared/vectors/vectors.json",
            "../shared/vectors/vectors.json",
            "../../../shared/vectors/vectors.json",
            "/Users/gareth/git/markdown.city/shared/vectors/vectors.json",
        ).filterNotNull()
        val f = candidates.map { File(it) }.firstOrNull { it.exists() }
            ?: error("vectors.json not found in ${candidates.map { File(it).absolutePath }}")
        KJ.parseToJsonElement(f.readText()).jsonObject
    }

    private fun obj(e: kotlinx.serialization.json.JsonElement): JsonObject = e.jsonObject
    private fun str(o: JsonObject, k: String): String = o[k]!!.jsonPrimitive.content
    private fun lng(o: JsonObject, k: String): Long = o[k]!!.jsonPrimitive.long
    private fun int(o: JsonObject, k: String): Int = o[k]!!.jsonPrimitive.int
    private fun arr(o: JsonObject, k: String): JsonArray = o[k]!!.jsonArray

    @Test fun keysAndBech32() {
        for (kEl in arr(vectors, "keys")) {
            val k = obj(kEl)
            val priv = Hex.decode(str(k, "priv_hex"))!!
            val pub = Hex.encode(Crypto.pubkeyXOnly(priv))
            assertEquals(str(k, "pub_hex"), pub)
            assertEquals(str(k, "nsec"), Bech32.encode("nsec", priv))
            assertEquals(str(k, "npub"), Bech32.encode("npub", Hex.decode(pub)!!))
            val dec = Bech32.decode(str(k, "nsec"))
            assertNotNull(dec)
            assertEquals("nsec", dec!!.first)
            assertArrayEquals(priv, dec.second)
        }
    }

    @Test fun nip44ConversationKeys() {
        val nip44 = obj(vectors["nip44"]!!)
        for (vEl in arr(nip44, "conversation_key")) {
            val v = obj(vEl)
            val priv = Hex.decode(str(v, "priv_a"))!!
            val pub = Hex.decode(str(v, "pub_b"))!!
            assertEquals(str(v, "conversation_key"), Hex.encode(Nip44.conversationKey(priv, pub)))
        }
    }

    @Test fun nip44MessageKeys() {
        val nip44 = obj(vectors["nip44"]!!)
        for (vEl in arr(nip44, "message_keys")) {
            val v = obj(vEl)
            val mk = Nip44.messageKeys(Hex.decode(str(v, "conversation_key"))!!, Hex.decode(str(v, "nonce"))!!)
            assertEquals(str(v, "chacha_key"), Hex.encode(mk.chachaKey))
            assertEquals(str(v, "chacha_nonce"), Hex.encode(mk.chachaNonce))
            assertEquals(str(v, "hmac_key"), Hex.encode(mk.hmacKey))
        }
    }

    @Test fun paddingTable() {
        val nip44 = obj(vectors["nip44"]!!)
        for (vEl in arr(nip44, "padding")) {
            val v = obj(vEl)
            assertEquals(int(v, "padded"), Nip44.calcPaddedLen(int(v, "len")))
        }
    }

    @Test fun chacha20Keystream() {
        val nip44 = obj(vectors["nip44"]!!)
        for (vEl in arr(nip44, "chacha20")) {
            val v = obj(vEl)
            val key = Hex.decode(str(v, "key_hex"))!!
            val nonce = Hex.decode(str(v, "nonce_hex"))!!
            val expected = Hex.decode(str(v, "keystream_hex"))!!
            val stream = ChaCha20.xor(key, nonce, ByteArray(expected.size))
            assertArrayEquals(expected, stream)
        }
    }

    @Test fun nip44EncryptDecryptVectors() {
        val nip44 = obj(vectors["nip44"]!!)
        val list = arr(nip44, "encrypt")
        assertTrue(list.size > 10)
        for (vEl in list) {
            val v = obj(vEl)
            val pt = str(v, "plaintext")
            val ck = Hex.decode(str(v, "conversation_key"))!!
            val nonce = Hex.decode(str(v, "nonce"))!!
            val payload = str(v, "payload")
            assertEquals("encrypt mismatch len ${pt.toByteArray().size}", payload, Nip44.encrypt(pt, ck, nonce))
            assertEquals(pt, Nip44.decrypt(payload, ck))
        }
    }

    @Test fun nip44TamperAndWrongKey() {
        val nip44 = obj(vectors["nip44"]!!)
        val list = arr(nip44, "encrypt")
        val v = obj(list[3])
        val ck = Hex.decode(str(v, "conversation_key"))!!
        val payload = str(v, "payload")
        val bytes = java.util.Base64.getDecoder().decode(payload)
        bytes[bytes.size - 5] = (bytes[bytes.size - 5].toInt() xor 0x01).toByte()
        val tampered = java.util.Base64.getEncoder().encodeToString(bytes)
        try { Nip44.decrypt(tampered, ck); fail("tampered payload must fail") } catch (e: Nip44Exception) { /* expected */ }
        val wrongKey = ByteArray(32) { 7 }
        try { Nip44.decrypt(payload, wrongKey); fail("wrong key must fail") } catch (e: Nip44Exception) { /* expected */ }
    }

    @Test fun eventIds() {
        for (vEl in arr(vectors, "event_id")) {
            val v = obj(vEl)
            val tags = arr(v, "tags").map { tagEl -> tagEl.jsonArray.map { it.jsonPrimitive.content } }
            val ev = NostrEvent(int(v, "kind"), str(v, "pubkey"), lng(v, "created_at"), tags, str(v, "content"))
            assertEquals(str(v, "id"), ev.computeId())
        }
    }

    @Test fun schnorrVectors() {
        for (vEl in arr(vectors, "schnorr")) {
            val v = obj(vEl)
            val priv = Hex.decode(str(v, "priv_hex"))!!
            val msg = Hex.decode(str(v, "msg_hex"))!!
            val aux = Hex.decode(str(v, "aux_hex"))!!
            val pub = Hex.decode(str(v, "pub_hex"))!!
            val sig = Crypto.schnorrSign(msg, priv, aux)
            assertEquals(str(v, "sig_hex"), Hex.encode(sig))
            assertTrue(Crypto.schnorrVerify(sig, msg, pub))
            val bad = sig.copyOf()
            bad[10] = (bad[10].toInt() xor 0x01).toByte()
            assertFalse(Crypto.schnorrVerify(bad, msg, pub))
        }
    }

    @Test fun opOrderVectors() {
        for (vEl in arr(vectors, "op_order")) {
            val v = obj(vEl)
            val a = Operation.parse(v["a"].toString())
            val b = Operation.parse(v["b"].toString())
            val winner = if (Operation.compare(a, b) >= 0) "A" else "B"
            assertEquals(str(v, "name"), str(v, "winner"), winner)
        }
    }

    @Test fun referenceWrapMatchesExactly() {
        val ref = obj(vectors["wrap_reference"]!!)
        val op = Operation.parse(ref["op"].toString())
        val identityPriv = Hex.decode(str(ref, "identity_priv_hex"))!!
        val identityPub = str(ref, "identity_pub_hex")
        val sealRef = obj(ref["seal"]!!)
        val wrapRef = obj(ref["wrap"]!!)
        val rumorRef = obj(ref["rumor"]!!)
        val built = GiftWrap.buildDeterministicWrap(
            op = op,
            identityPriv = identityPriv,
            identityPubHex = identityPub,
            wrapPriv = Hex.decode(str(ref, "wrap_priv_hex"))!!,
            sealCreatedAt = lng(sealRef, "created_at"),
            wrapCreatedAt = lng(wrapRef, "created_at"),
            sealNonce = Hex.decode(str(ref, "seal_nonce_hex"))!!,
            wrapNonce = Hex.decode(str(ref, "wrap_nonce_hex"))!!,
        )
        assertEquals(str(rumorRef, "id"), built.rumor.id)
        assertEquals(identityPub, built.seal.pubkey)
        assertEquals(identityPub, str(sealRef, "pubkey"))
        assertEquals(str(sealRef, "id"), built.seal.id)
        assertEquals(str(sealRef, "content"), built.seal.content)
        assertEquals(str(sealRef, "sig"), built.seal.sig)
        assertEquals(str(wrapRef, "id"), built.wrap.id)
        assertEquals(str(wrapRef, "content"), built.wrap.content)
        assertEquals(str(wrapRef, "sig"), built.wrap.sig)

        // Open the reference wrap produced by nostr-tools
        val refWrap = NostrEvent.parse(wrapRef.toString())!!
        val opened = GiftWrap.open(refWrap, identityPriv) as OpenedWrap.OpenedOperation
        assertEquals("put", opened.op.op)
        assertEquals("Reference Note", opened.op.title)
        assertEquals(op.id, opened.op.id)
        assertEquals(str(rumorRef, "id"), opened.rumorId)
    }

    @Test fun mc2ContentHashVectors() {
        val mc2 = obj(vectors["mc2"]!!)
        for (pair in arr(mc2, "content_hash")) {
            val p = pair.jsonArray
            val triple = p[0].jsonArray
            val title = triple[0].jsonPrimitive.content
            val body = triple[1].jsonPrimitive.content
            val tags = triple[2].jsonArray.map { it.jsonPrimitive.content }
            assertEquals(p[1].jsonPrimitive.content, Sidecar.contentHash(title, body, tags))
        }
    }

    @Test fun mc2ReferenceSidecarWrapMatchesExactly() {
        val mc2 = obj(vectors["mc2"]!!)
        val ref = obj(mc2["sidecar_reference"]!!)
        val sidecar = Sidecar.parse(obj(ref["sidecar"]!!).toString())
        val identityPriv = Hex.decode(str(ref, "identity_priv_hex"))!!
        val identityPub = str(ref, "identity_pub_hex")
        val rumorRef = obj(ref["rumor"]!!)
        val sealRef = obj(ref["seal"]!!)
        val wrapRef = obj(ref["wrap"]!!)
        val built = GiftWrap.buildDeterministicSidecarWrap(
            sidecar = sidecar,
            identityPriv = identityPriv,
            identityPubHex = identityPub,
            wrapPriv = Hex.decode(str(ref, "wrap_priv_hex"))!!,
            sealCreatedAt = lng(sealRef, "created_at"),
            wrapCreatedAt = lng(wrapRef, "created_at"),
            sealNonce = Hex.decode(str(ref, "seal_nonce_hex"))!!,
            wrapNonce = Hex.decode(str(ref, "wrap_nonce_hex"))!!,
        )
        assertEquals(sidecar.toJsonString(), str(rumorRef, "content"))
        assertEquals(sidecar.toJsonString(), built.rumor.content)
        assertEquals(str(rumorRef, "id"), built.rumor.id)
        assertEquals(identityPub, built.seal.pubkey)
        assertEquals(str(sealRef, "id"), built.seal.id)
        assertEquals(str(sealRef, "content"), built.seal.content)
        assertEquals(str(sealRef, "sig"), built.seal.sig)
        assertEquals(str(wrapRef, "id"), built.wrap.id)
        assertEquals(str(wrapRef, "content"), built.wrap.content)
        assertEquals(str(wrapRef, "sig"), built.wrap.sig)
        assertEquals(wrapRef.toString(), built.wrap.signedJson().let { NostrEvent.parse(it)!!.signedJson() })
        val opened = GiftWrap.open(NostrEvent.parse(wrapRef.toString())!!, identityPriv)
        assertTrue(opened is OpenedWrap.OpenedSidecar)
        val os = opened as OpenedWrap.OpenedSidecar
        assertEquals(sidecar, os.sidecar)
        assertEquals(str(rumorRef, "id"), os.rumorId)
    }

    @Test fun mc2MergeOrderVectors() {
        val mc2 = obj(vectors["mc2"]!!)
        fun key(o: JsonObject): Sidecar = Sidecar(
            id = "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10",
            contentHash = "0".repeat(64),
            summary = "s",
            keywords = emptyList(),
            model = "m",
            generatedAt = lng(o, "generated_at"),
            device = str(o, "device"),
            opId = str(o, "op_id"),
        )
        for (mEl in arr(mc2, "merge_order")) {
            val m = obj(mEl)
            val a = key(obj(m["a"]!!))
            val b = key(obj(m["b"]!!))
            val winner = if (Sidecar.compare(a, b) >= 0) "A" else "B"
            assertEquals(str(m, "name"), str(m, "winner"), winner)
        }
    }

    @Test fun mc2ValidationVectors() {
        val mc2 = obj(vectors["mc2"]!!)
        for (vEl in arr(mc2, "validation")) {
            val v = obj(vEl)
            val valid = (v["valid"] as JsonPrimitive).booleanOrNull
            val ok = try {
                Sidecar.parse(str(v, "sidecar_json"))
                true
            } catch (e: Exception) {
                false
            }
            assertEquals(str(v, "name"), valid, ok)
        }
    }

    private fun sha256Hex(s: String): String = Hex.encode(Crypto.sha256(s.toByteArray()))

    private fun makeEngine(store: TestStore, identity: ByteArray, now: () -> Long): SyncEngine = SyncEngine(store, identity, now = now)

    @Test fun createEditDeleteWrapRoundtripAndConflict() {
        val identity = SyncEngine.newIdentity()
        val aStore = TestStore(); val bStore = TestStore()
        val a = makeEngine(aStore, identity) { 1_766_700_000_000L }
        val b = makeEngine(bStore, identity) { 1_766_700_000_000L }
        assertNotEquals(a.deviceId, b.deviceId)
        val n = a.createNote("Groceries", "# List\n\n- milk\n- eggs", listOf("todo", "home"))
        assertEquals(1, aStore.outboxPendingCount())
        val wrapJson = aStore.pendingOutbox()[0].wrapJson
        val outcome = b.ingest(wrapJson)
        assertTrue(outcome is IngestOutcome.Applied)
        val bn = bStore.getNote(n.id)!!
        assertEquals("Groceries", bn.title)
        assertEquals("# List\n\n- milk\n- eggs", bn.body)
        assertEquals(listOf("todo", "home"), bn.tags)
        assertEquals(n.createdAt, bn.createdAt)
        // duplicate
        assertEquals(IngestOutcome.Duplicate, b.ingest(wrapJson))
        assertEquals(1, bStore.opCount())
        // edit on B
        b.now = { 1_766_700_005_000L }
        val edited = b.updateNote(n.id, "Groceries v2", "updated **body**", listOf("todo"))
        assertEquals(1_766_700_005_000L, edited.updatedAt)
        assertEquals(n.createdAt, edited.createdAt)
        val wrapB = bStore.pendingOutbox().last().wrapJson
        assertTrue(a.ingest(wrapB) is IngestOutcome.Applied)
        assertEquals("Groceries v2", aStore.getNote(n.id)!!.title)
        // delete on A newer
        a.now = { 1_766_700_010_000L }
        assertTrue(a.deleteNote(n.id))
        assertEquals(0, a.listNotes().size)
        assertEquals(true, aStore.getNote(n.id)!!.deleted)
        val delWrap = aStore.pendingOutbox().last().wrapJson
        val delOutcome = b.ingest(delWrap)
        assertTrue(delOutcome is IngestOutcome.Applied && (delOutcome as IngestOutcome.Applied).op == "delete")
        assertEquals(0, b.listNotes().size)
        assertEquals(true, bStore.getNote(n.id)!!.deleted)
        assertEquals(0, b.searchNotes("Groceries").size)

        // Fresh device C: apply ops out of order; stale put cannot resurrect
        val cStore = TestStore()
        val c = makeEngine(cStore, identity) { 1_766_700_011_000L }
        c.ingest(wrapJson)
        assertEquals(1, cStore.listNotes().size)
        c.ingest(wrapB)
        assertEquals(1, cStore.listNotes().size)
        c.ingest(delWrap)
        assertEquals(0, cStore.listNotes().size)
        val stale = Operation(op = "put", id = n.id, title = "Zombie", body = "x", tags = emptyList(), createdAt = 1000, updatedAt = 2000, device = "zzz", opId = "ffffffffffffffffffffffffffffffff")
        assertTrue(cStore.applyOperation(stale, "stale-rumor-id"))
        assertEquals(0, cStore.listNotes().size)
    }

    @Test fun offlineConcurrentEditsConvergeDeterministically() {
        val identity = SyncEngine.newIdentity()
        val aStore = TestStore(); val bStore = TestStore()
        val a = makeEngine(aStore, identity) { 1_766_700_000_000L }
        val b = makeEngine(bStore, identity) { 1_766_700_000_000L }
        val n = a.createNote("Base", "base", emptyList())
        val firstWrap = aStore.pendingOutbox()[0].wrapJson
        assertTrue(b.ingest(firstWrap) is IngestOutcome.Applied)
        a.now = { 1_766_700_009_000L }
        b.now = { 1_766_700_009_000L }
        val opA = a.updateNote(n.id, "From A", "A body", listOf("a"))
        val opB = b.updateNote(n.id, "From B", "B body", listOf("b"))
        assertEquals(1_766_700_009_000L, opA.updatedAt)
        assertEquals(1_766_700_009_000L, opB.updatedAt)
        assertNotEquals(opA.winDevice, opB.winDevice)
        val wrapA = aStore.pendingOutbox().last().wrapJson
        val wrapB = bStore.pendingOutbox().last().wrapJson
        // opposite order
        a.ingest(wrapB)
        b.ingest(wrapA)
        val fa = aStore.getNote(n.id)!!
        val fb = bStore.getNote(n.id)!!
        assertEquals(fa.title, fb.title)
        assertEquals(fa.body, fb.body)
        assertEquals(fa.tags, fb.tags)
        assertEquals(fa.updatedAt, fb.updatedAt)
        assertEquals(fa.winOpId, fb.winOpId)
        val expectedWinner = if (Operation.compareBytes(opA.winDevice.toByteArray(), opB.winDevice.toByteArray()) > 0) opA else opB
        assertEquals(expectedWinner.winOpId, fa.winOpId)
        assertEquals(3, aStore.opCount())
        assertEquals(3, bStore.opCount())
        assertEquals(1, a.listNotes().size)
        assertEquals(1, b.listNotes().size)
    }

    @Test fun tamperedAndWrongIdentityRejected() {
        val identity = SyncEngine.newIdentity()
        val aStore = TestStore()
        val a = makeEngine(aStore, identity) { 1_766_700_000_000L }
        a.createNote("Secret", "body", emptyList())
        val wrapJson = aStore.pendingOutbox()[0].wrapJson
        val wrap = NostrEvent.parse(wrapJson)!!
        val bStore = TestStore()
        val b = makeEngine(bStore, identity) { 1_766_700_000_000L }
        val bad = wrap.copy(content = wrap.content.replaceRange(0, 4, wrap.content.substring(4, 8)))
        assertTrue(b.ingest(bad) is IngestOutcome.Invalid)
        assertEquals(0, b.listNotes().size)
        val otherStore = TestStore()
        val other = makeEngine(otherStore, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        assertTrue(other.ingest(wrapJson) is IngestOutcome.Invalid)
        assertEquals(0, other.listNotes().size)
    }

    @Test fun searchAndOrdering() {
        val identity = SyncEngine.newIdentity()
        val s = TestStore()
        val e = makeEngine(s, identity) { 1_766_700_000_000L }
        val n1 = e.createNote("Alpha Note", "apples and oranges", listOf("fruit"))
        e.now = { 1_766_700_001_000L }
        val n2 = e.createNote("Beta", "banana bread recipe", listOf("food"))
        assertEquals(listOf(n2.id), e.searchNotes("banana").map { it.id })
        assertEquals(listOf(n1.id), e.searchNotes("ALPHA").map { it.id })
        assertEquals(2, e.searchNotes("").size)
        assertEquals(listOf(n2.id, n1.id), e.listNotes().map { it.id })
        assertEquals(0, e.searchNotes("100%").size)
        // Unicode case-insensitive search (non-ASCII queries)
        e.now = { 1_766_700_002_000L }
        val n3 = e.createNote("Café Ünïcode Note", "naïve résumé 100% _under_score_", listOf("tagged-only"))
        assertEquals(listOf(n3.id), e.searchNotes("ÜNÏCODE").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("ünïcode").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("CAFÉ").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("NAÏVE").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("_under_").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("100%").map { it.id })
        // Search includes tags as well as title and body (SYNC_SPEC §8)
        assertEquals(listOf(n3.id), e.searchNotes("tagged-only").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("#tagged-only").map { it.id })
        assertEquals(listOf(n3.id), e.searchNotes("TAGGED-ONLY").map { it.id })
        assertEquals(listOf(n2.id), e.searchNotes("#food").map { it.id })
        assertEquals(listOf(n1.id), e.searchNotes("fruit").map { it.id })
        assertEquals(0, e.searchNotes("no-such-tag").size)
        assertEquals(0, e.searchNotes("#").size)
    }

    @Test fun resurrectedNotesReportedWhenNewerEditWins() {
        val identity = SyncEngine.newIdentity()
        val sA = TestStore(); val sB = TestStore(); val sC = TestStore()
        val a = makeEngine(sA, identity) { 1_766_700_000_000L }
        val b = makeEngine(sB, identity) { 1_766_700_000_000L }
        val c = makeEngine(sC, identity) { 1_766_700_000_000L }
        val n = a.createNote("Revive Me", "v1", emptyList())
        val createWrap = sA.pendingOutbox()[0].wrapJson
        val r0 = b.ingest(createWrap)
        assertTrue(r0 is IngestOutcome.Applied && !r0.resurrected)

        // B deletes at T1; A receives the tombstone
        b.now = { 1_766_700_010_000L }
        assertTrue(b.deleteNote(n.id))
        val delWrap = sB.pendingOutbox().last().wrapJson
        val rDel = a.ingest(delWrap)
        assertTrue(rDel is IngestOutcome.Applied && rDel.op == "delete" && !rDel.resurrected)
        assertEquals(0, a.listNotes().size)

        // An offline device (C) still holds the note and edits it later than the tombstone
        c.ingest(createWrap)
        c.now = { 1_766_700_020_000L }
        c.updateNote(n.id, "Revived Title", "v2", listOf("revived"))
        val editWrap = sC.pendingOutbox().last().wrapJson

        // Newer put wins over tombstone: detected and reported as a resurrection
        val rEdit = b.ingest(editWrap)
        assertTrue(rEdit is IngestOutcome.Applied && rEdit.resurrected && rEdit.op == "put")
        assertEquals("Revived Title", sB.getNote(n.id)!!.title)
        assertFalse(sB.getNote(n.id)!!.deleted)

        // A normal edit over an active note is not a resurrection
        c.now = { 1_766_700_030_000L }
        c.updateNote(n.id, "Revived Title 2", "v3", listOf("revived"))
        val editWrap2 = sC.pendingOutbox().last().wrapJson
        val rEdit2 = b.ingest(editWrap2)
        assertTrue(rEdit2 is IngestOutcome.Applied && !rEdit2.resurrected)
    }

    @Test fun relayValidationAndPersistence() {
        val s = TestStore()
        val e = makeEngine(s, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        assertEquals(SyncSettings.defaultRelays, e.relayURLs)
        assertTrue(SyncEngine.isValidRelayUrl("wss://relay.example.com"))
        assertTrue(SyncEngine.isValidRelayUrl("ws://127.0.0.1:7777"))
        assertFalse(SyncEngine.isValidRelayUrl("banana"))
        assertFalse(SyncEngine.isValidRelayUrl("wss://bad url"))
        assertFalse(SyncEngine.isValidRelayUrl("http://relay.example.com"))
        assertFalse(SyncEngine.isValidRelayUrl("wss://"))
        try { e.setRelays(listOf("banana", "wss://bad url")); fail("invalid relay URLs must throw") } catch (ex: IllegalArgumentException) { /* expected */ }
        assertEquals(SyncSettings.defaultRelays, e.relayURLs) // unchanged on error
        try { e.setRelays(emptyList()); fail("empty relay list must throw") } catch (ex: IllegalArgumentException) { /* expected */ }
        try { e.setRelays(listOf("  ", "")); fail("blank relay list must throw") } catch (ex: IllegalArgumentException) { /* expected */ }
        e.setRelays(listOf("wss://relay.example.com", "ws://127.0.0.1:7777", "wss://relay.example.com"))
        assertEquals(listOf("wss://relay.example.com", "ws://127.0.0.1:7777"), e.relayURLs)
        // persisted across reopen
        val e2 = makeEngine(s, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        assertEquals(listOf("wss://relay.example.com", "ws://127.0.0.1:7777"), e2.relayURLs)
        // invalid entries left by an older build are sanitized; an unusable list falls back to defaults and persists them
        s.setSetting("relays", "[\"banana\",\"wss://bad url\"]")
        val e3 = makeEngine(s, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        assertEquals(SyncSettings.defaultRelays, e3.relayURLs)
        assertEquals(Json.stringArray(SyncSettings.defaultRelays), s.getSetting("relays"))
    }

    @Test fun noPlaintextLeakInPublishedEvents() {
        val identity = SyncEngine.newIdentity()
        val s = TestStore()
        val e = makeEngine(s, identity) { 1_766_700_000_000L }
        val secretTitle = "TITLE-LEAK-CANARY-7f3a9"
        val secretBody = "BODY-LEAK-CANARY-# Heading\n\nsecret token 9d1e2f"
        val secretTag = "TAG-LEAK-CANARY-4b8c"
        val n = e.createNote(secretTitle, secretBody, listOf(secretTag))
        e.now = { 1_766_700_099_000L }
        e.updateNote(n.id, "$secretTitle edited", "$secretBody more", listOf(secretTag, "second"))
        e.now = { 1_766_700_199_000L }
        e.deleteNote(n.id)
        val wraps = s.allOutbox()
        assertEquals(3, wraps.size)
        for (entry in wraps) {
            val raw = entry.wrapJson
            for (canary in listOf(secretTitle, secretBody, secretTag, "CANARY", n.id, e.deviceId, "note:" + n.id, "\"put\"", "\"delete\"", "updated_at", "op_id")) {
                assertFalse("leaked canary '$canary' in published event: $raw", raw.contains(canary))
            }
            val dict = obj(KJ.parseToJsonElement(raw))
            assertEquals(setOf("kind", "pubkey", "created_at", "tags", "content", "id", "sig"), dict.keys)
            assertEquals(1059, int(dict, "kind"))
            assertEquals("[[\"p\",\"${e.identityPubHex}\"]]", dict["tags"].toString())
            assertNotEquals(e.identityPubHex, str(dict, "pubkey"))
            val ev = NostrEvent.parse(raw)!!
            assertTrue(ev.verify())
            val data = java.util.Base64.getDecoder().decode(ev.content)
            assertEquals(2.toByte(), data[0])
            assertTrue(ev.content.matches(Regex("^[A-Za-z0-9+/]+={0,2}$")))
            // make sure no canary bytes inside decoded ciphertext except astronomically unlikely
            val decodedText = String(data, Charsets.ISO_8859_1)
            assertFalse(decodedText.contains(secretTitle))
        }
        // wraps decrypt back to original operations
        val opens = wraps.map { (GiftWrap.open(NostrEvent.parse(it.wrapJson)!!, identity) as OpenedWrap.OpenedOperation).op }
        assertEquals(secretTitle, opens[0].title)
        assertEquals("$secretBody more", opens[1].body)
        assertEquals("delete", opens[2].op)
    }

    @Test fun identityImportExport() {
        val s1 = TestStore()
        val priv = SyncEngine.loadOrCreateIdentity(s1)
        val e1 = SyncEngine(s1, priv)
        assertEquals(Bech32.encode("npub", Hex.decode(e1.identityPubHex)!!), e1.npub)
        assertEquals(Bech32.encode("nsec", priv), e1.nsec)
        val s2 = TestStore()
        val e2 = SyncEngine(s2, SyncEngine.loadOrCreateIdentity(s2))
        assertNotEquals(e1.identityPubHex, e2.identityPubHex)
        e2.importIdentity(e1.nsec)
        assertEquals(e1.identityPubHex, e2.identityPubHex)
        assertEquals(e1.nsec, e2.nsec)
        // persisted
        val again = SyncEngine.loadOrCreateIdentity(s2)
        assertArrayEquals(priv, again)
        try { e2.importIdentity("not-a-key"); fail("invalid key must throw") } catch (e: IllegalArgumentException) { /* expected */ }
        // hex import also accepted
        e2.importIdentity(Hex.encode(priv))
        assertEquals(e1.nsec, e2.nsec)
        assertArrayEquals(priv, SyncEngine.parseIdentity(e1.nsec))
        try { SyncEngine.parseIdentity("not-a-key"); fail("invalid key must throw") } catch (e: IllegalArgumentException) { /* expected */ }
    }

    @Test fun syncWithLocalRelay() = runBlocking {
        // Requires local relay on ws://127.0.0.1:7777; skipped silently when unavailable.
        val identity = SyncEngine.newIdentity()
        val aStore = TestStore()
        val bStore = TestStore()
        val a = SyncEngine(aStore, identity)
        val b = SyncEngine(bStore, identity)
        val client = RelayClient()
        val url = "ws://127.0.0.1:7777"
        try {
            client.fetch("{\"kinds\":[1059],\"#p\":[\"${a.identityPubHex}\"],\"limit\":1}", url, 3000)
        } catch (e: Exception) {
            println("SKIP syncWithLocalRelay: local relay not reachable: ${e.message}")
            return@runBlocking
        }
        a.setRelays(listOf(url))
        b.setRelays(listOf(url))
        val n = a.createNote("Kotlin Relay Note", "body from **Kotlin**", listOf("kotlin", "relay"))
        val sumA = a.sync(client)
        assertEquals(1, sumA.published)
        assertEquals(0, sumA.pendingRemaining)
        assertTrue(sumA.relays[0].fetchOk)
        val sumB = b.sync(client)
        assertTrue(sumB.appliedOps >= 1)
        val bn = bStore.getNote(n.id)
        assertNotNull(bn)
        assertEquals("Kotlin Relay Note", bn!!.title)
        // edit on B, sync, fetch on A
        val edited = b.updateNote(n.id, "Kotlin Relay Note v2", "edited on B", listOf("kotlin"))
        b.sync(client)
        val sumA2 = a.sync(client)
        assertTrue(sumA2.appliedOps >= 1)
        assertEquals("Kotlin Relay Note v2", aStore.getNote(n.id)!!.title)
        assertEquals(edited.updatedAt, aStore.getNote(n.id)!!.updatedAt)
        // delete on A, sync, fetch on B
        a.deleteNote(n.id)
        a.sync(client)
        b.sync(client)
        assertTrue(bStore.getNote(n.id)!!.deleted)
        assertEquals(0, b.listNotes().size)
    }
}
