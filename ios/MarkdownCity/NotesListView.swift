import SwiftUI
import MarkdownCityCore

private struct DeletedNoteRowIOS: View {
    let summary: DeletedNoteSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(MarkdownNoteTitle.displayTitle(body: summary.body, storedTitle: summary.title))
                .font(.callout)
                .lineLimit(1)
            Text("Deleted \(formatDate(summary.deletedAt))")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            if !summary.tags.isEmpty {
                Text(summary.tags.map { "#" + $0 }.joined(separator: " "))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct QuickInboxSheetIOS: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var fieldFocused: Bool

    private var trimmed: String {
        model.quickInboxText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Inbox item", text: $model.quickInboxText)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        if !trimmed.isEmpty { model.submitQuickInbox() }
                    }
                    .accessibilityIdentifier("inbox-quick-add-field")
                if !model.quickInboxError.isEmpty {
                    Text(model.quickInboxError)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-quick-add-error")
                }
                Text("Appends plain text to your inbox note without opening it.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Add to inbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { model.cancelQuickInbox() }
                        .accessibilityIdentifier("inbox-quick-add-cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add") { model.submitQuickInbox() }
                        .disabled(trimmed.isEmpty)
                        .accessibilityIdentifier("inbox-quick-add-confirm")
                }
            }
            .onAppear { fieldFocused = true }
        }
        .presentationDetents([.height(220)])
    }
}

struct NotesListView: View {
    @EnvironmentObject var model: AppModel
    /// Explicit navigation path so relaunching with a selected note still lands on the list.
    @State private var path: [String] = []
    private let newNoteRoute = "__new-note__"

    private var trimmedSearch: String {
        model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
            .navigationTitle("Markdown City")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $model.searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search notes"
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.showDeletedNotes ? "Notes" : "Deleted") {
                        model.showDeletedNotes.toggle()
                        model.refresh()
                    }
                    .accessibilityIdentifier("history-deleted-toggle")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(action: { requestNew() }) {
                        Label("New Note", systemImage: "plus")
                    }
                    .accessibilityIdentifier("new-note-button")
                    Button(action: { model.presentQuickInbox() }) {
                        Label("Inbox", systemImage: "tray")
                    }
                    .accessibilityIdentifier("inbox-quick-add-button")
                    Button(action: { model.syncNow() }) {
                        if model.syncing {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.small)
                                Text("Syncing…")
                            }
                        } else {
                            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(model.syncing)
                    .accessibilityLabel(model.syncing ? "Syncing…" : "Sync")
                    .accessibilityIdentifier("sync-button")
                    Button(action: { model.openSettings() }) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("settings-button")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                statusFooter
            }
            .navigationDestination(for: String.self) { _ in
                NoteDetailView()
            }
            .onChange(of: model.selectedId) { newValue in
                handleSelectedIdChange(newValue)
            }
            .onChange(of: model.isNewNoteDraft) { isNew in
                handleNewDraftFlagChange(isNew)
            }
            .onChange(of: model.searchText) { _ in model.refresh() }
            .sheet(isPresented: $model.showSettings) {
                SettingsView().environmentObject(model)
            }
            .sheet(isPresented: $model.showSyncDetails) {
                SyncDetailsView().environmentObject(model)
            }
            .sheet(isPresented: $model.showHistory) {
                HistoryView().environmentObject(model)
            }
            .sheet(isPresented: $model.showQuickInbox) {
                QuickInboxSheetIOS().environmentObject(model)
            }
            .confirmationDialog(
                "Unsaved changes",
                isPresented: Binding(
                    get: { model.showUnsavedDialog && path.isEmpty },
                    set: { if !$0 { model.showUnsavedDialog = false } }
                ),
                titleVisibility: .visible
            ) {
                Button("Save") {
                    model.saveAndPerformPending()
                    syncPathWithSelection()
                }
                Button("Discard Changes", role: .destructive) {
                    model.discardAndPerformPending()
                    syncPathWithSelection()
                }
                Button("Cancel", role: .cancel) { model.cancelPending() }
            } message: {
                Text("Your edits to the open note will be lost if you discard them.")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.showDeletedNotes {
            if model.deletedNotes.isEmpty {
                deletedEmptyState
            } else {
                deletedList
            }
        } else if model.notes.isEmpty {
            emptyState
        } else {
            notesList
        }
    }

    private var deletedList: some View {
        List {
            ForEach(model.deletedNotes) { summary in
                deletedRow(summary)
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("deleted-notes-list")
    }

    private func deletedRow(_ summary: DeletedNoteSummary) -> some View {
        Button(action: { model.openHistory(noteId: summary.noteId) }) {
            DeletedNoteRowIOS(summary: summary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("deleted-note-\(summary.noteId)")
    }

    private var notesList: some View {
        List {
            ForEach(model.notes, id: \.id) { note in
                noteRow(note)
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("notes-list")
    }

    private func noteRow(_ note: Note) -> some View {
        Button(action: { requestOpen(note.id) }) {
            NoteRowView(note: note)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("note-row")
    }

    private func handleSelectedIdChange(_ newValue: String?) {
        model.selectionChanged()
        if let id = newValue {
            if path.isEmpty { path = [id] }
        } else {
            path = model.isNewNoteDraft ? [newNoteRoute] : []
        }
    }

    private func handleNewDraftFlagChange(_ isNew: Bool) {
        guard !isNew else { return }
        guard model.selectedId == nil else { return }
        guard path.count == 1, path.first == newNoteRoute else { return }
        path = []
    }

    private func requestOpen(_ id: String) {
        model.requestSelection(id)
        if !model.showUnsavedDialog, model.selectedId == id {
            path = [id]
        }
    }

    private func requestNew() {
        model.requestNewNote()
        if !model.showUnsavedDialog, model.selectedId != nil || model.isNewNoteDraft {
            path = [model.selectedId ?? newNoteRoute]
        }
    }

    private func syncPathWithSelection() {
        if let id = model.selectedId {
            path = [id]
        } else {
            path = []
        }
    }

    private var deletedEmptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "trash")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("No deleted notes")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("deleted-empty-state")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: trimmedSearch.isEmpty ? "note.text" : "magnifyingglass")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text(trimmedSearch.isEmpty ? "No notes yet" : "No notes match your search")
                .font(.callout)
                .foregroundColor(.secondary)
            if trimmedSearch.isEmpty {
                Text("Tap + to create a note")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("empty-list-state")
    }

    private var statusFooter: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if model.syncing {
                    ProgressView()
                        .scaleEffect(0.7)
                        .frame(width: 14, height: 14)
                        .accessibilityLabel("Syncing…")
                }
                Text(model.statusMessage)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("status-label")
                Spacer(minLength: 0)
            }
            Text("Last synced: \(model.lastSyncedText)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("last-synced-label")
            HStack(spacing: 12) {
                Text(model.pendingText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("pending-count-label")
                Spacer(minLength: 0)
                Button("Sync details") { model.showSyncDetails = true }
                    .font(.caption2)
                    .accessibilityIdentifier("sync-details-button")
                if model.hasSyncFailures {
                    Button("Retry") { model.syncNow() }
                        .font(.caption2)
                        .disabled(model.syncing)
                        .accessibilityIdentifier("status-retry-button")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
