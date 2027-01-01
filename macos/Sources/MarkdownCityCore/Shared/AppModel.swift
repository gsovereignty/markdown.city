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
    /// Values of the note as last loaded/saved; dirty tracking compares the editor against this
    /// baseline so a remote update won while the draft is clean can be reloaded.
    private var loadedTitle = ""
    private var loadedBody = ""
    private var loadedTags = ""

    public init(dbPath: String, clipboard: @escaping (String) -> Void = { _ in }) throws {
        self.clipboard = clipboard
        store = try SQLiteStore(path: dbPath)
        let priv = try SyncEngine.loadOrCreateIdentity(store: store)
        engine = try SyncEngine(store: store, identityPriv: priv)
        relaysText = engine.relayText
        identityNsec = engine.nsec
        metaSharingEnabled = engine.metaSharingEnabled
        lastSync = engine.loadLastSync()
        if let persisted = lastSync { statusMessage = summaryMessage(persisted) }
        refresh()
        if let first = notes.first {
            selectedId = first.id
            loadDraft(first.id)
        }
    }

    /// True when the editor fields differ from the baseline last loaded/saved for this note.
    public var isDirty: Bool {
        guard selectedId != nil else { return false }
        return draftTitle != loadedTitle || draftBody != loadedBody || draftTags != loadedTags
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

    public func loadDraft(_ id: String?) {
        guard let id = id, let n = try? store.getNote(id), !n.deleted else {
            draftTitle = ""
            draftBody = ""
            draftTags = ""
            loadedTitle = ""
            loadedBody = ""
            loadedTags = ""
            refreshSelectedMeta()
            return
        }
        draftTitle = n.title
        draftBody = n.body
        draftTags = n.tags.joined(separator: ", ")
        loadedTitle = draftTitle
        loadedBody = draftBody
        loadedTags = draftTags
        refreshSelectedMeta()
    }

    public func selectionChanged() {
        loadDraft(selectedId)
    }

    /// Called by the sidebar selection binding; prompts before discarding unsaved edits.
    public func requestSelection(_ id: String?) {
        if id == selectedId { return }
        if isDirty {
            pendingAction = .select(id)
            showUnsavedDialog = true
        } else {
            selectedId = id
            loadDraft(id)
            if id != nil { readingMode = true }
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
        do {
            let n = try engine.createNote(title: "Untitled", body: "", tags: [])
            searchText = ""
            refresh()
            selectedId = n.id
            loadDraft(n.id)
            readingMode = false
            statusMessage = "Created note (queued for sync)"
        } catch {
            statusMessage = "Create failed: \(error.localizedDescription)"
        }
    }

    public func saveDraft() {
        guard let id = selectedId else { return }
        guard let existing = try? store.getNote(id), !existing.deleted else {
            statusMessage = "This note was deleted on another device."
            refresh()
            return
        }
        let tags = parsedTags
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
            loadDraft(id)
            refresh()
            statusMessage = "Saved ✓ (queued for sync)"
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
        performPending()
    }

    public func cancelPending() {
        showUnsavedDialog = false
        pendingAction = nil
    }

    private func performPending() {
        let action = pendingAction
        pendingAction = nil
        switch action {
        case .select(let id):
            selectedId = id
            loadDraft(id)
            if id != nil { readingMode = true }
        case .newNote:
            newNote()
        case .none:
            break
        }
    }

    public func deleteSelected() {
        guard let id = selectedId else { return }
        do {
            _ = try engine.deleteNote(id: id)
            selectedId = nil
            loadDraft(nil)
            refresh()
            statusMessage = "Deleted (tombstone queued for sync)"
        } catch {
            statusMessage = "Delete failed: \(error.localizedDescription)"
        }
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
        statusMessage = "Syncing with \(engine.relayURLs.count) relay(s)…"
        let eng = engine
        let openedBeforeSync = selectedId
        let relaysBeforeSync = engine.relayText
        Task {
            let summary = await eng.sync(client: client ?? RelayClient())
            self.syncing = false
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
            msg += self.relayReplacementSuffix(summary)
            self.statusMessage = msg
        }
    }

    public func openSettings() {
        settingsMessage = ""
        showSettings = true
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

