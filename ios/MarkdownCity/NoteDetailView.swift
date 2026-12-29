import SwiftUI
import MarkdownCityCore

struct NoteDetailView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmDelete = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case tags
        case body
    }

    private var navTitle: String {
        MarkdownNoteTitle.displayTitle(body: model.draftBody, storedTitle: model.draftTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !model.readingMode {
                    TextField("Tags (comma separated)", text: $model.draftTags)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: .tags)
                        .accessibilityIdentifier("note-tags")
                } else {
                    let tags = model.parsedTags
                    if !tags.isEmpty {
                        Text(tags.map { "#" + $0 }.joined(separator: " "))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                Picker("Mode", selection: $model.readingMode) {
                    Text("Edit").tag(false)
                    Text("Reading").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .accessibilityIdentifier("editor-mode")
            }

            if !model.readingMode {
                TextEditor(text: $model.draftBody)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    .focused($focusedField, equals: .body)
                    .accessibilityIdentifier("note-body")
            } else if model.draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Nothing to read")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
            } else {
                ScrollView {
                    MarkdownPreviewView(markdown: model.draftBody)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("markdown-reading")
                        .padding(12)
                }
                .background(Color(uiColor: .systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
            }

            if model.readingMode, let meta = model.selectedMeta {
                VStack(alignment: .leading, spacing: 5) {
                    Text("AI summary")
                        .font(.caption).fontWeight(.semibold)
                        .foregroundColor(.secondary)
                    Text(meta.summary)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("ai-summary")
                    if !meta.keywords.isEmpty {
                        Text("AI keywords")
                            .font(.caption).fontWeight(.semibold)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(meta.keywords, id: \.self) { k in
                                    Text(k)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.15))
                                        .cornerRadius(4)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ai-keywords")
                    }
                    Text("Machine-generated by \(meta.model)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("ai-meta-model")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 12) {
                Button(action: { model.saveDraft() }) {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("save-button")
                Button(action: { model.openHistory() }) {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("history-button")
                Button(role: .destructive, action: { confirmDelete = true }) {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("delete-button")
                .confirmationDialog(
                    "Delete this note? A tombstone will be synced to other devices.",
                    isPresented: $confirmDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { model.deleteSelected() }
                    Button("Cancel", role: .cancel) {}
                }
                Spacer(minLength: 0)
            }
            if let n = try? model.store.getNote(model.selectedId ?? "") {
                Text("Created \(formatDate(n.createdAt)) · Updated \(formatDate(n.updatedAt))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: { model.requestSelection(nil) }) {
                    Label("Notes", systemImage: "chevron.left")
                }
                .accessibilityIdentifier("back-button")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
                    .accessibilityIdentifier("keyboard-done-button")
            }
        }
        .alert(
            "Unsaved changes",
            isPresented: Binding(
                get: { model.showUnsavedDialog },
                set: { if !$0 { model.showUnsavedDialog = false } }
            )
        ) {
            Button("Save") { model.saveAndPerformPending() }
            Button("Discard Changes", role: .destructive) { model.discardAndPerformPending() }
            Button("Cancel", role: .cancel) { model.cancelPending() }
        } message: {
            Text("Your edits to the open note will be lost if you discard them.")
        }
        .sheet(isPresented: $model.showHistory) {
            HistoryView().environmentObject(model)
        }
    }
}
