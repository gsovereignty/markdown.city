import SwiftUI
import MarkdownCityCore

func formatDate(_ ms: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
    let f = DateFormatter()
    f.dateStyle = .medium
    f.timeStyle = .short
    return f.string(from: date)
}

struct NoteRowView: View {
    let note: Note
    var body: some View {
        let snippet = MarkdownNoteTitle.snippet(from: note.body)
        return VStack(alignment: .leading, spacing: 3) {
            Text(MarkdownNoteTitle.displayTitle(body: note.body, storedTitle: note.title))
                .font(.headline)
                .lineLimit(1)
            if !snippet.isEmpty {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Text(formatDate(note.updatedAt))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                ForEach(Array(note.tags.prefix(2)), id: \.self) { t in
                    Text("#" + t)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.15))
                        .cornerRadius(4)
                }
                if note.tags.count > 2 {
                    Text("+\(note.tags.count - 2)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct EditorView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if model.selectedId == nil {
                VStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary)
                    Text("No note selected")
                        .font(.title2)
                    Text("Click + to create a markdown note. Notes are stored locally first; use Sync to publish encrypted events.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if !model.readingMode {
                            TextField("Tags (comma separated)", text: $model.draftTags)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("note-tags")
                        } else {
                            Spacer()
                        }
                        Picker("Mode", selection: $model.readingMode) {
                            Text("Edit").tag(false)
                            Text("Reading").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                        .accessibilityIdentifier("editor-mode")
                    }
                    if !model.readingMode {
                        TextEditor(text: $model.draftBody)
                            .font(.system(.body, design: .monospaced))
                            .accessibilityIdentifier("note-body")
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.secondary.opacity(0.2))
                            )
                    } else if model.draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing to read")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.secondary.opacity(0.2))
                            )
                    } else {
                        ScrollView {
                            MarkdownPreviewView(markdown: model.draftBody)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("markdown-reading")
                                .padding(12)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.secondary.opacity(0.2))
                        )
                    }
                    HStack {
                        Button(action: { model.saveDraft() }) {
                            Label("Save", systemImage: "square.and.arrow.down")
                        }
                        .keyboardShortcut("s", modifiers: .command)
                        .accessibilityIdentifier("save-button")
                        Button(action: { model.openHistory() }) {
                            Label("History", systemImage: "clock.arrow.circlepath")
                        }
                        .accessibilityIdentifier("history-button")
                        Button(role: .destructive, action: { confirmDelete = true }) {
                            Label("Delete", systemImage: "trash")
                        }
                        .accessibilityIdentifier("delete-button")
                        Spacer()
                        if let n = try? model.store.getNote(model.selectedId ?? "") {
                            Text("Created \(formatDate(n.createdAt)) · Updated \(formatDate(n.updatedAt))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(16)
                .confirmationDialog("Delete this note? A tombstone will be synced to other devices.", isPresented: $confirmDelete) {
                    Button("Delete", role: .destructive) { model.deleteSelected() }
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
    }

}

/// Block-aware markdown preview (headings, lists, code fences, quotes, rules, tables, inline styles).
/// SwiftUI's Text(AttributedString(markdown:)) drops block separation and newlines, so blocks are
/// parsed explicitly here, mirroring the Android MarkdownView renderer.
enum MarkdownBlock {
    case heading(Int, String)
    case paragraph(String)
    case bullet(String)
    case numbered(String, String)
    case quote([String])
    case code(String)
    case table(MarkdownTable)
    case rule
    case spacer

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.code(codeLines.joined(separator: "\n")))
            } else if trimmed.range(of: "^(---|\\*\\*\\*|___)\\s*$", options: .regularExpression) != nil {
                blocks.append(.rule)
                i += 1
            } else if line.range(of: "^(#{1,6})\\s+.*", options: .regularExpression) != nil {
                let level = line.prefix(while: { $0 == "#" }).count
                let text = String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level, text))
                i += 1
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("> ") || trimmed == ">" {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].range(of: "^\\s*>", options: .regularExpression) != nil {
                    var q = lines[i].replacingOccurrences(of: "^\\s*>", with: "", options: .regularExpression)
                    if q.hasPrefix(" ") { q.removeFirst() }
                    quoteLines.append(q)
                    i += 1
                }
                blocks.append(.quote(quoteLines))
            } else if let r = line.range(of: "^\\s*[-*+]\\s+", options: .regularExpression) {
                blocks.append(.bullet(String(line[r.upperBound...])))
                i += 1
            } else if let r = line.range(of: "^\\s*(\\d+)\\.\\s+", options: .regularExpression) {
                let full = String(line[r])
                let num = full.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                blocks.append(.numbered(num, String(line[r.upperBound...])))
                i += 1
            } else if let parsed = MarkdownTables.parseAt(lines: lines, start: i) {
                blocks.append(.table(parsed.table))
                i = parsed.nextIndex
            } else if trimmed.isEmpty {
                blocks.append(.spacer)
                i += 1
            } else {
                var para: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty
                        || isBlockStart(l)
                        || MarkdownTables.parseAt(lines: lines, start: i) != nil { break }
                    para.append(l)
                    i += 1
                }
                if para.isEmpty {
                    // Defensive: a line that looks like a block start but was not matched by any
                    // block branch must still advance so parsing always terminates.
                    para.append(lines[i])
                    i += 1
                }
                blocks.append(.paragraph(para.joined(separator: "\n")))
            }
        }
        return blocks
    }

    static func isBlockStart(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") || t.hasPrefix("```") || t.hasPrefix("> ") { return true }
        if line.range(of: "^\\s*[-*+]\\s+", options: .regularExpression) != nil { return true }
        if line.range(of: "^\\s*\\d+\\.\\s+", options: .regularExpression) != nil { return true }
        if t.range(of: "^(---|\\*\\*\\*|___)\\s*$", options: .regularExpression) != nil { return true }
        return false
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let attr = try? AttributedString(markdown: text, options: options) {
            return attr
        }
        return AttributedString(text)
    }
}

struct MarkdownPreviewView: View {
    let markdown: String

    var body: some View {
        let blocks = MarkdownBlock.parse(markdown)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks.indices, id: \.self) { idx in
                blockView(blocks[idx])
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(4)
        case .table(let table):
            tableBlock(table)
        case .rule:
            Divider().padding(.vertical, 4)
        case .heading(let level, let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(MarkdownBlock.inline(text))
                    .font(.system(size: headingSize(level), weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if level <= 2 { Divider() }
            }
            .padding(.top, 2)
        case .quote(let lines):
            HStack(alignment: .top, spacing: 8) {
                Rectangle().fill(Color.accentColor).frame(width: 3)
                Text(MarkdownBlock.inline(lines.joined(separator: "\n")))
                    .italic()
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").bold().frame(width: 14, alignment: .leading)
                Text(MarkdownBlock.inline(text))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .numbered(let num, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(num).").bold().frame(minWidth: 22, alignment: .leading)
                Text(MarkdownBlock.inline(text))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .paragraph(let text):
            Text(MarkdownBlock.inline(text))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .spacer:
            Spacer().frame(height: 6)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 28
        case 2: return 23
        case 3: return 20
        case 4: return 18
        default: return 16
        }
    }

    private func tableColumnWidths(_ table: MarkdownTable) -> [CGFloat] {
        table.header.indices.map { col in
            let longest = ([table.header[col]] + table.rows.map { $0[col] })
                .map { $0.count }
                .max() ?? 0
            return min(max(CGFloat(longest) * 7.2 + 18, 76), 260)
        }
    }

    private func tableTextAlignment(_ alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func tableFrameAlignment(_ alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .left: return .topLeading
        case .center: return .top
        case .right: return .topTrailing
        }
    }

    private func tableCell(
        _ text: String,
        width: CGFloat,
        alignment: MarkdownTableAlignment,
        isHeader: Bool
    ) -> some View {
        Text(MarkdownBlock.inline(text))
            .font(.system(size: 13, weight: isHeader ? .bold : .regular))
            .multilineTextAlignment(tableTextAlignment(alignment))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: max(0, width - 16), alignment: tableFrameAlignment(alignment))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }

    private func tableRow(
        _ cells: [String],
        widths: [CGFloat],
        alignments: [MarkdownTableAlignment],
        isHeader: Bool
    ) -> some View {
        let totalWidth = widths.reduce(0, +)
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                tableCell(
                    cell,
                    width: widths[index],
                    alignment: alignments.indices.contains(index) ? alignments[index] : .left,
                    isHeader: isHeader
                )
            }
        }
        .frame(width: totalWidth, alignment: .leading)
        .background(isHeader ? Color.secondary.opacity(0.12) : Color.clear)
        .overlay(alignment: .topLeading) {
            GeometryReader { geo in
                Path { path in
                    var x: CGFloat = 0
                    for index in widths.indices {
                        x += widths[index]
                        if index < widths.count - 1 {
                            path.move(to: CGPoint(x: x - 0.5, y: 0))
                            path.addLine(to: CGPoint(x: x - 0.5, y: geo.size.height))
                        }
                    }
                }
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            }
        }
    }

    private func tableBlock(_ table: MarkdownTable) -> some View {
        let widths = tableColumnWidths(table)
        let totalWidth = widths.reduce(0, +)
        let gridLine = Color.secondary.opacity(0.25)
        return ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                tableRow(table.header, widths: widths, alignments: table.alignments, isHeader: true)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Rectangle()
                        .fill(gridLine)
                        .frame(width: totalWidth, height: 1)
                    tableRow(row, widths: widths, alignments: table.alignments, isHeader: false)
                }
            }
            .frame(width: totalWidth, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            )
        }
        .padding(.vertical, 6)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var pendingImportText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.title2).bold()
            GroupBox(label: Text("Sync Identity (shared between devices)")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Public key (npub / hex):").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Button("Copy npub") {
                            model.copyToPasteboard(model.engine.npub, confirmation: "npub copied to clipboard")
                        }
                        .accessibilityIdentifier("copy-npub-button")
                    }
                    Text(model.engine.npub).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Text(model.engine.identityPubHex).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    HStack {
                        Text("Secret key (nsec):").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Button(model.showNsec ? "Hide" : "Reveal") { model.showNsec.toggle() }
                    }
                    if model.showNsec {
                        Text(model.identityNsec).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Button("Copy nsec") {
                            model.copyToPasteboard(model.identityNsec, confirmation: "nsec copied to clipboard")
                        }
                    }
                    HStack {
                        TextField("Paste nsec1… or 64-char hex private key", text: $importText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("import-nsec-field")
                        Button("Import") {
                            requestImport()
                        }
                        .accessibilityIdentifier("import-nsec-button")
                    }
                }
                .padding(6)
            }
            GroupBox(label: Text("Relays (one wss:// URL per line)")) {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $model.relaysText)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 100)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.2)))
                        .accessibilityIdentifier("relays-editor")
                    HStack {
                        Button("Save relays") { model.saveRelays() }
                        Button("Reset defaults") { model.resetRelays() }
                        Spacer()
                        Text("Device id: \(model.engine.deviceId.prefix(8))…").font(.caption2).foregroundColor(.secondary)
                    }
                }
                .padding(6)
            }
            if !model.settingsMessage.isEmpty {
                Text(model.settingsMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings-status")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 580, height: 480)
        .alert(
            "Import new identity?",
            isPresented: Binding(get: { pendingImportText != nil }, set: { if !$0 { pendingImportText = nil } })
        ) {
            Button("Import Identity") {
                if let text = pendingImportText, model.importIdentity(text) {
                    importText = ""
                }
                pendingImportText = nil
            }
            Button("Cancel", role: .cancel) {
                pendingImportText = nil
                let msg = "Identity import cancelled; current identity unchanged."
                model.statusMessage = msg
                model.settingsMessage = msg
            }
        } message: {
            Text(pendingImportText.flatMap { _ in model.importWarningMessage() } ?? "Your local notes stay on this device. Queued changes remain addressed to the previous identity and will not be published under the new identity.")
        }
    }

    /// Validates the key first so invalid input shows the existing inline error without a warning;
    /// valid imports over existing notes or pending outbox entries require confirmation (SYNC_SPEC §7).
    private func requestImport() {
        do {
            _ = try SyncEngine.parseIdentity(importText)
        } catch {
            _ = model.importIdentity(importText)
            return
        }
        if model.importWarningMessage() != nil {
            pendingImportText = importText
        } else if model.importIdentity(importText) {
            importText = ""
        }
    }
}

/// Expandable sync details: per-relay status icon, publish/fetch outcome and error text,
/// plus Last synced time, pending count and a Retry action. State comes from AppModel.lastSync
/// which is loaded from the persisted last_sync setting on launch.
struct RelayStatusRow: View {
    let status: RelayStatus
    let index: Int

    private var iconName: String {
        if !status.reachable { return "xmark.octagon.fill" }
        return status.hasFailures ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }
    private var iconColor: Color {
        if !status.reachable { return .red }
        return status.hasFailures ? .orange : .green
    }
    private var stateLabel: String {
        if !status.reachable { return "Unreachable" }
        return status.hasFailures ? "Partial failure" : "OK"
    }
    private var publishText: String {
        if status.publishAttempts == 0 { return "Publish: nothing pending" }
        return "Publish: \(status.publishSuccesses)/\(status.publishAttempts) acknowledged"
    }
    private var fetchText: String {
        if status.fetchOk {
            return "Fetch: ok (\(status.fetchedEvents) event\(status.fetchedEvents == 1 ? "" : "s"))"
        }
        if let err = status.fetchError { return "Fetch: failed — \(err)" }
        return "Fetch: not attempted"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .foregroundColor(iconColor)
                .accessibilityLabel(stateLabel)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.relay)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Text(stateLabel)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(iconColor.opacity(0.15))
                        .cornerRadius(4)
                }
                Text(publishText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                ForEach(Array(status.publishErrors.enumerated()), id: \.offset) { _, err in
                    Text("Publish error: \(err)")
                        .font(.caption2)
                        .foregroundColor(.red)
                        .textSelection(.enabled)
                }
                Text(fetchText)
                    .font(.caption)
                    .foregroundColor(status.fetchOk ? .secondary : .red)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("relay-status-\(index)")
    }
}

struct SyncDetailsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sync details").font(.title2).bold()
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            VStack(alignment: .leading, spacing: 3) {
                Label("Last synced: \(model.lastSyncedText)", systemImage: "clock")
                    .font(.callout)
                    .accessibilityIdentifier("sync-details-last-synced")
                Label(model.pendingText, systemImage: "tray.and.arrow.up")
                    .font(.callout)
                    .accessibilityIdentifier("sync-details-pending")
                if let summary = model.lastSync {
                    Text(model.summaryBase(summary))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("sync-details-summary")
                } else {
                    Text("No sync has run yet. Local notes stay on this device until you sync.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Divider()
            if let summary = model.lastSync, !summary.relays.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(summary.relays.enumerated()), id: \.offset) { idx, r in
                            RelayStatusRow(status: r, index: idx)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("No relay results yet.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 8) {
                if model.syncing {
                    ProgressView().scaleEffect(0.6).frame(width: 16, height: 16)
                    Text("Syncing…").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button(action: { model.syncNow() }) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .disabled(model.syncing)
                .accessibilityIdentifier("sync-details-retry")
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
    }
}


struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Note history")
                    .font(.headline)
                Spacer()
                Button("Close") { model.closeHistory() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history-close")
            }
            .padding(12)
            Divider()
            if model.historyVersions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 30))
                        .foregroundColor(.secondary)
                    Text("No saved versions for this note.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(selection: Binding(
                        get: { model.historyPreviewOpId },
                        set: { newValue in
                            if let id = newValue { model.selectHistoryVersion(id) }
                        }
                    )) {
                        ForEach(model.historyVersions) { v in
                            HistoryVersionRow(version: v, isCurrent: model.isCurrentHistoryVersion(v))
                                .tag(v.opId)
                                .accessibilityIdentifier("history-version-\(v.opId)")
                        }
                    }
                    .listStyle(.sidebar)
                    .frame(width: 260)
                    Divider()
                    if let v = model.historyPreview {
                        HistoryPreviewPane(
                            version: v,
                            isCurrent: model.isCurrentHistoryVersion(v),
                            deviceLabel: deviceLabel(v.device),
                            onRestore: { model.restoreHistoryVersion(v) }
                        )
                    } else {
                        Text("Select a version to preview.")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(width: 860, height: 580)
    }

    private func deviceLabel(_ device: String) -> String {
        device == model.engine.deviceId ? "This device" : String(device.prefix(8))
    }
}

struct HistoryVersionRow: View {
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

struct HistoryPreviewPane: View {
    let version: NoteVersion
    let isCurrent: Bool
    let deviceLabel: String
    let onRestore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                if version.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Nothing to read")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                } else {
                    MarkdownPreviewView(markdown: version.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .accessibilityIdentifier("history-preview-body")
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
                    .disabled(isCurrent)
                    .accessibilityIdentifier("history-restore-button")
            }
            .padding(12)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("Search notes", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("search-field")
                    if !model.searchText.isEmpty {
                        Button(action: { model.searchText = "" }) { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
                if model.notes.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "note.text" : "magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundColor(.secondary)
                        Text(model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "No notes yet" : "No notes match your search")
                            .font(.callout)
                            .foregroundColor(.secondary)
                        if model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Click + to create a note")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("empty-list-state")
                } else {
                    List(selection: Binding(get: { model.selectedId }, set: { model.requestSelection($0) })) {
                        ForEach(model.notes, id: \.id) { note in
                            NoteRowView(note: note)
                                .tag(note.id)
                        }
                    }
                    .listStyle(.sidebar)
                }
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if model.syncing { ProgressView().scaleEffect(0.5).frame(width: 14, height: 14) }
                        Text(model.statusMessage)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .accessibilityIdentifier("status-label")
                        Spacer()
                    }
                    Text("Last synced: \(model.lastSyncedText)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("last-synced-label")
                    Text(model.pendingText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("pending-count-label")
                    HStack(spacing: 8) {
                        Button("Sync details") { model.showSyncDetails = true }
                            .font(.caption2)
                            .accessibilityIdentifier("sync-details-button")
                        if model.hasSyncFailures {
                            Button("Retry") { model.syncNow() }
                                .font(.caption2)
                                .disabled(model.syncing)
                                .accessibilityIdentifier("status-retry-button")
                        }
                        Spacer()
                    }
                }
                .padding(6)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 380)
            .toolbar {
                ToolbarItemGroup {
                    Button(action: { model.requestNewNote() }) { Label("New Note", systemImage: "plus") }
                        .help("New note")
                        .accessibilityIdentifier("new-note-button")
                    Button(action: { model.syncNow() }) { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(model.syncing)
                        .help("Publish pending notes and fetch changes")
                        .accessibilityIdentifier("sync-button")
                    Button(action: { model.openSettings() }) { Label("Settings", systemImage: "gearshape") }
                        .help("Relays and identity")
                        .accessibilityIdentifier("settings-button")
                }
            }
        } detail: {
            EditorView()
        }
        .onChange(of: model.selectedId) { _ in model.selectionChanged() }
        .onChange(of: model.searchText) { _ in model.refresh() }
        .sheet(isPresented: $model.showSettings) { SettingsView().environmentObject(model) }
        .sheet(isPresented: $model.showSyncDetails) { SyncDetailsView().environmentObject(model) }
        .sheet(isPresented: $model.showHistory) { HistoryView().environmentObject(model) }
        .confirmationDialog("Unsaved changes", isPresented: $model.showUnsavedDialog, titleVisibility: .visible) {
            Button("Save") { model.saveAndPerformPending() }
            Button("Discard Changes", role: .destructive) { model.discardAndPerformPending() }
            Button("Cancel", role: .cancel) { model.cancelPending() }
        } message: {
            Text("Your edits to the open note will be lost if you discard them.")
        }
        .frame(minWidth: 920, minHeight: 600)
    }
}
