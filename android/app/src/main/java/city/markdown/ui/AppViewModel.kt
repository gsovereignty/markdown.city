package city.markdown.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.core.Blossom
import city.markdown.core.ClientGateResult
import city.markdown.core.PublicCompare
import city.markdown.core.PublicPublishState
import city.markdown.core.PublicPublishStore
import city.markdown.core.ClientStateRules
import city.markdown.core.DeletedNoteSummary
import city.markdown.core.DeviceActor
import city.markdown.core.Note
import city.markdown.core.NoteDiff
import city.markdown.core.NoteDiffBuilder
import city.markdown.core.NoteHistory
import city.markdown.core.NoteHistoryEntry
import city.markdown.core.NoteVersion
import city.markdown.core.PublicDocument
import city.markdown.core.RelayClient
import city.markdown.core.RelayStatus
import city.markdown.core.RelayTransport
import city.markdown.core.Sidecar
import city.markdown.core.SyncEngine
import city.markdown.core.SyncSettings
import city.markdown.core.SyncSummary
import city.markdown.core.InboxAppend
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

/** One live delivery progress row (pending/ok/error) summarised from publish progress events. */
data class PublishProgressRow(
    val key: String,
    val label: String,
    val status: String,
    val error: String? = null,
)

class AppViewModel(
    private val store: AndroidSQLiteStore,
    private val prefs: DisplayPrefs,
    private val updater: AppUpdater,
    private val einkDetected: Boolean = EinkDetector.autoDetect(),
    private val publicTransport: RelayTransport? = null,
    private val syncTransport: RelayTransport? = null,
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
    /** Per-device local setting: open existing notes in Edit mode (default true). */
    private var openNotesInEditModeState by mutableStateOf(true)
    val openNotesInEditMode: Boolean get() = openNotesInEditModeState
    /** Per-device local setting: foreground sync after closing a note edited in this session (default true). */
    private var autoSyncOnCloseState by mutableStateOf(true)
    val autoSyncOnClose: Boolean get() = autoSyncOnCloseState
    /** True when the selected note has an unpublished outbox row ("queued for sync"). */
    var selectedHasPendingOutbox by mutableStateOf(false)
        private set
    /** Incremented on every search query change/clear so the list can reset scroll to top. */
    var searchResetTick by mutableStateOf(0)
        private set
    /** Quick-append inbox dialog state. */
    var showQuickInbox by mutableStateOf(false)
        private set
    var quickInboxText by mutableStateOf("")
    var quickInboxError by mutableStateOf("")
        private set
    /** True while the editor holds a new note that has not been persisted yet. */
    var isNewNoteDraft by mutableStateOf(false)
        private set
    /** Incremented whenever a different note/document is opened so editors can reset to the top. */
    var editorSession by mutableStateOf(0)
        private set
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
    var showPublishConfirm by mutableStateOf(false)
        private set
    var publishingPublicNote by mutableStateOf(false)
        private set
    var publishRetryingFailed by mutableStateOf(false)
        private set
    var publishResult by mutableStateOf<PublicDocument.PublishResult?>(null)
        private set
    var showPublishResult by mutableStateOf(false)
        private set
    var showPublishBlocked by mutableStateOf(false)
        private set
    var publishSummary by mutableStateOf("")
    var publishCover by mutableStateOf("")
    var publishLanguage by mutableStateOf("")
    var publishMetaError by mutableStateOf<String?>(null)
        private set
    var publishNormalizedMetadata by mutableStateOf<PublicDocument.PublishMetadata?>(null)
        private set
    var publishState by mutableStateOf<PublicPublishState?>(null)
        private set
    var publishComparison by mutableStateOf<PublicCompare.PublishedDiffSummary?>(null)
        private set
    var publishProgress by mutableStateOf<List<PublicDocument.PublishProgress>>(emptyList())
        private set
    var publishRetryError by mutableStateOf<String?>(null)
        private set
    var uploadingImage by mutableStateOf(false)
        private set
    var mediaServers by mutableStateOf<List<String>>(emptyList())
        private set
    var mediaListDirty by mutableStateOf(false)
        private set
    var mediaListLastSyncedAt by mutableStateOf<Long?>(null)
        private set
    private val publishProgressLock = Any()
    private var publishProgressEvents = ArrayList<PublicDocument.PublishProgress>()
    private var publishingNoteId: String? = null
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
    /** Identity of the document currently loaded in the editor (null for no note, "__new__" for a new draft). */
    private var editorDocumentKey: String? = null
    /** Note id whose open session created a local Note Operation (for close-triggered auto-sync). */
    private var sessionLocalChangeNoteId: String? = null
    /** Deferred auto-sync request when a close happened while another sync was running. */
    private var autoSyncDeferred = false
    /** Number of draft saves that happened while a sync was in flight (queued for next sync). */
    private var savedDuringSyncCount = 0

    init {
        val priv = SyncEngine.loadOrCreateIdentity(store)
        engine = SyncEngine(store, priv)
        relaysText = engine.relayText
        identityNsec = engine.nsec
        metaSharingEnabled = engine.metaSharingEnabled
        openNotesInEditModeState = (store.getSetting(OPEN_NOTES_IN_EDIT_KEY) ?: "1") != "0"
        autoSyncOnCloseState = (store.getSetting(AUTO_SYNC_ON_CLOSE_KEY) ?: "1") != "0"
        refreshMediaState()
        lastSummary = engine.loadLastSync()
        lastSummary?.let { statusMessage = summaryMessage(it) }
        refresh()
        checkForUpdate()
    }

    override fun onCleared() {
        updateScope.cancel()
        store.close()
    }

    /** True when an existing note or an unsaved new-note draft is open in the editor. */
    val hasOpenEditor: Boolean get() = selectedId != null || isNewNoteDraft

    /** True when the editor fields differ from the baseline last loaded/saved for this note. */
    val isDirty: Boolean
        get() {
            if (!hasOpenEditor) return false
            return draftTitle != loadedTitle || draftBody != loadedBody || draftTags != loadedTags
        }

    enum class EditorSaveState { NONE, UNSAVED, SAVED_QUEUED, SAVED_SYNCED }

    val saveState: EditorSaveState
        get() = when {
            !hasOpenEditor -> EditorSaveState.NONE
            isDirty -> EditorSaveState.UNSAVED
            isNewNoteDraft -> EditorSaveState.NONE
            selectedHasPendingOutbox -> EditorSaveState.SAVED_QUEUED
            else -> EditorSaveState.SAVED_SYNCED
        }

    val saveStateLabel: String
        get() = when (saveState) {
            EditorSaveState.NONE -> ""
            EditorSaveState.UNSAVED -> "Unsaved changes"
            EditorSaveState.SAVED_QUEUED -> "Saved ✓ · queued for sync"
            EditorSaveState.SAVED_SYNCED -> "Saved ✓ · synced"
        }

    val saveButtonTitle: String
        get() = when {
            !hasOpenEditor -> "Save"
            isDirty -> "Save"
            else -> "Saved ✓"
        }

    private fun refreshSaveState() {
        val id = selectedId
        selectedHasPendingOutbox = if (id == null) false else try { store.hasPendingOutbox(id) } catch (e: Exception) { false }
    }

    fun setOpenNotesInEditMode(enabled: Boolean) {
        try {
            store.setSetting(OPEN_NOTES_IN_EDIT_KEY, if (enabled) "1" else "0")
            openNotesInEditModeState = enabled
            statusMessage = if (enabled) "Notes open in Edit mode by default." else "Notes open in Reading mode by default."
        } catch (e: Exception) {
            statusMessage = "Settings failed: ${e.message}"
        }
    }

    fun setAutoSyncOnClose(enabled: Boolean) {
        try {
            store.setSetting(AUTO_SYNC_ON_CLOSE_KEY, if (enabled) "1" else "0")
            autoSyncOnCloseState = enabled
            statusMessage = if (enabled) "Sync automatically when closing an edited note." else "Sync is manual only."
        } catch (e: Exception) {
            statusMessage = "Settings failed: ${e.message}"
        }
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
        refreshSaveState()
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
            sessionLocalChangeNoteId = null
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
        searchResetTick++
        refresh()
    }

    /** Clears the search query and resets list paging/scroll to the top in default order. */
    fun clearSearch() {
        searchText = ""
        listPage = 0
        searchResetTick++
        refresh()
    }

    private fun beginEditorDocument(key: String?) {
        if (editorDocumentKey == key) return
        editorDocumentKey = key
        editorSession++
    }

    fun loadDraft(id: String?) {
        if (id == null && isNewNoteDraft) {
            // Keep the in-memory new-note draft; it has no store row yet.
            refreshSelectedMeta()
            refreshSaveState()
            return
        }
        val n = id?.let { store.getNote(it) }
        if (n == null || n.deleted) {
            beginEditorDocument(null)
            draftTitle = ""; draftBody = ""; draftTags = ""
            loadedTitle = ""; loadedBody = ""; loadedTags = ""
        } else {
            beginEditorDocument(id)
            draftTitle = n.title; draftBody = n.body; draftTags = n.tags.joinToString(", ")
            loadedTitle = draftTitle; loadedBody = draftBody; loadedTags = draftTags
        }
        refreshSelectedMeta()
        refreshSaveState()
    }

    fun parsedTags(): List<String> = draftTags.split(",").map { it.trim() }.filter { it.isNotEmpty() }

    fun newNote() {
        createNewNote(suppressAutoSync = false)
    }

    private fun createNewNote(suppressAutoSync: Boolean) {
        val hadPreviousSessionChange = sessionLocalChangeNoteId != null
        sessionLocalChangeNoteId = null
        isNewNoteDraft = true
        selectedId = null
        draftTitle = ""
        draftBody = ""
        draftTags = ""
        loadedTitle = ""
        loadedBody = ""
        loadedTags = ""
        readingMode = false
        setReaderAnchor(0, 0)
        beginEditorDocument("__new__")
        searchText = ""
        listPage = 0
        refresh()
        screen = "editor"
        statusMessage = "New note — not saved yet"
        if (hadPreviousSessionChange && !suppressAutoSync && autoSyncOnClose) requestAutoSync()
    }

    fun openNote(id: String) {
        openNoteInternal(id, suppressAutoSync = false)
    }

    private fun openNoteInternal(id: String, suppressAutoSync: Boolean) {
        val hadPreviousSessionChange = sessionLocalChangeNoteId != null
        sessionLocalChangeNoteId = null
        isNewNoteDraft = false
        selectedId = id
        loadDraft(id)
        readingMode = !openNotesInEditMode
        setReaderAnchor(0, 0)
        screen = "editor"
        if (hadPreviousSessionChange && !suppressAutoSync && autoSyncOnClose) requestAutoSync()
    }

    /** Opens a note from the list; asks before discarding unsaved edits of the open note. */
    fun requestOpenNote(id: String) {
        if (screen == "editor" && id == selectedId) return
        if (isDirty) {
            pending = PendingAction.Open(id)
            showUnsavedDialog = true
        } else {
            openNoteInternal(id, suppressAutoSync = false)
        }
    }

    /** Top-bar Back: asks before discarding unsaved edits. */
    fun requestBackToList() {
        if (isDirty) {
            pending = PendingAction.Back
            showUnsavedDialog = true
        } else {
            goToListInternal(suppressAutoSync = false)
        }
    }

    private fun goToList() {
        goToListInternal(suppressAutoSync = false)
    }

    private fun goToListInternal(suppressAutoSync: Boolean) {
        val hadLocalChange = sessionLocalChangeNoteId != null
        val hadNewDraft = isNewNoteDraft
        sessionLocalChangeNoteId = null
        isNewNoteDraft = false
        screen = "list"
        selectedId = null
        readingMode = false
        historyPreviewOpId = null
        if (hadNewDraft) loadDraft(null)
        refresh()
        if (hadLocalChange && !suppressAutoSync && autoSyncOnClose) requestAutoSync()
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
        performPending(suppressAutoSync = true)
    }

    fun cancelPending() {
        showUnsavedDialog = false
        pending = PendingAction.None
    }

    private fun performPending(suppressAutoSync: Boolean = false) {
        val action = pending
        pending = PendingAction.None
        when (action) {
            is PendingAction.Open -> openNoteInternal(action.id, suppressAutoSync)
            PendingAction.Back -> goToListInternal(suppressAutoSync)
            PendingAction.None -> {}
        }
    }

    private fun requestAutoSync() {
        if (syncing) autoSyncDeferred = true else syncNow(updateScope)
    }

    fun saveDraft(): Boolean {
        val tags = parsedTags()
        val trimmedBody = draftBody.trim()
        if (isNewNoteDraft) {
            if (trimmedBody.isEmpty() && tags.isEmpty()) {
                statusMessage = "Add some text before saving."
                return false
            }
            val derivedTitle = deriveMarkdownTitle(draftBody)
            val title = derivedTitle.ifEmpty { "Untitled" }
            return try {
                val created = engine.createNote(title, draftBody, tags)
                sessionLocalChangeNoteId = created.id
                isNewNoteDraft = false
                selectedId = created.id
                draftTitle = title
                editorDocumentKey = created.id
                loadDraft(created.id)
                refresh()
                if (syncing) {
                    savedDuringSyncCount++
                    statusMessage = "Saved ✓ · queued for sync (sync in progress — publishes on next sync)"
                } else {
                    statusMessage = "Saved ✓ (queued for sync)"
                }
                true
            } catch (e: Exception) {
                statusMessage = "Save failed: ${e.message}"
                false
            }
        }
        val id = selectedId ?: return false
        val existing = store.getNote(id)
        if (existing == null || existing.deleted) {
            statusMessage = "This note was deleted on another device."
            refresh()
            return false
        }
        if (trimmedBody.isEmpty() && tags.isEmpty() && existing.body.isNotBlank()) {
            statusMessage = "Can't save an empty note. Add text or delete it."
            return false
        }
        // The stored title is kept for sync compatibility, but the user never edits it directly:
        // derive it from the markdown heading (or first line) whenever the note is saved.
        val derivedTitle = deriveMarkdownTitle(draftBody)
        val title = derivedTitle.ifEmpty { existing.title.ifEmpty { "Untitled" } }
        draftTitle = title
        if (existing.title == title && existing.body == draftBody && existing.tags == tags) {
            loadedTitle = title; loadedBody = draftBody; loadedTags = draftTags
            refreshSaveState()
            statusMessage = "No changes to save"
            return true
        }
        return try {
            engine.updateNote(id, title, draftBody, tags)
            sessionLocalChangeNoteId = id
            loadDraft(id)
            refresh()
            if (syncing) {
                savedDuringSyncCount++
                statusMessage = "Saved ✓ · queued for sync (sync in progress — publishes on next sync)"
            } else {
                statusMessage = "Saved ✓ (queued for sync)"
            }
            true
        } catch (e: Exception) {
            statusMessage = "Save failed: ${e.message}"
            false
        }
    }

    fun deleteSelected() {
        if (isNewNoteDraft) {
            isNewNoteDraft = false
            selectedId = null
            loadDraft(null)
            refresh()
            readingMode = false
            setReaderAnchor(0, 0)
            screen = "list"
            statusMessage = "Discarded new note."
            return
        }
        val id = selectedId ?: return
        try {
            engine.deleteNote(id)
            sessionLocalChangeNoteId = id
            selectedId = null
            loadDraft(null)
            refresh()
            readingMode = false
            setReaderAnchor(0, 0)
            screen = "list"
            statusMessage = "Deleted (tombstone queued for sync)"
            closeSessionAndMaybeAutoSync(suppress = false)
        } catch (e: Exception) {
            statusMessage = "Delete failed: ${e.message}"
        }
    }

    private fun closeSessionAndMaybeAutoSync(suppress: Boolean) {
        val hadLocalChange = sessionLocalChangeNoteId != null
        sessionLocalChangeNoteId = null
        if (hadLocalChange && !suppress && autoSyncOnClose) requestAutoSync()
    }

    fun presentQuickInbox() {
        quickInboxText = ""
        quickInboxError = ""
        showQuickInbox = true
    }

    fun cancelQuickInbox() {
        showQuickInbox = false
        quickInboxError = ""
    }

    fun submitQuickInbox() {
        if (quickAppendInbox(quickInboxText)) {
            showQuickInbox = false
            quickInboxText = ""
            quickInboxError = ""
        } else {
            quickInboxError = statusMessage
        }
    }

    /** Appends plain text to the newest note titled inbox, else tagged inbox, else creates one. */
    fun quickAppendInbox(text: String): Boolean {
        val normalized = InboxAppend.normalize(text)
        if (normalized == null) {
            statusMessage = "Enter inbox text first."
            return false
        }
        return try {
            val target = InboxAppend.resolveInboxTarget(store.listNotes()) { deriveMarkdownTitle(it.body) }
            if (target != null) {
                appendInboxToExisting(target, normalized)
            } else {
                val body = InboxAppend.appendItem(InboxAppend.HEADING, normalized)
                    ?: (InboxAppend.HEADING + "\n" + normalized)
                val created = engine.createNote(InboxAppend.NOTE_TITLE, body, emptyList())
                searchText = ""
                listPage = 0
                refresh()
                val title = created.title.ifEmpty { InboxAppend.NOTE_TITLE }
                statusMessage = "Added to inbox ($title, queued for sync)"
                true
            }
        } catch (e: Exception) {
            statusMessage = "Add to inbox failed: ${e.message}"
            false
        }
    }

    private fun appendInboxToExisting(target: Note, normalized: String): Boolean {
        val isOpen = target.id == selectedId
        if (isOpen && isDirty) {
            val appended = InboxAppend.appendItem(draftBody, normalized) ?: return false
            draftBody = appended
            saveDraft()
            if (isDirty) return false
            val title = draftTitle.ifEmpty { InboxAppend.NOTE_TITLE }
            statusMessage = "Added to inbox ($title, queued for sync)"
            return true
        }
        val fresh = store.getNote(target.id)
        if (fresh == null || fresh.deleted) {
            statusMessage = "Inbox note no longer exists. Try again."
            refresh()
            return false
        }
        val newBody = InboxAppend.appendItem(fresh.body, normalized) ?: return false
        val derived = deriveMarkdownTitle(newBody)
        val title = derived.ifEmpty { fresh.title.ifEmpty { InboxAppend.NOTE_TITLE } }
        engine.updateNote(fresh.id, title, newBody, fresh.tags)
        if (isOpen) sessionLocalChangeNoteId = fresh.id
        if (isOpen) loadDraft(fresh.id)
        refresh()
        statusMessage = "Added to inbox ($title, queued for sync)"
        return true
    }

    // MARK: public document publishing (NIP-23, signed with the app identity key)

    /** Write relays targeted by a public publish (the app's configured outbox relays). */
    val publishWriteRelays: List<String>
        get() = engine.relayEntries.filter { it.write }.map { it.url }

    val publishBusyMessage: String
        get() = if (publishRetryingFailed) {
            "Retrying failed relays and media servers with the same signed event…"
        } else {
            "Publishing to ${publishWriteRelays.size} relay(s)…"
        }

    val publishDisplayTitle: String
        get() = versionDisplayTitle(draftBody, draftTitle)

    val publishConfirmMessage: String
        get() {
            val relays = publishWriteRelays
            val relaysText = if (relays.isEmpty()) {
                "No write relays are configured; add one in Settings before publishing."
            } else {
                "Write relays: " + relays.joinToString(", ")
            }
            return "Publishing “$publishDisplayTitle” makes its title, body, and tags public to anyone who has the link or queries public relays. It will be signed with this app's identity key ${engine.npub}. $relaysText Public posts can be copied and cached by relays; deleting the note in Markdown City does not remove published copies."
        }

    /** Live publish progress rows in arrival order (pending/ok/error per relay and media destination). */
    val publishProgressRows: List<PublishProgressRow>
        get() {
            val events = publishProgress
            val rows = ArrayList<PublishProgressRow>()
            val index = HashMap<String, Int>()
            fun setRow(key: String, label: String, status: String, error: String?) {
                val at = index[key]
                if (at != null) {
                    rows[at] = PublishProgressRow(key, label, status, error)
                    return
                }
                index[key] = rows.size
                rows.add(PublishProgressRow(key, label, status, error))
            }
            for (event in events) {
                when (event) {
                    is PublicDocument.PublishProgress.Relay -> {
                        val status = if (event.status == "start") "pending" else event.status
                        setRow("relay:" + event.relay, event.relay, status, if (event.status == "error") event.error else null)
                    }
                    is PublicDocument.PublishProgress.Media -> {
                        val status = if (event.status == "start") "pending" else event.status
                        setRow(
                            "media:" + event.server + ":" + event.sha256,
                            event.server + " · " + event.sha256.take(12),
                            status,
                            if (event.status == "error") event.error else null,
                        )
                    }
                    is PublicDocument.PublishProgress.LookupDone -> {}
                }
            }
            return rows
        }

    /** True when the confirm dialog may publish (metadata valid and a note is open). */
    val publishCanConfirm: Boolean
        get() = publishNormalizedMetadata != null && selectedId != null

    /** Normalized Blossom servers used for upload and mirroring. */
    val effectiveMediaServers: List<String>
        get() = Blossom.normalizeServerList(mediaServers, Blossom.UrlOptions(engine.allowLoopbackBlossom))

    /** Image references detected in the body and cover field for the publish confirmation preview. */
    data class PublishImagePreview(
        val blossom: List<Blossom.ImageReference>,
        val nonBlossom: List<String>,
        val servers: List<String>,
    )

    val publishImagePreview: PublishImagePreview
        get() {
            val cover = publishCover.trim()
            val refs = try {
                Blossom.extractImageReferences(draftBody, if (cover.isNotEmpty()) listOf(cover) else emptyList())
            } catch (e: Exception) {
                Blossom.ExtractedImageReferences(emptyList(), emptyList())
            }
            return PublishImagePreview(refs.blossom, refs.nonBlossom, effectiveMediaServers)
        }

    private fun revalidatePublishMetadata() {
        val input = PublicDocument.PublishMetadataInput(publishSummary, publishCover, publishLanguage)
        val allow = engine.allowLoopbackBlossom
        try {
            val meta = PublicDocument.normalizePublishMetadata(input, allow)
            publishMetaError = null
            publishNormalizedMetadata = meta
        } catch (e: PublicDocument.PublicPublishException) {
            publishMetaError = e.message
            publishNormalizedMetadata = null
        }
        val snapshot = publishState
        publishComparison = if (snapshot != null) {
            try {
                PublicCompare.comparePublishedState(snapshot, draftTitle, draftBody, parsedTags(), input, allow)
            } catch (e: Exception) {
                try {
                    PublicCompare.comparePublishedState(snapshot, draftTitle, draftBody, parsedTags(), null, allow)
                } catch (e2: Exception) {
                    null
                }
            }
        } else {
            null
        }
    }

    /** Updates optional publish metadata fields and re-validates them live. */
    fun updatePublishMetadata(summary: String? = null, cover: String? = null, language: String? = null) {
        if (summary != null) publishSummary = summary
        if (cover != null) publishCover = cover
        if (language != null) publishLanguage = language.lowercase()
        revalidatePublishMetadata()
    }

    /** Asks to publish the open note publicly. Dirty drafts must be saved first. */
    fun requestPublishPublic() {
        val id = selectedId
        val note = id?.let { store.getNote(it) }
        if (id == null || note == null || note.deleted) {
            statusMessage = "This note can't be published."
            return
        }
        if (isDirty) {
            statusMessage = "Save your changes before publishing."
            showPublishBlocked = true
            return
        }
        val stored = PublicPublishStore.getMetadata(store, id, engine.allowLoopbackBlossom)
        publishSummary = stored.summary
        publishCover = stored.image
        publishLanguage = stored.language
        publishState = PublicPublishStore.getState(store, id)
        publishRetryError = null
        synchronized(publishProgressLock) {
            publishProgressEvents = ArrayList()
            publishProgress = emptyList()
        }
        revalidatePublishMetadata()
        showPublishConfirm = true
    }

    fun dismissPublishBlocked() {
        showPublishBlocked = false
    }

    fun cancelPublishPublic() {
        showPublishConfirm = false
    }

    /** Restores the last published body/tags into the editable draft and closes the dialog (not saved). */
    fun loadPublishedVersionIntoEditor() {
        val snapshot = publishState ?: return
        if (selectedId == null) return
        draftBody = snapshot.body
        draftTags = snapshot.tags.joinToString(", ")
        readingMode = false
        showPublishConfirm = false
        statusMessage = "Loaded the published version into the draft — save to keep it."
    }

    fun confirmPublishPublic() {
        val id = selectedId ?: return
        val meta = publishNormalizedMetadata
        if (meta == null) {
            statusMessage = publishMetaError ?: "Publish details are invalid."
            return
        }
        showPublishConfirm = false
        startPublishPublic(id, PublicDocument.PublishMetadataInput(meta.summary, meta.image, meta.language))
    }

    private fun currentPublishMetadataInput(): PublicDocument.PublishMetadataInput {
        val meta = publishNormalizedMetadata
        if (meta != null) return PublicDocument.PublishMetadataInput(meta.summary, meta.image, meta.language)
        val id = publishingNoteId ?: selectedId
        val stored = if (id != null) PublicPublishStore.getMetadata(store, id, engine.allowLoopbackBlossom) else PublicDocument.PublishMetadata()
        return PublicDocument.PublishMetadataInput(stored.summary, stored.image, stored.language)
    }

    fun retryPublishPublic() {
        if (publishingPublicNote) return
        val id = publishingNoteId ?: selectedId ?: return
        startPublishPublic(id, currentPublishMetadataInput())
    }

    private fun progressHandler(): (PublicDocument.PublishProgress) -> Unit = { event ->
        synchronized(publishProgressLock) { publishProgressEvents.add(event) }
        updateScope.launch(Dispatchers.Main.immediate) {
            publishProgress = synchronized(publishProgressLock) { publishProgressEvents.toList() }
        }
    }

    private fun startPublishPublic(noteId: String, metadataInput: PublicDocument.PublishMetadataInput) {
        if (publishingPublicNote) return
        val note = store.getNote(noteId)
        if (note == null || note.deleted) {
            val result = PublicDocument.failure("invalid-note", "This note was deleted or is no longer available.")
            publishResult = result
            showPublishResult = true
            statusMessage = result.message
            return
        }
        publishingNoteId = noteId
        publishingPublicNote = true
        publishRetryingFailed = false
        showPublishResult = false
        publishResult = null
        publishRetryError = null
        synchronized(publishProgressLock) {
            publishProgressEvents = ArrayList()
            publishProgress = emptyList()
        }
        statusMessage = "Publishing publicly…"
        val identityPriv = engine.identityPriv
        val relays = publishWriteRelays
        val transport = publicTransport ?: RelayClient()
        val nowMs = System.currentTimeMillis()
        val allowLoopback = engine.allowLoopbackBlossom
        val mediaServersSnapshot = engine.readMediaServers()
        val onProgress = progressHandler()
        updateScope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val meta = try {
                        PublicPublishStore.setMetadata(store, noteId, metadataInput, allowLoopback)
                    } catch (e: PublicDocument.PublicPublishException) {
                        return@withContext PublicDocument.failure(e.code, e.message)
                    }
                    val res = PublicDocument.publish(
                        note = note,
                        identityPriv = identityPriv,
                        writeRelays = relays,
                        transport = transport,
                        nowMs = nowMs,
                        metadata = PublicDocument.PublishMetadataInput(meta.summary, meta.image, meta.language),
                        mediaServers = mediaServersSnapshot,
                        allowLoopback = allowLoopback,
                        onProgress = onProgress,
                    )
                    if (res.ok) {
                        PublicPublishStore.saveState(
                            store = store,
                            noteId = noteId,
                            title = note.title,
                            body = note.body,
                            tags = note.tags,
                            metadata = meta,
                            result = res,
                            publishedLocallyAt = System.currentTimeMillis(),
                        )
                    }
                    res
                }
                publishResult = result
                showPublishResult = true
                if (result.ok) {
                    publishState = PublicPublishStore.getState(store, noteId)
                    val failedRelays = result.relays.count { !it.ok }
                    val failedMedia = result.media.count { !it.ok }
                    statusMessage = when {
                        result.unchanged -> "Already published — no changes."
                        failedRelays > 0 || failedMedia > 0 -> "Published publicly, but some destinations missed it."
                        else -> "Published publicly — copy the share link."
                    }
                } else {
                    statusMessage = result.message
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val result = PublicDocument.failure("publish-failed", e.message ?: "Couldn't publish to any relay.")
                publishResult = result
                showPublishResult = true
                statusMessage = result.message
            } finally {
                publishingPublicNote = false
                publishRetryingFailed = false
            }
        }
    }

    /** Retries only the failed relay and media destinations of a successful publish with the exact same event. */
    fun retryFailedPublishRelays() {
        if (publishingPublicNote) return
        val result = publishResult ?: return
        if (!result.ok || result.unchanged) return
        val failedRelays = result.relays.any { !it.ok }
        val failedMedia = result.media.any { !it.ok }
        if (!failedRelays && !failedMedia) return
        publishingPublicNote = true
        publishRetryingFailed = true
        publishRetryError = null
        synchronized(publishProgressLock) {
            publishProgressEvents = ArrayList()
            publishProgress = emptyList()
        }
        statusMessage = if (failedRelays) "Retrying failed relays…" else "Retrying failed media…"
        val transport = publicTransport ?: RelayClient()
        val eventJson = result.eventJson
        val previous = result.relays
        val previousMedia = result.media
        val expectedD = result.d
        val expectedPubkey = engine.identityPubHex
        val identityPriv = engine.identityPriv
        val allowLoopback = engine.allowLoopbackBlossom
        val onProgress = progressHandler()
        updateScope.launch {
            try {
                val next = withContext(Dispatchers.IO) {
                    PublicDocument.retry(
                        eventJson = eventJson,
                        previousRelays = previous,
                        transport = transport,
                        expectedPubkey = expectedPubkey,
                        expectedD = expectedD,
                        previousMedia = previousMedia,
                        identityPriv = identityPriv,
                        allowLoopback = allowLoopback,
                        onProgress = onProgress,
                    )
                }
                publishResult = next
                showPublishResult = true
                if (next.ok) {
                    val noteId = expectedD
                    val updatedState = withContext(Dispatchers.IO) {
                        val note = store.getNote(noteId)
                        val existing = PublicPublishStore.getState(store, noteId)
                        val metadata = PublicPublishStore.getMetadata(store, noteId, allowLoopback)
                        if (note != null && !note.deleted) {
                            PublicPublishStore.saveState(
                                store, noteId, note.title, note.body, note.tags, metadata, next, System.currentTimeMillis(),
                            )
                        } else if (existing != null) {
                            PublicPublishStore.saveState(
                                store, noteId, existing.title, existing.body, existing.tags,
                                existing.metadata, next, System.currentTimeMillis(),
                            )
                        } else {
                            null
                        }
                    }
                    if (updatedState != null) publishState = updatedState
                    val remainingRelays = next.relays.count { !it.ok }
                    val remainingMedia = next.media.count { !it.ok }
                    statusMessage = if (remainingRelays == 0 && remainingMedia == 0) {
                        "All relays and media servers received this document."
                    } else {
                        val parts = ArrayList<String>()
                        if (remainingRelays > 0) parts.add("$remainingRelays relay(s)")
                        if (remainingMedia > 0) parts.add("$remainingMedia media destination(s)")
                        "Still missing " + parts.joinToString(" and ") + "."
                    }
                } else {
                    statusMessage = next.message
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                publishRetryError = e.message ?: "Couldn't retry this publish."
                statusMessage = publishRetryError ?: "Couldn't retry this publish."
            } finally {
                publishingPublicNote = false
                publishRetryingFailed = false
            }
        }
    }

    fun closePublishResult() {
        if (publishingPublicNote) return
        showPublishResult = false
        publishResult = null
        publishRetryError = null
    }

    // MARK: Blossom media servers and editor image upload

    fun refreshMediaState() {
        mediaServers = try { engine.readMediaServers() } catch (e: Exception) { emptyList() }
        mediaListDirty = engine.mediaListDirty
        mediaListLastSyncedAt = engine.mediaListLastSyncedAt
    }

    /** Last-synced/pending status for the ordered Blossom server list. */
    val mediaSyncStatusText: String
        get() = when {
            mediaListDirty -> "Pending Sync — your media server list publishes on the next Sync."
            mediaListLastSyncedAt != null -> "Last synced: ${formatDate(mediaListLastSyncedAt!!)}"
            else -> "Not synced yet. Sync to share your media server list."
        }

    /** Saves the ordered Blossom server list through the engine (validates URLs and bounds). */
    fun saveMediaServers(servers: List<String>): Boolean {
        return try {
            val cleaned = engine.setMediaServers(servers)
            refreshMediaState()
            statusMessage = if (cleaned.isEmpty()) "Media servers cleared." else "Media servers saved (${cleaned.size})"
            true
        } catch (e: Exception) {
            statusMessage = "Media server update failed: ${e.message}"
            refreshMediaState()
            false
        }
    }

    /** Uploads picked image bytes to the configured Blossom servers and inserts Markdown at [cursor]. */
    fun uploadImageForEditor(bytes: ByteArray, mime: String?, cursor: Int?) {
        if (uploadingImage) return
        val noteId = selectedId
        if (noteId == null) {
            statusMessage = "Open a note before adding an image."
            return
        }
        val servers = engine.readMediaServers()
        if (servers.isEmpty()) {
            statusMessage = "No Blossom media servers are configured. Add an HTTPS Blossom server in Settings → Media servers (Blossom)."
            return
        }
        val identityPriv = engine.identityPriv
        val allowLoopback = engine.allowLoopbackBlossom
        // Android providers may omit or non-canonicalize the MIME type; fall back to magic bytes.
        val resolvedMime = Blossom.normalizeImageMime(mime) ?: Blossom.detectImageMime(bytes)
        uploadingImage = true
        statusMessage = "Uploading image…"
        updateScope.launch {
            try {
                val uploaded = withContext(Dispatchers.IO) {
                    Blossom.uploadToAnyServer(
                        servers = servers,
                        bytes = bytes,
                        declaredMime = resolvedMime,
                        identityPriv = identityPriv,
                        options = Blossom.RequestOptions(allowLoopback = allowLoopback),
                    )
                }
                if (selectedId == noteId) {
                    val text = draftBody
                    val markdown = "![image](${uploaded.url})"
                    val pos = (cursor ?: text.length).coerceIn(0, text.length)
                    draftBody = text.substring(0, pos) + markdown + text.substring(pos)
                    statusMessage = "Image uploaded to ${uploaded.server} and inserted into the draft."
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                statusMessage = e.message ?: "Couldn't upload the image."
            } finally {
                uploadingImage = false
            }
        }
    }

    fun markShareLinkCopied() {
        statusMessage = "Share link copied to clipboard."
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
        savedDuringSyncCount = 0
        statusMessage = "Syncing with ${engine.relayURLs.size} relay(s)…"
        val openedId = if (screen == "editor") selectedId else null
        val relaysBeforeSync = engine.relayText
        scope.launch {
            try {
                val summary = withContext(Dispatchers.IO) { engine.sync(syncTransport ?: RelayClient()) }
                syncing = false
                val savedDuring = savedDuringSyncCount
                savedDuringSyncCount = 0
                lastSummary = summary
                if (relaysText == relaysBeforeSync) relaysText = engine.relayText
                refreshMediaState()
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
                if (savedDuring > 0) {
                    val noun = if (savedDuring == 1) "edit" else "edits"
                    msg += " · $savedDuring $noun saved during sync queued for next sync"
                }
                msg += relayReplacementSuffix(summary)
                statusMessage = msg
            } catch (e: Exception) {
                savedDuringSyncCount = 0
                statusMessage = "Sync error: ${e.message}"
            } finally {
                syncing = false
            }
            if (autoSyncDeferred) {
                autoSyncDeferred = false
                syncNow(scope)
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

    private companion object {
        const val OPEN_NOTES_IN_EDIT_KEY = "ui_open_notes_in_edit"
        const val AUTO_SYNC_ON_CLOSE_KEY = "ui_auto_sync_on_close"
    }
}
