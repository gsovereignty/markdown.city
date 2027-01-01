package city.markdown.core

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

private class ClientStateTestTransport(var failing: Boolean = false) : RelayTransport {
    private val lock = Any()
    private val eventsByRelay = LinkedHashMap<String, MutableList<String>>()
    private val publishedByRelay = LinkedHashMap<String, MutableList<String>>()

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(lock) {
            if (failing) throw RelayFailure("offline")
            publishedByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        synchronized(lock) {
            if (failing) throw RelayFailure("offline")
            val all = eventsByRelay[relayUrl]?.toList() ?: emptyList()
            val match = Regex("\"kinds\"\\s*:\\s*\\[(.*?)\\]").find(filterJson) ?: return all
            val wanted = match.groupValues[1].split(",").mapNotNull { it.trim().toIntOrNull() }.toSet()
            if (wanted.isEmpty()) return all
            return all.filter { raw -> NostrEvent.parse(raw)?.kind?.let { it in wanted } == true }
        }
    }

    fun published(relayUrl: String): List<String> = synchronized(lock) { publishedByRelay[relayUrl]?.toList() ?: emptyList() }
}

class ClientStateTest {
    private val vectors: JsonObject by lazy {
        val candidates = listOf(
            System.getenv("MC_CLIENT_STATE_VECTORS"),
            "../../shared/vectors/client_state_vectors.json",
            "../shared/vectors/client_state_vectors.json",
            "../../../shared/vectors/client_state_vectors.json",
            "/Volumes/SSD/git/markdown.city/shared/vectors/client_state_vectors.json",
        ).filterNotNull()
        val f = candidates.map { File(it) }.firstOrNull { it.exists() }
            ?: error("client_state_vectors.json not found")
        KJ.parseToJsonElement(f.readText()).jsonObject
    }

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

    private fun sampleState(
        device: String = "dev-a",
        seq: Long = 1,
        updatedAt: Long = 1_766_700_000_000L,
        lastSyncedAt: Long = updatedAt,
        capabilities: List<String> = listOf("client-state-1", "mc1", "mc2"),
        frontier: ClientFrontier = ClientFrontier.EMPTY,
        platform: String = "android",
        build: ClientBuildInfo = ClientBuildInfo("0.2.0", 20000, "0123456789abcdef0123456789abcdef01234567", "release"),
    ): ClientState = ClientState(
        device = device,
        platform = platform,
        build = build,
        capabilities = capabilities,
        seq = seq,
        updatedAt = updatedAt,
        lastSyncedAt = lastSyncedAt,
        frontier = frontier,
    )

    @Test fun clientStateConformanceVectorsCanonicalAndInvalid() {
        for (el in vectors["canonical"] as JsonArray) {
            val obj = el.jsonObject
            val name = obj["name"]!!.jsonPrimitive.content
            val json = obj["json"]!!.jsonPrimitive.content
            val parsed = ClientState.parse(json)
            assertEquals("canonical roundtrip $name", json, parsed.toJsonString())
            assertEquals("reparse $name", parsed, ClientState.parse(parsed.toJsonString()))
        }
        val invalid = vectors["invalid"] as JsonArray
        assertTrue(invalid.size >= 15)
        for (el in invalid) {
            val obj = el.jsonObject
            val name = obj["name"]!!.jsonPrimitive.content
            val json = obj["json"]!!.jsonPrimitive.content
            try {
                ClientState.parse(json)
                fail("invalid vector accepted: $name")
            } catch (e: ClientStateException) {
                // expected
            } catch (e: Exception) {
                fail("invalid vector $name threw wrong exception: $e")
            }
        }
        val merge = vectors["merge_order"] as JsonArray
        for (el in merge) {
            val obj = el.jsonObject
            val a = obj["a"]!!.jsonObject
            val b = obj["b"]!!.jsonObject
            val sa = ClientState.parse(a["state"]!!.jsonObject.toString())
            val sb = ClientState.parse(b["state"]!!.jsonObject.toString())
            val c = ClientState.mergeCompare(sa, a["rumor_id"]!!.jsonPrimitive.content, sb, b["rumor_id"]!!.jsonPrimitive.content)
            val winner = obj["winner"]!!.jsonPrimitive.content
            assertEquals("merge ${obj["name"]!!.jsonPrimitive.content}", winner == "A", c > 0)
        }
    }

    @Test fun capabilitiesBuildMetadataAndWrapIngest() {
        assertEquals(listOf("client-state-1", "mc1", "mc2"), BuildInfo.current.let { ClientState.CURRENT_CAPABILITIES })
        assertTrue(ClientState.CURRENT_CAPABILITIES == ClientState.CURRENT_CAPABILITIES.sorted())
        assertTrue(ClientState.CURRENT_CAPABILITIES.containsAll(ClientState.BASELINE_CAPABILITIES))
        val build = BuildInfo.current
        assertTrue(build.versionName.isNotEmpty())
        assertTrue(build.versionCode >= 0)
        assertTrue(build.gitCommit.matches(Regex("^([0-9a-f]{40}|unknown)$")))
        assertTrue(build.buildType == "release" || build.buildType == "debug")
        assertEquals("android", BuildInfo.PLATFORM)

        val identity = SyncEngine.newIdentity()
        val a = SyncEngine(TestStore(), identity) { 1_766_700_000_000L }
        val b = SyncEngine(TestStore(), identity) { 1_766_700_000_000L }
        val note = a.createNote("Groceries", "milk", listOf("todo"))
        val frontier = a.localFrontier()
        assertEquals(setOf(a.deviceId), frontier.ops.keys)
        assertEquals(1L, frontier.ops[a.deviceId]!!.count)
        assertEquals(a.store.getNote(note.id)!!.winOpId, frontier.ops[a.deviceId]!!.latestKey.opId)

        val state = a.buildOwnClientState(seq = 1, updatedAt = 1_766_700_100_000L, lastSyncedAt = 1_766_700_100_000L)
        assertEquals(1, state.v)
        assertEquals(BuildInfo.current, state.build)
        assertEquals(ClientState.CURRENT_CAPABILITIES, state.capabilities)
        assertEquals("client-state-1", state.capabilities.first())

        val (rumor, rumorJson) = GiftWrap.makeClientStateRumor(state, a.identityPubHex)
        assertEquals(30078, rumor.kind)
        assertEquals(a.identityPubHex, rumor.pubkey)
        assertEquals(listOf(listOf("d", "client:" + a.deviceId), listOf("v", "mc3")), rumor.tags)
        assertEquals(state.toJsonString(), rumor.content)
        assertEquals(1_766_700_100L, rumor.createdAt)

        val wrap = GiftWrap.createClientStateWrap(state, identity, a.identityPubHex, 1_766_700_100_000L)
        val opened = GiftWrap.open(wrap, identity)
        assertTrue(opened is OpenedWrap.OpenedClientState)
        assertEquals(state, (opened as OpenedWrap.OpenedClientState).state)

        val notesBefore = b.listNotes()
        val outcome = b.ingest(wrap)
        assertEquals(IngestOutcome.AppliedClientState(a.deviceId), outcome)
        assertTrue(b.store.isProcessed(wrap.id!!))
        assertEquals(state, b.store.clientStateFor(a.deviceId))
        assertEquals(notesBefore, b.listNotes())
        assertEquals(0, b.store.opCount())
        assertEquals(IngestOutcome.Duplicate, b.ingest(wrap))

        // Invalid mc3 (known schema, extra payload field) is rejected and marked processed.
        val badObj = KJ.parseToJsonElement(state.toJsonString()).jsonObject
        val badJson = JsonObject(badObj + ("extra" to JsonPrimitive(true))).toString()
        val badWrap = customWrap(identity, a.identityPubHex, listOf(listOf("d", "client:" + a.deviceId), listOf("v", "mc3")), badJson)
        val badOutcome = b.ingest(badWrap)
        assertTrue(badOutcome is IngestOutcome.Invalid)
        assertTrue(b.store.isProcessed(badWrap.id!!))
        assertEquals(state, b.store.clientStateFor(a.deviceId))
        assertEquals(0, b.store.opCount())

        // Wrong d-tag is known-schema invalid (marked processed).
        val wrongD = customWrap(identity, a.identityPubHex, listOf(listOf("d", "client:someone-else"), listOf("v", "mc3")), state.toJsonString())
        assertTrue(b.ingest(wrongD) is IngestOutcome.Invalid)
        assertTrue(b.store.isProcessed(wrongD.id!!))

        // Unknown version stays deferred and is NOT marked processed.
        val future = customWrap(identity, a.identityPubHex, listOf(listOf("d", "client:" + a.deviceId), listOf("v", "mc9")), "{}")
        val futureOutcome = b.ingest(future)
        assertTrue(futureOutcome is IngestOutcome.Unsupported)
        assertFalse(b.store.isProcessed(future.id!!))
        assertEquals(notesBefore, b.listNotes())
    }

    @Test fun storeMergeDedupeAndOlderIgnored() {
        val store = TestStore()
        val old = sampleState(seq = 2, updatedAt = 2000)
        val older = sampleState(seq = 1, updatedAt = 9000)
        val tieNewer = sampleState(seq = 2, updatedAt = 3000)
        val sameSeqSameTimeLowerRumor = sampleState(seq = 2, updatedAt = 3000)
        val sameSeqSameTimeHigherRumor = sampleState(seq = 2, updatedAt = 3000)

        assertTrue(store.applyClientState(old, "bbbb"))
        assertFalse(store.applyClientState(old, "bbbb")) // duplicate rumor id
        assertFalse(store.applyClientState(older, "ffff")) // older seq ignored
        assertEquals(old, store.clientStateFor("dev-a"))
        assertTrue(store.applyClientState(tieNewer, "aaaa"))
        assertEquals(tieNewer, store.clientStateFor("dev-a"))
        assertFalse(store.applyClientState(sameSeqSameTimeLowerRumor, "0000"))
        assertEquals(tieNewer, store.clientStateFor("dev-a"))
        assertTrue(store.applyClientState(sameSeqSameTimeHigherRumor, "ffff"))
        assertEquals(sameSeqSameTimeHigherRumor, store.clientStateFor("dev-a"))
        assertEquals(1, store.listClientStates().size)

        // Invalid mc3 wraps never create roster entries or touch notes.
        val identity = SyncEngine.newIdentity()
        val a = SyncEngine(store, identity) { 1_766_700_000_000L }
        val n = a.createNote("Note", "body", emptyList())
        val other = sampleState(device = "dev-b", seq = 1)
        val wrap = GiftWrap.createClientStateWrap(other, identity, a.identityPubHex, 1_766_700_100_000L)
        assertTrue(a.ingest(wrap) is IngestOutcome.AppliedClientState)
        assertEquals(other, store.clientStateFor("dev-b"))
        assertEquals("Note", store.getNote(n.id)!!.title)
        assertEquals(1, store.opCount())
        // Older record for dev-b ignored but marked processed.
        val olderB = sampleState(device = "dev-b", seq = 1, updatedAt = other.updatedAt - 5)
        val olderWrap = GiftWrap.createClientStateWrap(olderB, identity, a.identityPubHex, 1_766_700_200_000L)
        assertEquals(IngestOutcome.Duplicate, a.ingest(olderWrap))
        assertEquals(other, store.clientStateFor("dev-b"))
    }

    @Test fun publishCadenceAfterSuccessFailureFrontierBuildAndHeartbeat() = runBlocking {
        var clock = 1_766_700_000_000L
        val identity = SyncEngine.newIdentity()
        val store = TestStore()
        val engine = SyncEngine(store, identity) { clock }
        engine.setRelays(listOf("wss://relay.example"))
        val transport = ClientStateTestTransport()
        val n1 = engine.createNote("First", "a", emptyList())
        val pendingNote = store.pendingOutbox().single()

        // Failed sync never publishes and never creates an mc3 record.
        transport.failing = true
        val failed = engine.sync(transport)
        assertEquals(0, failed.published)
        assertNull(store.clientStateFor(engine.deviceId))
        assertEquals(1, store.pendingOutbox().size)
        assertFalse(engine.evaluateGate("mc2").allowed)

        // Successful sync publishes pending note wrap + first mc3 record (seq 1).
        transport.failing = false
        val first = engine.sync(transport)
        assertEquals(2, first.published)
        val own1 = store.clientStateFor(engine.deviceId)!!
        assertEquals(1L, own1.seq)
        assertEquals(1L, own1.frontier.ops[engine.deviceId]!!.count)
        assertEquals(store.getNote(n1.id)!!.winOpId, own1.frontier.ops[engine.deviceId]!!.latestKey.opId)
        assertEquals(BuildInfo.current, own1.build)
        assertEquals(ClientState.CURRENT_CAPABILITIES, own1.capabilities)
        assertEquals(1_766_700_000_000L, own1.updatedAt)
        assertEquals(1_766_700_000_000L, own1.lastSyncedAt)
        assertEquals(0, store.outboxPendingCount())
        assertTrue(first.relays.single().publishSuccesses >= 2)
        val relays = transport.published("wss://relay.example")
        // own wrap is stored and marked processed; it is a normal NIP-59 wrap addressed to identity.
        assertTrue(relays.any { raw ->
            val ev = NostrEvent.parse(raw) ?: return@any false
            GiftWrap.open(ev, identity) is OpenedWrap.OpenedClientState
        })
        assertEquals(pendingNote.wrapEventId, NostrEvent.parse(relays.first())?.id)

        // No change: no republish of mc3 record.
        clock += 60_000L
        val second = engine.sync(transport)
        assertEquals(0, second.published)
        assertEquals(1L, store.clientStateFor(engine.deviceId)!!.seq)

        // Own frontier advanced: seq increments and new frontier is published.
        clock += 60_000L
        engine.updateNote(n1.id, "First edited", "b", emptyList())
        val third = engine.sync(transport)
        assertEquals(2, third.published) // edit wrap + new mc3 record
        val own2 = store.clientStateFor(engine.deviceId)!!
        assertEquals(2L, own2.seq)
        assertEquals(2L, own2.frontier.ops[engine.deviceId]!!.count)
        assertTrue(OperationKey.compare(own2.frontier.ops[engine.deviceId]!!.latestKey, own1.frontier.ops[engine.deviceId]!!.latestKey) > 0)

        // Heartbeat: more than 24h since last record publishes a fresh seq even with no changes.
        clock += ClientState.HEARTBEAT_INTERVAL_MS + 1
        val fourth = engine.sync(transport)
        assertEquals(1, fourth.published)
        val own3 = store.clientStateFor(engine.deviceId)!!
        assertEquals(3L, own3.seq)
        assertEquals(clock, own3.lastSyncedAt)

        // Build/capability metadata change triggers publish.
        val changedBuild = own3.copy(build = own3.build.copy(versionName = "9.9.9"), seq = 7)
        store.applyClientState(changedBuild, "f".repeat(64))
        assertEquals("9.9.9", store.clientStateFor(engine.deviceId)!!.build.versionName)
        clock += 1000L
        val fifth = engine.sync(transport)
        assertEquals(1, fifth.published)
        val own4 = store.clientStateFor(engine.deviceId)!!
        assertEquals(8L, own4.seq)
        assertEquals(BuildInfo.current, own4.build)
    }

    @Test fun readinessCaughtUpStaleForgottenAndMissingRecordRules() {
        val k1 = OperationKey(1000, 0, "dev-a", "a".repeat(32))
        val k2 = OperationKey(2000, 0, "dev-a", "b".repeat(32))
        val localFrontier = ClientFrontier(mapOf("dev-a" to FrontierEntry(1, k1)))
        val upFrontier = ClientFrontier(mapOf("dev-a" to FrontierEntry(1, k1)))
        val now = 10_000_000_000L
        val ownRecord = sampleState(device = "dev-a", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = upFrontier)
        val oldCapB = sampleState(device = "dev-b", seq = 1, updatedAt = now, lastSyncedAt = now, capabilities = listOf("client-state-1", "mc1"), frontier = upFrontier)
        val behindB = sampleState(device = "dev-b", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = ClientFrontier.EMPTY)
        val lowKeyB = sampleState(device = "dev-b", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = ClientFrontier(mapOf("dev-a" to FrontierEntry(1, OperationKey(500, 0, "dev-a", "c".repeat(32))))))
        val readyB = sampleState(device = "dev-b", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = upFrontier)

        // Missing record device seen as op author: known but not ready, blocks.
        val missing = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord), authorDevices = setOf("dev-a", "dev-c"), forgotten = emptySet(),
        )
        assertFalse(missing.allowed)
        assertEquals(1, missing.blockers.size)
        assertEquals("dev-c", missing.blockers[0].deviceId)
        assertEquals(listOf(ClientStateRules.REASON_MISSING_RECORD), missing.blockers[0].reasons)
        val devC = missing.devices.first { it.deviceId == "dev-c" }
        assertFalse(devC.hasRecord)
        assertFalse(devC.ready)
        assertTrue(devC.blocked)

        // Old capability (missing mc2) blocks.
        val oldCap = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord, oldCapB), authorDevices = setOf("dev-a"), forgotten = emptySet(),
        )
        assertFalse(oldCap.allowed)
        assertEquals(listOf(ClientStateRules.REASON_OLD_CAPABILITY), oldCap.blockers.single().reasons)
        assertTrue(oldCap.blockers.single().capabilities.contains("mc1"))
        assertFalse(oldCap.blockers.single().capabilities.contains("mc2"))
        assertTrue(oldCap.blockers.single().versionName != null)
        assertEquals("0123456", ClientStateRules.shortCommit(oldCap.blockers.single().gitCommit))

        // Not caught up: missing author entry, lower count, or older latest key per author.
        for (behind in listOf(behindB, lowKeyB)) {
            val r = ClientStateRules.evaluate(
                featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
                localFrontier = localFrontier, records = listOf(ownRecord, behind), authorDevices = setOf("dev-a"), forgotten = emptySet(),
            )
            assertFalse(r.allowed)
            assertEquals(listOf(ClientStateRules.REASON_NOT_CAUGHT_UP), r.blockers.single().reasons)
            val b = r.devices.first { it.deviceId == "dev-b" }
            assertFalse(b.caughtUp)
            assertTrue(b.blocked)
        }

        // Fresh sync required even with no device blockers.
        val noFresh = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = false,
            localFrontier = localFrontier, records = listOf(ownRecord), authorDevices = setOf("dev-a"), forgotten = emptySet(),
        )
        assertFalse(noFresh.allowed)
        assertTrue(noFresh.blockers.isEmpty())
        assertTrue(ClientStateRules.blockerSummary(noFresh).contains("successful sync"))

        // Unknown feature fails closed.
        val unknown = ClientStateRules.evaluate(
            featureId = "mc9", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord), authorDevices = setOf("dev-a"), forgotten = emptySet(),
        )
        assertFalse(unknown.allowed)
        assertFalse(unknown.featureKnown)

        // All ready and caught up passes for mc2.
        val ok = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord, readyB), authorDevices = setOf("dev-a"), forgotten = emptySet(),
        )
        assertTrue(ok.allowed)
        assertTrue(ok.blockers.isEmpty())
        assertTrue(ok.devices.all { it.ready && it.caughtUp && !it.blocked })

        // Stale device still blocks and is flagged stale.
        val staleTime = now - ClientState.STALE_AFTER_MS - 1
        val staleB = readyB.copy(updatedAt = staleTime, lastSyncedAt = staleTime)
        val stale = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord, staleB), authorDevices = setOf("dev-a"), forgotten = emptySet(),
        )
        assertFalse(stale.allowed)
        assertEquals(listOf(ClientStateRules.REASON_STALE), stale.blockers.single().reasons)
        val staleEntry = stale.devices.first { it.deviceId == "dev-b" }
        assertTrue(staleEntry.stale)
        assertTrue(staleEntry.blocked)

        // Forgotten device is excluded from gate and blockers; roster still shows forgotten.
        val forgotten = ClientStateRules.evaluate(
            featureId = "mc2", ownDeviceId = "dev-a", nowMs = now, freshSync = true,
            localFrontier = localFrontier, records = listOf(ownRecord, staleB), authorDevices = setOf("dev-a"), forgotten = setOf("dev-b"),
        )
        assertTrue(forgotten.allowed)
        assertTrue(forgotten.blockers.isEmpty())
        val fEntry = forgotten.devices.first { it.deviceId == "dev-b" }
        assertTrue(fEntry.forgotten)
        assertFalse(fEntry.blocked)
        assertFalse(fEntry.ready)

        // Account frontier component-wise max and per-author latest key comparison.
        val kBig = OperationKey(3000, 1, "dev-b", "d".repeat(32))
        val rec1 = sampleState(device = "dev-a", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = ClientFrontier(mapOf("dev-a" to FrontierEntry(3, k1))))
        val rec2 = sampleState(device = "dev-b", seq = 1, updatedAt = now, lastSyncedAt = now, frontier = ClientFrontier(mapOf("dev-a" to FrontierEntry(1, kBig), "dev-b" to FrontierEntry(1, OperationKey(500, 0, "dev-b", "e".repeat(32))))))
        val account = ClientStateRules.accountFrontier(localFrontier, listOf(rec1, rec2), emptySet())
        assertEquals(3L, account.ops["dev-a"]!!.count)
        assertEquals(kBig, account.ops["dev-a"]!!.latestKey) // max key independent of max count
        assertEquals(1L, account.ops["dev-b"]!!.count)
        val caught = ClientFrontier(mapOf("dev-a" to FrontierEntry(3, kBig), "dev-b" to FrontierEntry(1, OperationKey(500, 0, "dev-b", "e".repeat(32)))))
        assertTrue(ClientStateRules.isCaughtUp(caught, account))
        assertFalse(ClientStateRules.isCaughtUp(ClientFrontier(mapOf("dev-a" to FrontierEntry(3, k2), "dev-b" to FrontierEntry(1, OperationKey(500, 0, "dev-b", "e".repeat(32))))), account))

        // Operation order key tie-break: ts, rank, device bytes, op_id bytes.
        assertTrue(OperationKey.compare(OperationKey(2, 0, "z", "a"), OperationKey(1, 1, "z", "z")) > 0)
        assertTrue(OperationKey.compare(OperationKey(1, 1, "a", "a"), OperationKey(1, 0, "z", "z")) > 0)
        assertTrue(OperationKey.compare(OperationKey(1, 0, "b", "a"), OperationKey(1, 0, "a", "z")) > 0)
        assertTrue(OperationKey.compare(OperationKey(1, 0, "a", "b"), OperationKey(1, 0, "a", "a")) > 0)
    }

    @Test fun mc2GateBlocksEnablingPublishAndRevalidatesOnSyncPath() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val aStore = TestStore()
        val bStore = TestStore()
        var clock = 1_766_700_000_000L
        val a = SyncEngine(aStore, identity) { clock }
        val b = SyncEngine(bStore, identity) { clock }
        a.setRelays(listOf("wss://relay.example"))
        b.setRelays(listOf("wss://relay.example"))
        val transport = ClientStateTestTransport()

        // Before any sync enabling mc2 is blocked with explicit gate details.
        try {
            a.setMetaSharing(true)
            fail("enabling must be blocked before a fresh sync")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("Cannot enable Note Summary Sidecar sharing"))
            assertTrue(e.message!!.contains("successful sync"))
        }
        assertFalse(a.metaSharingEnabled)

        val n = a.createNote("Groceries", "# List\n\n- milk", listOf("todo"))
        a.sync(transport)
        b.sync(transport)
        assertTrue(a.evaluateGate("mc2").allowed)
        assertTrue(b.evaluateGate("mc2").allowed)
        a.setMetaSharing(true)
        b.setMetaSharing(true)
        val sidecar = a.publishSidecar(n.id, "Summary", listOf("milk"), "model#1")
        val sidecarEntry = aStore.pendingOutbox().first { it.opId == sidecar.opId }
        val sidecarWrapId = sidecarEntry.wrapEventId

        // An old device appears with valid mc3 but no mc2 capability -> gate blocks enabling/publish.
        val oldDevice = "old-device-11111111"
        val oldState = sampleState(
            device = oldDevice,
            seq = 1,
            updatedAt = clock,
            lastSyncedAt = clock,
            capabilities = listOf("client-state-1", "mc1"),
            frontier = ClientFrontier(mapOf(a.deviceId to FrontierEntry(1, OperationKey(1_766_700_000_000L, 0, a.deviceId, n.winOpId)))),
        )
        val oldWrap = customWrap(identity, a.identityPubHex, listOf(listOf("d", "client:" + oldDevice), listOf("v", "mc3")), oldState.toJsonString())
        assertTrue(a.ingest(oldWrap) is IngestOutcome.AppliedClientState)
        val blockedGate = a.evaluateGate("mc2")
        assertFalse(blockedGate.allowed)
        val blocker = blockedGate.blockers.single { it.deviceId == oldDevice }
        assertEquals(listOf(ClientStateRules.REASON_OLD_CAPABILITY), blocker.reasons)
        assertEquals("android", blocker.platform)
        assertNotNull(blocker.versionName)
        assertEquals("0123456", ClientStateRules.shortCommit(blocker.gitCommit))
        assertEquals(listOf("client-state-1", "mc1"), blocker.capabilities)
        try {
            a.publishSidecar(n.id, "Blocked", listOf("k"), "m")
            fail("publishSidecar must fail closed when blocked")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("blocked"))
            assertTrue(e.message!!.contains(oldDevice.take(8)))
            assertTrue(e.message!!.contains("old capability"))
        }
        // Enabling another feature-gated action is also blocked after the old device appears.
        try {
            a.setMetaSharing(true)
            fail("re-enabling must be blocked")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("old capability"))
        }

        // Sync publish path re-checks the gate and refuses to publish the queued sidecar wrap.
        val blockingTransport = ClientStateTestTransport()
        val blockedSync = a.sync(blockingTransport)
        assertEquals(0, blockedSync.published)
        assertEquals(1, aStore.outboxPendingCount())
        assertTrue(aStore.pendingOutbox().any { it.wrapEventId == sidecarWrapId })
        assertTrue(blockingTransport.published("wss://relay.example").none { raw ->
            (NostrEvent.parse(raw)?.let { runCatching { GiftWrap.open(it, identity) }.getOrNull() } as? OpenedWrap.OpenedSidecar)?.sidecar?.opId == sidecar.opId
        })

        // Forget the stale/old device -> local exclusion lets the gate pass and the pending sidecar publish.
        a.forgetDevice(oldDevice)
        assertEquals(setOf(oldDevice), a.forgottenDevices())
        val afterForget = a.evaluateGate("mc2")
        assertTrue(afterForget.allowed)
        assertTrue(afterForget.devices.first { it.deviceId == oldDevice }.forgotten)
        val unblockedTransport = ClientStateTestTransport()
        val unblocked = a.sync(unblockedTransport)
        assertEquals(1, unblocked.published)
        assertEquals(0, aStore.outboxPendingCount())
        assertTrue(unblockedTransport.published("wss://relay.example").any { raw ->
            (NostrEvent.parse(raw)?.let { runCatching { GiftWrap.open(it, identity) }.getOrNull() } as? OpenedWrap.OpenedSidecar)?.sidecar?.opId == sidecar.opId
        })
        // Trying to forget the current device is rejected.
        try {
            a.forgetDevice(a.deviceId)
            fail("self forget must throw")
        } catch (e: IllegalArgumentException) {
            // expected
        }
    }

    @Test fun repairMigrationIngestsPreviouslyPoisonedMc3Wrap() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val a = SyncEngine(TestStore(), identity) { 1_766_700_000_000L }
        a.setRelays(listOf("wss://relay.example"))
        val transport = ClientStateTestTransport()
        val n = a.createNote("Groceries", "milk", emptyList())
        val noteWrapJson = a.store.pendingOutbox().first { it.noteId == n.id }.wrapJson
        a.sync(transport)
        val ownWrap = a.store.clientStateFor(a.deviceId)!!
        val wrap = GiftWrap.createClientStateWrap(ownWrap, identity, a.identityPubHex, 1_766_700_100_000L)

        val bStore = TestStore()
        bStore.markProcessed(wrap.id!!, 1) // poisoned by an older build that marked unknown wraps processed
        assertTrue(bStore.isProcessed(wrap.id!!))
        val b = SyncEngine(bStore, identity) { 1_766_700_000_000L }
        assertFalse(bStore.isProcessed(wrap.id!!))
        assertEquals("1", bStore.getSetting(SyncEngine.clientStateRescanSettingKey))
        assertTrue(bStore.getSetting(SyncEngine.rescanSettingKey) != null)
        val notesBefore = b.listNotes()
        val outcome = b.ingest(wrap)
        assertEquals(IngestOutcome.AppliedClientState(a.deviceId), outcome)
        assertEquals(ownWrap, bStore.clientStateFor(a.deviceId))
        assertEquals(notesBefore, b.listNotes())
        assertEquals(0, bStore.opCount())

        // An mc1 note wrap still ingests normally alongside the mc3 record.
        val result = b.ingest(noteWrapJson)
        assertTrue(result is IngestOutcome.Applied)
        assertEquals("Groceries", b.store.getNote(n.id)!!.title)
    }
}
