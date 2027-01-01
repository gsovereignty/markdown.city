package city.markdown.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.core.ClientGateResult
import city.markdown.core.ClientStateRules
import city.markdown.core.DeletedNoteSummary
import city.markdown.core.DeviceActor
import city.markdown.core.Note
import city.markdown.core.NoteDiff
import city.markdown.core.NoteDiffBuilder
import city.markdown.core.NoteHistory
import city.markdown.core.NoteHistoryEntry
import city.markdown.core.RelayStatus
import city.markdown.core.Sidecar
import city.markdown.core.SyncEngine
import city.markdown.core.SyncSettings
import city.markdown.core.SyncSummary
import city.markdown.core.UpdateRelease
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Startup update prompt state; [None] hides the dialog. */
sealed interface UpdateUiState {
    object None : UpdateUiState
    data class Available(val release: UpdateRelease) : UpdateUiState
    data class Downloading(val release: UpdateRelease, val progressPercent: Int?) : UpdateUiState
    data class NeedsPermission(val release: UpdateRelease) : UpdateUiState
    data class Failed(val release: UpdateRelease, val message: String) : UpdateUiState
}

class AppViewModel(
    private val store: AndroidSQLiteStore,
    private val prefs: DisplayPrefs,
    private val updater: AppUpdater,
    private val einkDetected: Boolean = EinkDetector.autoDetect(),
) : ViewModel() {
    val engine: SyncEngine
    var notes by mutableStateOf<List<Note>>(emptyList())
        private set
    /** User-chosen display mode. AUTO follows [einkDetected]; E-ink/Standard force a layout. */
    var displayMode by mutableStateOf(prefs.displayMode)
        private set
    val einkActive: Boolean
        get() = when (displayMode) {
            DisplayMode.AUTO -> einkDetected
            DisplayMode.EINK -> true
            DisplayMode.STANDARD -> false
        }
    val autoDetectionLabel: String
        get() = if (einkDetected) "E-ink display detected: ${EinkDetector.detectedDeviceLabel()}"
        else "Standard display detected: ${EinkDetector.detectedDeviceLabel()}"
    /** E-ink reading display preferences, persisted across launches. */
    var readerTextSize by mutableStateOf(prefs.readerTextSize)
        private set
    var readerLineSpacingTenths by mutableStateOf(prefs.readerLineSpacingTenths)
        private set
    var readerMargin by mutableStateOf(prefs.readerMargin)
        private set
    /** E-ink paginated list page (0-based); preserved across refresh/sync, clamped by the UI. */
    var listPage by mutableStateOf(0)
    /** Anchor of the first block/offset on the current e-ink reading page. Used to keep the
     *  reader's place when text size, spacing, margins, or window size change. */
    var readerAnchorBlock by mutableStateOf(0)
    var readerAnchorOffset by mutableStateOf(0)
    var selectedId by mutableStateOf<String?>(null)
    var draftTitle by mutableStateOf("")
    var draftBody by mutableStateOf("")
    var draftTags by mutableStateOf("")
    var searchText by mutableStateOf("")
    var statusMessage by mutableStateOf("Ready")
    var syncing by mutableStateOf(false)
        internal set
    var lastSummary by mutableStateOf<SyncSummary?>(null)
        private set
    var pendingCount by mutableStateOf(0)
        private set
    var screen by mutableStateOf("list") // "list" | "editor" | "settings" | "history"
    var readingMode by mutableStateOf(false)
    /** Full history entries (puts and deletes, newest first) while the history screen is open. */
    var historyEntries by mutableStateOf<List<NoteHistoryEntry>>(emptyList())
        private set
    /** Note whose history is open (may be a deleted note opened from Deleted notes). */
    var historyNoteId by mutableStateOf<String?>(null)
        private set
    /** True when the history's note projection is a delete tombstone (enables Resurrect). */
    var historyNoteDeleted by mutableStateOf(false)
        private set
    /** Selected history entry for preview; null shows the version list. */
    var historyPreviewOpId by mutableStateOf<String?>(null)
        private set
    val historyPreviewEntry: NoteHistoryEntry?
        get() = historyPreviewOpId?.let { opId -> historyEntries.firstOrNull { it.opId == opId } }
    /** Deleted notes (tombstoned projections with last put content) for history/resurrect. */
    var deletedNotes by mutableStateOf<List<DeletedNoteSummary>>(emptyList())
        private set
    /** Whether the list screen shows deleted notes instead of live notes. */
    var showDeletedNotes by mutableStateOf(false)
    var relaysText by mutableStateOf("")
    var identityNsec by mutableStateOf("")
    var showNsec by mutableStateOf(false)
    var showUnsavedDialog by mutableStateOf(false)
        private set
    var importedRelays by mutableStateOf<List<String>>(emptyList())
        private set
    /** Winning mc2 sidecar (AI summary/keywords) for the selected note's current saved revision. */
    var selectedMeta by mutableStateOf<Sidecar?>(null)
        private set
    /** Explicit publication gate for mc2 sidecars; default off (MC2_SIDECAR_SPEC §7.1). */
    var metaSharingEnabled by mutableStateOf(false)
        private set
    /** Computed mc3 device roster + readiness/caught-up gate for mc2 (CLIENT_STATE_SPEC §3). */
    var clientGate by mutableStateOf<ClientGateResult?>(null)
        private set
    /** Update prompt shown at startup when a newer APK is published on GitHub Releases. */
    var updateState by mutableStateOf<UpdateUiState>(UpdateUiState.None)
        private set
    private var updateJob: Job? = null
    private val updateScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private sealed class PendingAction {
        object Back : PendingAction()
        data class Open(val id: String) : PendingAction()
        object None : PendingAction()
    }
    private var pending: PendingAction = PendingAction.None
    /** Values of the note as last loaded/saved; dirty tracking compares the editor against this
     *  baseline so a remote update won while the draft is clean can be reloaded. */
    private var loadedTitle = ""
    private var loadedBody = ""
    private var loadedTags = ""

    init {
        val priv = SyncEngine.loadOrCreateIdentity(store)
        engine = SyncEngine(store, priv)
        relaysText = engine.relayText
        identityNsec = engine.nsec
        metaSharingEnabled = engine.metaSharingEnabled
        lastSummary = engine.loadLastSync()
        lastSummary?.let { statusMessage = summaryMessage(it) }
        refresh()
        checkForUpdate()
    }

    override fun onCleared() {
        updateScope.cancel()
        store.close()
    }

    /** True when the editor fields differ from the baseline last loaded/saved for this note. */
    val isDirty: Boolean
        get() {
            if (selectedId == null) return false
            return draftTitle != loadedTitle || draftBody != loadedBody || draftTags != loadedTags
        }

    fun refresh() {
        notes = try {
            engine.searchNotes(searchText)
        } catch (e: Exception) {
            statusMessage = "Load error: ${e.message}"
            emptyList()
        }
        pendingCount = try { store.outboxPendingCount() } catch (e: Exception) { pendingCount }
        deletedNotes = try {
            store.listDeletedNotes().map { n -> NoteHistory.deletedSummary(n, store.allOps(n.id)) }
        } catch (e: Exception) {
            emptyList()
        }
        reconcileSelection()
        refreshSelectedMeta()
        refreshClientRoster()
    }

    /** Recomputes the mc3 roster/readiness/caught-up view and persisted sharing flag. */
    private fun refreshClientRoster() {
        clientGate = engine.evaluateGate("mc2")
        metaSharingEnabled = engine.metaSharingEnabled
    }

    /** Reloads the displayed sidecar for the selected note (null when absent, stale, or tombstoned). */
    private fun refreshSelectedMeta() {
        val id = selectedId
        selectedMeta = if (id == null) null else try { store.displaySidecar(id) } catch (e: Exception) { null }
    }

    /**
     * Keeps the editor consistent with the store after refresh/sync: returns to the list if the
     * open note was deleted by another device, and reloads clean drafts when a newer remote
     * version won while the user had no unsaved edits.
     */
    private fun reconcileSelection() {
        val id = selectedId ?: return
        val n = store.getNote(id)
        if (n == null || n.deleted) {
            selectedId = null
            loadDraft(null)
            readingMode = false
            showUnsavedDialog = false
            pending = PendingAction.None
            screen = "list"
            statusMessage = "The open note was deleted on another device."
            return
        }
        if (!isDirty) {
            if (draftTitle != n.title || draftBody != n.body || draftTags != n.tags.joinToString(", ")) {
                loadDraft(id)
            }
        }
    }

    fun selectDisplayMode(mode: DisplayMode) {
        displayMode = mode
        prefs.displayMode = mode
    }

    fun changeReaderTextSize(deltaSteps: Int) {
        val v = ReaderPrefsLimits.adjustedTextSize(readerTextSize, deltaSteps)
        readerTextSize = v
        prefs.readerTextSize = v
    }

    fun changeReaderLineSpacing(deltaSteps: Int) {
        val v = ReaderPrefsLimits.adjustedLineSpacingTenths(readerLineSpacingTenths, deltaSteps)
        readerLineSpacingTenths = v
        prefs.readerLineSpacingTenths = v
    }

    fun changeReaderMargin(deltaSteps: Int) {
        val v = ReaderPrefsLimits.adjustedMargin(readerMargin, deltaSteps)
        readerMargin = v
        prefs.readerMargin = v
    }

    fun setReaderAnchor(block: Int, offset: Int) {
        readerAnchorBlock = block
        readerAnchorOffset = offset
    }

    fun searchChanged(q: String) {
        searchText = q
        listPage = 0
        refresh()
    }

    fun loadDraft(id: String?) {
        val n = id?.let { store.getNote(it) }
        if (n == null || n.deleted) {
            draftTitle = ""; draftBody = ""; draftTags = ""
            loadedTitle = ""; loadedBody = ""; loadedTags = ""
        } else {
            draftTitle = n.title; draftBody = n.body; draftTags = n.tags.joinToString(", ")
            loadedTitle = draftTitle; loadedBody = draftBody; loadedTags = draftTags
        }
        refreshSelectedMeta()
    }

    fun parsedTags(): List<String> = draftTags.split(",").map { it.trim() }.filter { it.isNotEmpty() }

    fun newNote() {
        try {
            val n = engine.createNote("Untitled", "", emptyList())
            searchText = ""
            listPage = 0
            refresh()
            selectedId = n.id
            loadDraft(n.id)
            readingMode = false
            setReaderAnchor(0, 0)
            screen = "editor"
            statusMessage = "Created note (queued for sync)"
        } catch (e: Exception) {
            statusMessage = "Create failed: ${e.message}"
        }
    }

    fun openNote(id: String) {
        selectedId = id
        loadDraft(id)
        readingMode = true
        setReaderAnchor(0, 0)
        screen = "editor"
    }

    /** Opens a note from the list; asks before discarding unsaved edits of the open note. */
    fun requestOpenNote(id: String) {
        if (screen == "editor" && id == selectedId) return
        if (isDirty) {
            pending = PendingAction.Open(id)
            showUnsavedDialog = true
        } else {
            openNote(id)
        }
    }

    /** Top-bar Back: asks before discarding unsaved edits. */
    fun requestBackToList() {
        if (isDirty) {
            pending = PendingAction.Back
            showUnsavedDialog = true
        } else {
            goToList()
        }
    }

    private fun goToList() {
        screen = "list"
        selectedId = null
        readingMode = false
        historyPreviewOpId = null
        refresh()
    }

    /** Switches the open note from reading to editing (or back) without losing the draft. */
    fun applyReadingMode(reading: Boolean) {
        readingMode = reading
    }

    /** Opens the full history for the currently open note. */
    fun openHistory() {
        openHistory(selectedId)
    }

    /** Opens full history (puts and deletes) for any note, including a deleted note. */
    fun openHistory(noteId: String?) {
        val id = noteId ?: return
        historyNoteId = id
        try {
            val ops = store.allOps(id)
            val note = store.getNote(id)
            historyEntries = NoteHistory.entries(ops, note?.winOpId)
            historyNoteDeleted = note?.deleted ?: false
        } catch (e: Exception) {
            statusMessage = "History error: ${e.message}"
            historyEntries = emptyList()
            historyNoteDeleted = false
        }
        historyPreviewOpId = null
        screen = "history"
    }

    fun closeHistory() {
        historyPreviewOpId = null
        historyNoteId = null
        historyNoteDeleted = false
        screen = if (selectedId != null) "editor" else "list"
    }

    fun previewHistoryEntry(opId: String) {
        if (historyEntries.any { it.opId == opId }) historyPreviewOpId = opId
    }

    fun closeHistoryPreview() {
        historyPreviewOpId = null
    }

    /** Resolves a history row's actor label (This device, agent, device, or short id). */
    fun historyActor(entry: NoteHistoryEntry): DeviceActor {
        val records = try { store.listClientStates() } catch (e: Exception) { emptyList() }
        return ClientStateRules.resolveActor(entry.device, engine.deviceId, records)
    }

    /** Diff between entry and the immediately preceding revision by total order. */
    fun historyDiff(entry: NoteHistoryEntry): NoteDiff {
        val previous = NoteHistory.previousEntry(historyEntries, entry.opId)
        return NoteDiffBuilder.diff(
            previous?.title ?: "",
            previous?.body ?: "",
            previous?.tags ?: emptyList(),
            entry.title,
            entry.body,
            entry.tags,
        )
    }

    /** Restores a put entry by saving its content as a new edit, or resurrects a deleted note. */
    fun restoreHistoryEntry(opId: String): Boolean {
        val entry = historyEntries.firstOrNull { it.opId == opId } ?: return false
        if (entry.opKind != "put") return false
        val id = historyNoteId ?: selectedId ?: return false
        val existing = store.getNote(id)
        if (existing == null) {
            statusMessage = "This note was deleted on another device."
            closeHistory()
            refresh()
            return false
        }
        return try {
            if (existing.deleted) {
                engine.resurrectNote(id, entry.opId)
            } else {
                if (entry.isCurrent) return false
                engine.updateNote(id, entry.title, entry.body, entry.tags)
            }
            selectedId = id
            loadDraft(id)
            refresh()
            readingMode = true
            setReaderAnchor(0, 0)
            historyPreviewOpId = null
            historyNoteId = null
            historyNoteDeleted = false
            screen = "editor"
            statusMessage = "Restored version from ${formatDate(entry.timestamp)} (new edit, queued for sync)"
            true
        } catch (e: Exception) {
            statusMessage = "Restore failed: ${e.message}"
            false
        }
    }

    /** Handles the Android system Back button while not on the list screen. */
    fun handleSystemBack() {
        when (screen) {
            "settings" -> { screen = "list"; refresh() }
            "editor" -> requestBackToList()
            "history" -> { if (historyPreviewOpId != null) closeHistoryPreview() else closeHistory() }
            else -> { /* list screen: default behavior */ }
        }
    }

    fun saveAndPerformPending() {
        showUnsavedDialog = false
        val ok = saveDraft()
        if (ok && !isDirty) performPending() else pending = PendingAction.None
    }

    fun discardAndPerformPending() {
        showUnsavedDialog = false
        performPending()
    }

    fun cancelPending() {
        showUnsavedDialog = false
        pending = PendingAction.None
    }

    private fun performPending() {
        val action = pending
        pending = PendingAction.None
        when (action) {
            is PendingAction.Open -> openNote(action.id)
            PendingAction.Back -> goToList()
            PendingAction.None -> {}
        }
    }

    fun saveDraft(): Boolean {
        val id = selectedId ?: return false
        val existing = store.getNote(id)
        if (existing == null || existing.deleted) {
            statusMessage = "This note was deleted on another device."
            refresh()
            return false
        }
        val tags = parsedTags()
        // The stored title is kept for sync compatibility, but the user never edits it directly:
        // derive it from the markdown heading (or first line) whenever the note is saved.
        val derivedTitle = deriveMarkdownTitle(draftBody)
        val title = derivedTitle.ifEmpty { existing.title.ifEmpty { "Untitled" } }
        draftTitle = title
        if (existing.title == title && existing.body == draftBody && existing.tags == tags) {
            loadedTitle = title; loadedBody = draftBody; loadedTags = draftTags
            statusMessage = "No changes to save"
            return true
        }
        return try {
            engine.updateNote(id, title, draftBody, tags)
            loadDraft(id)
            refresh()
            statusMessage = "Saved ✓ (queued for sync)"
            true
        } catch (e: Exception) {
            statusMessage = "Save failed: ${e.message}"
            false
        }
    }

    fun deleteSelected() {
        val id = selectedId ?: return
        try {
            engine.deleteNote(id)
            selectedId = null
            loadDraft(null)
            refresh()
            readingMode = false
            setReaderAnchor(0, 0)
            screen = "list"
            statusMessage = "Deleted (tombstone queued for sync)"
        } catch (e: Exception) {
            statusMessage = "Delete failed: ${e.message}"
        }
    }

    /** Persisted time of the last completed sync, or "Never" before the first sync. */
    val lastSyncedText: String get() = lastSummary?.let { formatDate(it.finishedAt) } ?: "Never"

    val pendingText: String get() = if (pendingCount == 1) "1 note pending" else "$pendingCount notes pending"

    /** True when the last sync had a failed relay (or no reachable relay); drives the Retry action. */
    val hasSyncFailures: Boolean
        get() = lastSummary?.let { s -> s.allRelaysFailed || s.relays.any { it.hasFailures } } ?: false

    /** One-line summary of a sync result (kept in the status line). */
    fun summaryBase(s: SyncSummary): String {
        val okRelays = s.relays.count { it.reachable }
        if (s.published == 0 && okRelays == 0 && s.fetchedEvents == 0) {
            return "Sync failed: no relay reachable. Local notes unaffected."
        }
        var msg = "Synced: published ${s.published}, fetched ${s.fetchedEvents}, applied ${s.appliedOps}, relays $okRelays/${s.relays.size}, pending ${s.pendingRemaining}"
        if (s.appliedMeta > 0) msg += ", metadata ${s.appliedMeta}"
        return msg
    }

    fun summaryMessage(s: SyncSummary): String {
        var msg = summaryBase(s)
        if (s.resurrectedTitles.isNotEmpty()) {
            val shown = s.resurrectedTitles.take(3).joinToString(", ")
            val more = if (s.resurrectedTitles.size > 3) " (+${s.resurrectedTitles.size - 3} more)" else ""
            msg += " · restored by newer edit: $shown$more"
        }
        msg += relayReplacementSuffix(s)
        return msg
    }

    /** Compact suffix describing relays replaced by NIP-66 discovery during the sync. */
    fun relayReplacementSuffix(s: SyncSummary): String {
        val replacements = s.replacedRelays
        if (replacements.isNullOrEmpty()) return ""
        val shown = replacements.take(2).joinToString(", ") { "${it.old} → ${it.new}" }
        val more = if (replacements.size > 2) " (+${replacements.size - 2} more)" else ""
        return " · relay replaced: $shown$more"
    }

    fun syncNow(scope: CoroutineScope) {
        if (syncing) return
        syncing = true
        statusMessage = "Syncing with ${engine.relayURLs.size} relay(s)…"
        val openedId = if (screen == "editor") selectedId else null
        val relaysBeforeSync = engine.relayText
        scope.launch {
            try {
                val summary = withContext(Dispatchers.IO) { engine.sync() }
                lastSummary = summary
                if (relaysText == relaysBeforeSync) relaysText = engine.relayText
                refresh()
                var msg = summaryBase(summary)
                if (openedId != null && store.getNote(openedId)?.deleted == true) {
                    msg += " · open note was deleted on another device"
                }
                if (summary.resurrectedTitles.isNotEmpty()) {
                    val shown = summary.resurrectedTitles.take(3).joinToString(", ")
                    val more = if (summary.resurrectedTitles.size > 3) " (+${summary.resurrectedTitles.size - 3} more)" else ""
                    msg += " · restored by newer edit: $shown$more"
                }
                msg += relayReplacementSuffix(summary)
                statusMessage = msg
            } catch (e: Exception) {
                statusMessage = "Sync error: ${e.message}"
            } finally {
                syncing = false
            }
        }
    }

    /** Toggles the Note Summary Sidecar publication gate (default off; enabling requires the computed Device Roster Record gate). */
    fun setMetaSharing(enabled: Boolean) {
        try {
            engine.setMetaSharing(enabled)
            statusMessage = if (enabled) {
                "AI metadata sharing enabled. All known devices are ready and caught up."
            } else {
                "AI metadata sharing disabled."
            }
        } catch (e: Exception) {
            statusMessage = "AI metadata setting failed: ${e.message}"
        }
        refreshClientRoster()
    }

    /** Locally forgets/excludes a stale or legacy device from the Note Summary Sidecar gate (does not delete its record). */
    fun forgetDevice(deviceId: String) {
        try {
            engine.forgetDevice(deviceId)
            statusMessage = "Forgot device ${ClientStateRules.devicesLabel(deviceId)}. It is excluded locally from note summary sharing."
        } catch (e: Exception) {
            statusMessage = "Forget failed: ${e.message}"
        }
        refreshClientRoster()
    }

    /** Clears the processed-wrap ledger and syncs to re-ingest relay history (idempotent). */
    fun rescanRelayHistory(scope: CoroutineScope) {
        if (syncing) return
        try {
            engine.rescanHistory()
        } catch (e: Exception) {
            statusMessage = "Rescan failed: ${e.message}"
            return
        }
        syncNow(scope)
    }

    fun saveRelays() {
        try {
            engine.setRelayText(relaysText)
            relaysText = engine.relayText
            statusMessage = "Relays saved (${engine.relayURLs.size})"
        } catch (e: Exception) {
            statusMessage = "Relay update failed: ${e.message}"
        }
    }

    fun resetRelays() {
        relaysText = SyncSettings.defaultRelays.joinToString("\n")
        saveRelays()
    }

    /**
     * Warning shown before importing an identity over existing local notes or pending outbox entries
     * (SYNC_SPEC §7). Returns null when the database is fresh and the import can proceed directly.
     */
    fun importWarningMessage(): String? {
        val notes = try { store.listNotes().size } catch (e: Exception) { 0 }
        val pending = try { store.outboxPendingCount() } catch (e: Exception) { 0 }
        if (notes == 0 && pending == 0) return null
        val nWord = if (notes == 1) "note" else "notes"
        val pWord = if (pending == 1) "change" else "changes"
        return "This device has $notes local $nWord and $pending pending $pWord. " +
            "Your local notes stay on this device. Queued changes remain addressed to the previous identity and will not be published under the new identity. " +
            "Notes created before the import are not re-published to the new identity until edited and saved."
    }

    fun importIdentity(text: String): Boolean {
        return try {
            engine.importIdentity(text)
            identityNsec = engine.nsec
            statusMessage = "Identity imported: ${engine.identityPubHex.take(12)}…"
            refresh()
            true
        } catch (e: Exception) {
            statusMessage = "Import failed: ${e.message}"
            false
        }
    }

    /** Pairing QR payload containing the versioned nsec URI and current relay hints. */
    fun identityQRPayload(): String = engine.identityQRPayload()

    /** Imports identity (and relay hints) decoded from a pairing QR code. */
    fun importIdentityFromQR(text: String): Boolean {
        return try {
            engine.importIdentityFromQR(text)
            identityNsec = engine.nsec
            relaysText = engine.relayText
            statusMessage = "Identity imported: ${engine.identityPubHex.take(12)}…"
            refresh()
            true
        } catch (e: Exception) {
            statusMessage = "Import failed: ${e.message}"
            false
        }
    }

    /** Checks GitHub Releases once per app start; offline or malformed responses stay silent. */
    fun checkForUpdate() {
        if (updateState !is UpdateUiState.None) return
        updateScope.launch {
            val release = withContext(Dispatchers.IO) {
                runCatching { updater.fetchLatestRelease() }.getOrNull()
            } ?: return@launch
            val available = withContext(Dispatchers.IO) {
                runCatching { updater.isUpdateAvailable(release) }.getOrDefault(false)
            }
            if (available && updateState is UpdateUiState.None) {
                updateState = UpdateUiState.Available(release)
            }
        }
    }

    /** Downloads the offered release APK and opens the system installer when allowed. */
    fun downloadUpdate() {
        val release = when (val state = updateState) {
            is UpdateUiState.Available -> state.release
            is UpdateUiState.Failed -> state.release
            else -> return
        }
        updateJob?.cancel()
        updateState = UpdateUiState.Downloading(release, null)
        updateJob = updateScope.launch {
            try {
                withContext(Dispatchers.IO) {
                    val checkActive: () -> Boolean = { isActive }
                    updater.downloadApk(
                        apkUrl = release.apkUrl,
                        shouldContinue = checkActive,
                        onProgress = { percent ->
                            updateScope.launch {
                                val current = updateState
                                if (current is UpdateUiState.Downloading &&
                                    current.release == release &&
                                    (current.progressPercent == null || percent > current.progressPercent)
                                ) {
                                    updateState = current.copy(progressPercent = percent)
                                }
                            }
                        },
                    )
                }
                val canInstall = withContext(Dispatchers.IO) { updater.canInstallPackages() }
                if (canInstall) {
                    openInstaller(release)
                } else {
                    updateState = UpdateUiState.NeedsPermission(release)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                updateState = UpdateUiState.Failed(release, e.message ?: "Update failed")
            }
        }
    }

    private suspend fun openInstaller(release: UpdateRelease) {
        val result = withContext(Dispatchers.IO) { runCatching { updater.launchInstaller() } }
        result.fold(
            onSuccess = { updateState = UpdateUiState.None },
            onFailure = { updateState = UpdateUiState.Failed(release, it.message ?: "Could not open installer") },
        )
    }

    /** Opens the system "install unknown apps" screen for this app. */
    fun openInstallPermissionSettings() {
        val release = (updateState as? UpdateUiState.NeedsPermission)?.release ?: return
        try {
            updater.openInstallPermissionSettings()
        } catch (e: Exception) {
            updateState = UpdateUiState.Failed(release, e.message ?: "Could not open settings")
        }
    }

    /** Retries installer launch when returning from the install-permission settings screen. */
    fun onAppResumed() {
        val state = updateState as? UpdateUiState.NeedsPermission ?: return
        if (!updater.canInstallPackages()) return
        updateJob?.cancel()
        updateJob = updateScope.launch {
            try {
                openInstaller(state.release)
            } catch (e: Exception) {
                updateState = UpdateUiState.Failed(state.release, e.message ?: "Could not open installer")
            }
        }
    }

    /** Hides the update prompt and cancels an in-flight download. */
    fun dismissUpdate() {
        updateState = UpdateUiState.None
        updateJob?.cancel()
        updateJob = null
    }

    fun relaySummary(): String {
        val s = lastSummary ?: return ""
        return s.relays.joinToString("\n") { r: RelayStatus ->
            val pub = if (r.publishAttempts > 0) "pub ${r.publishSuccesses}/${r.publishAttempts}" else "pub -"
            val fetch = if (r.fetchOk) "fetch ok (${r.fetchedEvents})" else "fetch fail: ${r.fetchError ?: "-"}"
            "${r.relay}  [$pub, $fetch]"
        }
    }
}
