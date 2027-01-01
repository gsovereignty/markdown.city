#if os(macOS)
import SwiftUI
import MarkdownCityCore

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
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(6)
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

/// Computed Device Roster Record roster and Note Summary Sidecar readiness gate (CLIENT_STATE_SPEC §3/§4).
struct DevicesRosterView: View {
    @EnvironmentObject var model: AppModel
    @Binding var pendingForget: String?

    private var gateStatusText: String {
        if model.clientGate.allowed {
            return "Note summary sharing: open — all known devices are ready and caught up"
        }
        let detail = ClientStateRules.blockerSummary(model.clientGate)
        return detail.isEmpty ? "Note summary sharing: blocked" : "Note summary sharing: blocked — \(detail)"
    }

    private func blockerText(_ b: GateBlocker) -> String {
        let build = b.versionName != nil
            ? "\(b.versionName!)(\(b.versionCode ?? 0))+\(ClientStateRules.shortCommit(b.gitCommit))"
            : "no build metadata"
        let last = b.lastSyncedAt.map { formatDate($0) } ?? "never synced"
        let caps = b.capabilities.isEmpty ? "none" : b.capabilities.joined(separator: ", ")
        return "Blocker \(b.label): \(b.reasons.joined(separator: ", ")) · \(b.platform ?? "unknown platform") · \(build) · \(last) · caps: \(caps)"
    }

    private var humanDevices: [DeviceRosterEntry] {
        model.clientGate.devices.filter { !$0.isAgent }
    }

    private var agentDevices: [DeviceRosterEntry] {
        model.clientGate.devices.filter { $0.isAgent }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(gateStatusText)
                .font(.caption)
                .foregroundColor(model.clientGate.allowed ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mc2-gate-status")
            if model.clientGate.devices.isEmpty {
                Text("No devices recorded yet. Sync to publish this device's Device Roster Record.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(humanDevices) { entry in
                            DeviceRosterRowMac(entry: entry) {
                                pendingForget = entry.deviceId
                            }
                        }
                        if !agentDevices.isEmpty {
                            Text("Agents")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundColor(.secondary)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(agentDevices) { entry in
                                    DeviceRosterRowMac(entry: entry) {
                                        pendingForget = entry.deviceId
                                    }
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("agents-roster")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .accessibilityIdentifier("devices-roster")
            }
            ForEach(model.clientGate.blockers, id: \.deviceId) { b in
                Text(blockerText(b))
                    .font(.caption2)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mc2-gate-blocker-\(b.deviceId)")
            }
        }
        .alert(
            "Forget device?",
            isPresented: Binding(
                get: { pendingForget != nil },
                set: { if !$0 { pendingForget = nil } }
            )
        ) {
            Button("Forget", role: .destructive) {
                if let id = pendingForget { model.forgetDevice(id) }
                pendingForget = nil
            }
            Button("Cancel", role: .cancel) { pendingForget = nil }
        } message: {
            Text("Forget this device locally? Its record stays on relays and notes are not deleted; it is excluded from note summary sharing on this device.")
        }
    }
}

struct DeviceRosterRowMac: View {
    let entry: DeviceRosterEntry
    let onForget: () -> Void

    private var buildText: String {
        guard let b = entry.build else { return "no build metadata" }
        return "\(b.versionName) (\(b.versionCode)) +\(ClientStateRules.shortCommit(b.gitCommit))"
    }

    private var capsText: String {
        entry.capabilities.isEmpty ? "none" : entry.capabilities.joined(separator: ", ")
    }

    private var lastSyncedText: String {
        entry.lastSyncedAt.map { formatDate($0) } ?? "never"
    }

    private var statusText: String {
        if entry.isAgent {
            var parts = ["Agent device"]
            if entry.forgotten { parts.append("Forgotten") }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = []
        parts.append(entry.hasRecord ? (entry.ready ? "Ready" : "Not ready") : "No record")
        parts.append(entry.caughtUp ? "Caught up" : "Behind")
        if entry.stale { parts.append("Stale") }
        if entry.forgotten { parts.append("Forgotten") }
        if entry.blocked { parts.append("Blocked: " + entry.reasons.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(entry.label + (entry.isSelf ? " (this device)" : ""))
                    .font(.system(.caption, design: .monospaced))
                    .fontWeight(.bold)
                Spacer()
                if !entry.isSelf && !entry.forgotten {
                    Button("Forget", action: onForget)
                        .font(.caption)
                        .accessibilityIdentifier("device-forget-\(entry.deviceId)")
                        .accessibilityLabel("Forget \(entry.label)")
                }
            }
            Text("\(entry.platform ?? "unknown platform") · \(buildText)" + (entry.isAgent ? " · \(String(entry.deviceId.prefix(8)))" : ""))
                .font(.caption2)
                .foregroundColor(.secondary)
            Text("Caps: \(capsText) · Last synced: \(lastSyncedText)")
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(statusText)
                .font(.caption2)
                .foregroundColor(entry.blocked ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device-row-\(entry.deviceId)")
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var pendingImportText: String?
    @State private var pendingImportIsQR = false
    @State private var pairingSheet: PairingSheet?
    @State private var pendingForgetDeviceId: String?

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
                        TextField("Paste nsec1…, 64-char hex key, or pairing link", text: $importText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("import-nsec-field")
                        Button("Import") {
                            requestImport()
                        }
                        .accessibilityIdentifier("import-nsec-button")
                    }
                    HStack(spacing: 8) {
                        Button("Show pairing QR") { pairingSheet = .showQR }
                            .accessibilityIdentifier("show-qr-button")
                        Button("Scan pairing QR") { pairingSheet = .scanQR }
                            .accessibilityIdentifier("scan-qr-button")
                    }
                }
                .padding(6)
            }
            GroupBox(label: Text("Relays (one wss:// URL per line; optional read/write role)")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A plain URL is both inbox and outbox. Append read or write to set NIP-65 roles; the list is shared across devices.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextEditor(text: $model.relaysText)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 80)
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
            GroupBox(label: Text("AI summaries & metadata")) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Share AI summaries across devices", isOn: Binding(
                        get: { model.metaSharingEnabled },
                        set: { model.setMetaSharing($0) }
                    ))
                    .accessibilityIdentifier("meta-sharing-toggle")
                    Text("Off by default. Enabling publishes encrypted AI summaries and keywords (Note Summary Sidecars) for notes you generate them for. It requires a fresh successful sync and every known device ready for Note Summary Sidecars and caught up to the account frontier; blocked devices are listed below.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
            }
            GroupBox(label: Text("Devices")) {
                DevicesRosterView(pendingForget: $pendingForgetDeviceId)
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
        .frame(width: 640, height: 800)
        .alert(
            "Import new identity?",
            isPresented: Binding(get: { pendingImportText != nil }, set: { if !$0 { pendingImportText = nil; pendingImportIsQR = false } })
        ) {
            Button("Import Identity") {
                if let text = pendingImportText {
                    if pendingImportIsQR {
                        if model.importIdentityFromQR(text) { model.syncNow() }
                    } else if model.importIdentity(text) {
                        importText = ""
                    }
                }
                pendingImportText = nil
                pendingImportIsQR = false
            }
            Button("Cancel", role: .cancel) {
                pendingImportText = nil
                pendingImportIsQR = false
                let msg = "Identity import cancelled; current identity unchanged."
                model.statusMessage = msg
                model.settingsMessage = msg
            }
        } message: {
            Text(pendingImportText.flatMap { _ in model.importWarningMessage() } ?? "Your local notes stay on this device. Queued changes remain addressed to the previous identity and will not be published under the new identity.")
        }
        .sheet(item: $pairingSheet) { sheet in
            switch sheet {
            case .showQR:
                PairingQRSheet(payload: model.identityQRPayload, onClose: { pairingSheet = nil })
            case .scanQR:
                QRScannerSheet(
                    onClose: { pairingSheet = nil },
                    onScanned: { code in
                        pairingSheet = nil
                        handleScanned(code)
                    }
                )
            }
        }
    }

    private func handleScanned(_ payload: String) {
        do {
            _ = try IdentityQR.parse(payload)
        } catch {
            let msg = "Import failed: \(error.localizedDescription)"
            model.statusMessage = msg
            model.settingsMessage = msg
            return
        }
        if model.importWarningMessage() != nil {
            pendingImportIsQR = true
            pendingImportText = payload
        } else if model.importIdentityFromQR(payload) {
            model.syncNow()
        }
    }

    /// Validates the key first so invalid input shows the existing inline error without a warning;
    /// valid imports over existing notes or pending outbox entries require confirmation (SYNC_SPEC §7).
    private func requestImport() {
        let trimmed = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        if IdentityQR.looksLikePairingPayload(trimmed) {
            if model.importWarningMessage() != nil {
                pendingImportIsQR = true
                pendingImportText = trimmed
            } else if model.importIdentityFromQR(trimmed) {
                importText = ""
                model.syncNow()
            }
            return
        }
        do {
            _ = try SyncEngine.parseIdentity(trimmed)
        } catch {
            _ = model.importIdentity(trimmed)
            return
        }
        if model.importWarningMessage() != nil {
            pendingImportIsQR = false
            pendingImportText = trimmed
        } else if model.importIdentity(trimmed) {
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
                Button(action: { model.rescanRelayHistory() }) {
                    Label("Rescan relay history", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.syncing)
                .accessibilityIdentifier("sync-details-rescan")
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
            if model.historyEntries.isEmpty {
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
                        ForEach(model.historyEntries) { entry in
                            HistoryVersionRow(entry: entry, actor: model.historyActor(for: entry))
                                .tag(entry.opId)
                                .accessibilityIdentifier("history-version-\(entry.opId)")
                        }
                    }
                    .listStyle(.sidebar)
                    .frame(width: 290)
                    Divider()
                    if let entry = model.historyPreviewEntry {
                        HistoryPreviewPane(
                            entry: entry,
                            actor: model.historyActor(for: entry),
                            isCurrent: entry.isCurrent,
                            noteDeleted: model.historyNoteDeleted,
                            diff: model.historyDiff(for: entry),
                            onRestore: { model.restoreHistoryEntry(entry) }
                        )
                        .id(entry.opId)
                    } else {
                        Text("Select a version to preview.")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(width: 920, height: 620)
    }
}

struct HistoryVersionRow: View {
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

struct HistoryPreviewPane: View {
    let entry: NoteHistoryEntry
    let actor: DeviceActor
    let isCurrent: Bool
    let noteDeleted: Bool
    let diff: NoteDiff
    let onRestore: () -> Void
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(entry.opKind == "delete" ? "Deleted note" : MarkdownNoteTitle.displayTitle(body: entry.body, storedTitle: entry.title))
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button(showDiff ? "Preview" : "Diff") { showDiff.toggle() }
                    .accessibilityIdentifier("history-diff-toggle")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            ScrollView {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .accessibilityIdentifier("history-preview-body")
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(formatDate(entry.timestamp)) · \(timeZoneLabel) · \(actor.deviceLabel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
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
                        .disabled(!noteDeleted && isCurrent)
                        .accessibilityIdentifier("history-restore-button")
                }
            }
            .padding(12)
        }
    }
}

struct HistoryDiffView: View {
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

struct DeletedNoteRowView: View {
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
                HStack(spacing: 6) {
                    Text(model.showDeletedNotes ? "Deleted notes" : "Notes")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(model.showDeletedNotes ? "Show notes" : "Deleted notes") {
                        model.showDeletedNotes.toggle()
                        model.refresh()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityIdentifier("history-deleted-toggle")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                Divider()
                if model.showDeletedNotes {
                    if model.deletedNotes.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "trash")
                                .font(.system(size: 26))
                                .foregroundColor(.secondary)
                            Text("No deleted notes")
                                .font(.callout)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("deleted-empty-state")
                    } else {
                        List {
                            ForEach(model.deletedNotes) { summary in
                                Button(action: { model.openHistory(noteId: summary.noteId) }) {
                                    DeletedNoteRowView(summary: summary)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("deleted-note-\(summary.noteId)")
                            }
                        }
                        .listStyle(.sidebar)
                        .accessibilityIdentifier("deleted-notes-list")
                    }
                } else if model.notes.isEmpty {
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

#endif
