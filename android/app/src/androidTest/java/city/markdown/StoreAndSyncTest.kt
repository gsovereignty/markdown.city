package city.markdown

import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.ClientBuildInfo
import city.markdown.core.ClientFrontier
import city.markdown.core.ClientState
import city.markdown.core.GiftWrap
import city.markdown.core.IngestOutcome
import city.markdown.core.NostrEvent
import city.markdown.core.OpenedWrap
import city.markdown.core.Operation
import city.markdown.core.RelayClient
import city.markdown.core.SyncEngine
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class StoreAndSyncTest {
    private fun store(): AndroidSQLiteStore = AndroidSQLiteStore(ApplicationProvider.getApplicationContext(), null)

    @Test
    fun sqliteCrudSearchPersistenceAcrossReopen() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val dbName = "test-crud-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        var s = AndroidSQLiteStore(ctx, dbName)
        val identity = SyncEngine.newIdentity()
        var engine = SyncEngine(s, identity) { 1_766_700_000_000L }
        val n1 = engine.createNote("Alpha Note", "apples and oranges", listOf("fruit"))
        engine = SyncEngine(s, identity) { 1_766_700_001_000L }
        val n2 = engine.createNote("Beta", "banana bread recipe", listOf("food"))
        assertEquals(listOf(n2.id), engine.searchNotes("banana").map { it.id })
        assertEquals(listOf(n1.id), engine.searchNotes("ALPHA").map { it.id })
        assertEquals(listOf(n2.id, n1.id), engine.listNotes().map { it.id })
        assertEquals(2, s.outboxPendingCount())
        assertEquals(2, s.opCount())
        // close and reopen: data survives
        s.close()
        s = AndroidSQLiteStore(ctx, dbName)
        val engine2 = SyncEngine(s, identity)
        assertEquals(2, engine2.listNotes().size)
        assertEquals("Alpha Note", s.getNote(n1.id)!!.title)
        assertEquals(listOf("fruit"), s.getNote(n1.id)!!.tags)
        // edit
        engine = SyncEngine(s, identity) { 1_766_700_005_000L }
        val edited = engine.updateNote(n1.id, "Alpha Note v2", "updated", listOf("fruit", "v2"))
        assertEquals(1_766_700_005_000L, edited.updatedAt)
        assertEquals(n1.createdAt, edited.createdAt)
        assertEquals("Alpha Note v2", s.getNote(n1.id)!!.title)
        // delete
        assertTrue(engine.deleteNote(n1.id))
        assertEquals(1, engine.listNotes().size)
        assertEquals(true, s.getNote(n1.id)!!.deleted)
        assertEquals(0, engine.searchNotes("Alpha").size)
        assertFalse(engine.deleteNote(n1.id))
        s.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun sqliteUnicodeSearchIsCaseInsensitive() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val dbName = "test-unicode-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val s = AndroidSQLiteStore(ctx, dbName)
        val engine = SyncEngine(s, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        val n = engine.createNote("Café Ünïcode Note", "naïve résumé 100% _under_score_", listOf("tagged-only"))
        assertEquals(listOf(n.id), engine.searchNotes("ÜNÏCODE").map { it.id })
        assertEquals(listOf(n.id), engine.searchNotes("ünïcode").map { it.id })
        assertEquals(listOf(n.id), engine.searchNotes("CAFÉ").map { it.id })
        assertEquals(listOf(n.id), engine.searchNotes("_under_").map { it.id })
        assertEquals(listOf(n.id), engine.searchNotes("tagged-only").map { it.id })
        assertEquals(listOf(n.id), engine.searchNotes("#tagged-only").map { it.id })
        // relay validation is enforced before persisting
        var threw = false
        try { engine.setRelays(listOf("wss://bad url", "banana")) } catch (e: IllegalArgumentException) { threw = true }
        assertTrue("invalid relay URLs must be rejected", threw)
        assertTrue(engine.relayURLs.isNotEmpty())
        s.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun sqliteSearchIncludesTags() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val dbName = "test-tags-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val s = AndroidSQLiteStore(ctx, dbName)
        val identity = SyncEngine.newIdentity()
        var engine = SyncEngine(s, identity) { 1_766_700_000_000L }
        val n1 = engine.createNote("Alpha Note", "apples and oranges", listOf("fruit"))
        engine = SyncEngine(s, identity) { 1_766_700_001_000L }
        val n2 = engine.createNote("Beta", "banana bread recipe", listOf("food"))
        engine = SyncEngine(s, identity) { 1_766_700_002_000L }
        val n3 = engine.createNote("Tagged", "body has #hash mention", listOf("tagged-only"))
        assertEquals(listOf(n2.id), engine.searchNotes("food").map { it.id })
        assertEquals(listOf(n2.id), engine.searchNotes("#food").map { it.id })
        assertEquals(listOf(n1.id), engine.searchNotes("FRUIT").map { it.id })
        assertEquals(listOf(n1.id), engine.searchNotes("#fruit").map { it.id })
        assertEquals(listOf(n3.id), engine.searchNotes("tagged-only").map { it.id })
        assertEquals(listOf(n3.id), engine.searchNotes("#tagged-only").map { it.id })
        // bare '#' is matched literally in title/body only
        assertEquals(listOf(n3.id), engine.searchNotes("#").map { it.id })
        // deleted notes are excluded from tag search
        engine.deleteNote(n1.id)
        assertEquals(0, engine.searchNotes("fruit").size)
        assertEquals(0, engine.searchNotes("#fruit").size)
        s.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun sqliteConflictResolutionIsDeterministic() {
        val identity = SyncEngine.newIdentity()
        val sA = store(); val sB = store()
        val a = SyncEngine(sA, identity) { 1_766_700_000_000L }
        val b = SyncEngine(sB, identity) { 1_766_700_000_000L }
        val n = a.createNote("Base", "base", emptyList())
        val first = sA.pendingOutbox()[0].wrapJson
        assertTrue(b.ingest(first) is IngestOutcome.Applied)
        a.now = { 1_766_700_009_000L }; b.now = { 1_766_700_009_000L }
        // same-ms concurrent edit: tiebreak by device id; also test delete beats put at same ts
        val opA = a.updateNote(n.id, "From A", "A body", listOf("a"))
        val opB = b.updateNote(n.id, "From B", "B body", listOf("b"))
        val wrapA = sA.pendingOutbox().last().wrapJson
        val wrapB = sB.pendingOutbox().last().wrapJson
        a.ingest(wrapB); b.ingest(wrapA)
        val fa = sA.getNote(n.id)!!; val fb = sB.getNote(n.id)!!
        assertEquals(fa.title, fb.title); assertEquals(fa.winOpId, fb.winOpId); assertEquals(fa.updatedAt, fb.updatedAt)
        // direct tie: delete at same ts as put wins
        val tieTs = 1_766_700_010_000L
        val putOp = Operation(op = "put", id = n.id, title = "T", body = "B", tags = emptyList(), createdAt = 1000, updatedAt = tieTs, device = "zz", opId = "ffffffffffffffffffffffffffffffff")
        val delOp = Operation(op = "delete", id = n.id, deletedAt = tieTs, device = "aa", opId = "00000000000000000000000000000001")
        assertTrue(sA.applyOperation(putOp, "tie-put"))
        assertTrue(sA.applyOperation(delOp, "tie-del"))
        assertTrue(sA.getNote(n.id)!!.deleted)
        // stale ops on a fresh store converge to the same state regardless of arrival order
        val sC = store(); val sD = store()
        listOf("tie-put" to putOp, "tie-del" to delOp).forEach { (rid, op) -> sC.applyOperation(op, rid) }
        listOf("tie-del" to delOp, "tie-put" to putOp).forEach { (rid, op) -> sD.applyOperation(op, rid) }
        assertEquals(sC.getNote(n.id)!!.winOpId, sD.getNote(n.id)!!.winOpId)
        assertEquals(sC.getNote(n.id)!!.deleted, true)
        sA.close(); sB.close(); sC.close(); sD.close()
    }

    @Test
    fun sqliteStoreLeakTestAndRoundtrip() {
        val identity = SyncEngine.newIdentity()
        val s = store()
        val e = SyncEngine(s, identity) { 1_766_700_000_000L }
        val secretTitle = "TITLE-LEAK-CANARY-7f3a9"
        val secretBody = "BODY-LEAK-CANARY-# Heading\n\nsecret token 9d1e2f"
        val secretTag = "TAG-LEAK-CANARY-4b8c"
        val n = e.createNote(secretTitle, secretBody, listOf(secretTag))
        e.now = { 1_766_700_099_000L }
        e.updateNote(n.id, "$secretTitle edited", "$secretBody more", listOf(secretTag))
        e.now = { 1_766_700_199_000L }
        e.deleteNote(n.id)
        val wraps = s.pendingOutbox()
        assertEquals(3, wraps.size)
        for (w in wraps) {
            for (canary in listOf(secretTitle, secretBody, secretTag, "CANARY", n.id, e.deviceId, "note:" + n.id, "updated_at", "op_id")) {
                assertFalse("leaked $canary in ${w.wrapJson}", w.wrapJson.contains(canary))
            }
            val ev = NostrEvent.parse(w.wrapJson)!!
            assertEquals(1059, ev.kind)
            assertEquals(listOf(listOf("p", e.identityPubHex)), ev.tags)
            assertNotEquals(e.identityPubHex, ev.pubkey)
            assertTrue(ev.verify())
            val decoded = java.util.Base64.getDecoder().decode(ev.content)
            assertEquals(2.toByte(), decoded[0])
        }
        val opened = wraps.map { (GiftWrap.open(NostrEvent.parse(it.wrapJson)!!, identity) as OpenedWrap.OpenedOperation).op }
        assertEquals(secretTitle, opened[0].title)
        assertEquals("delete", opened[2].op)
        s.close()
    }

    @Test
    fun syncAgainstLocalRelayFromEmulator(): Unit = runBlocking {
        // 10.0.2.2 is the host loopback from the Android emulator
        val url = "ws://10.0.2.2:7777"
        val client = RelayClient()
        val probeIdentity = SyncEngine.newIdentity()
        try {
            client.fetch("{\"kinds\":[1059],\"#p\":[\"${city.markdown.core.Hex.encode(city.markdown.core.Crypto.pubkeyXOnly(probeIdentity))}\"],\"limit\":1}", url, 4000)
        } catch (e: Exception) {
            throw AssertionError("local relay not reachable at $url (start relay/relay.js on host): ${e.message}")
        }
        val identity = SyncEngine.newIdentity()
        val sA = store(); val sB = store()
        val a = SyncEngine(sA, identity)
        val b = SyncEngine(sB, identity)
        a.setRelays(listOf(url)); b.setRelays(listOf(url))
        val n = a.createNote("Emulator Note", "from Android **SQLite**", listOf("android", "relay"))
        val sumA = a.sync(client)
        assertEquals(2, sumA.published) // note wrap + own mc3 client-state record
        assertEquals(0, sumA.pendingRemaining)
        assertTrue(sumA.relays[0].fetchOk)
        val sumB = b.sync(client)
        assertTrue(sumB.appliedOps >= 1)
        assertTrue(sumB.appliedClientStates >= 1)
        assertEquals(1, sumB.published) // b publishes its own mc3 record
        val bn = sB.getNote(n.id)
        assertNotNull(bn)
        assertEquals("Emulator Note", bn!!.title)
        b.updateNote(n.id, "Emulator Note edited", "edit from device B", listOf("android"))
        b.sync(client)
        val sumA2 = a.sync(client)
        assertTrue(sumA2.appliedOps >= 1)
        assertEquals("Emulator Note edited", sA.getNote(n.id)!!.title)
        a.deleteNote(n.id)
        a.sync(client)
        b.sync(client)
        assertTrue(sB.getNote(n.id)!!.deleted)
        assertEquals(0, b.listNotes().size)
        sA.close(); sB.close()
    }


    @Test
    fun sqliteNoteMetaMigrationAndSidecarRoundtrip(): Unit = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val name = "mc2-migration-test.db"
        context.deleteDatabase(name)
        // Seed a latest-schema database, then downgrade its file to v1 by dropping note_meta so
        // reopening exercises the real onUpgrade path to schema v3 (note_meta + client_states).
        val seed = AndroidSQLiteStore(context, name)
        assertEquals(0, seed.sidecarCount())
        seed.close()
        val raw = android.database.sqlite.SQLiteDatabase.openOrCreateDatabase(context.getDatabasePath(name), null)
        raw.execSQL("DROP TABLE IF EXISTS note_meta")
        raw.execSQL("DELETE FROM settings WHERE key='schema_version'")
        raw.version = 1
        raw.close()

        val store = AndroidSQLiteStore(context, name)
        assertEquals(0, store.sidecarCount())
        assertEquals("3", store.getSetting("schema_version"))
        val engine = SyncEngine(store, SyncEngine.newIdentity()) { 1_766_700_000_000L }
        engine.setRelays(listOf("wss://relay.example"))
        val events = ArrayList<String>()
        val transport = object : city.markdown.core.RelayTransport {
            override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
                events.add(eventJson)
                return NostrEvent.parse(eventJson)?.id ?: "ok"
            }
            override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> = events.toList()
        }
        val note = engine.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        engine.sync(transport) // fresh successful sync + own mc3 record opens the mc2 gate
        engine.setMetaSharing(true)
        val s = engine.publishSidecar(note.id, "  sqlite summary  ", listOf("a", "a", " b "), "model#1")
        assertEquals("sqlite summary", s.summary)
        assertEquals(listOf("a", "b"), s.keywords)
        assertEquals(s, store.displaySidecar(note.id))
        assertEquals(1, store.sidecarCount())
        assertEquals(s.generatedAt, store.latestSidecarGeneratedAt(note.id, s.contentHash))
        assertEquals(1, store.outboxPendingCount())
        store.markProcessed("poison", 1)
        assertTrue(store.isProcessed("poison"))
        store.clearProcessedEvents()
        assertFalse(store.isProcessed("poison"))
        store.close()
        context.deleteDatabase(name)
    }

    @Test
    fun mc3ReadinessGateRosterForgetAndPublishRevalidation(): Unit = runBlocking {
        val identity = SyncEngine.newIdentity()
        val now = 1_766_700_000_000L
        val sA = store(); val sB = store()
        val a = SyncEngine(sA, identity) { now }
        val b = SyncEngine(sB, identity) { now }
        val url = "wss://relay.example"
        a.setRelays(listOf(url)); b.setRelays(listOf(url))
        val events = ArrayList<String>()
        val transport = object : city.markdown.core.RelayTransport {
            override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
                val id = NostrEvent.parse(eventJson)?.id ?: "ok"
                if (events.none { NostrEvent.parse(it)?.id == id }) events.add(eventJson)
                return id
            }
            override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> = events.toList()
        }
        // Fail closed before any fresh successful sync.
        val initial = a.evaluateGate("mc2")
        assertFalse(initial.allowed)
        assertFalse(initial.freshSync)
        var threw = false
        try { a.setMetaSharing(true) } catch (e: IllegalArgumentException) { threw = true }
        assertTrue("enabling mc2 must be blocked before a fresh sync", threw)

        val note = a.createNote("Gate note", "body", listOf("gate"))
        val sumA = a.sync(transport)
        assertTrue(sumA.relays.any { it.fetchOk })
        assertEquals(2, sumA.published) // note wrap + own mc3 client-state record
        val gateA0 = a.evaluateGate("mc2")
        assertTrue(gateA0.allowed)
        assertTrue(gateA0.devices.any { it.isSelf && it.ready && it.caughtUp })
        a.setMetaSharing(true)
        assertEquals("first", a.publishSidecar(note.id, "first", listOf("one"), "model").summary)

        // Device B learns A's note + mc3 record and publishes its own record.
        val sumB = b.sync(transport)
        assertTrue(sumB.appliedOps >= 1)
        assertTrue(sumB.appliedClientStates >= 1)
        assertEquals(1, sumB.published)
        val gateB = b.evaluateGate("mc2")
        assertTrue(gateB.allowed)
        assertEquals(2, gateB.devices.size)
        assertTrue(gateB.devices.all { it.ready && it.caughtUp })
        // A learns B's record; both known devices are ready and caught up.
        a.sync(transport)
        val gateBoth = a.evaluateGate("mc2")
        assertTrue(gateBoth.allowed)
        assertEquals(setOf(a.deviceId, b.deviceId), gateBoth.devices.map { it.deviceId }.toSet())

        // A known older device without the mc2 capability blocks the gate and publishing.
        val oldId = "legacy-mac-device-1"
        val oldRecord = ClientState(
            device = oldId,
            platform = ClientState.PLATFORM_MACOS,
            build = ClientBuildInfo("0.9.0", 900, "0123456789abcdef0123456789abcdef01234567", "release"),
            capabilities = listOf("client-state-1", "mc1"),
            seq = 1,
            updatedAt = now,
            lastSyncedAt = now,
            frontier = ClientFrontier.EMPTY,
        )
        assertTrue(a.mergeClientState(oldRecord, "legacy-rumor-1"))
        val blocked = a.evaluateGate("mc2")
        assertFalse(blocked.allowed)
        assertEquals(1, blocked.blockers.size)
        assertEquals(oldId, blocked.blockers[0].deviceId)
        assertTrue(blocked.blockers[0].reasons.contains("old capability"))
        assertFalse(blocked.devices.first { it.deviceId == oldId }.ready)
        threw = false
        try { a.publishSidecar(note.id, "second", listOf("two"), "model") } catch (e: IllegalArgumentException) { threw = true }
        assertTrue("publishSidecar must re-check the gate and refuse while blocked", threw)
        threw = false
        try { a.setMetaSharing(true) } catch (e: IllegalArgumentException) { threw = true }
        assertTrue("enabling mc2 must be refused while blocked", threw)

        // Forget is local: record remains, gate opens and publishing works again.
        a.forgetDevice(oldId)
        assertNotNull(sA.clientStateFor(oldId))
        val afterForget = a.evaluateGate("mc2")
        assertTrue(afterForget.allowed)
        assertTrue(afterForget.devices.first { it.deviceId == oldId }.forgotten)
        a.setMetaSharing(true)
        assertEquals("third", a.publishSidecar(note.id, "third", listOf("three"), "model").summary)
        threw = false
        try { a.forgetDevice(a.deviceId) } catch (e: IllegalArgumentException) { threw = true }
        assertTrue("own device cannot be forgotten", threw)
        sA.close(); sB.close()
    }
}

