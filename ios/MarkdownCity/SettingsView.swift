import SwiftUI
import MarkdownCityCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var importText = ""
    @State private var pendingImportText: String?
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
                TextField("Paste nsec1… or 64-char hex private key", text: $importText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .importKey)
                    .accessibilityIdentifier("import-nsec-field")
                Button("Import") { requestImport() }
                    .accessibilityIdentifier("import-nsec-button")
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var relaysCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Relays (one wss:// URL per line)")
                .font(.headline)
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
