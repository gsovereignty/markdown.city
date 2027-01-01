import SwiftUI
import MarkdownCityCore

struct DeviceRosterRowIOS: View {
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
                Spacer(minLength: 0)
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
    @Environment(\.dismiss) private var dismiss
    @State private var importText = ""
    @State private var pendingImportText: String?
    @State private var pendingImportIsQR = false
    @State private var pairingSheet: PairingSheet?
    @State private var pendingForgetDeviceId: String?
    @FocusState private var focusedField: Field?

    private enum Field {
        case importKey
        case relays
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    identityCard
                    relaysCard
                    mediaCard
                    metaCard
                    editorCard
                    devicesCard
                    if !model.settingsMessage.isEmpty {
                        Text(model.settingsMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("settings-status")
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings-done-button")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                        .accessibilityIdentifier("keyboard-done-button")
                }
            }
            .alert(
                "Import new identity?",
                isPresented: Binding(
                    get: { pendingImportText != nil },
                    set: { if !$0 { pendingImportText = nil } }
                )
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

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sync Identity (shared between devices)")
                .font(.headline)
            HStack {
                Text("Public key (npub / hex):")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Copy npub") {
                    model.copyToPasteboard(model.engine.npub, confirmation: "npub copied to clipboard")
                }
                .font(.caption)
                .accessibilityIdentifier("copy-npub-button")
            }
            Text(model.engine.npub)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityIdentifier("npub-value")
            Text(model.engine.identityPubHex)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
            HStack {
                Text("Secret key (nsec):")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button(model.showNsec ? "Hide" : "Reveal") { model.showNsec.toggle() }
                    .font(.caption)
                    .accessibilityIdentifier("reveal-nsec-button")
            }
            if model.showNsec {
                Text(model.identityNsec)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("nsec-value")
                Button("Copy nsec") {
                    model.copyToPasteboard(model.identityNsec, confirmation: "nsec copied to clipboard")
                }
                .font(.caption)
                .accessibilityIdentifier("copy-nsec-button")
            }
            HStack(spacing: 8) {
                TextField("Paste nsec1…, 64-char hex key, or pairing link", text: $importText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .importKey)
                    .accessibilityIdentifier("import-nsec-field")
                Button("Import") { requestImport() }
                    .accessibilityIdentifier("import-nsec-button")
            }
            HStack(spacing: 8) {
                Button("Show pairing QR") { pairingSheet = .showQR }
                    .accessibilityIdentifier("show-qr-button")
                Button("Scan pairing QR") { pairingSheet = .scanQR }
                    .accessibilityIdentifier("scan-qr-button")
            }
            .font(.caption)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var relaysCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Relays (one wss:// URL per line; optional read/write role)")
                .font(.headline)
            Text("A plain URL is both inbox and outbox. Append read or write to set NIP-65 roles; the list is shared across devices.")
                .font(.caption2)
                .foregroundColor(.secondary)
            TextEditor(text: $model.relaysText)
                .font(.system(.caption, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 150)
                .background(Color(uiColor: .systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                .focused($focusedField, equals: .relays)
                .accessibilityIdentifier("relays-editor")
            HStack(spacing: 12) {
                Button("Save relays") { model.saveRelays() }
                    .accessibilityIdentifier("save-relays-button")
                Button("Reset defaults") { model.resetRelays() }
                    .accessibilityIdentifier("reset-relays-button")
                Spacer(minLength: 0)
                Text("Device id: \(model.engine.deviceId.prefix(8))…")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var mediaSyncStatusText: String {
        let synced = model.mediaLastSyncedAt.map { formatDate($0) } ?? "never"
        return "kind 10063 last synced: \(synced)" + (model.mediaListDirty ? " · pending publish on next Sync" : "")
    }

    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Media servers (Blossom)")
                .font(.headline)
            Text("Ordered HTTPS Blossom servers used for image upload and mirroring. Markdown City has no default server: upload and mirroring stay disabled until you add one. The list is shared as a NIP-B7 kind 10063 event on the next Sync.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.mediaServersDraft.isEmpty {
                Text("No Blossom servers configured.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .accessibilityIdentifier("media-server-empty")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(model.mediaServersDraft.enumerated()), id: \.element) { index, server in
                        HStack(spacing: 6) {
                            Text(server)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            Button("↑") { model.moveMediaServer(from: index, to: index - 1) }
                                .disabled(index == 0)
                                .accessibilityLabel("Move \(server) up")
                                .accessibilityIdentifier("media-server-up-\(index)")
                            Button("↓") { model.moveMediaServer(from: index, to: index + 1) }
                                .disabled(index == model.mediaServersDraft.count - 1)
                                .accessibilityLabel("Move \(server) down")
                                .accessibilityIdentifier("media-server-down-\(index)")
                            Button("Remove") { model.removeMediaServer(at: index) }
                                .font(.caption)
                                .accessibilityLabel("Remove \(server)")
                                .accessibilityIdentifier("media-server-remove-\(index)")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("media-server-row-\(index)")
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Secure HTTPS origin of your Blossom server", text: $model.mediaServerInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { _ = model.addMediaServerFromInput() }
                    .accessibilityIdentifier("media-server-url")
                Button("Add server") { _ = model.addMediaServerFromInput() }
                    .font(.caption)
                    .disabled(model.mediaServerInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("media-server-add-button")
            }
            HStack(spacing: 12) {
                Button("Save media servers") { model.saveMediaServers() }
                    .font(.caption)
                    .accessibilityIdentifier("media-server-save-button")
                Spacer(minLength: 0)
            }
            Text(mediaSyncStatusText)
                .font(.caption2)
                .foregroundColor(.secondary)
                .accessibilityIdentifier("media-server-status")
            Text("Suggested public servers are documented in docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md. Server policies and limits vary; every upload or mirror still checks the server response and reports failures as retryable gaps.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var metaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AI summaries & metadata")
                .font(.headline)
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
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Editing & sync")
                .font(.headline)
            Toggle("Open notes in Edit mode", isOn: Binding(
                get: { model.openNotesInEditMode },
                set: { model.setOpenNotesInEditMode($0) }
            ))
            .accessibilityIdentifier("open-in-edit-toggle")
            Toggle("Sync when closing edited note", isOn: Binding(
                get: { model.autoSyncOnClose },
                set: { model.setAutoSyncOnClose($0) }
            ))
            .accessibilityIdentifier("auto-sync-close-toggle")
            Text("Off: existing notes open in Reading mode; new notes always open in Edit. Sync runs in the foreground only — when you close an edited note or press Sync; there is no background timer.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var devicesCard: some View {
        let gate = model.clientGate
        let status: String = {
            if gate.allowed {
                return "Note summary sharing: open — all known devices are ready and caught up"
            }
            let detail = ClientStateRules.blockerSummary(gate)
            return detail.isEmpty ? "Note summary sharing: blocked" : "Note summary sharing: blocked — \(detail)"
        }()
        return VStack(alignment: .leading, spacing: 8) {
            Text("Devices")
                .font(.headline)
            Text(status)
                .font(.caption)
                .foregroundColor(gate.allowed ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mc2-gate-status")
            if gate.devices.isEmpty {
                Text("No devices recorded yet. Sync to publish this device's Device Roster Record.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(gate.devices.filter { !$0.isAgent }) { entry in
                        DeviceRosterRowIOS(entry: entry) {
                            pendingForgetDeviceId = entry.deviceId
                        }
                    }
                    let agents = gate.devices.filter { $0.isAgent }
                    if !agents.isEmpty {
                        Text("Agents")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(agents) { entry in
                                DeviceRosterRowIOS(entry: entry) {
                                    pendingForgetDeviceId = entry.deviceId
                                }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("agents-roster")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("devices-roster")
            }
            ForEach(gate.blockers, id: \.deviceId) { b in
                Text(iOSBlockerText(b))
                    .font(.caption2)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mc2-gate-blocker-\(b.deviceId)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .alert(
            "Forget device?",
            isPresented: Binding(
                get: { pendingForgetDeviceId != nil },
                set: { if !$0 { pendingForgetDeviceId = nil } }
            )
        ) {
            Button("Forget", role: .destructive) {
                if let id = pendingForgetDeviceId { model.forgetDevice(id) }
                pendingForgetDeviceId = nil
            }
            Button("Cancel", role: .cancel) { pendingForgetDeviceId = nil }
        } message: {
            Text("Forget this device locally? Its record stays on relays and notes are not deleted; it is excluded from note summary sharing on this device.")
        }
    }

    private func iOSBlockerText(_ b: GateBlocker) -> String {
        let build = b.versionName != nil
            ? "\(b.versionName!)(\(b.versionCode ?? 0))+\(ClientStateRules.shortCommit(b.gitCommit))"
            : "no build metadata"
        let last = b.lastSyncedAt.map { formatDate($0) } ?? "never synced"
        let caps = b.capabilities.isEmpty ? "none" : b.capabilities.joined(separator: ", ")
        return "Blocker \(b.label): \(b.reasons.joined(separator: ", ")) · \(b.platform ?? "unknown platform") · \(build) · \(last) · caps: \(caps)"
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
