import SwiftUI
import MarkdownCityCore

/// Full note history (puts and deletes, including superseded versions) with per-operation
/// attribution, diff toggle, and restore/resurrect (Agent Tooling Spec §12.1).
struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if model.historyEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 30))
                            .foregroundColor(.secondary)
                        Text("No saved versions for this note.")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history-empty-state")
                } else {
                    List {
                        ForEach(model.historyEntries) { entry in
                            NavigationLink {
                                HistoryPreviewView(
                                    entry: entry,
                                    actor: model.historyActor(for: entry),
                                    isCurrent: entry.isCurrent,
                                    noteDeleted: model.historyNoteDeleted,
                                    diff: model.historyDiff(for: entry),
                                    onRestore: { _ = model.restoreHistoryEntry(entry) }
                                )
                                .onAppear { model.selectHistoryVersion(entry.opId) }
                            } label: {
                                HistoryVersionRow(entry: entry, actor: model.historyActor(for: entry))
                            }
                            .accessibilityIdentifier("history-version-\(entry.opId)")
                        }
                    }
                    .listStyle(.plain)
                    .accessibilityIdentifier("history-list")
                }
            }
            .navigationTitle("Note history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { model.closeHistory() }
                        .accessibilityIdentifier("history-close")
                }
            }
        }
    }
}

private struct HistoryVersionRow: View {
    let entry: NoteHistoryEntry
    let actor: DeviceActor

    private var title: String {
        entry.opKind == "delete"
            ? "Deleted note"
            : MarkdownNoteTitle.displayTitle(body: entry.body, storedTitle: entry.title)
    }

    private var actionBadge: String {
        switch entry.action {
        case "created": return "Created"
        case "deleted": return "Deleted"
        default: return "Edited"
        }
    }

    private var snippet: String {
        entry.opKind == "delete" ? "" : MarkdownNoteTitle.snippet(from: entry.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(actionBadge)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14))
                    .cornerRadius(4)
                if entry.isCurrent {
                    Text("Current")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18))
                        .cornerRadius(4)
                }
            }
            if !snippet.isEmpty {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Text(actor.deviceLabel)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("history-actor-\(entry.opId)")
            HStack(spacing: 6) {
                Text(formatDate(entry.timestamp))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if entry.superseded {
                    Text("Superseded")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryPreviewView: View {
    let entry: NoteHistoryEntry
    let actor: DeviceActor
    let isCurrent: Bool
    let noteDeleted: Bool
    let diff: NoteDiff
    let onRestore: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showDiff: Bool = false

    private var agentBuildText: String? {
        guard actor.deviceType == "agent", let b = actor.build else { return nil }
        return "\(b.versionName) (\(b.versionCode)) +\(ClientStateRules.shortCommit(b.gitCommit))"
    }

    private var timeZoneLabel: String {
        let f = DateFormatter()
        f.dateFormat = "ZZZZ"
        return f.string(from: Date(timeIntervalSince1970: Double(entry.timestamp) / 1000.0))
    }

    private var restoreLabel: String {
        if noteDeleted { return "Resurrect this version" }
        return isCurrent ? "Current version" : "Restore this version"
    }

    private var titleText: String {
        entry.opKind == "delete"
            ? "Deleted note"
            : MarkdownNoteTitle.displayTitle(body: entry.body, storedTitle: entry.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                Group {
                    if showDiff {
                        HistoryDiffView(diff: diff)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else if entry.opKind == "delete" || entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(entry.opKind == "delete" ? "This version deleted the note." : "Nothing to read")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(20)
                    } else {
                        MarkdownPreviewView(markdown: entry.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .accessibilityIdentifier("history-preview-body")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Text("\(formatDate(entry.timestamp)) · \(timeZoneLabel) · \(actor.deviceLabel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("history-preview-actor")
                    if let build = agentBuildText {
                        Text("Agent build: \(build)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if entry.opKind == "put" && !entry.tags.isEmpty {
                        Text(entry.tags.map { "#" + $0 }.joined(separator: " "))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if entry.opKind == "put" {
                    Button(restoreLabel, action: onRestore)
                        .buttonStyle(.borderedProminent)
                        .disabled(!noteDeleted && isCurrent)
                        .accessibilityIdentifier("history-restore-button")
                }
            }
            .padding(12)
        }
        .navigationTitle(isCurrent ? "Current version" : (entry.opKind == "delete" ? "Deleted version" : "Saved version"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: { dismiss() }) {
                    Label("History", systemImage: "chevron.left")
                }
                .accessibilityIdentifier("history-preview-back")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(showDiff ? "Preview" : "Diff") { showDiff.toggle() }
                    .accessibilityIdentifier("history-diff-toggle")
            }
        }
    }
}

private struct HistoryDiffView: View {
    let diff: NoteDiff

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if diff.titleBefore != diff.titleAfter {
                Text("Title")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                Text("Before: \(diff.titleBefore.isEmpty ? "(empty)" : diff.titleBefore)")
                    .font(.caption)
                Text("After: \(diff.titleAfter.isEmpty ? "(empty)" : diff.titleAfter)")
                    .font(.caption)
            }
            if diff.tagsBefore != diff.tagsAfter {
                Text("Tags")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                Text("Before: \(diff.tagsBefore.isEmpty ? "(none)" : diff.tagsBefore.joined(separator: ", "))")
                    .font(.caption)
                Text("After: \(diff.tagsAfter.isEmpty ? "(none)" : diff.tagsAfter.joined(separator: ", "))")
                    .font(.caption)
            }
            Text("Body")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)
            if diff.body.unified.isEmpty {
                Text("No body changes")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(diff.body.unified)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if diff.body.truncated {
                    Text("Diff truncated at 64 KiB")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Text("+\(diff.body.addedLines) added · -\(diff.body.removedLines) removed")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}
