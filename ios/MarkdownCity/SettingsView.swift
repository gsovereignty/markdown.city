import SwiftUI
import MarkdownCityCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var importText = ""
    @State private var pendingImportText: String?
    @State private var pendingImportIsQR = false
    @State private var pairingSheet: PairingSheet?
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
                    metaCard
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

    private var metaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AI summaries & metadata")
                .font(.headline)
            Toggle("Share AI summaries across devices", isOn: Binding(
                get: { model.metaSharingEnabled },
                set: { model.setMetaSharing($0) }
            ))
            .accessibilityIdentifier("meta-sharing-toggle")
            Text("Off by default. Enabling publishes encrypted AI summaries and keywords (mc2) for notes you generate them for. Only enable after every device syncing this identity is updated to a build that supports mc2; older devices are unaffected but may not see the metadata.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
