#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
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
    @State private var showImagePicker = false
    @State private var imageDropTargeted = false

    var body: some View {
        Group {
            if !model.hasOpenEditor {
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
                        if !model.saveStateLabel.isEmpty {
                            Text(model.saveStateLabel)
                                .font(.caption2)
                                .foregroundColor(model.isDirty ? .orange : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12))
                                .cornerRadius(4)
                                .accessibilityIdentifier("save-state-label")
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
                        MarkdownSourceTextView(text: $model.draftBody, editorSession: model.editorSession)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("note-body")
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(imageDropTargeted ? Color.accentColor : Color.secondary.opacity(0.2))
                            )
                            .onDrop(of: [UTType.fileURL], isTargeted: $imageDropTargeted) { providers in
                                handleDroppedImages(providers)
                            }
                        HStack(spacing: 8) {
                            Button {
                                showImagePicker = true
                            } label: {
                                Label(model.uploadingImage ? "Uploading…" : "Insert image", systemImage: "photo")
                            }
                            .disabled(model.uploadingImage || model.mediaServers.isEmpty)
                            .help(model.mediaServers.isEmpty ? "Add a Blossom server in Settings first" : "Upload an image and insert Markdown")
                            .accessibilityIdentifier("editor-image-button")
                            Button {
                                pasteImageFromPasteboard()
                            } label: {
                                Label("Paste image", systemImage: "doc.on.clipboard")
                            }
                            .disabled(model.uploadingImage || model.mediaServers.isEmpty)
                            .help("Upload the image on the clipboard and insert Markdown")
                            .accessibilityIdentifier("editor-paste-image-button")
                            if model.uploadingImage {
                                ProgressView().scaleEffect(0.6)
                            }
                            Text(model.mediaServers.isEmpty
                                ? "Add a Blossom server in Settings → Media servers to upload images."
                                : "PNG, JPEG, WebP, GIF, or AVIF up to 20 MiB. Paste or drop an image into the editor.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                                .accessibilityIdentifier("editor-image-hint")
                            Spacer()
                        }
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
                        Button(action: {
                            if model.isDirty { model.saveDraft() }
                        }) {
                            Label(model.saveButtonTitle, systemImage: model.isDirty ? "square.and.arrow.down" : "checkmark")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.isDirty)
                        .keyboardShortcut("s", modifiers: .command)
                        .accessibilityIdentifier("save-button")
                        Button(action: { model.requestPublishPublic() }) {
                            Label("Publish…", systemImage: "globe")
                        }
                        .disabled(model.selectedId == nil || model.publishingPublicNote)
                        .help("Publish this note publicly")
                        .accessibilityIdentifier("publish-button")
                        Button(action: { model.openHistory() }) {
                            Label("History", systemImage: "clock.arrow.circlepath")
                        }
                        .disabled(model.selectedId == nil)
                        .accessibilityIdentifier("history-button")
                        Button(role: .destructive, action: { confirmDelete = true }) {
                            Label("Delete", systemImage: "trash")
                        }
                        .disabled(model.selectedId == nil)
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
        .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.image]) { result in
            handleImagePickerResult(result)
        }
    }

    private func handleImagePickerResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            guard let data = loadImageFile(url) else { return }
            Task { @MainActor in
                _ = await model.uploadEditorImage(data: [UInt8](data), filename: url.lastPathComponent)
            }
        case .failure(let error):
            model.statusMessage = "Image picker failed: \(error.localizedDescription)"
        }
    }

    private func loadImageFile(_ url: URL) -> Data? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Blossom.maxBlobBytes {
            model.statusMessage = "The image is larger than 20 MiB and can't be uploaded."
            return nil
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            model.statusMessage = "Could not read the image: \(error.localizedDescription)"
            return nil
        }
    }

    private func pasteImageFromPasteboard() {
        guard let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            model.statusMessage = "No image found on the clipboard. Copy an image first, then paste it into the editor."
            return
        }
        Task { @MainActor in
            _ = await model.uploadEditorImage(data: [UInt8](png), filename: "pasted-image.png")
        }
    }

    private func handleDroppedImages(_ providers: [NSItemProvider]) -> Bool {
        guard !model.uploadingImage, !model.mediaServers.isEmpty else { return false }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                }
                guard let url = url else { return }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= Blossom.maxBlobBytes, let data = try? Data(contentsOf: url) else { return }
                Task { @MainActor in
                    _ = await model.uploadEditorImage(data: [UInt8](data), filename: url.lastPathComponent)
                }
            }
            return true
        }
        return false
    }

}

struct PublishDocumentSheet: View {
    @EnvironmentObject var model: AppModel

    private func hasFailedRelays(_ result: PublicDocument.PublishResult) -> Bool {
        result.ok && !result.unchanged && result.relays.contains { !$0.ok }
    }

    private func hasFailedMedia(_ result: PublicDocument.PublishResult) -> Bool {
        result.ok && result.media.contains { !$0.ok }
    }

    private func progressSymbol(_ row: PublishProgressRow) -> String {
        switch row.status {
        case .pending: return "…"
        case .ok: return "✓"
        case .error: return "✗ " + (row.error ?? "failed")
        }
    }

    private func progressColor(_ row: PublishProgressRow) -> Color {
        switch row.status {
        case .pending: return .secondary
        case .ok: return .green
        case .error: return .red
        }
    }

    private func gapHint(_ result: PublicDocument.PublishResult) -> String {
        let relay = hasFailedRelays(result)
        let media = hasFailedMedia(result)
        if relay && media {
            return "Some relays and Blossom servers missed this document. Retry sends the same signed event only to failed relays and mirrors the same images again."
        }
        if relay {
            return "Some relays missed this document. Retry sends the same signed event only to those relays."
        }
        return "Some Blossom servers missed these images. Retry mirrors the same images again."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.publishingPublicNote {
                HStack(spacing: 10) {
                    ProgressView().scaleEffect(0.8)
                    Text(model.publishBusyMessage)
                        .accessibilityIdentifier("publish-busy")
                }
                if !model.publishProgressRows.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.publishProgressRows) { row in
                            HStack(spacing: 5) {
                                Text(row.label)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                Text(progressSymbol(row))
                                    .font(.caption)
                                    .foregroundColor(progressColor(row))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("publish-live-list")
                }
            } else if let result = model.publishResult {
                Text(result.ok ? (result.unchanged ? "Already published" : "Published publicly") : "Couldn't publish")
                    .font(.title3).fontWeight(.semibold)
                    .accessibilityIdentifier("publish-result-title")
                if result.ok {
                    if result.unchanged {
                        Text("Already published — no changes.")
                            .accessibilityIdentifier("publish-unchanged")
                    } else {
                        Text("Published to \(result.okRelayCount) of \(result.relays.count) relay(s).")
                    }
                    relayList(result.relays)
                    if !result.media.isEmpty {
                        mediaList(result.media)
                    }
                    if hasFailedRelays(result) || hasFailedMedia(result) {
                        Text(gapHint(result))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .accessibilityIdentifier("publish-gap-hint")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Share link").font(.caption).foregroundColor(.secondary)
                        TextField("Share link", text: .constant(result.shareURL))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("publish-share-url")
                        Button("Copy link") { model.copyPublishShareLink() }
                            .accessibilityIdentifier("publish-copy-link")
                        Text("naddr: \(result.naddr)")
                            .font(.caption)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("publish-naddr")
                        Text("event \(result.eventId)")
                            .font(.caption)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("publish-event-id")
                    }
                    HStack {
                        if hasFailedRelays(result) || hasFailedMedia(result) {
                            Button(hasFailedRelays(result) ? "Retry failed relays" : "Retry failed media") { model.retryFailedPublishRelays() }
                                .disabled(model.publishingPublicNote)
                                .accessibilityIdentifier("publish-retry-failed-button")
                        }
                        Spacer()
                        Button("Close") { model.closePublishResult() }
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("publish-close-button")
                    }
                } else {
                    Text(result.message)
                        .foregroundColor(.red)
                        .accessibilityIdentifier("publish-error")
                    if !result.relays.isEmpty { relayList(result.relays) }
                    HStack {
                        Spacer()
                        Button("Close") { model.closePublishResult() }
                            .accessibilityIdentifier("publish-close-button")
                        Button("Try again") { model.retryPublishPublic() }
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("publish-retry-button")
                    }
                }
            } else {
                Text("Publishing…")
            }
        }
        .padding(18)
        .frame(minWidth: 460, minHeight: 180, alignment: .topLeading)
    }

    @ViewBuilder
    private func relayList(_ outcomes: [PublicDocument.RelayOutcome]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(outcomes) { outcome in
                HStack(spacing: 5) {
                    Text(outcome.relay)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Text(outcome.ok ? "✓" : "✗ " + (outcome.error ?? "failed"))
                        .font(.caption)
                        .foregroundColor(outcome.ok ? .green : .red)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("publish-relay-list")
    }

    @ViewBuilder
    private func mediaList(_ outcomes: [PublicDocument.MediaOutcome]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Media destinations (\(outcomes.count))").font(.caption).foregroundColor(.secondary)
            ForEach(outcomes) { outcome in
                HStack(spacing: 5) {
                    Text(outcome.server)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Text(String(outcome.sha256.prefix(12)))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(outcome.ok ? "✓" : "✗ " + (outcome.error ?? "failed"))
                        .font(.caption)
                        .foregroundColor(outcome.ok ? .green : .red)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("publish-media-list")
    }
}

struct PublishConfirmSheet: View {
    @EnvironmentObject var model: AppModel

    private var writeRelays: [String] { model.publishWriteRelays }
    private var metadataError: String { model.publishMetadataError }
    private var imageRefs: Blossom.ExtractedImageReferences { model.publishImageReferences }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Publish note publicly?")
                .font(.title3).fontWeight(.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.publishConfirmMessage)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("publish-confirm-message")
                    if let state = model.publishState {
                        publishedStateBlock(state)
                    }
                    publishMetadataBlock
                    mediaPreview
                    relaysBlock
                }
            }
            .frame(maxHeight: 480)
            HStack {
                Button("Cancel") { model.cancelPublishPublic() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("publish-cancel-button")
                Spacer()
                Button("Publish") { model.confirmPublishPublic() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(writeRelays.isEmpty || !metadataError.isEmpty || model.publishingPublicNote)
                    .accessibilityIdentifier("publish-confirm-button")
            }
        }
        .padding(18)
        .frame(width: 560, height: 620, alignment: .topLeading)
    }

    private var publishMetadataBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Details (optional)")
                .font(.caption).fontWeight(.semibold).foregroundColor(.secondary)
            Text("Summary").font(.caption)
            TextField("Short summary for cards and previews", text: $model.publishSummary)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("publish-meta-summary")
            Text("Cover image address").font(.caption)
            TextField("Hash-addressed Blossom image address", text: $model.publishCoverImage)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("publish-meta-image")
            Text("Language").font(.caption)
            TextField("en", text: $model.publishLanguage)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("publish-meta-language")
                .onChange(of: model.publishLanguage) { value in
                    let cleaned = String(value.lowercased().filter { $0.isLetter }.prefix(2))
                    if cleaned != value { model.publishLanguage = cleaned }
                }
            Text("Two-letter ISO 639-1 code, e.g. en, de, ja. Leave empty to omit language tags.")
                .font(.caption2).foregroundColor(.secondary)
            if !metadataError.isEmpty {
                Text(metadataError)
                    .font(.caption)
                    .foregroundColor(.red)
                    .accessibilityIdentifier("publish-metadata-error")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(6)
    }

    private var mediaPreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Images").font(.caption).fontWeight(.semibold).foregroundColor(.secondary)
            if !imageRefs.blossom.isEmpty {
                Text("\(imageRefs.blossom.count) hash-addressed Blossom image(s) detected.")
                    .font(.caption)
                if model.mediaServers.isEmpty {
                    Text("No Blossom servers are configured. The document can still publish, but images are not uploaded or mirrored. Add HTTPS servers in Settings → Media servers.")
                        .font(.caption2).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("publish-media-destinations")
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("On publish they are mirrored to your Blossom servers:")
                            .font(.caption2).foregroundColor(.secondary)
                        ForEach(model.mediaServers, id: \.self) { server in
                            Text(server)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("publish-media-destinations")
                }
            }
            if !imageRefs.nonBlossom.isEmpty {
                Text("\(imageRefs.nonBlossom.count) image reference(s) are not hash-addressed Blossom images. They will not be uploaded, mirrored, or copied to your Blossom servers, and readers show them as inert links.")
                    .font(.caption2).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("publish-nonblossom-warning")
            }
            if imageRefs.blossom.isEmpty && imageRefs.nonBlossom.isEmpty {
                Text("No images detected in the body or cover field.")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private var relaysBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if writeRelays.isEmpty {
                Text("No write relays are configured. Add a relay in Settings before publishing.")
                    .font(.caption).foregroundColor(.orange)
                    .accessibilityIdentifier("publish-no-relays-warning")
            } else {
                Text("Write relays (\(writeRelays.count))")
                    .font(.caption).fontWeight(.semibold).foregroundColor(.secondary)
                ForEach(writeRelays, id: \.self) { relay in
                    Text(relay)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            Text("Public posts can be copied and cached by relays. Deleting the note in Markdown City does not remove published copies.")
                .font(.caption2).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func publishedStateBlock(_ state: PublicDocument.PublishState) -> some View {
        let comparison = model.publishComparison
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Last published \(formatDate(state.publishedLocallyAt)) · event \(String(state.eventId.prefix(12)))")
                    .font(.caption).foregroundColor(.secondary)
                if let link = model.publishStateShareURL.flatMap({ URL(string: $0) }) {
                    Link("View public version", destination: link)
                        .font(.caption)
                        .accessibilityIdentifier("publish-view-public-link")
                }
            }
            if let comparison = comparison {
                if !comparison.changed && metadataError.isEmpty {
                    Text("Published version matches this saved note — no local changes.")
                        .font(.caption2).foregroundColor(.secondary)
                        .accessibilityIdentifier("publish-state-unchanged")
                }
                if comparison.changed {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Unpublished local changes: \(comparison.changes.joined(separator: ", ")).")
                            .font(.caption).foregroundColor(.orange)
                            .accessibilityIdentifier("publish-local-changes")
                        DisclosureGroup("Compare with published version (+\(comparison.addedLines) / -\(comparison.removedLines))") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(Array(comparison.diff.enumerated()), id: \.offset) { _, line in
                                        Text(diffPrefix(line.kind) + line.text)
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundColor(diffColor(line.kind))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(6)
                            }
                            .frame(maxHeight: 150)
                            .background(Color.secondary.opacity(0.08))
                            .cornerRadius(4)
                        }
                        .accessibilityIdentifier("publish-diff-details")
                        Button("Load published version into editor") { model.loadPublishedVersionIntoDraft() }
                            .accessibilityIdentifier("publish-load-published-button")
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("publish-state")
    }

    private func diffPrefix(_ kind: PublicDocument.DiffLine.Kind) -> String {
        switch kind {
        case .added: return "+ "
        case .removed: return "- "
        case .same: return "  "
        }
    }

    private func diffColor(_ kind: PublicDocument.DiffLine.Kind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .same: return .secondary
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
            let item = Self.bulletParts(text)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.marker).bold().frame(width: 14, alignment: .leading)
                Text(MarkdownBlock.inline(item.body))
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

    /// Renders GFM task-list items as ☐/☑ and strips the marker from the inline body; other bullets keep •.
    private static func bulletParts(_ text: String) -> (marker: String, body: String) {
        if text.hasPrefix("[ ] ") { return ("☐", String(text.dropFirst(4))) }
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return ("☑", String(text.dropFirst(4))) }
        return ("•", text)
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

    private var mediaSyncStatusText: String {
        let synced = model.mediaLastSyncedAt.map { formatDate($0) } ?? "never"
        return "kind 10063 last synced: \(synced)" + (model.mediaListDirty ? " · pending publish on next Sync" : "")
    }

    var body: some View {
        ScrollView {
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
            GroupBox(label: Text("Media servers (Blossom)")) {
                VStack(alignment: .leading, spacing: 6) {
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
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(model.mediaServersDraft.enumerated()), id: \.element) { index, server in
                                HStack(spacing: 6) {
                                    Text(server)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button("↑") { model.moveMediaServer(from: index, to: index - 1) }
                                        .disabled(index == 0)
                                        .help("Move up")
                                        .accessibilityIdentifier("media-server-up-\(index)")
                                    Button("↓") { model.moveMediaServer(from: index, to: index + 1) }
                                        .disabled(index == model.mediaServersDraft.count - 1)
                                        .help("Move down")
                                        .accessibilityIdentifier("media-server-down-\(index)")
                                    Button("Remove") { model.removeMediaServer(at: index) }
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
                            .accessibilityIdentifier("media-server-url")
                            .onSubmit { _ = model.addMediaServerFromInput() }
                        Button("Add server") { _ = model.addMediaServerFromInput() }
                            .disabled(model.mediaServerInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("media-server-add-button")
                    }
                    HStack {
                        Button("Save media servers") { model.saveMediaServers() }
                            .accessibilityIdentifier("media-server-save-button")
                        Spacer()
                        Text(mediaSyncStatusText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .accessibilityIdentifier("media-server-status")
                    }
                    Text("Suggested public servers are documented in docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md. Server policies and limits vary; every upload or mirror still checks the server response and reports failures as retryable gaps.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
            GroupBox(label: Text("Editing & sync")) {
                VStack(alignment: .leading, spacing: 6) {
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
        }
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

struct QuickInboxSheet: View {
    @EnvironmentObject var model: AppModel

    private var trimmed: String {
        model.quickInboxText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to inbox")
                .font(.title3).fontWeight(.semibold)
            Text("Appends plain text to your inbox note without opening it.")
                .font(.caption)
                .foregroundColor(.secondary)
            TextField("Inbox item", text: $model.quickInboxText)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("inbox-quick-add-field")
                .onSubmit {
                    if !trimmed.isEmpty { model.submitQuickInbox() }
                }
            if !model.quickInboxError.isEmpty {
                Text(model.quickInboxError)
                    .font(.caption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox-quick-add-error")
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancelQuickInbox() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("inbox-quick-add-cancel")
                Button("Add") { model.submitQuickInbox() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
                    .accessibilityIdentifier("inbox-quick-add-confirm")
            }
        }
        .padding(18)
        .frame(width: 380)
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
                        if model.syncing {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 14, height: 14)
                                .accessibilityLabel("Syncing…")
                        }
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
                    Button(action: { model.presentQuickInbox() }) { Label("Inbox", systemImage: "tray") }
                        .help("Add to inbox")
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
                    .help(model.syncing ? "Syncing…" : "Publish pending notes and fetch changes")
                    .accessibilityLabel(model.syncing ? "Syncing…" : "Sync")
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
        .sheet(isPresented: $model.showQuickInbox) { QuickInboxSheet().environmentObject(model) }
        .sheet(
            isPresented: Binding(
                get: { model.publishingPublicNote || model.showPublishResult },
                set: { presented in
                    if !presented { model.closePublishResult() }
                }
            )
        ) {
            PublishDocumentSheet().environmentObject(model)
        }
        .sheet(isPresented: $model.showPublishConfirm) {
            PublishConfirmSheet().environmentObject(model)
        }
        .alert("Save your changes before publishing.", isPresented: $model.showPublishBlocked) {
            Button("OK", role: .cancel) {}
        }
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
