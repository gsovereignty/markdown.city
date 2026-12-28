import SwiftUI
import MarkdownCityCore

/// Saved-version history for the currently open note. Mirrors the macOS/Android history
/// flow: newest-first version list, markdown preview with metadata/devices, and restore
/// (which saves the chosen version as a new edit so the full history and sync chain stay intact).
struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    private func deviceLabel(_ device: String) -> String {
        device == model.engine.deviceId ? "This device" : String(device.prefix(8))
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.historyVersions.isEmpty {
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
                        ForEach(model.historyVersions) { v in
                            NavigationLink {
                                HistoryPreviewView(
                                    version: v,
                                    isCurrent: model.isCurrentHistoryVersion(v),
                                    deviceLabel: deviceLabel(v.device),
                                    onRestore: { _ = model.restoreHistoryVersion(v) }
                                )
                                .onAppear { model.selectHistoryVersion(v.opId) }
                            } label: {
                                HistoryVersionRow(version: v, isCurrent: model.isCurrentHistoryVersion(v))
                            }
                            .accessibilityIdentifier("history-version-\(v.opId)")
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
    let version: NoteVersion
    let isCurrent: Bool

    private var snippet: String { MarkdownNoteTitle.snippet(from: version.body) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(MarkdownNoteTitle.displayTitle(body: version.body, storedTitle: version.title))
                    .font(.headline)
                    .lineLimit(1)
                if isCurrent {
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
            Text(formatDate(version.timestamp))
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryPreviewView: View {
    let version: NoteVersion
    let isCurrent: Bool
    let deviceLabel: String
    let onRestore: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                if version.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Nothing to read")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                        .accessibilityIdentifier("history-preview-body")
                } else {
                    MarkdownPreviewView(markdown: version.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .accessibilityIdentifier("history-preview-body")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(formatDate(version.timestamp)) · \(deviceLabel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if !version.tags.isEmpty {
                        Text(version.tags.map { "#" + $0 }.joined(separator: " "))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button(isCurrent ? "Current version" : "Restore this version", action: onRestore)
                    .buttonStyle(.borderedProminent)
                    .disabled(isCurrent)
                    .accessibilityIdentifier("history-restore-button")
            }
            .padding(12)
        }
        .navigationTitle(isCurrent ? "Current version" : "Saved version")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: { dismiss() }) {
                    Label("History", systemImage: "chevron.left")
                }
                .accessibilityIdentifier("history-preview-back")
            }
        }
    }
}
