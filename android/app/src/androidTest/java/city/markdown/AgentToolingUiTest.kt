package city.markdown

import android.content.Context
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.core.ClientBuildInfo
import city.markdown.core.ClientFrontier
import city.markdown.core.ClientState
import city.markdown.core.NostrEvent
import city.markdown.core.Operation
import city.markdown.core.RelayTransport
import city.markdown.core.SyncEngine
import city.markdown.ui.AppRoot
import city.markdown.ui.AppViewModel
import city.markdown.ui.DisplayPrefs
import city.markdown.ui.EinkHistoryScreen
import city.markdown.ui.EinkSettingsScreen
import city.markdown.ui.HistoryScreen
import city.markdown.ui.SettingsScreen
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Instrumented UI coverage for Agent Tooling Spec §12 (standard + e-ink) using a seeded DB. */
@RunWith(AndroidJUnit4::class)
class AgentToolingUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    private val agentA = "11111111-1111-4111-8111-111111111111"
    private val agentB = "22222222-2222-4222-8222-222222222222"
    private val noteId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val deletedId = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val baseTs = 1_766_700_000_000L

    private fun agentState(deviceId: String, name: String, now: Long): ClientState = ClientState(
        device = deviceId,
        platform = ClientState.PLATFORM_MACOS,
        build = ClientBuildInfo("1.0.0", 1, "0123456789abcdef0123456789abcdef01234567", "release"),
        capabilities = listOf("agent", "agent-name-$name", "agent-write-1", "client-state-1", "mc1", "mc2"),
        seq = 1,
        updatedAt = now,
        lastSyncedAt = now,
        frontier = ClientFrontier.EMPTY,
    )

    private fun seedStore(ctx: Context, dbName: String, withDeleted: Boolean = false): AndroidSQLiteStore {
        val store = AndroidSQLiteStore(ctx, dbName)
        val identity = SyncEngine.loadOrCreateIdentity(store)
        val now = System.currentTimeMillis()
        val engine = SyncEngine(store, identity) { now }
        engine.setRelays(listOf("wss://relay.example"))
        val events = ArrayList<String>()
        val transport = object : RelayTransport {
            override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
                val id = NostrEvent.parse(eventJson)?.id ?: "ui-ok"
                if (events.none { NostrEvent.parse(it)?.id == id }) events.add(eventJson)
                return id
            }
            override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> = events.toList()
        }
        runBlocking { engine.sync(transport) }
        assertTrue(store.applyClientState(agentState(agentA, "mcode", now), "ui-agent-a-state"))
        assertTrue(store.applyClientState(agentState(agentB, "claude-code", now), "ui-agent-b-state"))
        // Two agent-authored versions of a live note: mcode creates, claude-code edits.
        assertTrue(store.applyOperation(Operation(
            op = "put", id = noteId, title = "Agent Note", body = "# Agent Note\n\nline one",
            tags = listOf("agent"), createdAt = baseTs, updatedAt = baseTs, device = agentA,
            opId = "10000000000000000000000000000001",
        ), "ui-op-1"))
        assertTrue(store.applyOperation(Operation(
            op = "put", id = noteId, title = "Agent Note", body = "# Agent Note\n\nline two",
            tags = listOf("agent", "edited"), createdAt = baseTs, updatedAt = baseTs + 1000, device = agentB,
            opId = "20000000000000000000000000000002",
        ), "ui-op-2"))
        if (withDeleted) {
            assertTrue(store.applyOperation(Operation(
                op = "put", id = deletedId, title = "Gone Note", body = "# Gone Note\n\nlost body",
                tags = listOf("gone"), createdAt = baseTs, updatedAt = baseTs, device = agentA,
                opId = "30000000000000000000000000000003",
            ), "ui-op-3"))
            assertTrue(store.applyOperation(Operation(
                op = "delete", id = deletedId, deletedAt = baseTs + 2000, device = agentB,
                opId = "40000000000000000000000000000004",
            ), "ui-op-4"))
        }
        return store
    }

    private fun buildVm(ctx: Context, store: AndroidSQLiteStore): Pair<AppViewModel, ViewModelStore> {
        val vmStore = ViewModelStore()
        val factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T =
                AppViewModel(store, DisplayPrefs(ctx), AppUpdater(ctx)) as T
        }
        return ViewModelProvider(vmStore, factory)[AppViewModel::class.java] to vmStore
    }

    @Test
    fun standardHistoryShowsAgentAttributionDiffSupersededAndRestore() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-hist-std-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh(); vm.openHistory(noteId) }
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }
        val newer = "20000000000000000000000000000002"
        val older = "10000000000000000000000000000001"
        composeRule.onNodeWithTag("history-version-$newer").assertExists()
            .assertTextContains("Current", substring = true)
        composeRule.onNodeWithTag("history-version-$older").assertExists()
            .assertTextContains("Superseded", substring = true)
        composeRule.onNodeWithTag("history-actor-$newer", useUnmergedTree = true).assertTextContains("claude-code (agent)", substring = true)
        composeRule.onNodeWithTag("history-actor-$older", useUnmergedTree = true).assertTextContains("mcode (agent)", substring = true)
        // Newer row: preview and toggle unified diff against the preceding revision.
        composeRule.onNodeWithTag("history-version-$newer").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-preview-body").assertExists()
        composeRule.onNodeWithTag("history-diff-toggle").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("--- before", substring = true).assertExists()
        composeRule.onNodeWithText("+line two", substring = true).assertExists()
        composeRule.onNodeWithText("-line one", substring = true).assertExists()
        // Return to the list and restore the older version as a new edit.
        composeRule.onNodeWithTag("history-back").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-version-$older").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-restore")
            .assertTextContains("Restore this version", substring = true)
            .performClick()
        composeRule.waitForIdle()
        assertEquals("# Agent Note\n\nline one", store.getNote(noteId)!!.body)
        assertTrue(vm.statusMessage.startsWith("Restored version from"))
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun standardToolbarSyncAnimatesWhileSyncingAndPlusCreatesNote() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-toolbar-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }
        composeRule.onNodeWithTag("toolbar-sync").assertExists().assertIsEnabled()
        composeRule.onNodeWithTag("new-note").assertExists().assertIsEnabled()

        // While syncing, the sync button is disabled, reports Syncing, and rotates.
        composeRule.mainClock.autoAdvance = false
        composeRule.runOnIdle { vm.syncing = true }
        composeRule.mainClock.advanceTimeBy(100)
        composeRule.onNodeWithTag("toolbar-sync").assertIsNotEnabled()
        composeRule.onNodeWithContentDescription("Syncing").assertExists()
        val first = composeRule.onNodeWithTag("toolbar-sync").captureToImage().toPixelMap()
        composeRule.mainClock.advanceTimeBy(250)
        val second = composeRule.onNodeWithTag("toolbar-sync").captureToImage().toPixelMap()
        var changedPixels = 0
        for (y in 0 until minOf(first.height, second.height)) {
            for (x in 0 until minOf(first.width, second.width)) {
                if (first[x, y] != second[x, y]) changedPixels++
            }
        }
        assertTrue("sync icon should rotate while syncing", changedPixels > 0)
        composeRule.runOnIdle { vm.syncing = false }
        composeRule.mainClock.advanceTimeByFrame()
        composeRule.onNodeWithTag("toolbar-sync").assertIsEnabled()
        composeRule.mainClock.autoAdvance = true
        composeRule.waitForIdle()

        // The orange "+" button opens an unsaved draft; nothing is persisted until Save.
        composeRule.onNodeWithTag("new-note").performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertEquals("editor", vm.screen)
            assertTrue(vm.isNewNoteDraft)
            assertTrue(vm.notes.none { it.title == "Untitled" })
            vm.draftBody = "# Saved later"
            assertTrue(vm.saveDraft())
            assertTrue(vm.notes.any { it.title == "Saved later" })
        }
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun standardDeletedNoteToggleHistoryAndResurrect() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-del-std-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName, withDeleted = true)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }
        composeRule.onNodeWithTag("menu-button").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("menu-deleted").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deleted-note-$deletedId").assertExists().performClick()
        composeRule.waitForIdle()
        val deleteOp = "40000000000000000000000000000004"
        val putOp = "30000000000000000000000000000003"
        composeRule.onNodeWithTag("history-version-$deleteOp").assertExists()
            .assertTextContains("Current", substring = true)
        composeRule.onNodeWithTag("history-actor-$deleteOp", useUnmergedTree = true).assertTextContains("claude-code (agent)", substring = true)
        composeRule.onNodeWithTag("history-version-$deleteOp").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("This version deleted the note.", substring = true).assertExists()
        composeRule.onNodeWithTag("history-back").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-version-$putOp").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-restore")
            .assertTextContains("Resurrect this version", substring = true)
            .performClick()
        composeRule.waitForIdle()
        assertFalse(store.getNote(deletedId)!!.deleted)
        assertEquals("# Gone Note\n\nlost body", store.getNote(deletedId)!!.body)
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun einkHistoryShowsCompactActorActionTimeSupersededAndDiff() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-hist-eink-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh(); vm.openHistory(noteId) }
        composeRule.setContent { MarkdownCityTheme(eink = true) { AppRoot(vm) } }
        val newer = "20000000000000000000000000000002"
        val older = "10000000000000000000000000000001"
        composeRule.onNodeWithTag("history-actor-$newer", useUnmergedTree = true)
            .assertTextContains("claude-code (agent) · Edited ·", substring = true)
        composeRule.onNodeWithTag("history-actor-$older", useUnmergedTree = true)
            .assertTextContains("mcode (agent) · Created ·", substring = true)
        composeRule.onNodeWithTag("history-version-$newer").assertExists()
            .assertTextContains("Current", substring = true)
        composeRule.onNodeWithTag("history-version-$older").assertExists()
            .assertTextContains("Superseded", substring = true)
        composeRule.onNodeWithTag("history-version-$newer").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-diff-toggle").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("+line two", substring = true, useUnmergedTree = true).assertExists()
        composeRule.onNodeWithText("-line one", substring = true, useUnmergedTree = true).assertExists()
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun einkDeletedNoteToggleHistoryAndResurrect() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-del-eink-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName, withDeleted = true)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.setContent { MarkdownCityTheme(eink = true) { AppRoot(vm) } }
        composeRule.onNodeWithTag("history-deleted-toggle").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deleted-note-$deletedId").assertExists().performClick()
        composeRule.waitForIdle()
        val deleteOp = "40000000000000000000000000000004"
        val putOp = "30000000000000000000000000000003"
        composeRule.onNodeWithTag("history-actor-$deleteOp", useUnmergedTree = true)
            .assertTextContains("claude-code (agent) · Deleted ·", substring = true)
        composeRule.onNodeWithTag("history-version-$putOp").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-restore")
            .assertTextContains("Resurrect this version", substring = true)
            .performClick()
        composeRule.waitForIdle()
        assertFalse(store.getNote(deletedId)!!.deleted)
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun standardAgentsRosterForgetsAgentButHistoryLabelRemains() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-roster-std-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh(); vm.screen = "settings" }
        composeRule.setContent {
            MarkdownCityTheme(eink = false) {
                if (vm.screen == "history") HistoryScreen(vm) else SettingsScreen(vm)
            }
        }
        composeRule.onNodeWithTag("agents-roster").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo()
            .assertTextContains("open", substring = true)
        composeRule.onNodeWithTag("device-row-$agentA").performScrollTo().assertExists()
        composeRule.onNodeWithText("mcode (agent)", substring = true, useUnmergedTree = true).assertExists()
        composeRule.onNodeWithTag("device-forget-$agentA").performScrollTo().performClick()
        composeRule.onNodeWithTag("device-forget-confirm").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("device-forget-$agentA").assertDoesNotExist()
        composeRule.onNodeWithTag("device-row-$agentA").assertDoesNotExist()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo()
            .assertTextContains("open", substring = true)
        assertTrue(vm.clientGate?.allowed == true)
        assertTrue(vm.clientGate?.devices?.none { it.deviceId == agentA } == true)
        // History still resolves the forgotten agent's label.
        composeRule.runOnIdle { vm.openHistory(noteId) }
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-actor-10000000000000000000000000000001", useUnmergedTree = true)
            .assertTextContains("mcode (agent)", substring = true)
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun einkAgentsRosterForgetsAgentButHistoryLabelRemains() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "agent-ui-roster-eink-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh(); vm.screen = "settings" }
        composeRule.setContent {
            MarkdownCityTheme(eink = true) {
                if (vm.screen == "history") EinkHistoryScreen(vm) else EinkSettingsScreen(vm)
            }
        }
        composeRule.onNodeWithTag("agents-roster").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo()
            .assertTextContains("open", substring = true)
        composeRule.onNodeWithTag("device-row-$agentA").performScrollTo().assertExists()
        composeRule.onNodeWithText("mcode (agent)", substring = true, useUnmergedTree = true).assertExists()
        composeRule.onNodeWithTag("device-forget-$agentA").performScrollTo().performClick()
        composeRule.onNodeWithTag("eink-device-forget-confirm").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("device-forget-$agentA").assertDoesNotExist()
        composeRule.onNodeWithTag("device-row-$agentA").assertDoesNotExist()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo()
            .assertTextContains("open", substring = true)
        assertTrue(vm.clientGate?.allowed == true)
        assertTrue(vm.clientGate?.devices?.none { it.deviceId == agentA } == true)
        composeRule.runOnIdle { vm.openHistory(noteId) }
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("history-actor-10000000000000000000000000000001", useUnmergedTree = true)
            .assertTextContains("mcode (agent)", substring = true)
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }
}
