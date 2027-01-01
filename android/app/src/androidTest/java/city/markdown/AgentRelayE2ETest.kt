package city.markdown

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.ClientState
import city.markdown.core.ClientStateRules
import city.markdown.core.NoteDiffBuilder
import city.markdown.core.NoteHistory
import city.markdown.core.RelayClient
import city.markdown.core.SyncEngine
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Writer-driven local-relay E2E (Agent Tooling Spec §16.4). The host-side prep script
 * (scripts/e2e-agent-tooling-local-relay.sh) runs the Swift Writer CLI to create/update/
 * delete/resurrect notes for the mcode and claude-code agents on the host identity, then
 * syncs the resulting wraps to relay/relay.js on ws://127.0.0.1:7777. This test imports the
 * same identity on Android (emulator reaches host loopback via 10.0.2.2), syncs the app
 * outbox, and verifies projections, labels, diffs, deleted-note reachability, and gate.
 */
@RunWith(AndroidJUnit4::class)
class AgentRelayE2ETest {
    companion object {
        const val ALICE_NSEC = "nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0"
        const val RELAY_URL = "ws://10.0.2.2:7777"
    }

    private fun relayReachable(): Boolean = try {
        Socket().use { it.connect(InetSocketAddress("10.0.2.2", 7777), 2000); true }
    } catch (e: Exception) {
        false
    }

    private fun newAliceEngine(store: AndroidSQLiteStore): SyncEngine {
        val engine = SyncEngine(store, SyncEngine.loadOrCreateIdentity(store))
        engine.importIdentity(ALICE_NSEC)
        engine.setRelays(listOf(RELAY_URL))
        return engine
    }

    @Test
    fun writerAgentOperationsConvergeWithAttributionDeletedHistoryAndOpenGate(): Unit = runBlocking {
        assertTrue(
            "local relay not reachable at 10.0.2.2:7777 (run scripts/e2e-agent-tooling-local-relay.sh)",
            relayReachable(),
        )
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-relay-e2e-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = AndroidSQLiteStore(ctx, dbName)
        val engine = newAliceEngine(store)
        val summary = engine.sync(RelayClient())
        assertTrue("relay fetch failed: ${summary.relays}", summary.relays.isNotEmpty() && summary.relays.all { it.fetchOk })
        assertEquals("pending outbox after sync: ${summary.pendingRemaining}", 0, summary.pendingRemaining)
        assertTrue("expected fetched agent wraps, got ${summary.fetchedEvents}", summary.fetchedEvents > 0)

        // Agent-created/updated live note.
        val live = engine.listNotes().firstOrNull { it.title == "Agent Relay Note" }
            ?: error("Agent Relay Note missing; live titles: ${engine.listNotes().map { it.title }}")
        assertEquals("# Agent Relay Note\n\nline two", live.body)
        assertEquals(listOf("agent", "relay", "edited"), live.tags)
        assertTrue("Agent Revived Note should be live after Writer resurrect", engine.listNotes().any { it.title == "Agent Revived Note" })
        assertFalse("Agent Gone Note should not appear in live notes", engine.listNotes().any { it.title == "Agent Gone Note" })

        val records = store.listClientStates()
        val liveEntries = NoteHistory.entries(store.allOps(live.id), live.winOpId)
        assertEquals(listOf("edited", "created"), liveEntries.map { it.action })
        assertEquals(listOf(true, false), liveEntries.map { it.isCurrent })
        assertEquals(listOf(false, true), liveEntries.map { it.superseded })
        val liveActors = liveEntries.map { ClientStateRules.resolveActor(it.device, engine.deviceId, records) }
        assertEquals("claude-code (agent)", liveActors[0].deviceLabel)
        assertEquals("mcode (agent)", liveActors[1].deviceLabel)
        assertEquals("agent", liveActors[0].deviceType)
        assertEquals("agent", liveActors[1].deviceType)
        assertTrue(liveEntries.all { it.timestamp > 0 })
        val previous = NoteHistory.previousEntry(liveEntries, liveEntries[0].opId)!!
        val diff = NoteDiffBuilder.diff(
            previous.title, previous.body, previous.tags,
            liveEntries[0].title, liveEntries[0].body, liveEntries[0].tags,
        )
        assertEquals(1, diff.body.addedLines)
        assertEquals(1, diff.body.removedLines)
        assertTrue(diff.body.unified.contains("-line one"))
        assertTrue(diff.body.unified.contains("+line two"))
        assertTrue(diff.titleBefore == "Agent Relay Note" && diff.titleAfter == "Agent Relay Note")
        assertEquals(listOf("agent", "relay"), diff.tagsBefore)
        assertEquals(listOf("agent", "relay", "edited"), diff.tagsAfter)

        // Writer delete → resurrect history.
        val revived = engine.listNotes().first { it.title == "Agent Revived Note" }
        assertEquals("# Agent Revived Note\n\nrevived body", revived.body)
        val revivedEntries = NoteHistory.entries(store.allOps(revived.id), revived.winOpId)
        assertEquals(listOf("edited", "deleted", "created"), revivedEntries.map { it.action })
        assertEquals(listOf(true, false, false), revivedEntries.map { it.isCurrent })
        val revivedActors = revivedEntries.map { ClientStateRules.resolveActor(it.device, engine.deviceId, records).deviceLabel }
        assertEquals(listOf("claude-code (agent)", "mcode (agent)", "mcode (agent)"), revivedActors)

        // Deleted note remains reachable with delete/put history and agent attribution.
        val deleted = store.listDeletedNotes().firstOrNull {
            NoteHistory.deletedSummary(it, store.allOps(it.id)).title == "Agent Gone Note"
        } ?: error("Agent Gone Note missing from deleted notes")
        val deletedSummary = NoteHistory.deletedSummary(deleted, store.allOps(deleted.id))
        assertEquals("# Agent Gone Note\n\ngone body", deletedSummary.body)
        val deletedEntries = NoteHistory.entries(store.allOps(deleted.id), deleted.winOpId)
        assertEquals(listOf("deleted", "created"), deletedEntries.map { it.action })
        assertEquals(listOf(true, false), deletedEntries.map { it.isCurrent })
        val deletedActors = deletedEntries.map { ClientStateRules.resolveActor(it.device, engine.deviceId, records).deviceLabel }
        assertEquals(listOf("claude-code (agent)", "mcode (agent)"), deletedActors)

        // Agent roster present and gate remains open for summary sharing.
        val gate = engine.evaluateGate("mc2")
        assertTrue("gate blocked: ${gate.blockers}", gate.allowed)
        assertTrue(gate.freshSync)
        assertTrue(gate.blockers.isEmpty())
        assertEquals(
            setOf("mcode (agent)", "claude-code (agent)"),
            gate.devices.filter { it.isAgent }.map { it.label }.toSet(),
        )
        assertTrue(store.listClientStates().any { ClientState.isAgent(it.capabilities) && ClientState.agentName(it.capabilities) == "mcode" })
        assertEquals(0, store.outboxPendingCount())

        // App sync publishes its own outbox; a second app peer converges on the same projections.
        val local = engine.createNote("Android Relay Note", "created on Android", listOf("android"))
        val publishSummary = engine.sync(RelayClient())
        assertTrue(publishSummary.published >= 1)
        assertEquals(0, publishSummary.pendingRemaining)
        val peerDbName = "agent-relay-peer-${System.nanoTime()}.sqlite"
        val peerStore = AndroidSQLiteStore(ctx, peerDbName)
        val peerEngine = newAliceEngine(peerStore)
        val peerSummary = peerEngine.sync(RelayClient())
        assertTrue(peerSummary.relays.isNotEmpty() && peerSummary.relays.all { it.fetchOk })
        assertEquals("Android Relay Note", peerStore.getNote(local.id)?.title)
        val peerLive = peerStore.getNote(live.id)
        assertEquals(live.body, peerLive?.body)
        assertEquals(live.winOpId, peerLive?.winOpId)
        assertEquals(deleted.winOpId, peerStore.getNote(deleted.id)?.winOpId)
        assertTrue(peerStore.getNote(deleted.id)!!.deleted)
        assertEquals(revived.winOpId, peerStore.getNote(revived.id)?.winOpId)
        // Agent roster survives peer convergence (gate may reflect the host peer not yet re-synced).
        assertTrue(peerEngine.evaluateGate("mc2").devices.any { it.isAgent })

        peerStore.close()
        ctx.deleteDatabase(peerDbName)
        store.close()
        ctx.deleteDatabase(dbName)
    }
}
