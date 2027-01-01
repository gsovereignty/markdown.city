import SwiftUI
import UIKit
import UniformTypeIdentifiers
import MarkdownCityCore

struct NoteDetailView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmDelete = false
    @State private var showImagePicker = false
    @State private var imageDropTargeted = false
    @State private var keyboardDismissTick = 0
    @FocusState private var focusedField: Field?

    private enum Field {
        case tags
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
                MarkdownSourceTextViewIOS(
                    text: $model.draftBody,
                    dismissTrigger: keyboardDismissTick,
                    editorSession: model.editorSession
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(6)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(imageDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25)))
                    .accessibilityIdentifier("note-body")
                    .onDrop(of: [UTType.fileURL], isTargeted: $imageDropTargeted) { providers in
                        handleDroppedImages(providers)
                    }
                HStack(spacing: 8) {
                    Button {
                        showImagePicker = true
                    } label: {
                        Label(model.uploadingImage ? "Uploading…" : "Insert image", systemImage: "photo")
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                    .disabled(model.uploadingImage || model.mediaServers.isEmpty)
                    .accessibilityIdentifier("editor-image-button")
                    Button {
                        pasteImageFromPasteboard()
                    } label: {
                        Label("Paste image", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                    .disabled(model.uploadingImage || model.mediaServers.isEmpty)
                    .accessibilityIdentifier("editor-paste-image-button")
                    if model.uploadingImage {
                        ProgressView()
                    }
                    Text(model.mediaServers.isEmpty
                        ? "Add a Blossom server in Settings → Media servers to upload images."
                        : "PNG, JPEG, WebP, GIF, or AVIF up to 20 MiB. Paste or drop an image into the editor.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .accessibilityIdentifier("editor-image-hint")
                    Spacer(minLength: 0)
                }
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

            if !model.saveStateLabel.isEmpty {
                Text(model.saveStateLabel)
                    .font(.caption2)
                    .foregroundColor(model.isDirty ? .orange : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityIdentifier("save-state-label")
            }

            HStack(spacing: 12) {
                Button(action: {
                    if model.isDirty { model.saveDraft() }
                }) {
                    Label(model.saveButtonTitle, systemImage: model.isDirty ? "square.and.arrow.down" : "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.isDirty)
                .accessibilityIdentifier("save-button")
                Button(action: { model.openHistory() }) {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.bordered)
                .disabled(model.selectedId == nil)
                .accessibilityIdentifier("history-button")
                Button(role: .destructive, action: { confirmDelete = true }) {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(model.selectedId == nil)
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
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: { model.requestPublishPublic() }) {
                    Label("Publish", systemImage: "globe")
                }
                .disabled(model.selectedId == nil || model.publishingPublicNote)
                .accessibilityIdentifier("publish-button")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                    keyboardDismissTick += 1
                }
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
        .sheet(
            isPresented: Binding(
                get: { model.publishingPublicNote || model.showPublishResult },
                set: { presented in
                    if !presented { model.closePublishResult() }
                }
            )
        ) {
            PublishDocumentSheetIOS().environmentObject(model)
        }
        .sheet(isPresented: $model.showPublishConfirm) {
            PublishConfirmSheetIOS().environmentObject(model)
        }
        .alert("Save your changes before publishing.", isPresented: $model.showPublishBlocked) {
            Button("OK", role: .cancel) {}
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
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > Blossom.maxBlobBytes {
                model.statusMessage = "The image is larger than 20 MiB and can't be uploaded."
                return
            }
            do {
                let data = try Data(contentsOf: url)
                Task { @MainActor in
                    _ = await model.uploadEditorImage(data: [UInt8](data), filename: url.lastPathComponent)
                }
            } catch {
                model.statusMessage = "Could not read the image: \(error.localizedDescription)"
            }
        case .failure(let error):
            model.statusMessage = "Image picker failed: \(error.localizedDescription)"
        }
    }

    private func pasteImageFromPasteboard() {
        guard let image = UIPasteboard.general.image, let png = image.pngData() else {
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

/// Live-styled Markdown source editor for iOS (MC-1): applies `MarkdownSourceTokenizer` attributes
/// to a `UITextView` without rewriting characters, so the raw Markdown source round-trips exactly.
struct MarkdownSourceTextViewIOS: UIViewRepresentable {
    @Binding var text: String
    var dismissTrigger: Int = 0
    var editorSession: Int = 0

    static let baseFontSize: CGFloat = 17

    static func headingFontSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 28
        case 2: return 23
        case 3: return 20
        case 4: return 18
        default: return 16
        }
    }

    static func baseFont() -> UIFont {
        UIFont.monospacedSystemFont(ofSize: baseFontSize, weight: .regular)
    }

    static func headingLineHeight(_ level: Int) -> CGFloat {
        ceil(headingFontSize(level) * 1.3)
    }

    static func headingLevel(at location: Int, in text: String) -> Int? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let clamped = max(0, min(location, ns.length))
        let lineRange = ns.lineRange(for: NSRange(location: clamped, length: 0))
        var line = ns.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        if line.hasSuffix("\r") { line.removeLast() }
        let chars = Array(line)
        var i = 0
        while i < chars.count && i < 3 && chars[i] == " " { i += 1 }
        var hashes = 0
        while i + hashes < chars.count && chars[i + hashes] == "#" { hashes += 1 }
        guard (1...6).contains(hashes) else { return nil }
        let next = i + hashes
        if next < chars.count && chars[next] != " " && chars[next] != "\t" { return nil }
        return hashes
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.textColor = .label
        textView.font = Self.baseFont()
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.spellCheckingType = .no
        textView.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.adjustsFontForContentSizeCategory = false
        textView.accessibilityIdentifier = "note-body"
        textView.text = text
        context.coordinator.textView = textView
        context.coordinator.lastDismissTrigger = dismissTrigger
        context.coordinator.lastSession = editorSession
        context.coordinator.installAccessory(on: textView)
        context.coordinator.applyStyling(to: textView, text: text)
        Self.scrollToStart(textView)
        return textView
    }

    static func scrollToStart(_ textView: UITextView) {
        let start = NSRange(location: 0, length: 0)
        textView.selectedRange = start
        textView.scrollRangeToVisible(start)
        textView.setContentOffset(.zero, animated: false)
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastDismissTrigger != dismissTrigger {
            context.coordinator.lastDismissTrigger = dismissTrigger
            if textView.isFirstResponder {
                textView.resignFirstResponder()
            }
        }
        let sessionChanged = context.coordinator.lastSession != editorSession
        if sessionChanged {
            // If IME marked text is active, retry on the next update instead of losing the reset.
            guard textView.markedTextRange == nil else { return }
            context.coordinator.lastSession = editorSession
            if textView.text != text {
                textView.text = text
            }
            context.coordinator.applyStyling(to: textView, text: text)
            Self.scrollToStart(textView)
            return
        }
        if textView.text != text, textView.markedTextRange == nil {
            let previous = textView.selectedRange
            textView.text = text
            let length = (text as NSString).length
            let location = min(previous.location, length)
            textView.selectedRange = NSRange(location: location, length: 0)
            context.coordinator.applyStyling(to: textView, text: text)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownSourceTextViewIOS
        weak var textView: UITextView?
        var lastDismissTrigger = 0
        var lastSession = 0
        private var pendingRestyle = false

        init(_ parent: MarkdownSourceTextViewIOS) {
            self.parent = parent
        }

        /// Fallback accessory bar so Done always dismisses the keyboard for the bridged text view.
        func installAccessory(on textView: UITextView) {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            toolbar.items = [
                UIBarButtonItem(systemItem: .flexibleSpace),
                UIBarButtonItem(title: "Done", style: .done, target: self, action: #selector(doneTapped)),
            ]
            toolbar.sizeToFit()
            textView.inputAccessoryView = toolbar
        }

        @objc func doneTapped() {
            textView?.resignFirstResponder()
        }

        func textViewDidChange(_ textView: UITextView) {
            // Skip restyling and binding updates while an IME composition is marked.
            if textView.markedTextRange != nil {
                pendingRestyle = true
                return
            }
            pendingRestyle = false
            let newText = textView.text ?? ""
            if parent.text != newText {
                parent.text = newText
            }
            applyStyling(to: textView, text: newText)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.markedTextRange != nil { return }
            if pendingRestyle {
                pendingRestyle = false
                let newText = textView.text ?? ""
                if parent.text != newText {
                    parent.text = newText
                }
                applyStyling(to: textView, text: newText)
                return
            }
            updateTypingAttributes(textView)
        }

        private func updateTypingAttributes(_ textView: UITextView) {
            let text = textView.text ?? ""
            let level = MarkdownSourceTextViewIOS.headingLevel(at: textView.selectedRange.location, in: text)
            let font: UIFont = level.map {
                UIFont.monospacedSystemFont(ofSize: MarkdownSourceTextViewIOS.headingFontSize($0), weight: .bold)
            } ?? MarkdownSourceTextViewIOS.baseFont()
            textView.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
        }

        /// Attribute-only styling: characters, selection, scroll and undo are untouched.
        func applyStyling(to textView: UITextView, text: String) {
            if textView.markedTextRange != nil { return }
            let storage = textView.textStorage
            guard storage.string == text else { return }
            let baseFont = MarkdownSourceTextViewIOS.baseFont()
            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: UIColor.label,
            ]
            let lines = MarkdownSourceTokenizer.tokenize(text)

            storage.beginEditing()
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.setAttributes(baseAttributes, range: fullRange)

            var offset = 0
            for (lineIndex, line) in lines.enumerated() {
                let lineOffset = offset
                let heading = line.headingLevel
                let size = heading.map(MarkdownSourceTextViewIOS.headingFontSize) ?? MarkdownSourceTextViewIOS.baseFontSize
                let lineFont: UIFont = heading != nil
                    ? UIFont.monospacedSystemFont(ofSize: size, weight: .bold)
                    : baseFont
                for token in line.tokens {
                    let length = (token.text as NSString).length
                    if length > 0, offset + length <= storage.length {
                        let range = NSRange(location: offset, length: length)
                        var attrs: [NSAttributedString.Key: Any] = [:]
                        switch token.kind {
                        case .plain:
                            attrs[.font] = lineFont
                        case .bold:
                            attrs[.font] = heading != nil
                                ? lineFont
                                : UIFont.monospacedSystemFont(ofSize: size, weight: .bold)
                        case .italic:
                            attrs[.font] = lineFont
                            attrs[.obliqueness] = 0.18
                        case .code:
                            attrs[.font] = lineFont
                            attrs[.backgroundColor] = UIColor.label.withAlphaComponent(0.08)
                        case .mark:
                            attrs[.font] = lineFont
                            attrs[.foregroundColor] = UIColor.secondaryLabel
                        case .checkbox:
                            attrs[.font] = UIFont.monospacedSystemFont(ofSize: size, weight: .bold)
                            attrs[.foregroundColor] = UIColor.tintColor
                        }
                        if !attrs.isEmpty {
                            storage.addAttributes(attrs, range: range)
                        }
                    }
                    offset += length
                }
                if heading != nil {
                    let style = NSMutableParagraphStyle()
                    style.minimumLineHeight = MarkdownSourceTextViewIOS.headingLineHeight(line.headingLevel ?? 6)
                    let lineLength = offset - lineOffset + (lineIndex < lines.count - 1 ? 1 : 0)
                    if lineLength > 0, lineOffset + lineLength <= storage.length {
                        storage.addAttribute(
                            .paragraphStyle,
                            value: style,
                            range: NSRange(location: lineOffset, length: lineLength)
                        )
                    }
                }
                if lineIndex < lines.count - 1 {
                    offset += 1
                }
            }
            storage.endEditing()
            updateTypingAttributes(textView)
        }
    }
}

struct PublishDocumentSheetIOS: View {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.publishingPublicNote {
                    HStack(spacing: 10) {
                        ProgressView()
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Share link").font(.caption).foregroundColor(.secondary)
                            TextField("Share link", text: .constant(result.shareURL))
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .accessibilityIdentifier("publish-share-url")
                            Button("Copy link") { model.copyPublishShareLink() }
                                .buttonStyle(.bordered)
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
                                    .buttonStyle(.bordered)
                                    .disabled(model.publishingPublicNote)
                                    .accessibilityIdentifier("publish-retry-failed-button")
                            }
                            Spacer()
                            Button("Close") { model.closePublishResult() }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("publish-close-button")
                        }
                    } else {
                        Text(result.message)
                            .foregroundColor(.red)
                            .accessibilityIdentifier("publish-error")
                        if !result.relays.isEmpty { relayList(result.relays) }
                        HStack {
                            Button("Close") { model.closePublishResult() }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("publish-close-button")
                            Spacer()
                            Button("Try again") { model.retryPublishPublic() }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("publish-retry-button")
                        }
                    }
                } else {
                    Text("Publishing…")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

struct PublishConfirmSheetIOS: View {
    @EnvironmentObject var model: AppModel

    private var writeRelays: [String] { model.publishWriteRelays }
    private var metadataError: String { model.publishMetadataError }
    private var imageRefs: Blossom.ExtractedImageReferences { model.publishImageReferences }

    var body: some View {
        NavigationStack {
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
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Publish note publicly?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { model.cancelPublishPublic() }
                        .accessibilityIdentifier("publish-cancel-button")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Publish") { model.confirmPublishPublic() }
                        .disabled(writeRelays.isEmpty || !metadataError.isEmpty || model.publishingPublicNote)
                        .accessibilityIdentifier("publish-confirm-button")
                }
            }
        }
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
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("publish-meta-image")
            Text("Language").font(.caption)
            TextField("en", text: $model.publishLanguage)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
                            .background(Color(uiColor: .systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .accessibilityIdentifier("publish-diff-details")
                        Button("Load published version into editor") { model.loadPublishedVersionIntoDraft() }
                            .buttonStyle(.bordered)
                            .font(.caption)
                            .accessibilityIdentifier("publish-load-published-button")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
