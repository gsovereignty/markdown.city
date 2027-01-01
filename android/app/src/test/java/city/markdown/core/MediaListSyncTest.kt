package city.markdown.core

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

private class MediaFakeRelay : RelayTransport {
    private val events = ArrayList<Pair<String, String>>()
    private val publishLog = ArrayList<Pair<String, String>>()

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(this) {
            publishLog.add(relayUrl to eventJson)
            events.add(relayUrl to eventJson)
        }
        return NostrEvent.parse(eventJson)?.id ?: "ok"
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        val wantedKinds = try {
            val obj = KJ.parseToJsonElement(filterJson) as? JsonObject
            (obj?.get("kinds") as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.intOrNull }?.toSet()
        } catch (e: Exception) {
            null
        }
        synchronized(this) {
            return events.filter { it.first == relayUrl }.map { it.second }.filter { raw ->
                wantedKinds == null || NostrEvent.parse(raw)?.kind?.let { it in wantedKinds } == true
            }
        }
    }

    fun addEvent(relay: String, eventJson: String) {
        synchronized(this) { events.add(relay to eventJson) }
    }

    fun eventsFor(relay: String): List<NostrEvent> =
        synchronized(this) { events.filter { it.first == relay }.mapNotNull { NostrEvent.parse(it.second) } }

    fun publishLogEvents(): List<NostrEvent> =
        synchronized(this) { publishLog.mapNotNull { NostrEvent.parse(it.second) } }
}

class MediaListSyncTest {
    private val priv = ByteArray(32) { 0x22 }
    private val pub = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    private val relayUrl = "wss://relay.test"
    private val nowMs = 1_700_000_000_000L

    private fun makeEngine(relay: MediaFakeRelay): SyncEngine {
        val store = TestStore()
        val engine = SyncEngine(store, priv, allowLoopbackBlossom = true) { nowMs }
        engine.setRelays(listOf(relayUrl))
        // Clear the NIP-65 list dirty flag from the relay setup so it does not add unrelated noise.
        store.setSetting(SyncEngine.relayListDirtyKey, "0")
        return engine
    }

    @Test fun publishesOnSyncStaysCleanAndAvoidsDuplicateEvents() = runBlocking {
        val relay = MediaFakeRelay()
        val engine = makeEngine(relay)
        engine.setMediaServers(listOf("https://b.example", "https://a.example"))
        assertEquals("1", engine.store.getSetting(SyncEngine.mediaListDirtyKey))
        engine.sync(relay)
        val events = relay.eventsFor(relayUrl).filter { it.kind == 10063 }
        assertEquals(1, events.size)
        assertEquals(listOf(listOf("server", "https://b.example"), listOf("server", "https://a.example")), events[0].tags)
        assertEquals("", events[0].content)
        assertEquals("0", engine.store.getSetting(SyncEngine.mediaListDirtyKey))
        assertEquals(nowMs.toString(), engine.store.getSetting(SyncEngine.mediaListLastSyncedAtKey))
        engine.sync(relay)
        assertEquals(1, relay.eventsFor(relayUrl).filter { it.kind == 10063 }.size)
    }

    @Test fun clearingTheListPublishesNothingAndDoesNotReimportStaleRemoteList() = runBlocking {
        val relay = MediaFakeRelay()
        val stale = Blossom.makeSignedServerListEvent(
            listOf("https://stale.example"), priv, pub, 100, Blossom.UrlOptions(allowLoopback = true),
        )
        relay.addEvent(relayUrl, stale.signedJson())
        val engine = makeEngine(relay)
        engine.setMediaServers(emptyList())
        assertEquals("0", engine.store.getSetting(SyncEngine.mediaListDirtyKey))
        engine.sync(relay)
        assertEquals(emptyList<String>(), engine.readMediaServers())
        val publishedMedia = relay.publishLogEvents().filter { it.kind == 10063 }
        assertEquals(0, publishedMedia.size)
    }

    @Test fun adoptsNewerRemoteListFromAnotherDevice() = runBlocking {
        val relay = MediaFakeRelay()
        val a = makeEngine(relay)
        a.setMediaServers(listOf("https://x.example", "https://y.example"))
        a.sync(relay)
        val b = makeEngine(relay)
        b.sync(relay)
        assertEquals(listOf("https://x.example", "https://y.example"), b.readMediaServers())
        assertEquals("0", b.store.getSetting(SyncEngine.mediaListDirtyKey))
        b.setMediaServers(listOf("https://z.example", "https://x.example"))
        b.sync(relay)
        a.sync(relay)
        assertEquals(listOf("https://z.example", "https://x.example"), a.readMediaServers())
        assertEquals("0", a.store.getSetting(SyncEngine.mediaListDirtyKey))
    }

    @Test fun newerThinnerRemoteListNeverDropsLocalServersAndIsRepublishedMerged() = runBlocking {
        val relay = MediaFakeRelay()
        val engine = makeEngine(relay)
        val local = listOf("https://local1.example", "https://local2.example", "https://local3.example", "https://local4.example")
        engine.setMediaServers(local)
        val thin = Blossom.makeSignedServerListEvent(
            listOf("https://remote.example"), priv, pub, 1_700_000_100, Blossom.UrlOptions(allowLoopback = true),
        )
        relay.addEvent(relayUrl, thin.signedJson())
        engine.sync(relay)
        val expected = listOf("https://remote.example") + local
        assertEquals(expected, engine.readMediaServers())
        assertEquals("0", engine.store.getSetting(SyncEngine.mediaListDirtyKey))
        val latest = relay.eventsFor(relayUrl)
            .filter { it.kind == 10063 }
            .sortedByDescending { it.createdAt }
            .first()
        assertEquals(expected.map { listOf("server", it) }, latest.tags)
        assertEquals(1_700_000_101L, latest.createdAt)
    }

    @Test fun dirtyLocalListNewerThanRemoteWinsAndRepublishes() = runBlocking {
        val relay = MediaFakeRelay()
        val engine = makeEngine(relay)
        val oldRemote = Blossom.makeSignedServerListEvent(
            listOf("https://old.example"), priv, pub, 1_600_000_000, Blossom.UrlOptions(allowLoopback = true),
        )
        relay.addEvent(relayUrl, oldRemote.signedJson())
        engine.setMediaServers(listOf("https://new.example"))
        engine.sync(relay)
        assertEquals(listOf("https://new.example"), engine.readMediaServers())
        assertEquals("0", engine.store.getSetting(SyncEngine.mediaListDirtyKey))
        val latest = relay.eventsFor(relayUrl)
            .filter { it.kind == 10063 }
            .sortedByDescending { it.createdAt }
            .first()
        assertEquals(listOf(listOf("server", "https://new.example")), latest.tags)
    }

    @Test fun rejectsInvalidServerUrlsAndValidatesListBounds() {
        val relay = MediaFakeRelay()
        val engine = makeEngine(relay)
        var caught: IllegalArgumentException? = null
        try {
            engine.setMediaServers(listOf("http://blossom.example"))
        } catch (e: IllegalArgumentException) {
            caught = e
        }
        assertTrue(caught!!.message!!.contains("Invalid Blossom server URL"))
        caught = null
        try {
            engine.setMediaServers((0 until 17).map { "https://s$it.example" })
        } catch (e: IllegalArgumentException) {
            caught = e
        }
        assertTrue(caught!!.message!!.contains("At most 16"))
        engine.setMediaServers(listOf("https://ok.example", "https://ok.example"))
        assertEquals(listOf("https://ok.example"), engine.readMediaServers())
    }
}
