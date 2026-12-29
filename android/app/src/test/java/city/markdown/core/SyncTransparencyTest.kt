package city.markdown.core

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Deterministic in-memory transport for sync transparency tests. */
private class FakeRelayTransport(
    failing: Set<String> = emptySet(),
) : RelayTransport {
    private val lock = Any()
    private var failing: Set<String> = failing
    private val publishedByRelay = LinkedHashMap<String, MutableList<String>>()
    private val eventsByRelay = LinkedHashMap<String, MutableList<String>>()

    fun setFailing(relays: Set<String>) {
        synchronized(lock) { failing = relays }
    }

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(lock) {
            if (relayUrl in failing) throw RelayFailure("connect failed: host unreachable")
            publishedByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        synchronized(lock) {
            if (relayUrl in failing) throw RelayFailure("timeout after 20s")
            val all = eventsByRelay[relayUrl]?.toList() ?: emptyList()
            val wanted = try {
                val obj = KJ.parseToJsonElement(filterJson) as? JsonObject
                (obj?.get("kinds") as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.intOrNull }?.toSet()
            } catch (e: Exception) { null }
            if (wanted == null) return all
            return all.filter { raw -> NostrEvent.parse(raw)?.kind?.let { it in wanted } == true }
        }
    }

    fun published(relayUrl: String): List<String> = synchronized(lock) { publishedByRelay[relayUrl]?.toList() ?: emptyList() }
}

class SyncTransparencyTest {
    private fun makeEngine(store: NoteStore, identity: ByteArray): SyncEngine =
        SyncEngine(store, identity) { 1_766_700_000_000L }

    @Test fun syncDetailsIdentifyUnreachableRelayAndPersistAcrossReopen() = runBlocking {
        val store = TestStore()
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(store, identity)
        a.setRelays(listOf("wss://good.example", "wss://bad.example"))
        a.createNote("Pending Note", "hello", listOf("t"))
        assertEquals(1, store.outboxPendingCount())

        val transport = FakeRelayTransport(setOf("wss://bad.example"))
        val summary = a.sync(transport)

        assertEquals(2, summary.published)
        assertEquals(0, summary.pendingRemaining)
        assertEquals(1, summary.reachableRelayCount)
        assertFalse(summary.allRelaysFailed)
        assertEquals(listOf("wss://good.example", "wss://bad.example"), summary.relays.map { it.relay })

        val good = summary.relays[0]
        assertTrue(good.reachable)
        assertFalse(good.hasFailures)
        assertEquals(2, good.publishAttempts)
        assertEquals(2, good.publishSuccesses)
        assertTrue(good.fetchOk)

        val bad = summary.relays[1]
        assertFalse(bad.reachable)
        assertTrue(bad.hasFailures)
        assertEquals(2, bad.publishAttempts)
        assertEquals(0, bad.publishSuccesses)
        assertTrue(bad.publishErrors.isNotEmpty())
        assertTrue(bad.publishErrors[0].contains("unreachable"))
        assertNotNull(bad.fetchError)
        assertFalse(bad.fetchOk)
        assertTrue(transport.published("wss://bad.example").isEmpty())
        val goodWraps = transport.published("wss://good.example").filter { NostrEvent.parse(it)?.kind == 1059 }
        assertEquals(2, goodWraps.size) // note wrap + mc3 client-state wrap
        val goodLists = transport.published("wss://good.example").filter { NostrEvent.parse(it)?.kind == 10002 }
        assertEquals(1, goodLists.size)

        // Persisted JSON survives a relaunch (new SyncEngine over the same store) and decodes identically.
        val raw = store.getSetting(SyncEngine.lastSyncSettingKey)
        assertNotNull(raw)
        assertEquals(summary, SyncStatusJson.parseSyncSummary(raw))
        val reopened = makeEngine(store, identity)
        val persisted = reopened.loadLastSync()
        assertEquals(summary, persisted)
        assertEquals("wss://bad.example", persisted!!.relays[1].relay)
        assertFalse(persisted.relays[1].reachable)
        assertTrue(persisted.relays[1].hasFailures)
        assertEquals(bad.publishErrors, persisted.relays[1].publishErrors)
        assertEquals(bad.fetchError, persisted.relays[1].fetchError)
    }

    @Test fun retryRepublishesUnchangedPendingWraps() = runBlocking {
        val store = TestStore()
        val identity = SyncEngine.newIdentity()
        val a = makeEngine(store, identity)
        a.setRelays(listOf("wss://good.example", "wss://bad.example"))
        a.createNote("Offline Note", "queued while offline", emptyList())
        val pendingBefore = store.pendingOutbox()
        assertEquals(1, pendingBefore.size)
        val wrapJson = pendingBefore[0].wrapJson
        val wrapId = pendingBefore[0].wrapEventId

        // All relays unreachable: wrap stays pending and every relay is flagged failed.
        val transport = FakeRelayTransport(setOf("wss://good.example", "wss://bad.example"))
        val first = a.sync(transport)
        assertEquals(0, first.published)
        assertEquals(1, first.pendingRemaining)
        assertTrue(first.allRelaysFailed)
        assertEquals(0, first.reachableRelayCount)
        assertTrue(first.relays.all { !it.reachable && it.hasFailures })
        assertEquals(listOf(wrapJson), store.pendingOutbox().map { it.wrapJson })
        assertEquals(1, store.outboxPendingCount())

        // Retry once one relay is reachable: identical signed wrap republished, bad relay still identified.
        transport.setFailing(setOf("wss://bad.example"))
        val retry = a.sync(transport)
        assertEquals(2, retry.published) // pending note wrap + own mc3 record
        assertEquals(0, retry.pendingRemaining)
        assertEquals(1, retry.reachableRelayCount)
        assertFalse(retry.allRelaysFailed)
        val goodWraps = transport.published("wss://good.example").filter { NostrEvent.parse(it)?.kind == 1059 }
        assertEquals(2, goodWraps.size)
        assertTrue(goodWraps.contains(wrapJson))
        assertTrue(transport.published("wss://bad.example").isEmpty())
        assertEquals(wrapId, NostrEvent.parse(goodWraps.first { it == wrapJson })?.id)
        assertFalse(retry.relays.first { it.relay == "wss://bad.example" }.reachable)
        assertTrue(retry.relays.first { it.relay == "wss://bad.example" }.hasFailures)
        assertEquals(0, store.outboxPendingCount())

        // Retry summary persists across reopen.
        assertEquals(retry, a.loadLastSync())
        val reopened = makeEngine(store, identity)
        assertEquals(retry, reopened.loadLastSync())
        assertTrue(reopened.loadLastSync()!!.relays.first { it.relay == "wss://bad.example" }.hasFailures)

        // Next sync has nothing pending, so no new publishes are sent.
        val clean = a.sync(transport)
        assertEquals(0, clean.published)
        assertEquals(0, clean.relays.first { it.relay == "wss://good.example" }.publishAttempts)
        val allGood = transport.published("wss://good.example")
        assertEquals(2, allGood.count { NostrEvent.parse(it)?.kind == 1059 })
        assertEquals(1, allGood.count { NostrEvent.parse(it)?.kind == 10002 })
    }

    @Test fun syncStatusJsonRoundTripAndCorruptHandling() {
        val summary = SyncSummary(
            startedAt = 1000L,
            finishedAt = 2000L,
            published = 2,
            pendingRemaining = 1,
            fetchedEvents = 5,
            appliedOps = 3,
            resurrectedTitles = listOf("Title \"quoted\"", "Café"),
            duplicates = 1,
            invalid = 0,
            relays = listOf(
                RelayStatus("wss://ok.example", 2, 2, emptyList(), true, 5, null),
                RelayStatus("wss://down.example", 1, 0, listOf("id123…: connect failed"), false, 0, "timeout after 20s"),
            ),
        )
        val json = SyncStatusJson.toJson(summary)
        assertEquals(summary, SyncStatusJson.parseSyncSummary(json))
        val s = TestStore()
        s.setSetting(SyncEngine.lastSyncSettingKey, json)
        assertEquals(summary, SyncStatusJson.parseSyncSummary(s.getSetting(SyncEngine.lastSyncSettingKey)))
        assertNull(SyncStatusJson.parseSyncSummary(null))
        assertNull(SyncStatusJson.parseSyncSummary(""))
        assertNull(SyncStatusJson.parseSyncSummary("{not json"))
        assertNull(SyncStatusJson.parseSyncSummary("{\"startedAt\":1,\"finishedAt\":2,\"relays\":\"oops\"}"))
        // Missing optional fields fall back to defaults.
        val minimal = SyncStatusJson.parseSyncSummary("{\"startedAt\":1,\"finishedAt\":2,\"relays\":[{\"relay\":\"wss://x.example\"}]}")
        assertNotNull(minimal)
        assertEquals(RelayStatus("wss://x.example"), minimal!!.relays[0])
    }
}
