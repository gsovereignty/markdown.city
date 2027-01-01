package city.markdown.core

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Filter-aware deterministic relay network for discovery/NIP-65 tests. */
private class RelayDiscoveryTransport : RelayTransport {
    private val lock = Any()
    var failing: Set<String> = emptySet()
    var fetchOverride: ((String, String) -> List<String>?)? = null
    private val eventsByRelay = LinkedHashMap<String, MutableList<String>>()
    private val publishedByRelay = LinkedHashMap<String, MutableList<String>>()
    private val calls = ArrayList<Pair<String, String>>()

    fun seed(events: List<NostrEvent>, relays: List<String>) {
        synchronized(lock) {
            for (relay in relays) for (ev in events) eventsByRelay.getOrPut(relay) { ArrayList() }.add(ev.signedJson())
        }
    }

    fun published(relay: String, kind: Int? = null): List<String> = synchronized(lock) {
        val all = publishedByRelay[relay]?.toList() ?: emptyList()
        if (kind == null) all else all.filter { NostrEvent.parse(it)?.kind == kind }
    }

    fun fetchCalls(): List<Pair<String, String>> = synchronized(lock) { calls.toList() }

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(lock) {
            if (relayUrl in failing) throw RelayFailure("connect failed: host unreachable")
            publishedByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        val override: ((String, String) -> List<String>?)?
        val isFailing: Boolean
        val all: List<String>
        synchronized(lock) {
            calls.add(relayUrl to filterJson)
            override = fetchOverride
            isFailing = relayUrl in failing
            all = eventsByRelay[relayUrl]?.toList() ?: emptyList()
        }
        if (override != null) {
            val result = override.invoke(relayUrl, filterJson)
            if (result != null) return result
        }
        if (isFailing) throw RelayFailure("timeout after 20s")
        val obj = try { KJ.parseToJsonElement(filterJson) as? JsonObject } catch (e: Exception) { null }
        val rawKinds = obj?.get("kinds") as? JsonArray
        if (rawKinds != null) {
            val wanted = rawKinds.mapNotNull { (it as? JsonPrimitive)?.intOrNull }.toSet()
            if (wanted.isNotEmpty()) {
                return all.filter { raw -> NostrEvent.parse(raw)?.kind?.let { it in wanted } == true }
            }
        }
        return all
    }
}

class RelayDiscoveryTest {
    private class TestClock(var now: Long)

    private fun signEvent(priv: ByteArray, kind: Int, createdAt: Long, tags: List<List<String>>, content: String = ""): NostrEvent {
        val pub = Hex.encode(Crypto.pubkeyXOnly(priv))
        var event = NostrEvent(kind = kind, pubkey = pub, createdAt = createdAt, tags = tags, content = content)
        val id = event.computeId()
        val sig = Hex.encode(Crypto.schnorrSign(Hex.decode(id)!!, priv))
        event = event.copy(id = id, sig = sig)
        return event
    }

    private fun monitorEvent(
        d: String,
        priv: ByteArray,
        createdAt: Long,
        nips: List<String> = listOf("1", "59"),
        restrictions: List<String> = listOf("!auth", "!payment"),
        network: String = "clearnet",
        rtt: String? = "42",
    ): NostrEvent {
        val tags = ArrayList<List<String>>()
        tags.add(listOf("d", d))
        tags.add(listOf("n", network))
        for (nip in nips) tags.add(listOf("N", nip))
        for (r in restrictions) tags.add(listOf("R", r))
        if (rtt != null) tags.add(listOf("rtt-open", rtt))
        return signEvent(priv, 30166, createdAt, tags)
    }

    @Test fun nip65RoundTripSignsAndParsesRoles() {
        val priv = SyncEngine.newIdentity()
        val pub = Hex.encode(Crypto.pubkeyXOnly(priv))
        val entries = listOf(
            RelayEntry("wss://both.example", read = true, write = true),
            RelayEntry("wss://read.example", read = true, write = false),
            RelayEntry("wss://write.example", read = false, write = true),
        )
        val ev = Nip65RelayList.makeSignedEvent(entries, priv, pub, 1_766_700_000L)
        assertEquals(10002, ev.kind)
        assertEquals(pub, ev.pubkey)
        assertEquals(
            listOf(
                listOf("r", "wss://both.example"),
                listOf("r", "wss://read.example", "read"),
                listOf("r", "wss://write.example", "write"),
            ),
            ev.tags,
        )
        assertTrue(ev.verify())
        assertEquals(entries, Nip65RelayList.parseEntries(ev))
        val tampered = ev.copy(tags = listOf(listOf("r", "wss://evil.example")))
        assertFalse(tampered.verify())
        assertNull(Nip65RelayList.parseEntries(tampered))
    }

    @Test fun relayTextRolesParsingPersistenceAndErrors() {
        val store = TestStore()
        val engine = SyncEngine(store, SyncEngine.newIdentity())
        assertEquals(RelayDirectory.entries(SyncSettings.defaultRelays), engine.relayEntries)
        engine.setRelayText("wss://r1.example read\nwss://r2.example write\nwss://r1.example read")
        assertEquals(
            listOf(RelayEntry("wss://r1.example", read = true, write = false), RelayEntry("wss://r2.example", read = false, write = true)),
            engine.relayEntries,
        )
        assertEquals("wss://r1.example read\nwss://r2.example write", engine.relayText)
        assertEquals(listOf("wss://r1.example", "wss://r2.example"), engine.relayURLs)
        assertEquals(Json.stringArray(listOf("wss://r1.example", "wss://r2.example")), store.getSetting("relays"))
        assertEquals(Json.stringArray(listOf("wss://r1.example read", "wss://r2.example write")), store.getSetting(SyncEngine.relayEntriesSettingKey))
        // Reopen restores roles from relay_entries.
        val reopened = SyncEngine(store, engine.identityPriv)
        assertEquals(engine.relayEntries, reopened.relayEntries)
        assertEquals(engine.relayText, reopened.relayText)
        // Validation: bad URL, bad role, read-only list rejected without modifying state.
        for (bad in listOf("not-a-url", "wss://r1.example sideways", "wss://r1.example read")) {
            var threw = false
            try { engine.setRelayText(bad) } catch (e: Exception) { threw = true }
            assertTrue(threw)
        }
        assertEquals(reopened.relayEntries, engine.relayEntries)
        // Legacy relays without roles load as both roles.
        store.setSetting("relays", Json.stringArray(listOf("wss://legacy.example")))
        store.setSetting(SyncEngine.relayEntriesSettingKey, Json.stringArray(listOf("wss://legacy.example read")))
        val legacy = SyncEngine(store, engine.identityPriv)
        assertEquals(listOf(RelayEntry("wss://legacy.example", read = true, write = true)), legacy.relayEntries)
    }

    @Test fun nip66SelectCandidatesRequiresMultipleFreshMonitorsAndNoRestrictions() {
        val m1 = SyncEngine.newIdentity()
        val m2 = SyncEngine.newIdentity()
        val now = 1_766_700_000L
        val good1 = monitorEvent("wss://good-candidate.example/", m1, now - 60, rtt = "80")
        val good2 = monitorEvent("wss://good-candidate.example", m2, now - 120, rtt = "40")
        val single = monitorEvent("wss://single.example", m1, now - 60)
        val restricted = monitorEvent("wss://restricted.example", m1, now - 60, restrictions = listOf("auth"))
        val restricted2 = monitorEvent("wss://restricted.example", m2, now - 60, restrictions = listOf("!auth"))
        val no59 = monitorEvent("wss://no59.example", m1, now - 60, nips = listOf("1"))
        val no59b = monitorEvent("wss://no59.example", m2, now - 60, nips = listOf("1"))
        val stale1 = monitorEvent("wss://stale.example", m1, now - 8 * 86400)
        val stale2 = monitorEvent("wss://stale.example", m2, now - 8 * 86400)
        val tor1 = monitorEvent("wss://tor.example", m1, now - 60, network = "tor")
        val tor2 = monitorEvent("wss://tor.example", m2, now - 60, network = "tor")
        val existing1 = monitorEvent("wss://existing.example", m1, now - 60)
        val existing2 = monitorEvent("wss://existing.example", m2, now - 60)
        val events = listOf(good1, good2, single, restricted, restricted2, no59, no59b, stale1, stale2, tor1, tor2, existing1, existing2)
        val candidates = Nip66RelayDiscovery.selectCandidates(events, setOf("wss://existing.example"), now)
        assertEquals(listOf("wss://good-candidate.example"), candidates.map { it.url })
        assertEquals(2, candidates.first().monitorCount)
        assertEquals(40L, candidates.first().rttOpenMs)
        // Tampered monitor event is ignored.
        val bad = good1.copy(content = "tampered")
        assertTrue(Nip66RelayDiscovery.selectCandidates(listOf(bad, good2), emptySet(), now).isEmpty())
        // Private/local relay URLs are never candidates.
        assertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://127.0.0.1:7777"))
        assertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://localhost:7777"))
        assertFalse(Nip66RelayDiscovery.isPublicClearnetRelayURL("ws://relay.example"))
        assertTrue(Nip66RelayDiscovery.isPublicClearnetRelayURL("wss://relay.example"))
    }

    @Test fun syncUsesWriteRelaysForPublishingAndAllRelaysForFetching() = runBlocking {
        val engine = SyncEngine(TestStore(), SyncEngine.newIdentity())
        engine.setRelayEntries(listOf(
            RelayEntry("wss://read.example", read = true, write = false),
            RelayEntry("wss://write.example", read = false, write = true),
            RelayEntry("wss://both.example", read = true, write = true),
        ))
        engine.createNote("Roles", "body", emptyList())
        val net = RelayDiscoveryTransport()
        val summary = engine.sync(net)
        assertEquals(2, summary.published) // note wrap + own mc3 client-state record
        assertEquals(0, net.published("wss://read.example", 1059).size)
        assertEquals(2, net.published("wss://write.example", 1059).size)
        assertEquals(2, net.published("wss://both.example", 1059).size)
        assertEquals(0, net.published("wss://read.example", 10002).size)
        assertEquals(1, net.published("wss://write.example", 10002).size)
        assertEquals(1, net.published("wss://both.example", 10002).size)
        val listJson = net.published("wss://write.example", 10002)[0]
        val list = NostrEvent.parse(listJson)!!
        assertTrue(list.verify())
        assertEquals(
            listOf(
                listOf("r", "wss://read.example", "read"),
                listOf("r", "wss://write.example", "write"),
                listOf("r", "wss://both.example"),
            ),
            list.tags,
        )
        for (relay in listOf("wss://read.example", "wss://write.example", "wss://both.example")) {
            assertTrue(net.fetchCalls().any { it.first == relay && it.second.contains("1059") })
        }
        val roles = engine.relayEntries.associate { it.url to it.rolesLabel }
        assertEquals("inbox", roles["wss://read.example"])
        assertEquals("outbox", roles["wss://write.example"])
        assertEquals("inbox+outbox", roles["wss://both.example"])
    }

    @Test fun nip65PublishesInitialListAndAdoptsNewerRemoteList() = runBlocking {
        val store = TestStore()
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val engine = SyncEngine(store, identity) { clock.now }
        val relays = listOf("wss://r1.example", "wss://r2.example")
        engine.setRelays(relays)
        assertTrue(engine.relayListDirty)
        val net = RelayDiscoveryTransport()
        val first = engine.sync(net)
        assertNull(first.replacedRelays)
        assertFalse(engine.relayListDirty)
        val published = net.published("wss://r1.example", 10002)
        assertEquals(1, published.size)
        val localEvent = NostrEvent.parse(published[0])!!
        assertTrue(localEvent.verify())
        assertEquals(engine.identityPubHex, localEvent.pubkey)
        assertEquals(listOf(listOf("r", "wss://r1.example"), listOf("r", "wss://r2.example")), localEvent.tags)
        assertEquals(relays, Nip65RelayList.parseEntries(localEvent)?.map { it.url })

        // A newer remote kind-10002 from another device sharing the identity is adopted.
        val remoteCreated = localEvent.createdAt + 100
        val remote = Nip65RelayList.makeSignedEvent(
            listOf(
                RelayEntry("wss://remote-read.example", read = true, write = false),
                RelayEntry("wss://remote-write.example", read = false, write = true),
            ),
            identity,
            engine.identityPubHex,
            remoteCreated,
        )
        net.seed(listOf(remote), relays)
        val adopted = engine.sync(net)
        assertEquals(0, adopted.published)
        assertEquals(listOf("wss://remote-read.example", "wss://remote-write.example"), engine.relayURLs)
        assertEquals("wss://remote-read.example read\nwss://remote-write.example write", engine.relayText)
        assertFalse(engine.relayListDirty)
        assertEquals(1, net.published("wss://r1.example", 10002).size)
        val reopened = SyncEngine(store, identity) { clock.now }
        assertEquals(engine.relayEntries, reopened.relayEntries)

        // A local change newer than the remote list wins and publishes a newer kind-10002.
        clock.now += 500_000
        engine.setRelayEntries(listOf(
            RelayEntry("wss://local-read.example", read = true, write = false),
            RelayEntry("wss://local-write.example", read = false, write = true),
        ))
        val localNet = RelayDiscoveryTransport()
        val localSummary = engine.sync(localNet)
        assertEquals(0, localSummary.published)
        assertEquals(listOf("wss://local-read.example", "wss://local-write.example"), engine.relayURLs)
        val localPublished = localNet.published("wss://local-write.example", 10002)
        assertEquals(1, localPublished.size)
        val newerEvent = NostrEvent.parse(localPublished[0])!!
        assertTrue(newerEvent.verify())
        assertEquals(
            listOf(listOf("r", "wss://local-read.example", "read"), listOf("r", "wss://local-write.example", "write")),
            newerEvent.tags,
        )
        assertTrue(newerEvent.createdAt > remoteCreated)
        assertFalse(engine.relayListDirty)
    }

    @Test fun nip65ThinRemoteListMergesLocalsAndRepublishes() = runBlocking {
        val store = TestStore()
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val engine = SyncEngine(store, identity) { clock.now }
        val local = listOf(
            RelayEntry("wss://local1.example"),
            RelayEntry("wss://local2.example"),
            RelayEntry("wss://local3.example"),
            RelayEntry("wss://local4.example"),
        )
        engine.setRelayEntries(local)
        val net = RelayDiscoveryTransport()
        engine.sync(net)
        val firstEvent = NostrEvent.parse(net.published("wss://local1.example", 10002).first())!!
        val thin = Nip65RelayList.makeSignedEvent(
            listOf(RelayEntry("wss://remote.example")),
            identity,
            engine.identityPubHex,
            firstEvent.createdAt + 100,
        )
        net.seed(listOf(thin), local.map { it.url })
        engine.sync(net)
        val expected = listOf("wss://remote.example", "wss://local1.example", "wss://local2.example", "wss://local3.example", "wss://local4.example")
        assertEquals(expected, engine.relayURLs)
        assertFalse(engine.relayListDirty)
        val merged = net.published("wss://remote.example", 10002)
            .mapNotNull { NostrEvent.parse(it) }
            .maxByOrNull { it.createdAt }!!
        assertEquals(expected.map { listOf("r", it) }, merged.tags)
        assertEquals(thin.createdAt + 1, merged.createdAt)
    }

    @Test fun remoteTamperedRelayListIsIgnored() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val engine = SyncEngine(TestStore(), identity) { 1_766_700_000_000L }
        val relays = listOf("wss://r1.example", "wss://r2.example")
        engine.setRelays(relays)
        val net = RelayDiscoveryTransport()
        engine.sync(net)
        val remote = Nip65RelayList.makeSignedEvent(
            listOf(RelayEntry("wss://evil.example")),
            identity,
            engine.identityPubHex,
            1_766_700_100L,
        )
        val tampered = remote.copy(tags = listOf(listOf("r", "wss://evil.example", "write")))
        net.seed(listOf(tampered), relays)
        engine.sync(net)
        assertEquals(relays, engine.relayURLs)
    }

    @Test fun transientFailuresAndNetworkOutageDoNotReplaceRelays() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val config = RelayDiscoveryConfig(failureThreshold = 3, minFailureSpanMs = 60 * 60 * 1000L, discoveryCooldownMs = 60 * 60 * 1000L)
        val engine = SyncEngine(TestStore(), identity, config) { clock.now }
        val relays = listOf("wss://good1.example", "wss://good2.example", "wss://bad.example")
        engine.setRelays(relays)
        val net = RelayDiscoveryTransport()
        // Single failure: not replaced and not yet discovery-eligible.
        net.failing = setOf("wss://bad.example")
        engine.sync(net)
        assertEquals(1, engine.relayHealthFor("wss://bad.example")?.consecutiveFailures)
        assertEquals(relays, engine.relayURLs)
        // Success resets the streak.
        net.failing = emptySet()
        engine.sync(net)
        assertEquals(0, engine.relayHealthFor("wss://bad.example")?.consecutiveFailures)
        assertEquals(relays, engine.relayURLs)

        // Network-wide outage (all relays fail) never counts as relay-specific failure.
        net.failing = relays.toSet()
        repeat(4) {
            clock.now += 20 * 60 * 1000L
            engine.sync(net)
        }
        assertEquals(0, engine.relayHealthFor("wss://bad.example")?.consecutiveFailures)
        assertEquals(relays, engine.relayURLs)

        // Partial outage: only 2 of 4 relays unreachable (< required healthy quorum) does not count.
        clock.now += 60 * 60 * 1000L
        engine.setRelays(listOf("wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"))
        val partial = RelayDiscoveryTransport()
        partial.failing = setOf("wss://c.example", "wss://d.example")
        repeat(4) {
            clock.now += 20 * 60 * 1000L
            engine.sync(partial)
        }
        assertEquals(0, engine.relayHealthFor("wss://c.example")?.consecutiveFailures)
        assertEquals(0, engine.relayHealthFor("wss://d.example")?.consecutiveFailures)
        assertEquals(listOf("wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"), engine.relayURLs)
    }

    @Test fun replacementRequiresRepeatedFailuresAcrossTimeAndHealthyPeers() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val config = RelayDiscoveryConfig(failureThreshold = 3, minFailureSpanMs = 60 * 60 * 1000L, discoveryCooldownMs = 60 * 60 * 1000L)
        val engine = SyncEngine(TestStore(), identity, config) { clock.now }
        engine.setRelayEntries(listOf(
            RelayEntry("wss://good1.example"),
            RelayEntry("wss://good2.example"),
            RelayEntry("wss://old.example", read = true, write = false),
        ))
        val net = RelayDiscoveryTransport()
        net.failing = setOf("wss://old.example")
        val m1 = SyncEngine.newIdentity()
        val m2 = SyncEngine.newIdentity()
        val nowSec = clock.now / 1000
        net.seed(listOf(
            monitorEvent("wss://candidate.example/", m1, nowSec - 30, rtt = "25"),
            monitorEvent("wss://candidate.example", m2, nowSec - 40, rtt = "35"),
        ), listOf("wss://good1.example", "wss://good2.example"))
        // Two failures: below threshold, no discovery.
        engine.sync(net)
        clock.now += 10 * 60 * 1000L
        engine.sync(net)
        assertEquals(2, engine.relayHealthFor("wss://old.example")?.consecutiveFailures)
        assertEquals(listOf("wss://good1.example", "wss://good2.example", "wss://old.example"), engine.relayURLs)
        // Third failure but span only 20 minutes (< 1 hour): still not replaced.
        clock.now += 10 * 60 * 1000L
        engine.sync(net)
        assertEquals(3, engine.relayHealthFor("wss://old.example")?.consecutiveFailures)
        assertEquals(listOf("wss://good1.example", "wss://good2.example", "wss://old.example"), engine.relayURLs)
        assertFalse(net.fetchCalls().any { it.second.contains("30166") })

        // After the failure span has elapsed, discovery runs, live-probes the candidate and replaces
        // the old relay while preserving its read-only role.
        clock.now += 50 * 60 * 1000L
        val summary = engine.sync(net)
        assertEquals(listOf(RelayReplacement("wss://old.example", "wss://candidate.example")), summary.replacedRelays)
        assertEquals(
            listOf(
                RelayEntry("wss://good1.example"),
                RelayEntry("wss://good2.example"),
                RelayEntry("wss://candidate.example", read = true, write = false),
            ),
            engine.relayEntries,
        )
        assertNull(engine.relayHealthFor("wss://old.example"))
        assertNotNull(engine.relayHealthFor("wss://candidate.example"))
        assertTrue(net.fetchCalls().any { it.second.contains("30166") })
        assertTrue(net.fetchCalls().any { it.first == "wss://candidate.example" && it.second.contains("\"limit\":1") })
        // NIP-65 list is republished with the replacement and marked clean.
        assertFalse(engine.relayListDirty)
        val publishedList = net.published("wss://good1.example", 10002)
        val latest = NostrEvent.parse(publishedList.last())!!
        assertTrue(latest.tags.contains(listOf("r", "wss://candidate.example", "read")))
        assertFalse(latest.tags.any { it.size >= 2 && it[1] == "wss://old.example" })
    }

    @Test fun liveProbeOfOldRelayPreventsRemovalAndResetsHealth() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val config = RelayDiscoveryConfig(failureThreshold = 3, minFailureSpanMs = 0, discoveryCooldownMs = 0)
        val engine = SyncEngine(TestStore(), identity, config) { clock.now }
        val relays = listOf("wss://good1.example", "wss://good2.example", "wss://old.example")
        engine.setRelays(relays)
        val net = RelayDiscoveryTransport()
        net.failing = setOf("wss://old.example")
        repeat(3) {
            clock.now += 60_000L
            engine.sync(net)
        }
        assertEquals(3, engine.relayHealthFor("wss://old.example")?.consecutiveFailures)
        // Next sync's live probe succeeds (the sync fetch itself still failed) -> relay kept, health reset.
        net.fetchOverride = { relay, filter ->
            if (relay == "wss://old.example" && filter.contains("\"limit\":1")) emptyList() else null
        }
        val monitorCallsBefore = net.fetchCalls().count { it.second.contains("30166") }
        val summary = engine.sync(net)
        assertNull(summary.replacedRelays)
        assertEquals(relays, engine.relayURLs)
        assertEquals(0, engine.relayHealthFor("wss://old.example")?.consecutiveFailures)
        assertEquals(monitorCallsBefore, net.fetchCalls().count { it.second.contains("30166") })
    }

    @Test fun discoveryCooldownAndNoCandidateKeepsOldRelay() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val config = RelayDiscoveryConfig(failureThreshold = 2, minFailureSpanMs = 0, discoveryCooldownMs = 60 * 60 * 1000L)
        val engine = SyncEngine(TestStore(), identity, config) { clock.now }
        val relays = listOf("wss://good1.example", "wss://good2.example", "wss://old.example")
        engine.setRelays(relays)
        val net = RelayDiscoveryTransport()
        net.failing = setOf("wss://old.example")
        clock.now += 60_000L
        engine.sync(net)
        clock.now += 60_000L
        val firstAttempt = engine.sync(net)
        assertNull(firstAttempt.replacedRelays)
        assertEquals(relays, engine.relayURLs)
        val monitorCallsAfterFirst = net.fetchCalls().count { it.second.contains("30166") }
        assertTrue(monitorCallsAfterFirst > 0)

        // Seed a valid candidate now, but sync inside the cooldown must not query monitors or replace.
        val m1 = SyncEngine.newIdentity()
        val m2 = SyncEngine.newIdentity()
        val nowSec = clock.now / 1000
        net.seed(listOf(
            monitorEvent("wss://candidate.example", m1, nowSec),
            monitorEvent("wss://candidate.example", m2, nowSec),
        ), listOf("wss://good1.example"))
        clock.now += 10 * 60 * 1000L
        engine.sync(net)
        assertEquals(monitorCallsAfterFirst, net.fetchCalls().count { it.second.contains("30166") })
        assertEquals(relays, engine.relayURLs)

        // After the cooldown expires the same candidate is discovered and adopted.
        clock.now += 60 * 60 * 1000L
        val replaced = engine.sync(net)
        assertEquals(listOf(RelayReplacement("wss://old.example", "wss://candidate.example")), replaced.replacedRelays)
        assertEquals(listOf("wss://good1.example", "wss://good2.example", "wss://candidate.example"), engine.relayURLs)
    }

    @Test fun discoveryRejectsSingleMonitorRestrictedAndUnreachableCandidates() = runBlocking {
        val identity = SyncEngine.newIdentity()
        val clock = TestClock(1_766_700_000_000L)
        val config = RelayDiscoveryConfig(failureThreshold = 2, minFailureSpanMs = 0, discoveryCooldownMs = 0, minMonitorAgreement = 2)
        val engine = SyncEngine(TestStore(), identity, config) { clock.now }
        val relays = listOf("wss://good1.example", "wss://good2.example", "wss://old.example")
        engine.setRelays(relays)
        val net = RelayDiscoveryTransport()
        net.failing = setOf("wss://old.example", "wss://dead-candidate.example")
        val m1 = SyncEngine.newIdentity()
        val m2 = SyncEngine.newIdentity()
        val nowSec = clock.now / 1000
        net.seed(listOf(
            monitorEvent("wss://single.example", m1, nowSec),
            monitorEvent("wss://restricted.example", m1, nowSec, restrictions = listOf("auth")),
            monitorEvent("wss://restricted.example", m2, nowSec, restrictions = listOf("!auth")),
            monitorEvent("wss://dead-candidate.example", m1, nowSec),
            monitorEvent("wss://dead-candidate.example", m2, nowSec),
            monitorEvent("wss://live-candidate.example", m1, nowSec, rtt = "100"),
            monitorEvent("wss://live-candidate.example", m2, nowSec, rtt = "90"),
        ), listOf("wss://good1.example", "wss://good2.example"))
        clock.now += 60_000L
        engine.sync(net)
        clock.now += 60_000L
        val summary = engine.sync(net)
        assertEquals(listOf(RelayReplacement("wss://old.example", "wss://live-candidate.example")), summary.replacedRelays)
        assertEquals(listOf("wss://good1.example", "wss://good2.example", "wss://live-candidate.example"), engine.relayURLs)
    }

    @Test fun summaryJsonRoundTripsReplacementRecords() {
        val summary = SyncSummary(
            startedAt = 1,
            finishedAt = 2,
            published = 0,
            pendingRemaining = 0,
            fetchedEvents = 0,
            appliedOps = 0,
            resurrectedTitles = emptyList(),
            duplicates = 0,
            invalid = 0,
            relays = listOf(RelayStatus(relay = "wss://old.example", fetchError = "timeout")),
            replacedRelays = listOf(RelayReplacement("wss://old.example", "wss://new.example")),
        )
        val json = SyncStatusJson.toJson(summary)
        assertEquals(summary, SyncStatusJson.parseSyncSummary(json))
        val legacy = "{\"startedAt\":1,\"finishedAt\":2,\"published\":0,\"pendingRemaining\":0,\"fetchedEvents\":0,\"appliedOps\":0,\"resurrectedTitles\":[],\"duplicates\":0,\"invalid\":0,\"relays\":[]}"
        assertNull(SyncStatusJson.parseSyncSummary(legacy)?.replacedRelays)
    }
}
