package city.markdown

import android.content.Context
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.core.RelayClient
import city.markdown.core.RelayTransport
import city.markdown.core.SyncEngine
import city.markdown.ui.AppViewModel
import city.markdown.ui.DisplayPrefs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Local-relay E2E for the issue plan: auto-sync on close publishes the queued wrap, and an edit
 * saved while sync is in progress stays queued and publishes on the next sync. The relay capture
 * is verified ciphertext-only/host-side by scripts/e2e-issue-plan-local-relay.sh.
 */
@RunWith(AndroidJUnit4::class)
class IssuePlanLocalRelayTest {
    @get:Rule
    val composeRule = createComposeRule()

    private val relayUrl = "ws://10.0.2.2:7777" // emulator loopback to host relay

    private class GatedTransport(private val delegate: RelayTransport) : RelayTransport {
        @Volatile private var block = false
        @Volatile private var entered = CountDownLatch(1)
        @Volatile private var gate = CountDownLatch(1)

        fun blockNextPublish() {
            entered = CountDownLatch(1)
            gate = CountDownLatch(1)
            block = true
        }

        fun awaitPublishEntered(): Boolean = entered.await(10, TimeUnit.SECONDS)

        fun release() {
            block = false
            gate.countDown()
        }

        override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
            if (block) {
                entered.countDown()
                gate.await(15, TimeUnit.SECONDS)
            }
            return delegate.publish(eventJson, relayUrl, timeoutMs)
        }

        override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> =
            delegate.fetch(filterJson, relayUrl, timeoutMs)
    }

    private fun relayReachable(): Boolean = try {
        Socket().use { it.connect(InetSocketAddress("10.0.2.2", 7777), 1200); true }
    } catch (e: Exception) {
        false
    }

    private fun waitUntil(timeoutMs: Long = 25_000, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return
            Thread.sleep(100)
        }
        assertTrue("condition not met within ${timeoutMs}ms", condition())
    }

    @Test
    fun autoSyncOnCloseAndEditDuringSyncPublishOverLocalRelay() {
        assumeTrue("local relay not reachable at ws://10.0.2.2:7777", relayReachable())
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-local-relay-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = AndroidSQLiteStore(ctx, dbName)
        val identity = SyncEngine.loadOrCreateIdentity(store)
        val now = System.currentTimeMillis()
        val engine = SyncEngine(store, identity) { now }
        engine.setRelays(listOf(relayUrl))
        val transport = GatedTransport(RelayClient())
        val vmStore = ViewModelStore()
        val factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T =
                AppViewModel(store, DisplayPrefs(ctx), AppUpdater(ctx), false, null, transport) as T
        }
        val vm = ViewModelProvider(vmStore, factory)[AppViewModel::class.java]
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        composeRule.runOnIdle { vm.refresh() }

        // 1) Save a new note, close it: auto-sync publishes the pending wrap to the local relay.
        composeRule.runOnIdle {
            vm.newNote()
            vm.draftBody = "# Local E2E Note\n\nCANARY_LOCAL_AUTO_SYNC body"
            assertTrue(vm.saveDraft())
            assertTrue(store.outboxPendingCount() > 0)
            vm.requestBackToList()
        }
        waitUntil { !vm.syncing && store.outboxPendingCount() == 0 && vm.statusMessage.contains("Synced:") }
        composeRule.runOnIdle {
            assertTrue("auto-sync should complete with a synced summary: " + vm.statusMessage, vm.statusMessage.contains("Synced:"))
            assertEquals(0, store.outboxPendingCount())
        }
        val noteId = composeRule.runOnIdle { vm.notes.first { it.title.contains("Local E2E") }.id }

        // 2) Start a sync with a pending edit, then save another edit while the sync is publishing.
        composeRule.runOnIdle {
            vm.openNote(noteId)
            vm.draftBody += "\n\nPRE_SYNC_MARKER"
            assertTrue(vm.saveDraft())
        }
        transport.blockNextPublish()
        composeRule.runOnIdle { vm.syncNow(scope) }
        assertTrue("sync should reach publish on the local relay transport", transport.awaitPublishEntered())
        composeRule.runOnIdle {
            vm.draftBody += "\n\nDURING_SYNC_MARKER"
            assertTrue(vm.saveDraft())
            assertTrue("status should report sync in progress: " + vm.statusMessage, vm.statusMessage.contains("sync in progress"))
        }
        transport.release()
        waitUntil { !vm.syncing }
        composeRule.runOnIdle {
            assertTrue("completion should report the edit saved during sync: " + vm.statusMessage,
                vm.statusMessage.contains("saved during sync queued for next sync"))
            assertEquals(1, store.outboxPendingCount())
            assertTrue(store.getNote(noteId)!!.body.contains("DURING_SYNC_MARKER"))
        }

        // 3) The next sync publishes the remaining wrap.
        composeRule.runOnIdle { vm.syncNow(scope) }
        waitUntil { !vm.syncing && store.outboxPendingCount() == 0 }
        composeRule.runOnIdle {
            assertTrue(vm.statusMessage.contains("Synced:"))
            assertEquals(0, store.outboxPendingCount())
        }
        scope.cancel()
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }
}
