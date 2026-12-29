import SwiftUI
import MarkdownCityCore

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

/// Expandable sync details: per-relay status icon, publish/fetch outcome and error text,
/// plus Last synced time, pending count and a Retry action. State comes from AppModel.lastSync
/// which is loaded from the persisted last_sync setting on launch.
struct SyncDetailsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock").accessibilityHidden(true)
                        Text("Last synced: \(model.lastSyncedText)")
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sync-details-last-synced")
                    HStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.up").accessibilityHidden(true)
                        Text(model.pendingText)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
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
                            .accessibilityIdentifier("sync-details-note")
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
                        .accessibilityIdentifier("sync-details-empty")
                }
                HStack(spacing: 8) {
                    if model.syncing {
                        ProgressView().scaleEffect(0.7).frame(width: 16, height: 16)
                        Text("Syncing…").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(action: { model.rescanRelayHistory() }) {
                        Label("Rescan", systemImage: "arrow.triangle.2.circlepath")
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
            .padding(16)
            .navigationTitle("Sync details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("sync-details-done-button")
                }
            }
        }
    }
}
