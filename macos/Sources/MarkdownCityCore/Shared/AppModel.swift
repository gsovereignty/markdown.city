import Foundation
import Combine

@MainActor
public final class AppModel: ObservableObject {
    public let store: SQLiteStore
    public let engine: SyncEngine
    private let clipboard: (String) -> Void

    @Published public var notes: [Note] = []
    @Published public var selectedId: String?
    /// Existing notes open straight into Reading; new notes open in Edit so they can be typed into.
    @Published public var readingMode: Bool = true
    /// Per-device local setting: open existing notes in Edit mode (default true).
    @Published public private(set) var openNotesInEditMode: Bool = true
    /// Per-device local setting: foreground sync after closing a note edited in this session (default true).
    @Published public private(set) var autoSyncOnClose: Bool = true
    /// True when the selected note has an unpublished outbox row ("queued for sync").
    @Published public private(set) var selectedHasPendingOutbox: Bool = false
    /// True while the quick-append inbox sheet/dialog is presented.
    @Published public var showQuickInbox: Bool = false
    @Published public var quickInboxText: String = ""
    @Published public var quickInboxError: String = ""
    /// True while the editor holds a new note that has not been persisted yet.
    @Published public private(set) var isNewNoteDraft: Bool = false
    /// Incremented whenever a different note/document is opened so editors can reset to the top.
    @Published public private(set) var editorSession: Int = 0

    @Published public var draftTitle: String = ""
    @Published public var draftBody: String = ""
    @Published public var draftTags: String = ""
    @Published public var searchText: String = ""
    @Published public var statusMessage: String = "Ready"
    @Published public var settingsMessage: String = ""
    @Published public var syncing: Bool = false
    @Published public var showSettings: Bool = false
    @Published public var relaysText: String = ""
    @Published public var identityNsec: String = ""
    @Published public var showNsec: Bool = false
    @Published public var lastSync: SyncSummary? = nil
    @Published public var pendingCount: Int = 0
    @Published public var showSyncDetails: Bool = false
    @Published public var showHistory: Bool = false
    @Published public var showPublishConfirm: Bool = false
    @Published public var publishingPublicNote: Bool = false
    @Published public var publishRetryingFailed: Bool = false
    @Published public var publishResult: PublicDocument.PublishResult? = nil
    @Published public var showPublishResult: Bool = false
    @Published public var showPublishBlocked: Bool = false
    @Published public var publishSummary: String = ""
    @Published public var publishCoverImage: String = ""
    @Published public var publishLanguage: String = ""
    @Published public var publishState: PublicDocument.PublishState? = nil
    @Published public var publishProgressRows: [PublishProgressRow] = []
    @Published public var mediaServers: [String] = []
    @Published public var mediaServersDraft: [String] = []
    @Published public var mediaServerInput: String = ""
    @Published public var mediaListDirty: Bool = false
    @Published public var mediaLastSyncedAt: Int64? = nil
    @Published public var uploadingImage: Bool = false
    @Published public var historyVersions: [NoteVersion] = []
    @Published public var historyEntries: [NoteHistoryEntry] = []
    /// Note whose history is open (may be a deleted note opened from Deleted notes).
    @Published public var historyNoteId: String? = nil
    /// True when the history's note projection is a delete tombstone (enables Resurrect).
    @Published public var historyNoteDeleted: Bool = false
    @Published public var historyPreviewOpId: String? = nil
    /// Deleted notes (tombstoned projections with last put content) for history/resurrect.
    @Published public var deletedNotes: [DeletedNoteSummary] = []
    /// Whether the note list shows deleted notes instead of live notes.
    @Published public var showDeletedNotes: Bool = false
    @Published public var showUnsavedDialog: Bool = false
    /// Winning mc2 sidecar (AI summary/keywords) for the selected note's current saved revision.
    @Published public var selectedMeta: Sidecar? = nil
    /// Explicit publication gate for mc2 sidecars; default off (MC2_SIDECAR_SPEC §7.1).
    @Published public var metaSharingEnabled: Bool = false
    /// Computed mc3 device roster + readiness/caught-up gate for mc2 (CLIENT_STATE_SPEC §3).
    @Published public var clientGate: ClientGateResult = ClientGateResult(
        featureId: "mc2",
        featureKnown: true,
        requiredCapabilities: ["mc2"],
        allowed: false,
        freshSync: false,
        blockers: [],
        devices: []
    )

    public var historyPreview: NoteVersion? {
        historyPreviewOpId.flatMap { id in historyVersions.first { $0.opId == id } }
    }

    public var historyPreviewEntry: NoteHistoryEntry? {
        historyPreviewOpId.flatMap { id in historyEntries.first { $0.opId == id } }
    }

    private enum PendingAction {
        case select(String?)
        case newNote
    }
    private var pendingAction: PendingAction?
    private var publishingNoteId: String?
    /// Values of the note as last loaded/saved; dirty tracking compares the editor against this
    /// baseline so a remote update won while the draft is clean can be reloaded.
    private var loadedTitle = ""
    private var loadedBody = ""
    private var loadedTags = ""
    /// Identity of the document currently loaded in the editor (nil for no note, "__new__" for a new draft).
    private var editorDocumentKey: String?
    /// Note id whose open session created a local Note Operation (for close-triggered auto-sync).
    private var sessionLocalChangeNoteId: String?
    /// Deferred auto-sync request when a close happened while another sync was running.
    private var autoSyncDeferred = false
    /// Number of draft saves that happened while a sync was in flight (queued for next sync).
    private var savedDuringSyncCount = 0
    public var syncTransport: RelayTransport?
    public var publicPublishTransport: RelayTransport?
    public var blossomHTTP: Blossom.HTTPClient
    public var nowMs: () -> Int64

    public init(
        dbPath: String,
        clipboard: @escaping (String) -> Void = { _ in },
        publicPublishTransport: RelayTransport? = nil,
        blossomHTTP: Blossom.HTTPClient? = nil,
        nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        allowLoopbackBlossom: Bool = false,
        syncTransport: RelayTransport? = nil
    ) throws {
        self.clipboard = clipboard
        self.syncTransport = syncTransport
        self.publicPublishTransport = publicPublishTransport
        self.blossomHTTP = blossomHTTP ?? Blossom.URLSessionHTTPClient()
        self.nowMs = nowMs
        store = try SQLiteStore(path: dbPath)
        let priv = try SyncEngine.loadOrCreateIdentity(store: store)
        engine = try SyncEngine(store: store, identityPriv: priv, allowLoopbackBlossom: allowLoopbackBlossom)
        relaysText = engine.relayText
        identityNsec = engine.nsec
        metaSharingEnabled = engine.metaSharingEnabled
        openNotesInEditMode = ((try? store.getSetting(Self.openNotesInEditKey)) ?? "1") != "0"
        autoSyncOnClose = ((try? store.getSetting(Self.autoSyncOnCloseKey)) ?? "1") != "0"
        lastSync = engine.loadLastSync()
        if let persisted = lastSync { statusMessage = summaryMessage(persisted) }
        refresh()
        if let first = notes.first {
            selectedId = first.id
            readingMode = !openNotesInEditMode
            loadDraft(first.id)
        }
    }

    public static let openNotesInEditKey = "ui_open_notes_in_edit"
    public static let autoSyncOnCloseKey = "ui_auto_sync_on_close"

    /// True when an existing note or an unsaved new-note draft is open in the editor.
    public var hasOpenEditor: Bool { selectedId != nil || isNewNoteDraft }

    /// True when the editor fields differ from the baseline last loaded/saved for this note.
    public var isDirty: Bool {
        guard hasOpenEditor else { return false }
        return draftTitle != loadedTitle || draftBody != loadedBody || draftTags != loadedTags
    }

    /// Derived save state for the editor (persistent chip / Save button).
    public enum EditorSaveState: Equatable { case none, unsaved, savedQueued, savedSynced }

    public var saveState: EditorSaveState {
        guard hasOpenEditor else { return .none }
        if isDirty { return .unsaved }
        if isNewNoteDraft { return .none }
        return selectedHasPendingOutbox ? .savedQueued : .savedSynced
    }

    public var saveStateLabel: String {
        switch saveState {
        case .none: return ""
        case .unsaved: return "Unsaved changes"
        case .savedQueued: return "Saved ✓ · queued for sync"
        case .savedSynced: return "Saved ✓ · synced"
        }
    }

    public var saveButtonTitle: String {
        guard hasOpenEditor else { return "Save" }
        return isDirty ? "Save" : "Saved ✓"
    }

    private func refreshSaveState() {
        guard let id = selectedId else {
            selectedHasPendingOutbox = false
            return
        }
        selectedHasPendingOutbox = (try? store.hasPendingOutbox(noteId: id)) ?? false
    }

    public func setOpenNotesInEditMode(_ enabled: Bool) {
        do {
            try store.setSetting(Self.openNotesInEditKey, enabled ? "1" : "0")
            openNotesInEditMode = enabled
            let msg = enabled ? "Notes open in Edit mode by default." : "Notes open in Reading mode by default."
            settingsMessage = msg
            statusMessage = msg
        } catch {
            let msg = "Settings failed: \(error.localizedDescription)"
            settingsMessage = msg
            statusMessage = msg
        }
    }

    public func setAutoSyncOnClose(_ enabled: Bool) {
        do {
            try store.setSetting(Self.autoSyncOnCloseKey, enabled ? "1" : "0")
            autoSyncOnClose = enabled
            let msg = enabled ? "Sync automatically when closing an edited note." : "Sync is manual only."
            settingsMessage = msg
            statusMessage = msg
        } catch {
            let msg = "Settings failed: \(error.localizedDescription)"
            settingsMessage = msg
            statusMessage = msg
        }
    }

    public func refresh() {
        do {
            notes = try engine.searchNotes(searchText)
        } catch {
            statusMessage = "Load error: \(error.localizedDescription)"
        }
        pendingCount = (try? store.outboxPendingCount()) ?? 0
        let deleted = (try? store.listDeletedNotes()) ?? []
        deletedNotes = deleted.map { n in
            let ops = (try? store.allOps(noteId: n.id)) ?? []
            return NoteHistory.deletedSummary(note: n, ops: ops)
        }
        reconcileSelection()
        refreshSelectedMeta()
        refreshClientRoster()
        refreshMediaSettings()
        refreshSaveState()
    }

    private func refreshMediaSettings() {
        let previous = mediaServers
        let saved = engine.readMediaServers()
        mediaServers = saved
        mediaListDirty = engine.mediaListDirty
        mediaLastSyncedAt = engine.mediaLastSyncedAt
        if mediaServersDraft == previous || mediaServersDraft.isEmpty {
            mediaServersDraft = saved
        }
    }

    /// Recomputes the mc3 roster/readiness/caught-up view and persisted sharing flag.
    public func refreshClientRoster() {
        clientGate = engine.clientRoster(featureId: "mc2")
        metaSharingEnabled = engine.metaSharingEnabled
    }

    /// Reloads the displayed sidecar for the selected note (null when absent, stale, or tombstoned).
    private func refreshSelectedMeta() {
        guard let id = selectedId else {
            selectedMeta = nil
            return
        }
        selectedMeta = (try? store.displaySidecar(noteId: id)) ?? nil
    }

    /// Keeps the editor consistent with the store after refresh/sync: clears the selection if the
    /// open note was deleted by another device, and reloads clean drafts when a newer remote
    /// version won while the user had no unsaved edits.
    private func reconcileSelection() {
        guard let id = selectedId else { return }
        guard let n = try? store.getNote(id), !n.deleted else {
            selectedId = nil
            loadDraft(nil)
            statusMessage = "The open note was deleted on another device."
            return
        }
        if !isDirty {
            let freshTags = n.tags.joined(separator: ", ")
            if draftTitle != n.title || draftBody != n.body || draftTags != freshTags {
                loadDraft(id)
            }
        }
    }

    private func beginEditorDocument(_ key: String?) {
        guard editorDocumentKey != key else { return }
        editorDocumentKey = key
        editorSession &+= 1
    }

    public func loadDraft(_ id: String?) {
        if id == nil && isNewNoteDraft {
            // Keep the in-memory new-note draft; it has no store row yet.
            refreshSelectedMeta()
            refreshSaveState()
            return
        }
        guard let id = id, let n = try? store.getNote(id), !n.deleted else {
            beginEditorDocument(nil)
            draftTitle = ""
            draftBody = ""
            draftTags = ""
            loadedTitle = ""
            loadedBody = ""
            loadedTags = ""
            refreshSelectedMeta()
            refreshSaveState()
            return
        }
        beginEditorDocument(id)
        draftTitle = n.title
        draftBody = n.body
        draftTags = n.tags.joined(separator: ", ")
        loadedTitle = draftTitle
        loadedBody = draftBody
        loadedTags = draftTags
        refreshSelectedMeta()
        refreshSaveState()
    }

    public func selectionChanged() {
        loadDraft(selectedId)
    }

    /// Called by the sidebar selection binding; prompts before discarding unsaved edits.
    public func requestSelection(_ id: String?) {
        if id == selectedId && !(id == nil && isNewNoteDraft) { return }
        if isDirty {
            pendingAction = .select(id)
            showUnsavedDialog = true
        } else {
            isNewNoteDraft = false
            selectedId = id
            loadDraft(id)
            if id != nil { readingMode = !openNotesInEditMode }
            closeSessionAndMaybeAutoSync(suppress: false)
        }
    }

    public var parsedTags: [String] {
        draftTags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public func requestNewNote() {
        if isDirty {
            pendingAction = .newNote
            showUnsavedDialog = true
        } else {
            newNote()
        }
    }

    public func newNote() {
        createNewNote(suppressAutoSync: false)
    }

    private func createNewNote(suppressAutoSync: Bool) {
        let hadPreviousSessionChange = sessionLocalChangeNoteId != nil
        sessionLocalChangeNoteId = nil
        isNewNoteDraft = true
        selectedId = nil
        draftTitle = ""
        draftBody = ""
        draftTags = ""
        loadedTitle = ""
        loadedBody = ""
        loadedTags = ""
        readingMode = false
        beginEditorDocument("__new__")
        searchText = ""
        refresh()
        statusMessage = "New note — not saved yet"
        if hadPreviousSessionChange && !suppressAutoSync && autoSyncOnClose { requestAutoSync() }
    }

    public func saveDraft() {
        let tags = parsedTags
        let trimmedBody = draftBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if isNewNoteDraft {
            guard !trimmedBody.isEmpty || !tags.isEmpty else {
                statusMessage = "Add some text before saving."
                return
            }
            let derivedTitle = MarkdownNoteTitle.derive(from: draftBody)
            let title = derivedTitle.isEmpty ? "Untitled" : derivedTitle
            do {
                let created = try engine.createNote(title: title, body: draftBody, tags: tags)
                sessionLocalChangeNoteId = created.id
                isNewNoteDraft = false
                selectedId = created.id
                draftTitle = title
                editorDocumentKey = created.id
                loadDraft(created.id)
                refresh()
                if syncing {
                    savedDuringSyncCount += 1
                    statusMessage = "Saved ✓ · queued for sync (sync in progress — publishes on next sync)"
                } else {
                    statusMessage = "Saved ✓ (queued for sync)"
                }
            } catch {
                statusMessage = "Save failed: \(error.localizedDescription)"
            }
            return
        }
        guard let id = selectedId else { return }
        guard let existing = try? store.getNote(id), !existing.deleted else {
            statusMessage = "This note was deleted on another device."
            refresh()
            return
        }
        if trimmedBody.isEmpty && tags.isEmpty
            && !existing.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusMessage = "Can't save an empty note. Add text or delete it."
            return
        }
        // The stored title is kept for sync compatibility, but the user never edits it directly:
        // derive it from the markdown heading (or first line) whenever the note is saved.
        let derivedTitle = MarkdownNoteTitle.derive(from: draftBody)
        let title = derivedTitle.isEmpty ? (existing.title.isEmpty ? "Untitled" : existing.title) : derivedTitle
        draftTitle = title
        if existing.title == title && existing.body == draftBody && existing.tags == tags {
            loadedTitle = title
            loadedBody = draftBody
            loadedTags = draftTags
            statusMessage = "No changes to save"
            return
        }
        do {
            _ = try engine.updateNote(id: id, title: title, body: draftBody, tags: tags)
            sessionLocalChangeNoteId = id
            loadDraft(id)
            refresh()
            if syncing {
                savedDuringSyncCount += 1
                statusMessage = "Saved ✓ · queued for sync (sync in progress — publishes on next sync)"
            } else {
                statusMessage = "Saved ✓ (queued for sync)"
            }
        } catch {
            statusMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    public func saveAndPerformPending() {
        showUnsavedDialog = false
        saveDraft()
        if !isDirty { performPending() } else { pendingAction = nil }
    }

    public func discardAndPerformPending() {
        showUnsavedDialog = false
        performPending(suppressAutoSync: true)
    }

    public func cancelPending() {
        showUnsavedDialog = false
        pendingAction = nil
    }

    private func performPending(suppressAutoSync: Bool = false) {
        let action = pendingAction
        pendingAction = nil
        switch action {
        case .select(let id):
            isNewNoteDraft = false
            selectedId = id
            loadDraft(id)
            if id != nil { readingMode = !openNotesInEditMode }
            closeSessionAndMaybeAutoSync(suppress: suppressAutoSync)
        case .newNote:
            createNewNote(suppressAutoSync: suppressAutoSync)
        case .none:
            break
        }
    }

    /// Finishes the open-note session and starts a foreground sync when it created local changes.
    private func closeSessionAndMaybeAutoSync(suppress: Bool) {
        let hadLocalChange = sessionLocalChangeNoteId != nil
        sessionLocalChangeNoteId = nil
        guard hadLocalChange, !suppress, autoSyncOnClose else { return }
        requestAutoSync()
    }

    private func requestAutoSync() {
        if syncing {
            autoSyncDeferred = true
        } else {
            syncNow()
        }
    }

    public func deleteSelected() {
        if isNewNoteDraft {
            isNewNoteDraft = false
            selectedId = nil
            loadDraft(nil)
            refresh()
            statusMessage = "Discarded new note."
            return
        }
        guard let id = selectedId else { return }
        do {
            _ = try engine.deleteNote(id: id)
            sessionLocalChangeNoteId = id
            selectedId = nil
            loadDraft(nil)
            refresh()
            statusMessage = "Deleted (tombstone queued for sync)"
            closeSessionAndMaybeAutoSync(suppress: false)
        } catch {
            statusMessage = "Delete failed: \(error.localizedDescription)"
        }
    }

    // MARK: quick-append inbox

    public func presentQuickInbox() {
        quickInboxText = ""
        quickInboxError = ""
        showQuickInbox = true
    }

    public func cancelQuickInbox() {
        showQuickInbox = false
        quickInboxError = ""
    }

    public func submitQuickInbox() {
        if quickAppendInbox(text: quickInboxText) {
            showQuickInbox = false
            quickInboxText = ""
            quickInboxError = ""
        } else {
            quickInboxError = statusMessage
        }
    }

    /// Appends plain text to the newest note titled inbox, else tagged inbox, else creates one.
    @discardableResult
    public func quickAppendInbox(text: String) -> Bool {
        guard let normalized = InboxAppend.normalize(text) else {
            statusMessage = "Enter inbox text first."
            return false
        }
        do {
            let liveNotes = try store.listNotes()
            let target = InboxAppend.resolveTarget(in: liveNotes)
            if let target = target {
                return try appendInboxToExisting(target: target, normalized: normalized)
            }
            let body = InboxAppend.appendItem(body: InboxAppend.heading, text: normalized)
                ?? (InboxAppend.heading + "\n" + normalized)
            let created = try engine.createNote(title: InboxAppend.noteTitle, body: body, tags: [])
            searchText = ""
            refresh()
            statusMessage = "Added to inbox (\(created.title.isEmpty ? InboxAppend.noteTitle : created.title), queued for sync)"
            return true
        } catch {
            statusMessage = "Add to inbox failed: \(error.localizedDescription)"
            return false
        }
    }

    private func appendInboxToExisting(target: Note, normalized: String) throws -> Bool {
        let isOpen = target.id == selectedId
        if isOpen && isDirty {
            guard let appended = InboxAppend.appendItem(body: draftBody, text: normalized) else { return false }
            draftBody = appended
            saveDraft()
            if isDirty {
                // Save failed: keep the user's draft (including the appended line) intact.
                return false
            }
            let title = draftTitle.isEmpty ? InboxAppend.noteTitle : draftTitle
            statusMessage = "Added to inbox (\(title), queued for sync)"
            return true
        }
        guard let fresh = try store.getNote(target.id), !fresh.deleted else {
            statusMessage = "Inbox note no longer exists. Try again."
            refresh()
            return false
        }
        guard let newBody = InboxAppend.appendItem(body: fresh.body, text: normalized) else { return false }
        let derivedTitle = MarkdownNoteTitle.derive(from: newBody)
        let title = derivedTitle.isEmpty ? (fresh.title.isEmpty ? InboxAppend.noteTitle : fresh.title) : derivedTitle
        _ = try engine.updateNote(id: fresh.id, title: title, body: newBody, tags: fresh.tags)
        if isOpen { sessionLocalChangeNoteId = fresh.id }
        if isOpen { loadDraft(fresh.id) }
        refresh()
        statusMessage = "Added to inbox (\(title), queued for sync)"
        return true
    }

    // MARK: public document publishing (NIP-23, signed with the app identity key)

    /// Write relays targeted by a public publish (the app's configured outbox relays).
    public var publishWriteRelays: [String] {
        engine.relayEntries.filter { $0.write }.map { $0.url }
    }

    public var publishBusyMessage: String {
        publishRetryingFailed
            ? "Retrying failed destinations with the same signed event…"
            : "Publishing to \(publishWriteRelays.count) relay(s)…"
    }

    /// Asks to publish the selected note publicly. Dirty drafts must be saved first.
    public func requestPublishPublic() {
        guard let id = selectedId, let note = try? store.getNote(id), !note.deleted else {
            statusMessage = "This note can't be published."
            return
        }
        _ = note
        if isDirty {
            statusMessage = "Save your changes before publishing."
            showPublishBlocked = true
            return
        }
        let metadata = getPublishMetadata(noteId: id)
        publishSummary = metadata.summary
        publishCoverImage = metadata.image
        publishLanguage = metadata.language
        publishState = getPublishState(noteId: id)
        publishProgressRows = []
        showPublishConfirm = true
    }

    public func cancelPublishPublic() {
        showPublishConfirm = false
    }

    public func confirmPublishPublic() {
        guard let id = selectedId else {
            showPublishConfirm = false
            return
        }
        do {
            let metadata = try setPublishMetadata(
                noteId: id,
                input: PublicDocument.PublishMetadataInput(
                    summary: publishSummary,
                    image: publishCoverImage,
                    language: publishLanguage
                )
            )
            publishSummary = metadata.summary
            publishCoverImage = metadata.image
            publishLanguage = metadata.language
        } catch {
            let msg = (error as? PublicDocument.PublishError)?.message ?? error.localizedDescription
            statusMessage = msg
            return
        }
        showPublishConfirm = false
        startPublishPublic(noteId: id)
    }

    /// Retries the last publish attempt from the result sheet.
    public func retryPublishPublic() {
        guard !publishingPublicNote else { return }
        guard let id = publishingNoteId ?? selectedId else { return }
        startPublishPublic(noteId: id)
    }

    private func startPublishPublic(noteId: String) {
        guard !publishingPublicNote else { return }
        guard let note = try? store.getNote(noteId), !note.deleted else {
            let result = PublicDocument.PublishResult.failure(
                code: .invalidNote,
                message: "This note was deleted or is no longer available."
            )
            publishResult = result
            showPublishResult = true
            statusMessage = result.message
            return
        }
        let metadata = getPublishMetadata(noteId: noteId)
        publishingNoteId = noteId
        publishingPublicNote = true
        publishRetryingFailed = false
        showPublishResult = false
        publishResult = nil
        publishProgressRows = []
        statusMessage = "Publishing publicly…"
        let identityPriv = engine.identityPriv
        let relays = publishWriteRelays
        let mediaServers = engine.readMediaServers()
        let transport = publicPublishTransport ?? RelayClient()
        let http = blossomHTTP
        let nowValue = self.nowMs()
        let allowLoopback = engine.allowLoopbackBlossom
        let metadataInput = PublicDocument.PublishMetadataInput(
            summary: metadata.summary,
            image: metadata.image,
            language: metadata.language
        )
        let onProgress: PublicDocument.PublishProgressHandler = { [weak self] progress in
            Task { @MainActor [weak self] in self?.applyPublishProgress(progress) }
        }
        Task {
            let result = await PublicDocument.publish(
                note: note,
                identityPriv: identityPriv,
                writeRelays: relays,
                transport: transport,
                nowMs: nowValue,
                metadata: metadataInput,
                mediaServers: mediaServers,
                http: http,
                allowLoopback: allowLoopback,
                onProgress: onProgress
            )
            self.publishingPublicNote = false
            self.publishRetryingFailed = false
            self.publishResult = result
            self.showPublishResult = true
            if result.ok {
                self.savePublishState(
                    noteId: noteId,
                    title: note.title,
                    body: note.body,
                    tags: note.tags,
                    metadata: metadata,
                    result: result
                )
                self.publishState = self.getPublishState(noteId: noteId)
                if result.unchanged {
                    self.statusMessage = "Already published — no changes."
                } else if result.relays.contains(where: { !$0.ok }) || result.media.contains(where: { !$0.ok }) {
                    self.statusMessage = "Published publicly, but some destinations missed it."
                } else {
                    self.statusMessage = "Published publicly — copy the share link."
                }
            } else {
                self.statusMessage = result.message
            }
        }
    }

    /// Retries only the failed relay destinations of a successful publish with the exact same event.
    public func retryFailedPublishRelays() {
        guard !publishingPublicNote else { return }
        guard let result = publishResult, result.ok, !result.unchanged,
              result.relays.contains(where: { !$0.ok }) || result.media.contains(where: { !$0.ok }) else { return }
        guard let noteId = publishingNoteId ?? selectedId else { return }
        publishingPublicNote = true
        publishRetryingFailed = true
        statusMessage = "Retrying failed destinations…"
        let transport = publicPublishTransport ?? RelayClient()
        let http = blossomHTTP
        let eventJson = result.eventJson
        let previous = result.relays
        let previousMedia = result.media
        let expectedD = result.d
        let identityPriv = engine.identityPriv
        let allowLoopback = engine.allowLoopbackBlossom
        let onProgress: PublicDocument.PublishProgressHandler = { [weak self] progress in
            Task { @MainActor [weak self] in self?.applyPublishProgress(progress) }
        }
        Task {
            let next = await PublicDocument.retry(
                eventJson: eventJson,
                previousRelays: previous,
                transport: transport,
                expectedPubkey: self.engine.identityPubHex,
                expectedD: expectedD,
                previousMedia: previousMedia,
                identityPriv: identityPriv,
                http: http,
                allowLoopback: allowLoopback,
                onProgress: onProgress
            )
            self.publishingPublicNote = false
            self.publishRetryingFailed = false
            self.publishResult = next
            self.showPublishResult = true
            if next.ok {
                let metadata = self.getPublishMetadata(noteId: noteId)
                if let note = try? self.store.getNote(noteId), !note.deleted {
                    self.savePublishState(
                        noteId: noteId,
                        title: note.title,
                        body: note.body,
                        tags: note.tags,
                        metadata: metadata,
                        result: next
                    )
                } else if let existing = self.getPublishState(noteId: noteId) ?? self.publishState {
                    self.savePublishState(
                        noteId: noteId,
                        title: existing.title,
                        body: existing.body,
                        tags: existing.tags,
                        metadata: existing.metadata,
                        result: next
                    )
                }
                self.publishState = self.getPublishState(noteId: noteId)
                let remainingRelays = next.relays.filter { !$0.ok }.count
                let remainingMedia = next.media.filter { !$0.ok }.count
                if remainingRelays == 0 && remainingMedia == 0 {
                    self.statusMessage = "All relay and media destinations received this document."
                } else {
                    var parts: [String] = []
                    if remainingRelays > 0 { parts.append("\(remainingRelays) relay(s)") }
                    if remainingMedia > 0 { parts.append("\(remainingMedia) media gap(s)") }
                    self.statusMessage = "Still missing " + parts.joined(separator: " and ") + "."
                }
            } else {
                self.statusMessage = next.message
            }
        }
    }

    public func closePublishResult() {
        guard !publishingPublicNote else { return }
        showPublishResult = false
        publishResult = nil
        publishProgressRows = []
    }

    public func copyPublishShareLink() {
        guard let result = publishResult, result.ok, !result.shareURL.isEmpty else { return }
        copyToPasteboard(result.shareURL, confirmation: "Share link copied to clipboard.")
    }

    // MARK: publish metadata / state / confirmation helpers

    public var publishTargetNote: Note? {
        guard let id = selectedId else { return nil }
        guard let note = try? store.getNote(id), !note.deleted else { return nil }
        return note
    }

    public var publishMetadataError: String {
        do {
            _ = try PublicDocument.normalizeMetadata(
                PublicDocument.PublishMetadataInput(
                    summary: publishSummary,
                    image: publishCoverImage,
                    language: publishLanguage
                ),
                allowLoopback: engine.allowLoopbackBlossom
            )
            return ""
        } catch {
            return (error as? PublicDocument.PublishError)?.message ?? error.localizedDescription
        }
    }

    public var publishComparison: PublicDocument.PublishedDiffSummary? {
        guard let state = publishState, let note = publishTargetNote else { return nil }
        return try? PublicDocument.comparePublishedState(
            state: state,
            note: note,
            metadataInput: PublicDocument.PublishMetadataInput(
                summary: publishSummary,
                image: publishCoverImage,
                language: publishLanguage
            ),
            allowLoopback: engine.allowLoopbackBlossom
        )
    }

    public var publishImageReferences: Blossom.ExtractedImageReferences {
        let body = publishTargetNote?.body ?? draftBody
        let cover = publishCoverImage.trimmingCharacters(in: .whitespacesAndNewlines)
        return Blossom.extractImageReferences(body: body, extraUrls: cover.isEmpty ? [] : [cover])
    }

    public var publishStateShareURL: String? {
        guard let state = publishState, !state.naddr.isEmpty else { return nil }
        return PublicDocument.shareURL(naddr: state.naddr)
    }

    public var publishConfirmMessage: String {
        let title = MarkdownNoteTitle.displayTitle(body: draftBody, storedTitle: draftTitle)
        let relays = publishWriteRelays
        let relaysText = relays.isEmpty
            ? "No write relays are configured; add one in Settings before publishing."
            : "Write relays: " + relays.joined(separator: ", ")
        var msg = "Publishing “\(title)” makes its title, body, and tags public to anyone who has the link or queries public relays. It will be signed with this app's identity key \(engine.npub). \(relaysText) Public posts can be copied and cached by relays; deleting the note in Markdown City does not remove published copies."
        let refs = publishImageReferences
        if !refs.blossom.isEmpty {
            if mediaServers.isEmpty {
                msg += " No Blossom media servers are configured; images are not mirrored."
            } else {
                msg += " Media will be copied to: " + mediaServers.joined(separator: ", ") + "."
            }
        }
        if !refs.nonBlossom.isEmpty {
            msg += " These images are not Blossom hash-addressed and will not be uploaded or mirrored: " + refs.nonBlossom.joined(separator: ", ") + "."
        }
        return msg
    }

    public func getPublishMetadata(noteId: String) -> PublicDocument.PublishMetadata {
        guard let raw = try? store.getSetting("publish_meta:" + noteId),
              let data = raw.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(PublicDocument.PublishMetadata.self, from: data) else {
            return .empty
        }
        let input = PublicDocument.PublishMetadataInput(
            summary: parsed.summary,
            image: parsed.image,
            language: parsed.language
        )
        return (try? PublicDocument.normalizeMetadata(input, allowLoopback: engine.allowLoopbackBlossom)) ?? .empty
    }

    @discardableResult
    public func setPublishMetadata(noteId: String, input: PublicDocument.PublishMetadataInput) throws -> PublicDocument.PublishMetadata {
        let metadata = try PublicDocument.normalizeMetadata(input, allowLoopback: engine.allowLoopbackBlossom)
        let data = try JSONEncoder().encode(metadata)
        try store.setSetting("publish_meta:" + noteId, String(decoding: data, as: UTF8.self))
        return metadata
    }

    public func getPublishState(noteId: String) -> PublicDocument.PublishState? {
        guard let raw = try? store.getSetting("publish_state:" + noteId),
              let data = raw.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(PublicDocument.PublishState.self, from: data),
              !parsed.eventId.isEmpty, !parsed.naddr.isEmpty else { return nil }
        return parsed
    }

    private func savePublishState(
        noteId: String,
        title: String,
        body: String,
        tags: [String],
        metadata: PublicDocument.PublishMetadata,
        result: PublicDocument.PublishResult
    ) {
        guard result.ok else { return }
        let state = PublicDocument.PublishState(
            eventId: result.eventId,
            d: result.d,
            createdAt: result.createdAt,
            publishedAt: result.publishedAt,
            naddr: result.naddr,
            relayHints: result.relayHints,
            relays: result.relays,
            media: result.media,
            eventJson: result.eventJson,
            title: title,
            body: body,
            tags: tags,
            metadata: metadata,
            publishedLocallyAt: self.nowMs()
        )
        do {
            let data = try JSONEncoder().encode(state)
            try store.setSetting("publish_state:" + noteId, String(decoding: data, as: UTF8.self))
        } catch {
            statusMessage = "Publish state save failed: \(error.localizedDescription)"
        }
    }

    /// Loads the last published body/tags into the editable draft without saving.
    public func loadPublishedVersionIntoDraft() {
        guard let id = selectedId,
              let note = try? store.getNote(id), !note.deleted,
              let state = publishState ?? getPublishState(noteId: id) else {
            statusMessage = "No published version is available."
            return
        }
        publishState = state
        draftBody = state.body
        draftTags = state.tags.joined(separator: ", ")
        let derived = MarkdownNoteTitle.derive(from: state.body)
        draftTitle = derived.isEmpty ? state.title : derived
        showPublishConfirm = false
        showPublishResult = false
        readingMode = false
        statusMessage = "Loaded published version into the editor (not saved)."
    }

    private func applyPublishProgress(_ progress: PublicDocument.PublishProgress) {
        switch progress {
        case .lookupDone:
            break
        case .relay(let relay, let status, let error):
            updatePublishProgressRow(
                id: "relay:" + relay,
                label: relay,
                status: mapPublishStatus(status),
                error: status == .error ? error : nil
            )
        case .media(let server, let sha256, let status, _, let error):
            updatePublishProgressRow(
                id: "media:" + server + ":" + sha256,
                label: server + " · " + String(sha256.prefix(12)),
                status: mapPublishStatus(status),
                error: status == .error ? error : nil
            )
        }
    }

    private func mapPublishStatus(_ status: PublicDocument.PublishStageStatus) -> PublishProgressRow.Status {
        switch status {
        case .start: return .pending
        case .ok: return .ok
        case .error: return .error
        }
    }

    private func updatePublishProgressRow(id: String, label: String, status: PublishProgressRow.Status, error: String?) {
        let row = PublishProgressRow(id: id, label: label, status: status, error: error)
        if let index = publishProgressRows.firstIndex(where: { $0.id == id }) {
            publishProgressRows[index] = row
        } else {
            publishProgressRows.append(row)
        }
    }

    // MARK: Blossom media servers and editor image upload

    @discardableResult
    public func addMediaServerFromInput() -> Bool {
        let trimmed = mediaServerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        guard let normalized = Blossom.normalizeServerURL(trimmed, allowLoopback: engine.allowLoopbackBlossom) else {
            let msg = "Invalid Blossom server URL: \(trimmed). Use a secure HTTPS server address (plain HTTP is only accepted for loopback local testing)."
            settingsMessage = msg
            statusMessage = msg
            return false
        }
        if mediaServersDraft.contains(normalized) {
            mediaServerInput = ""
            return true
        }
        if mediaServersDraft.count >= Blossom.maxServers {
            let msg = "At most 16 Blossom media servers are supported."
            settingsMessage = msg
            statusMessage = msg
            return false
        }
        mediaServersDraft.append(normalized)
        mediaServerInput = ""
        settingsMessage = ""
        return true
    }

    public func removeMediaServer(at index: Int) {
        guard mediaServersDraft.indices.contains(index) else { return }
        mediaServersDraft.remove(at: index)
    }

    public func moveMediaServer(from index: Int, to destination: Int) {
        guard mediaServersDraft.indices.contains(index) else { return }
        guard destination >= 0 && destination < mediaServersDraft.count else { return }
        if index == destination { return }
        let item = mediaServersDraft.remove(at: index)
        mediaServersDraft.insert(item, at: destination)
    }

    public func saveMediaServers() {
        do {
            let cleaned = try engine.setMediaServers(mediaServersDraft)
            mediaServers = cleaned
            mediaServersDraft = cleaned
            mediaListDirty = engine.mediaListDirty
            mediaLastSyncedAt = engine.mediaLastSyncedAt
            let msg = cleaned.isEmpty ? "Media servers cleared." : "Media servers saved (\(cleaned.count))"
            settingsMessage = msg
            statusMessage = msg
        } catch {
            let msg = "Media server update failed: \(error.localizedDescription)"
            settingsMessage = msg
            statusMessage = msg
        }
    }

    private func imageAltText(_ filename: String?) -> String {
        guard let filename = filename else { return "image" }
        let base = (filename as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "image" : stem
    }

    private func insertImageMarkdown(url: String, alt: String) {
        let safeAlt = alt
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = safeAlt.isEmpty ? "image" : safeAlt
        let markdown = "![\(label)](\(url))"
        if draftBody.isEmpty {
            draftBody = markdown
        } else if draftBody.unicodeScalars.last?.value == 10 {
            draftBody += markdown
        } else {
            draftBody += "\n\n" + markdown
        }
    }

    /// Validates image bytes, uploads to the first working configured Blossom server, and inserts Markdown.
    @discardableResult
    public func uploadEditorImage(bytes: [UInt8], mime: String, filename: String? = nil) async -> Bool {
        guard !uploadingImage else { return false }
        guard let detected = Blossom.detectImageMime(bytes), let declared = Blossom.normalizeImageMime(mime), declared == detected else {
            let msg = "The file content is not a supported image (PNG, JPEG, WebP, GIF, or AVIF)."
            statusMessage = msg
            return false
        }
        let servers = engine.readMediaServers()
        if servers.isEmpty {
            let msg = "No Blossom media servers are configured. Add an HTTPS Blossom server in Settings before uploading images."
            statusMessage = msg
            settingsMessage = msg
            return false
        }
        uploadingImage = true
        defer { uploadingImage = false }
        let priv = engine.identityPriv
        var errors: [String] = []
        for server in servers {
            do {
                let descriptor = try await Blossom.uploadImageToServer(
                    serverRaw: server,
                    bytes: bytes,
                    declaredMime: detected,
                    identityPriv: priv,
                    http: blossomHTTP,
                    options: Blossom.RequestOptions(
                        allowLoopback: engine.allowLoopbackBlossom,
                        nowSec: self.nowMs() / 1000
                    )
                )
                insertImageMarkdown(url: descriptor.url, alt: imageAltText(filename))
                statusMessage = "Image uploaded to \(server) — inserted into draft."
                return true
            } catch {
                let message = (error as? Blossom.BlossomError)?.message ?? error.localizedDescription
                errors.append(server + ": " + message)
            }
        }
        let label = filename.map { " " + $0 } ?? ""
        let msg = "Could not upload the image" + label + " to any configured Blossom server (" + errors.joined(separator: "; ") + ")."
        statusMessage = msg
        settingsMessage = msg
        return false
    }

    /// Convenience wrapper for file/paste/drop data: detects the MIME from magic bytes first.
    @discardableResult
    public func uploadEditorImage(data: [UInt8], filename: String? = nil) async -> Bool {
        guard let mime = Blossom.detectImageMime(data) else {
            let msg = "The file content is not a supported image (PNG, JPEG, WebP, GIF, or AVIF)."
            statusMessage = msg
            return false
        }
        return await uploadEditorImage(bytes: data, mime: mime, filename: filename)
    }

    /// Opens the saved-version history for the currently selected note, newest first.
    public func openHistory() {
        openHistory(noteId: selectedId)
    }

    /// Opens full history (puts and deletes) for any note, including a deleted note.
    public func openHistory(noteId: String?) {
        guard let id = noteId else { return }
        historyNoteId = id
        do {
            let ops = try store.allOps(noteId: id)
            let note = try store.getNote(id)
            historyEntries = NoteHistory.entries(from: ops, currentWinOpId: note?.winOpId)
            historyVersions = NoteHistory.versions(from: ops)
            historyNoteDeleted = note?.deleted ?? false
        } catch {
            historyEntries = []
            historyVersions = []
            historyNoteDeleted = false
            statusMessage = "History error: \(error.localizedDescription)"
        }
        historyPreviewOpId = historyEntries.first?.opId
        showHistory = true
    }

    public func closeHistory() {
        showHistory = false
        historyPreviewOpId = nil
        historyNoteId = nil
        historyNoteDeleted = false
    }

    public func selectHistoryVersion(_ opId: String) {
        if historyEntries.contains(where: { $0.opId == opId }) {
            historyPreviewOpId = opId
        }
    }

    public func isCurrentHistoryVersion(_ version: NoteVersion) -> Bool {
        guard let id = historyNoteId ?? selectedId, let note = try? store.getNote(id) else { return false }
        return note.winOpId == version.opId
    }

    /// Resolves a history row's actor label (This device, agent, device, or short id).
    public func historyActor(for entry: NoteHistoryEntry) -> DeviceActor {
        let records = (try? store.listClientStates()) ?? []
        return ClientStateRules.resolveActor(deviceId: entry.device, ownDeviceId: engine.deviceId, records: records)
    }

    /// Diff between `entry` and the immediately preceding revision by total order.
    public func historyDiff(for entry: NoteHistoryEntry) -> NoteDiff {
        let previous = NoteHistory.previousEntry(in: historyEntries, opId: entry.opId)
        return NoteDiffBuilder.diff(
            beforeTitle: previous?.title ?? "",
            beforeBody: previous?.body ?? "",
            beforeTags: previous?.tags ?? [],
            afterTitle: entry.title,
            afterBody: entry.body,
            afterTags: entry.tags
        )
    }

    /// Restores an older version by saving its content as a new edit (keeps full history, syncs).
    @discardableResult
    public func restoreHistoryVersion(_ version: NoteVersion) -> Bool {
        guard let id = historyNoteId ?? selectedId else { return false }
        guard let existing = try? store.getNote(id) else {
            statusMessage = "This note was deleted on another device."
            closeHistory()
            refresh()
            return false
        }
        if existing.deleted {
            return resurrectFromHistory(noteId: id, sourceOpId: version.opId, timestamp: version.timestamp)
        }
        do {
            _ = try engine.updateNote(id: id, title: version.title, body: version.body, tags: version.tags)
            loadDraft(id)
            refresh()
            readingMode = true
            statusMessage = "Restored version from \(formatDate(version.timestamp)) (new edit, queued for sync)"
            closeHistory()
            return true
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Restores a put entry from history, resurrecting the note when it is deleted.
    @discardableResult
    public func restoreHistoryEntry(_ entry: NoteHistoryEntry) -> Bool {
        guard entry.opKind == "put" else { return false }
        guard let id = historyNoteId ?? selectedId else { return false }
        guard let existing = try? store.getNote(id) else { return false }
        if existing.deleted {
            return resurrectFromHistory(noteId: id, sourceOpId: entry.opId, timestamp: entry.timestamp)
        }
        do {
            _ = try engine.updateNote(id: id, title: entry.title, body: entry.body, tags: entry.tags)
            loadDraft(id)
            refresh()
            readingMode = true
            statusMessage = "Restored version from \(formatDate(entry.timestamp)) (new edit, queued for sync)"
            closeHistory()
            return true
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
            return false
        }
    }

    private func resurrectFromHistory(noteId: String, sourceOpId: String, timestamp: Int64) -> Bool {
        do {
            _ = try engine.resurrectNote(id: noteId, sourceOpId: sourceOpId)
            isNewNoteDraft = false
            selectedId = noteId
            loadDraft(noteId)
            refresh()
            readingMode = true
            statusMessage = "Restored version from \(formatDate(timestamp)) (new edit, queued for sync)"
            closeHistory()
            return true
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Persisted time of the last completed sync, or "Never" before the first sync.
    public var lastSyncedText: String {
        guard let s = lastSync else { return "Never" }
        return formatDate(s.finishedAt)
    }

    public var pendingText: String {
        pendingCount == 1 ? "1 note pending" : "\(pendingCount) notes pending"
    }

    /// True when the last sync had a failed relay (or no reachable relay); drives the Retry action.
    public var hasSyncFailures: Bool {
        guard let s = lastSync else { return false }
        return s.allRelaysFailed || s.relays.contains { $0.hasFailures }
    }

    /// One-line summary of a sync result (kept in the status footer).
    public func summaryBase(_ s: SyncSummary) -> String {
        let okRelays = s.relays.filter { $0.reachable }.count
        if s.published == 0 && okRelays == 0 && s.fetchedEvents == 0 {
            return "Sync failed: no relay reachable. Local notes unaffected."
        }
        var msg = "Synced: published \(s.published), fetched \(s.fetchedEvents), applied \(s.appliedOps), relays \(okRelays)/\(s.relays.count), pending \(s.pendingRemaining)"
        if s.appliedMeta > 0 { msg += ", metadata \(s.appliedMeta)" }
        return msg
    }

    public func summaryMessage(_ s: SyncSummary) -> String {
        var msg = summaryBase(s)
        if !s.resurrectedTitles.isEmpty {
            let shown = s.resurrectedTitles.prefix(3).joined(separator: ", ")
            let more = s.resurrectedTitles.count > 3 ? " (+\(s.resurrectedTitles.count - 3) more)" : ""
            msg += " · restored by newer edit: \(shown)\(more)"
        }
        msg += relayReplacementSuffix(s)
        return msg
    }

    /// Compact suffix describing relays replaced by NIP-66 discovery during the sync.
    public func relayReplacementSuffix(_ s: SyncSummary) -> String {
        guard let replacements = s.replacedRelays, !replacements.isEmpty else { return "" }
        let shown = replacements.prefix(2).map { "\($0.old) → \($0.new)" }.joined(separator: ", ")
        let more = replacements.count > 2 ? " (+\(replacements.count - 2) more)" : ""
        return " · relay replaced: \(shown)\(more)"
    }

    public func syncNow(client: RelayTransport? = nil) {
        guard !syncing else { return }
        syncing = true
        savedDuringSyncCount = 0
        statusMessage = "Syncing with \(engine.relayURLs.count) relay(s)…"
        let eng = engine
        let openedBeforeSync = selectedId
        let relaysBeforeSync = engine.relayText
        let transport = client ?? syncTransport ?? RelayClient()
        Task {
            let summary = await eng.sync(client: transport)
            self.syncing = false
            let savedDuring = self.savedDuringSyncCount
            self.savedDuringSyncCount = 0
            self.lastSync = summary
            if self.relaysText == relaysBeforeSync {
                self.relaysText = self.engine.relayText
            }
            self.refresh()
            var msg = self.summaryBase(summary)
            if let opened = openedBeforeSync, self.selectedId == nil, (try? self.store.getNote(opened))?.deleted == true {
                msg += " · open note was deleted on another device"
            }
            if !summary.resurrectedTitles.isEmpty {
                let shown = summary.resurrectedTitles.prefix(3).joined(separator: ", ")
                let more = summary.resurrectedTitles.count > 3 ? " (+\(summary.resurrectedTitles.count - 3) more)" : ""
                msg += " · restored by newer edit: \(shown)\(more)"
            }
            if savedDuring > 0 {
                msg += " · \(savedDuring) \(savedDuring == 1 ? "edit" : "edits") saved during sync queued for next sync"
            }
            msg += self.relayReplacementSuffix(summary)
            self.statusMessage = msg
            if self.autoSyncDeferred {
                self.autoSyncDeferred = false
                self.syncNow()
            }
        }
    }

    public func openSettings() {
        settingsMessage = ""
        reloadMediaServersDraft()
        showSettings = true
    }

    public func reloadMediaServersDraft() {
        mediaServers = engine.readMediaServers()
        mediaServersDraft = mediaServers
        mediaServerInput = ""
        mediaListDirty = engine.mediaListDirty
        mediaLastSyncedAt = engine.mediaLastSyncedAt
    }

    /// Toggles the Note Summary Sidecar publication gate (default off; enabling requires the computed Device Roster Record gate).
    public func setMetaSharing(_ enabled: Bool) {
        do {
            try engine.setMetaSharing(enabled)
            metaSharingEnabled = engine.metaSharingEnabled
            let msg = enabled
                ? "AI metadata sharing enabled. All known devices are ready and caught up."
                : "AI metadata sharing disabled."
            settingsMessage = msg
            statusMessage = msg
        } catch {
            let msg = "AI metadata setting failed: \(error.localizedDescription)"
            settingsMessage = msg
            statusMessage = msg
        }
        refreshClientRoster()
    }

    /// Locally forgets/excludes a stale or legacy device from the Note Summary Sidecar gate (does not delete its record).
    public func forgetDevice(_ deviceId: String) {
        do {
            try engine.forgetDevice(deviceId)
            let msg = "Forgot device \(ClientStateRules.devicesLabel(deviceId)). It is excluded locally from note summary sharing."
            settingsMessage = msg
            statusMessage = msg
        } catch {
            let msg = "Forget failed: \(error.localizedDescription)"
            settingsMessage = msg
            statusMessage = msg
        }
        refreshClientRoster()
    }

    /// Clears the processed-wrap ledger and syncs to re-ingest relay history (idempotent).
    public func rescanRelayHistory() {
        guard !syncing else { return }
        do {
            try engine.rescanHistory()
        } catch {
            statusMessage = "Rescan failed: \(error.localizedDescription)"
            return
        }
        syncNow()
    }

    public func saveRelays() {
        do {
            try engine.setRelayText(relaysText)
            relaysText = engine.relayText
            let msg = "Relays saved (\(engine.relayURLs.count))"
            statusMessage = msg
            settingsMessage = msg
        } catch {
            let msg = "Relay update failed: \(error.localizedDescription)"
            statusMessage = msg
            settingsMessage = msg
        }
    }

    public func resetRelays() {
        relaysText = SyncSettings.defaultRelays.joined(separator: "\n")
        saveRelays()
    }

    /// Warning shown before importing an identity over existing local notes or pending outbox entries
    /// (SYNC_SPEC §7). Returns nil when the database is fresh and the import can proceed directly.
    public func importWarningMessage() -> String? {
        let notes = (try? store.listNotes().count) ?? 0
        let pending = (try? store.outboxPendingCount()) ?? 0
        if notes == 0 && pending == 0 { return nil }
        let nWord = notes == 1 ? "note" : "notes"
        let pWord = pending == 1 ? "change" : "changes"
        return "This device has \(notes) local \(nWord) and \(pending) pending \(pWord). Your local notes stay on this device. Queued changes remain addressed to the previous identity and will not be published under the new identity. Notes created before the import are not re-published to the new identity until edited and saved."
    }

    @discardableResult
    public func importIdentity(_ text: String) -> Bool {
        do {
            try engine.importIdentity(text)
            identityNsec = engine.nsec
            let msg = "Identity imported: \(engine.identityPubHex.prefix(12))…"
            statusMessage = msg
            settingsMessage = msg
            refresh()
            return true
        } catch {
            let msg = "Import failed: \(error.localizedDescription)"
            statusMessage = msg
            settingsMessage = msg
            return false
        }
    }

    /// Pairing QR payload containing the versioned nsec URI and current relay hints.
    public var identityQRPayload: String { engine.identityQRPayload() }

    /// Imports identity (and relay hints) decoded from a pairing QR code. Callers warn first
    /// when local notes/pending changes exist, then trigger sync to pull shared notes.
    @discardableResult
    public func importIdentityFromQR(_ text: String) -> Bool {
        do {
            _ = try engine.importIdentity(fromQR: text)
            identityNsec = engine.nsec
            relaysText = engine.relayText
            let msg = "Identity imported: \(engine.identityPubHex.prefix(12))…"
            statusMessage = msg
            settingsMessage = msg
            refresh()
            return true
        } catch {
            let msg = "Import failed: \(error.localizedDescription)"
            statusMessage = msg
            settingsMessage = msg
            return false
        }
    }

    public func copyToPasteboard(_ text: String, confirmation: String) {
        clipboard(text)
        statusMessage = confirmation
        settingsMessage = confirmation
    }

    public func wipeLocalData() {
        // Not used; intentionally omitted to protect notes.
    }
}

