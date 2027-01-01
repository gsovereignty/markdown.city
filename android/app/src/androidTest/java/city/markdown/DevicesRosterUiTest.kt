package city.markdown

import android.content.Context
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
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
import city.markdown.core.RelayTransport
import city.markdown.core.SyncEngine
import city.markdown.ui.AppViewModel
import city.markdown.ui.DisplayPrefs
import city.markdown.ui.EinkSettingsScreen
import city.markdown.ui.SettingsScreen
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class DevicesRosterUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    private fun seedBlockedRoster(ctx: Context, dbName: String, oldId: String): AndroidSQLiteStore {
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
        val legacy = ClientState(
            device = oldId,
            platform = ClientState.PLATFORM_MACOS,
            build = ClientBuildInfo("0.9.0", 900, "0123456789abcdef0123456789abcdef01234567", "release"),
            capabilities = listOf("client-state-1", "mc1"),
            seq = 1,
            updatedAt = now,
            lastSyncedAt = now,
            frontier = ClientFrontier.EMPTY,
        )
        assertTrue(store.applyClientState(legacy, "ui-legacy-rumor-1"))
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
    fun standardSettingsShowsGateBlockersAndForgetsDevice() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "roster-ui-std-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val oldId = "legacy-mac-0001"
        val store = seedBlockedRoster(ctx, dbName, oldId)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.setContent {
            MarkdownCityTheme(eink = false) { SettingsScreen(vm) }
        }
        composeRule.onNodeWithTag("devices-roster").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo().assertTextContains("blocked", substring = true)
        composeRule.onNodeWithTag("device-row-${vm.engine.deviceId}").performScrollTo().assertExists()
        composeRule.onNodeWithTag("device-row-$oldId").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-blocker-$oldId").performScrollTo().assertExists()
            .assertTextContains("old capability", substring = true)
        composeRule.onNodeWithTag("device-forget-${vm.engine.deviceId}").assertDoesNotExist()
        composeRule.onNodeWithTag("device-forget-$oldId").performScrollTo().performClick()
        composeRule.onNodeWithTag("device-forget-confirm").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo().assertTextContains("open", substring = true)
        composeRule.onNodeWithTag("mc2-gate-blocker-$oldId").assertDoesNotExist()
        composeRule.onNodeWithTag("device-row-$oldId").performScrollTo().assertExists()
        composeRule.runOnIdle { vmStore.clear() }
        ctx.deleteDatabase(dbName)
    }

    @Test
    fun einkSettingsShowsGateBlockersAndForgetsDevice() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "roster-ui-eink-${System.nanoTime()}.sqlite"
        ctx.deleteDatabase(dbName)
        val oldId = "legacy-eink-0001"
        val store = seedBlockedRoster(ctx, dbName, oldId)
        val (vm, vmStore) = buildVm(ctx, store)
        composeRule.setContent {
            MarkdownCityTheme(eink = true) { EinkSettingsScreen(vm) }
        }
        composeRule.onNodeWithTag("devices-roster").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo().assertTextContains("blocked", substring = true)
        composeRule.onNodeWithTag("device-row-${vm.engine.deviceId}").performScrollTo().assertExists()
        composeRule.onNodeWithTag("device-row-$oldId").performScrollTo().assertExists()
        composeRule.onNodeWithTag("mc2-gate-blocker-$oldId").performScrollTo().assertExists()
            .assertTextContains("old capability", substring = true)
        composeRule.onNodeWithTag("device-forget-${vm.engine.deviceId}").assertDoesNotExist()
        composeRule.onNodeWithTag("device-forget-$oldId").performScrollTo().performClick()
        composeRule.onNodeWithTag("eink-device-forget-confirm").assertExists().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("mc2-gate-status").performScrollTo().assertTextContains("open", substring = true)
        composeRule.onNodeWithTag("mc2-gate-blocker-$oldId").assertDoesNotExist()
        composeRule.onNodeWithTag("device-row-$oldId").performScrollTo().assertExists()
        composeRule.runOnIdle { vmStore.clear() }
        ctx.deleteDatabase(dbName)
    }
}
