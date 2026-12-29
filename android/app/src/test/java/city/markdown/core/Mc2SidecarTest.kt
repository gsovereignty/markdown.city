package city.markdown.core

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

private class Mc2TestTransport : RelayTransport {
    private val lock = Any()
    private val eventsByRelay = LinkedHashMap<String, MutableList<String>>()

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(lock) {
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        synchronized(lock) {
            val all = eventsByRelay[relayUrl]?.toList() ?: emptyList()
            val match = Regex("\"kinds\"\\s*:\\s*\\[(.*?)\\]").find(filterJson) ?: return all
            val wanted = match.groupValues[1].split(",").mapNotNull { it.trim().toIntOrNull() }.toSet()
            if (wanted.isEmpty()) return all
            return all.filter { raw -> NostrEvent.parse(raw)?.kind?.let { it in wanted } == true }
        }
    }
}

class Mc2SidecarTest {
    private fun makeEngine(store: TestStore, identity: ByteArray, now: Long = 1_766_700_000_000L): SyncEngine =
        SyncEngine(store, identity) { now }

    private fun customWrap(
        identityPriv: ByteArray,
        identityPubHex: String,
        tags: List<List<String>>,
        content: String,
        createdAt: Long = 1_766_700_000L,
    ): NostrEvent {
        val (_, rumorJson) = GiftWrap.makeUnsignedRumor(identityPubHex, createdAt, tags, content)
        val seal = GiftWrap.makeSeal(rumorJson, identityPriv, identityPubHex, createdAt - 100, Hex.randomBytes(32))
        var wrapPriv = Hex.randomBytes(32)
        while (!Crypto.isValidPrivateKey(wrapPriv)) wrapPriv = Hex.randomBytes(32)
        return GiftWrap.makeWrap(seal.signedJson(), identityPubHex, wrapPriv, createdAt - 200, Hex.randomBytes(32))
    }

    private fun sidecarJsonFor(noteId: String, summary: String): String {
        val hash = Sidecar.contentHash("Groceries", "# List\n\n- milk", listOf("todo"))
        return Sidecar(
            id = noteId,
            contentHash = hash,
            summary = summary,
            keywords = listOf("x"),
            model = "m#1",
            generatedAt = 1_766_700_000_000L,
            device = "11111111-2222-4333-8444-555555555555",
            opId = "aabbccddeeff00112233445566778899",
        ).toJsonString()
    }

    @Test fun sidecarPublishGateNormalizationAndDisplay() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val note = a.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        a.sync(transport)
        assertFalse(a.metaSharingEnabled)
        assertNull(a.store.displaySidecar(note.id))
        // Sharing off (and gate not yet enabled) must reject before the fresh sync gate passes.
        try {
            a.publishSidecar(note.id, "x", listOf("k"), "m")
            fail("gate must reject")
        } catch (e: IllegalArgumentException) {
            // expected
        }
        assertEquals(0, a.store.sidecarCount())

        a.setMetaSharing(true)
        assertTrue(a.metaSharingEnabled)
        val longSummary = "  " + "é".repeat(600) + "  "
        val rawKeywords = listOf(" todo ", "todo", "", "   ", "milk", "line\nbreak", "k".repeat(60)) +
            (0 until 20).map { "extra$it" }
        val s = a.publishSidecar(note.id, longSummary, rawKeywords, "  test-model#1  ")
        assertEquals("test-model#1", s.model)
        assertTrue(s.summary.toByteArray(Charsets.UTF_8).size <= 1024)
        assertTrue(s.summary.isNotEmpty())
        assertEquals(Sidecar.contentHash("Groceries", "# List\n\n- milk", listOf("todo")), s.contentHash)
        assertEquals(note.id, s.id)
        assertEquals(a.deviceId, s.device)
        assertEquals(12, s.keywords.size)
        assertEquals(listOf("todo", "milk", "linebreak", "k".repeat(48), "extra0"), s.keywords.take(5))
        assertTrue(Sidecar.isValidKeyword(s.keywords[3]))
        assertEquals(1, a.store.sidecarCount())
        assertEquals(1, a.store.outboxPendingCount())
        val entry = a.store.pendingOutbox().first { it.opId == s.opId }
        assertEquals(note.id, entry.noteId)
        assertEquals(s, a.store.displaySidecar(note.id))
        assertEquals(1, a.store.opCount())
        assertEquals("Groceries", a.store.getNote(note.id)!!.title)

        val s2 = a.publishSidecar(note.id, "Second summary", listOf("k"), "m2")
        assertTrue(s2.generatedAt > s.generatedAt)
        assertEquals(s2, a.store.displaySidecar(note.id))
        assertEquals(2, a.store.allSidecars(note.id).size)
        assertNull(a.store.displaySidecar("00000000-0000-4000-8000-000000000000"))
        try {
            a.publishSidecar(note.id, " \n\t ", emptyList(), "m")
            fail("empty summary must reject")
        } catch (e: SidecarException) {
            // expected
        }
    }

    @Test fun sidecarIngestMergeStaleDeleteAndRestore() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        val b = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        b.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val n = a.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        val createWrap = a.store.pendingOutbox()[0].wrapJson
        a.sync(transport)
        b.sync(transport)
        assertEquals("Groceries", b.store.getNote(n.id)!!.title)
        a.setMetaSharing(true)
        b.setMetaSharing(true)

        a.now = { 1_766_700_050_000L }
        b.now = { 1_766_700_050_000L }
        val sa = a.publishSidecar(n.id, "From A", listOf("a"), "model-a")
        val sb = b.publishSidecar(n.id, "From B", listOf("b"), "model-b")
        assertEquals(sa.generatedAt, sb.generatedAt)
        val wrapA = a.store.pendingOutbox().first { it.opId == sa.opId }.wrapJson
        val wrapB = b.store.pendingOutbox().first { it.opId == sb.opId }.wrapJson
        val outB = b.ingest(wrapA)
        assertTrue(outB is IngestOutcome.AppliedMeta)
        outB as IngestOutcome.AppliedMeta
        assertEquals(n.id, outB.noteId)
        assertEquals(sa.opId, outB.opId)
        assertTrue(a.ingest(wrapB) is IngestOutcome.AppliedMeta)
        val expectedWinner = if (Sidecar.compare(sa, sb) >= 0) sa else sb
        assertEquals(expectedWinner, a.store.displaySidecar(n.id))
        assertEquals(expectedWinner, b.store.displaySidecar(n.id))
        assertEquals(IngestOutcome.Duplicate, b.ingest(wrapA))
        assertEquals(2, b.store.sidecarCount())
        assertEquals(1, b.store.opCount())
        assertEquals("Groceries", b.store.getNote(n.id)!!.title)

        b.now = { 1_766_700_060_000L }
        val edited = b.updateNote(n.id, "Groceries v2", "new body", listOf("todo"))
        assertNull(b.store.displaySidecar(n.id))
        val editWrap = b.store.pendingOutbox().first { it.opId == edited.winOpId }.wrapJson
        assertTrue(a.ingest(editWrap) is IngestOutcome.Applied)
        assertNull(a.store.displaySidecar(n.id))
        assertEquals(2, a.store.sidecarCount())

        val c = makeEngine(TestStore(), identity)
        assertTrue(c.ingest(createWrap) is IngestOutcome.Applied)
        assertTrue(c.ingest(editWrap) is IngestOutcome.Applied)
        assertTrue(c.ingest(wrapA) is IngestOutcome.AppliedMeta)
        assertNull(c.store.displaySidecar(n.id))
        c.now = { 1_766_700_070_000L }
        c.updateNote(n.id, "Groceries", "# List\n\n- milk", listOf("todo"))
        assertEquals(sa, c.store.displaySidecar(n.id))

        c.now = { 1_766_700_080_000L }
        assertTrue(c.deleteNote(n.id))
        assertNull(c.store.displaySidecar(n.id))
        assertEquals(1, c.store.sidecarCount())
        val revived = Operation(
            op = "put",
            id = n.id,
            title = "Groceries",
            body = "# List\n\n- milk",
            tags = listOf("todo"),
            createdAt = 1_766_700_000_000L,
            updatedAt = 1_766_700_090_000L,
            device = c.deviceId,
            opId = Operation.randomOpId(),
        )
        assertTrue(c.store.applyOperation(revived, Operation.randomOpId()))
        assertEquals(sa, c.store.displaySidecar(n.id))
    }

    @Test fun sidecarSyncPublishesFetchesAndCountsMetadata() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        val b = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        b.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val n = a.createNote("Groceries", "milk", listOf("todo"))
        val initial = a.sync(transport)
        assertEquals(2, initial.published) // note wrap + own mc3 record
        a.setMetaSharing(true)
        val s = a.publishSidecar(n.id, "Sync summary", listOf("milk"), "test#1")
        assertEquals(1, a.store.outboxPendingCount())
        val sumA = a.sync(transport)
        assertEquals(1, sumA.published) // sidecar wrap
        val sumB = b.sync(transport)
        assertEquals(1, sumB.appliedOps)
        assertEquals(1, sumB.appliedMeta)
        assertEquals(1, sumB.appliedClientStates)
        assertEquals(1, sumB.published) // b publishes its own mc3 record
        assertEquals("Groceries", b.store.getNote(n.id)!!.title)
        assertEquals(s, b.store.displaySidecar(n.id))
        assertEquals(sumB, b.loadLastSync())
        assertEquals(1, b.loadLastSync()!!.appliedMeta)
        val sumB2 = b.sync(transport)
        assertEquals(0, sumB2.appliedOps)
        assertEquals(0, sumB2.appliedMeta)
        assertEquals(0, sumB2.appliedClientStates)
        assertEquals(0, sumB2.published)
        assertEquals(4, sumB2.duplicates)
    }

    @Test fun unsupportedVersionDeferredAndRescanRepairsPoisonedSidecar() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val n = a.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        val createWrapJson = a.store.pendingOutbox()[0].wrapJson
        a.sync(transport)
        a.setMetaSharing(true)
        val s = a.publishSidecar(n.id, "Compat summary", listOf("compat"), "test#1")
        val sidecarWrapJson = a.store.pendingOutbox().first { it.opId == s.opId }.wrapJson
        val sidecarWrapId = NostrEvent.parse(sidecarWrapJson)!!.id!!

        val b = makeEngine(TestStore(), identity)
        val future = customWrap(identity, a.identityPubHex, listOf(listOf("d", "meta:" + n.id), listOf("v", "mc9")), "{}")
        val futureOutcome = b.ingest(future)
        assertTrue(futureOutcome is IngestOutcome.Unsupported)
        assertEquals("mc9", (futureOutcome as IngestOutcome.Unsupported).version)
        assertFalse(b.store.isProcessed(future.id!!))
        assertEquals(0, b.listNotes().size)
        assertEquals(0, b.store.sidecarCount())

        val noVersion = customWrap(identity, a.identityPubHex, listOf(listOf("d", "meta:" + n.id)), "{}")
        val noV = b.ingest(noVersion)
        assertTrue(noV is IngestOutcome.Unsupported)
        assertNull((noV as IngestOutcome.Unsupported).version)
        assertFalse(b.store.isProcessed(noVersion.id!!))

        val wrongD = customWrap(
            identity,
            a.identityPubHex,
            listOf(listOf("d", "note:" + n.id), listOf("v", "mc2")),
            sidecarJsonFor(n.id, "Bad tag"),
        )
        assertTrue(b.ingest(wrongD) is IngestOutcome.Invalid)
        assertTrue(b.store.isProcessed(wrongD.id!!))
        assertEquals(0, b.store.sidecarCount())

        val store = TestStore()
        store.markProcessed(sidecarWrapId, 1)
        assertTrue(store.isProcessed(sidecarWrapId))
        val migrated = SyncEngine(store, identity)
        assertFalse(store.isProcessed(sidecarWrapId))
        assertEquals("1", store.getSetting(SyncEngine.rescanSettingKey))
        assertTrue(migrated.ingest(createWrapJson) is IngestOutcome.Applied)
        assertTrue(migrated.ingest(sidecarWrapJson) is IngestOutcome.AppliedMeta)
        assertEquals("Compat summary", store.displaySidecar(n.id)?.summary)

        val d = makeEngine(TestStore(), identity)
        val createOutcome = d.ingest(createWrapJson)
        assertTrue(createOutcome is IngestOutcome.Applied)
        createOutcome as IngestOutcome.Applied
        assertEquals(n.id, createOutcome.noteId)
        assertEquals("put", createOutcome.op)
        assertFalse(createOutcome.resurrected)
        d.store.markProcessed(sidecarWrapId, 1)
        d.rescanHistory()
        assertFalse(d.store.isProcessed(sidecarWrapId))
        assertEquals(IngestOutcome.Duplicate, d.ingest(createWrapJson))
        assertEquals("Groceries", d.store.getNote(n.id)!!.title)
        assertTrue(d.ingest(sidecarWrapJson) is IngestOutcome.AppliedMeta)
        assertEquals("Compat summary", d.store.displaySidecar(n.id)?.summary)
    }

    @Test fun sidecarNoPlaintextLeakAndIsAdvisory() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val secretTitle = "TITLE-LEAK-CANARY-mc2"
        val n = a.createNote(secretTitle, "body", listOf("usertag"))
        a.sync(transport)
        a.setMetaSharing(true)
        val summaryCanary = "SUMMARY-CANARY-77a1"
        val keywordCanary = "KEYWORD-CANARY-88b2"
        val modelCanary = "MODEL-CANARY-99c3"
        val s = a.publishSidecar(n.id, "$summaryCanary note summary", listOf(keywordCanary), modelCanary)
        val entry = a.store.pendingOutbox().first { it.opId == s.opId }
        val raw = entry.wrapJson
        for (canary in listOf(summaryCanary, keywordCanary, modelCanary, secretTitle, n.id, "meta:" + n.id, "\"mc2\"", "\"meta\"", "summary", "keywords")) {
            assertFalse("leaked canary '$canary' in sidecar wrap: $raw", raw.contains(canary))
        }
        val dict = Json.parseToJsonElement(raw).jsonObject
        assertEquals(setOf("kind", "pubkey", "created_at", "tags", "content", "id", "sig"), dict.keys)
        val ev = NostrEvent.parse(raw)!!
        assertTrue(ev.verify())
        val opened = GiftWrap.open(ev, identity)
        assertTrue(opened is OpenedWrap.OpenedSidecar)
        assertEquals(s, (opened as OpenedWrap.OpenedSidecar).sidecar)
        assertEquals(1, a.store.opCount())
        val stored = a.store.getNote(n.id)!!
        assertEquals(secretTitle, stored.title)
        assertEquals(listOf("usertag"), stored.tags)
        assertEquals(s, a.store.displaySidecar(n.id))
    }

    @Test fun rescanSyncLeavesNotesIdenticalWithoutResurrection() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(TestStore(), identity)
        a.setRelays(listOf("wss://relay.example"))
        val transport = Mc2TestTransport()
        val n = a.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        val createWrapJson = a.store.pendingOutbox()[0].wrapJson
        a.sync(transport)
        a.setMetaSharing(true)
        val s = a.publishSidecar(n.id, "Rescan summary", listOf("rescan"), "test#1")
        val sidecarWrapJson = a.store.pendingOutbox().first { it.opId == s.opId }.wrapJson
        val sidecarWrapId = NostrEvent.parse(sidecarWrapJson)!!.id!!
        transport.publish(sidecarWrapJson, "wss://relay.example", 1000)

        val b = makeEngine(TestStore(), identity)
        b.setRelays(listOf("wss://relay.example"))
        assertTrue(b.ingest(createWrapJson) is IngestOutcome.Applied)
        b.store.markProcessed(sidecarWrapId, 1)
        assertTrue(b.store.isProcessed(sidecarWrapId))
        val beforeNote = b.store.getNote(n.id)!!

        b.rescanHistory()
        val summary = b.sync(transport)
        assertEquals(0, summary.appliedOps)
        assertEquals(1, summary.appliedMeta)
        assertTrue(summary.resurrectedTitles.isEmpty())
        assertEquals(0, summary.invalid)
        assertEquals(beforeNote, b.store.getNote(n.id))
        assertEquals("Rescan summary", b.store.displaySidecar(n.id)?.summary)
        assertEquals(1, b.store.opCount())
    }
}
