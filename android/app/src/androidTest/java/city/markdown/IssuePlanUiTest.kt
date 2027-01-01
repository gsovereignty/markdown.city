package city.markdown

import android.content.Context
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.core.NostrEvent
import city.markdown.core.Operation
import city.markdown.core.RelayTransport
import city.markdown.core.SyncEngine
import city.markdown.ui.AppRoot
import city.markdown.ui.AppViewModel
import city.markdown.ui.DisplayPrefs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Instrumented coverage for the Markdown City issue plan (MC-1…MC-9). */
@RunWith(AndroidJUnit4::class)
class IssuePlanUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    private val noteId = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val otherId = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    private val deviceId = "11111111-1111-4111-8111-111111111111"
    private val baseTs = 1_766_700_000_000L

    private class StubTransport(private val gate: CountDownLatch? = null) : RelayTransport {
        val events = ArrayList<String>()
        val publishEntered = CountDownLatch(1)
        val publishCalls = java.util.concurrent.atomic.AtomicInteger(0)

        override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
            publishCalls.incrementAndGet()
            publishEntered.countDown()
            gate?.await(10, TimeUnit.SECONDS)
            val id = NostrEvent.parse(eventJson)?.id ?: "stub-ok"
            synchronized(events) {
                if (events.none { NostrEvent.parse(it)?.id == id }) events.add(eventJson)
            }
            return id
        }

        override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> =
            synchronized(events) { events.toList() }

        fun eventCount(): Int = synchronized(events) { events.size }
    }

    private fun seedStore(ctx: Context, dbName: String): AndroidSQLiteStore {
        val store = AndroidSQLiteStore(ctx, dbName)
        val identity = SyncEngine.loadOrCreateIdentity(store)
        val now = System.currentTimeMillis()
        val engine = SyncEngine(store, identity) { now }
        engine.setRelays(listOf("wss://relay.example"))
        runBlocking { engine.sync(StubTransport()) }
        assertTrue(store.applyOperation(Operation(
            op = "put", id = noteId, title = "Styled Note",
            body = "# Styled\n\n**bold** and *italic* and `code`\n- [ ] task",
            tags = listOf("work"), createdAt = baseTs, updatedAt = baseTs, device = deviceId,
            opId = "a0000000000000000000000000000001",
        ), "ui-op-a"))
        assertTrue(store.applyOperation(Operation(
            op = "put", id = otherId, title = "Older Note", body = "plain body",
            tags = listOf("other"), createdAt = baseTs, updatedAt = baseTs - 5000, device = deviceId,
            opId = "a0000000000000000000000000000002",
        ), "ui-op-b"))
        return store
    }

    private fun buildVm(
        ctx: Context,
        store: AndroidSQLiteStore,
        syncTransport: RelayTransport? = null,
        einkDetected: Boolean = false,
    ): Pair<AppViewModel, ViewModelStore> {
        val vmStore = ViewModelStore()
        val factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T =
                AppViewModel(store, DisplayPrefs(ctx), AppUpdater(ctx), einkDetected, null, syncTransport) as T
        }
        return ViewModelProvider(vmStore, factory)[AppViewModel::class.java] to vmStore
    }

    private fun waitUntil(timeoutMs: Long = 8_000, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return
            Thread.sleep(50)
        }
        assertTrue("condition not met within ${timeoutMs}ms", condition())
    }

    private fun cleanup(ctx: Context, dbName: String, vmStore: ViewModelStore, store: AndroidSQLiteStore) {
        composeRule.runOnIdle { vmStore.clear() }
        store.close()
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun standardEditorOpensMinimalFocusedAndPersistsDraftEdit() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-editor-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }

        composeRule.onNodeWithTag("note-title-$noteId", useUnmergedTree = true).performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertEquals("editor", vm.screen)
            assertFalse("opening a note should land in Edit mode by default", vm.readingMode)
        }
        composeRule.onNodeWithTag("body-field").assertExists().assertIsFocused()
        val selection = composeRule.onNodeWithTag("body-field").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.TextSelectionRange)
        assertTrue("edit box should open with the cursor at the start", selection != null && selection.start == 0)

        // Edit mode is only the edit box: no top bar, tags, save chip, status, or action chrome.
        for (tag in listOf(
            "save-state-label", "save-button", "tags-field", "editor-sync", "editor-status",
            "editor-history", "editor-publish", "editor-image-upload", "editor-image-guidance",
            "markdown-reading",
        )) {
            composeRule.onNodeWithTag(tag).assertDoesNotExist()
        }
        composeRule.onNodeWithText("Edit note").assertDoesNotExist()

        composeRule.runOnIdle {
            vm.draftBody = vm.draftBody + "\n\nmore"
            assertTrue(vm.saveDraft())
        }
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertTrue(store.getNote(noteId)!!.body.endsWith("more"))
            assertTrue(store.hasPendingOutbox(noteId))
        }
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun editorSessionResetsCursorToTopWhenOpeningAnotherNote() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-session-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }

        composeRule.runOnIdle { vm.openNote(noteId) }
        composeRule.waitForIdle()
        val firstSession = composeRule.runOnIdle { vm.editorSession }
        val firstSelection = composeRule.onNodeWithTag("body-field").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.TextSelectionRange)
        assertTrue("first open should place the cursor at the start", firstSelection != null && firstSelection.start == 0)

        composeRule.runOnIdle { vm.openNote(otherId) }
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertTrue("opening another note should start a new editor session", vm.editorSession > firstSession)
        }
        val secondSelection = composeRule.onNodeWithTag("body-field").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.TextSelectionRange)
        assertTrue("second open should place the cursor at the start", secondSelection != null && secondSelection.start == 0)
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun standardInboxQuickAddAppendsPlainTextWithoutOpeningNoteAndRejectsBlank() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-inbox-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }

        composeRule.onNodeWithTag("toolbar-sync").assertExists()
        composeRule.onNodeWithTag("inbox-quick-add-button").assertExists()
        composeRule.onNodeWithTag("new-note").assertExists()
        val syncLeft = composeRule.onNodeWithTag("toolbar-sync").fetchSemanticsNode().boundsInRoot.left
        val inboxLeft = composeRule.onNodeWithTag("inbox-quick-add-button").fetchSemanticsNode().boundsInRoot.left
        val newLeft = composeRule.onNodeWithTag("new-note").fetchSemanticsNode().boundsInRoot.left
        assertTrue("Inbox should sit next to Sync and +", syncLeft < inboxLeft && inboxLeft < newLeft)

        composeRule.onNodeWithTag("inbox-quick-add-button").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("inbox-quick-add-dialog").assertExists()
        composeRule.onNodeWithTag("inbox-quick-add-confirm").assertIsNotEnabled()
        composeRule.onNodeWithTag("inbox-quick-add-field").performTextInput("buy milk")
        composeRule.onNodeWithTag("inbox-quick-add-confirm").assertIsEnabled().performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertFalse(vm.showQuickInbox)
            assertEquals("list", vm.screen)
            val inbox = vm.notes.firstOrNull { it.title.equals("inbox", ignoreCase = true) }
            assertTrue("inbox note should be created", inbox != null)
            assertEquals("# inbox\nbuy milk", inbox!!.body)
            assertFalse("inbox append must not add a checkbox", inbox.body.contains("- [ ]"))
            assertTrue(store.hasPendingOutbox(inbox.id))
            assertTrue(vm.statusMessage.contains("Added to inbox"))
            assertTrue(vm.statusMessage.contains("queued for sync"))
        }
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun standardSearchClearRestoresFullListAtTopInDefaultOrder() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-search-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = false) { AppRoot(vm) } }

        composeRule.onNodeWithTag("search-field").performTextInput("Older")
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("note-title-$otherId", useUnmergedTree = true).assertExists()
        composeRule.onNodeWithTag("note-title-$noteId", useUnmergedTree = true).assertDoesNotExist()
        composeRule.onNodeWithTag("search-clear").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertEquals("", vm.searchText)
            assertEquals(0, vm.listPage)
            assertEquals(listOf(noteId, otherId), vm.notes.map { it.id })
        }
        composeRule.onNodeWithTag("note-title-$noteId", useUnmergedTree = true).assertExists()
        composeRule.onNodeWithTag("search-clear").assertDoesNotExist()
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun einkInboxAndSearchClearWorkWithStaticControls() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-eink-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store, einkDetected = true)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = true) { AppRoot(vm) } }

        composeRule.onNodeWithTag("search-field").performTextInput("Styled")
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search-clear").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle { assertEquals(2, vm.notes.size) }

        val syncLeft = composeRule.onNodeWithTag("list-sync").fetchSemanticsNode().boundsInRoot.left
        val inboxLeft = composeRule.onNodeWithTag("list-inbox").fetchSemanticsNode().boundsInRoot.left
        val newLeft = composeRule.onNodeWithTag("new-note").fetchSemanticsNode().boundsInRoot.left
        assertTrue("e-ink Inbox should sit between Sync and + New note", syncLeft < inboxLeft && inboxLeft < newLeft)

        composeRule.onNodeWithTag("list-inbox").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("inbox-quick-add-dialog").assertExists()
        composeRule.onNodeWithTag("inbox-quick-add-field").performTextInput("eink task")
        composeRule.onNodeWithTag("inbox-quick-add-confirm").performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            val inbox = vm.notes.firstOrNull { it.title.equals("inbox", ignoreCase = true) }
            assertTrue(inbox != null)
            assertEquals("# inbox\neink task", inbox!!.body)
            assertFalse(inbox.body.contains("- [ ]"))
        }
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun einkEditorOpensMinimalFocusedEditBoxOnly() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-eink-editor-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store, einkDetected = true)
        composeRule.runOnIdle { vm.refresh() }
        composeRule.setContent { MarkdownCityTheme(eink = true) { AppRoot(vm) } }

        composeRule.onNodeWithTag("note-title-$noteId", useUnmergedTree = true).performClick()
        composeRule.waitForIdle()
        composeRule.runOnIdle {
            assertEquals("editor", vm.screen)
            assertFalse(vm.readingMode)
        }
        composeRule.onNodeWithTag("body-field").assertExists().assertIsFocused()
        val selection = composeRule.onNodeWithTag("body-field").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.TextSelectionRange)
        assertTrue("e-ink edit box should open with the cursor at the start", selection != null && selection.start == 0)
        for (tag in listOf("save-state-label", "save-button", "tags-field", "editor-back", "editor-sync", "editor-history")) {
            composeRule.onNodeWithTag(tag).assertDoesNotExist()
        }
        composeRule.onNodeWithText("Edit note").assertDoesNotExist()
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun settingsPersistDefaultEditAndAutoSyncOnClose() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-settings-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.runOnIdle {
            assertTrue(vm.openNotesInEditMode)
            assertTrue(vm.autoSyncOnClose)
            vm.setOpenNotesInEditMode(false)
            vm.setAutoSyncOnClose(false)
        }
        assertEquals("0", store.getSetting("ui_open_notes_in_edit"))
        assertEquals("0", store.getSetting("ui_auto_sync_on_close"))
        // A fresh ViewModel on the same store reads the persisted settings.
        val (vm2, vmStore2) = buildVm(ctx, store)
        composeRule.runOnIdle {
            assertFalse(vm2.openNotesInEditMode)
            assertFalse(vm2.autoSyncOnClose)
            vm2.openNote(noteId)
            assertTrue("setting off should open Reading mode", vm2.readingMode)
        }
        vmStore2.clear()
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun viewModelAutoSyncOnCloseCoversEditedUneditedDiscardAndSettingOff() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-autosync-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val transport = StubTransport()
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store, transport)
        composeRule.runOnIdle { vm.refresh() }

        // Unedited open/close does not sync.
        composeRule.runOnIdle { vm.openNote(noteId); vm.requestBackToList() }
        Thread.sleep(300)
        assertEquals(0, transport.eventCount())

        // Dirty close + Discard does not save or sync.
        composeRule.runOnIdle { vm.openNote(noteId); vm.draftBody += "\n\ndiscard me"; vm.requestBackToList() }
        composeRule.runOnIdle { assertTrue(vm.showUnsavedDialog) }
        composeRule.runOnIdle { vm.discardAndPerformPending() }
        Thread.sleep(300)
        assertEquals(0, transport.eventCount())
        assertEquals(0, store.outboxPendingCount())

        // Edited + saved close triggers auto-sync and drains the outbox.
        composeRule.runOnIdle {
            vm.openNote(noteId)
            vm.draftBody += "\n\nsaved edit"
            assertTrue(vm.saveDraft())
            assertTrue(store.hasPendingOutbox(noteId))
            vm.requestBackToList()
        }
        waitUntil { store.outboxPendingCount() == 0 && transport.eventCount() > 0 }
        composeRule.runOnIdle { assertTrue(vm.autoSyncOnClose) }

        // Setting off: closing an edited note leaves the outbox pending (manual-only).
        transport.events.clear()
        composeRule.runOnIdle { vm.setAutoSyncOnClose(false) }
        composeRule.runOnIdle {
            vm.openNote(noteId)
            vm.draftBody += "\n\nmanual only"
            assertTrue(vm.saveDraft())
            vm.requestBackToList()
        }
        Thread.sleep(400)
        assertEquals(0, transport.eventCount())
        assertEquals(1, store.outboxPendingCount())
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun viewModelDefersAutoSyncWhileSyncIsRunning() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-defer-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val gate = CountDownLatch(1)
        val transport = StubTransport(gate)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store, transport)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        composeRule.runOnIdle { vm.refresh() }

        // First create a pending edit so the gated sync blocks in phase 1 publish.
        composeRule.runOnIdle {
            vm.openNote(noteId)
            vm.draftBody += "\n\nfirst edit"
            assertTrue(vm.saveDraft())
        }
        val firstPending = store.outboxPendingCount()
        assertEquals(1, firstPending)
        composeRule.runOnIdle { vm.syncNow(scope) }
        assertTrue("sync should reach publish", transport.publishEntered.await(5, TimeUnit.SECONDS))

        // Close while syncing: defer, do not start a second overlapping sync.
        composeRule.runOnIdle {
            vm.draftBody += "\n\nsecond edit"
            assertTrue(vm.saveDraft())
            assertTrue(vm.statusMessage.contains("sync in progress"))
            vm.requestBackToList()
        }
        assertEquals(2, store.outboxPendingCount())
        composeRule.runOnIdle { vm.requestBackToList() }
        gate.countDown()
        waitUntil { store.outboxPendingCount() == 0 }
        composeRule.runOnIdle { assertTrue("deferred auto-sync should run after first sync", transport.publishCalls.get() >= 2) }
        scope.cancel()
        cleanup(ctx, dbName, vmStore, store)
    }

    @Test
    fun viewModelEditDuringSyncStaysQueuedAndReportsNextSync() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "issue-plan-edit-sync-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val gate = CountDownLatch(1)
        val transport = StubTransport(gate)
        val store = seedStore(ctx, dbName)
        val (vm, vmStore) = buildVm(ctx, store, transport)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        composeRule.runOnIdle { vm.refresh() }

        composeRule.runOnIdle {
            vm.openNote(noteId)
            vm.draftBody += "\n\npre-sync"
            assertTrue(vm.saveDraft())
        }
        composeRule.runOnIdle { vm.syncNow(scope) }
        assertTrue(transport.publishEntered.await(5, TimeUnit.SECONDS))
        composeRule.runOnIdle {
            vm.draftBody += "\n\nduring sync"
            assertTrue(vm.saveDraft())
            assertTrue(vm.statusMessage.contains("sync in progress"))
        }
        gate.countDown()
        // First sync publishes only the pre-sync wrap; the edit saved during sync remains queued.
        waitUntil { vm.syncing == false && vm.statusMessage.contains("saved during sync queued for next sync") }
        composeRule.runOnIdle {
            assertEquals(1, store.outboxPendingCount())
            assertTrue(store.getNote(noteId)!!.body.contains("during sync"))
        }

        // Next sync publishes the remaining edit.
        composeRule.runOnIdle { vm.syncNow(scope) }
        waitUntil { store.outboxPendingCount() == 0 && vm.syncing == false }
        scope.cancel()
        cleanup(ctx, dbName, vmStore, store)
    }
}
