#if os(macOS)
import SwiftUI
import AppKit
import MarkdownCityCore

/// Live-styled Markdown source editor (MC-1).
/// Wraps an `NSTextView` and applies attributes from `MarkdownSourceTokenizer` without ever
/// rewriting characters: markers stay visible and editable and the binding round-trips exactly.
struct MarkdownSourceTextView: NSViewRepresentable {
    @Binding var text: String
    var editorSession: Int = 0

    static let baseFontSize: CGFloat = 13

    static func headingFontSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 28
        case 2: return 23
        case 3: return 20
        case 4: return 18
        default: return 16
        }
    }

    static func headingLineHeight(_ level: Int) -> CGFloat {
        ceil(headingFontSize(level) * 1.3)
    }

    static func baseAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: baseFontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        let scrollView = NSScrollView(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = NSTextView(frame: frame)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.font = NSFont.monospacedSystemFont(ofSize: Self.baseFontSize, weight: .regular)
        textView.delegate = context.coordinator
        textView.setAccessibilityIdentifier("note-body")

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastSession = editorSession
        textView.string = text
        context.coordinator.applyStyling(to: textView, text: text)
        Self.scrollToStart(textView, in: scrollView)
        return scrollView
    }

    static func scrollToStart(_ textView: NSTextView, in scrollView: NSScrollView) {
        let start = NSRange(location: 0, length: 0)
        textView.setSelectedRange(start)
        textView.scrollRangeToVisible(start)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let sessionChanged = context.coordinator.lastSession != editorSession
        if sessionChanged {
            // If IME marked text is active, retry on the next update instead of losing the reset.
            guard !textView.hasMarkedText() else { return }
            context.coordinator.lastSession = editorSession
            if textView.string != text {
                textView.string = text
            }
            context.coordinator.applyStyling(to: textView, text: text)
            Self.scrollToStart(textView, in: scrollView)
            return
        }
        guard textView.string != text, !textView.hasMarkedText() else { return }
        let previous = textView.selectedRange()
        textView.string = text
        let length = (text as NSString).length
        let location = min(previous.location, length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        context.coordinator.applyStyling(to: textView, text: text)
    }

    /// Fast ATX heading detection for the caret line so typing attributes match the line style.
    static func headingLevel(at location: Int, in text: String) -> Int? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let clamped = max(0, min(location, ns.length))
        let lineRange = ns.lineRange(for: NSRange(location: clamped, length: 0))
        var scalars = Array(ns.substring(with: lineRange).unicodeScalars)
        if scalars.last?.value == 10 { scalars.removeLast() }
        if scalars.last?.value == 13 { scalars.removeLast() }
        let chars = scalars.map { Character($0) }
        var i = 0
        while i < chars.count && i < 3 && chars[i] == " " { i += 1 }
        var hashes = 0
        while i + hashes < chars.count && chars[i + hashes] == "#" { hashes += 1 }
        guard (1...6).contains(hashes) else { return nil }
        let next = i + hashes
        if next < chars.count && chars[next] != " " && chars[next] != "\t" { return nil }
        return hashes
    }

    static func typingAttributes(forHeading level: Int?) -> [NSAttributedString.Key: Any] {
        let size = level.map(headingFontSize) ?? baseFontSize
        let weight: NSFont.Weight = level == nil ? .regular : .bold
        return [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.labelColor,
        ]
    }

    static func updateTypingAttributes(for textView: NSTextView) {
        let level = headingLevel(at: textView.selectedRange().location, in: textView.string)
        textView.typingAttributes = typingAttributes(forHeading: level)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownSourceTextView
        weak var textView: NSTextView?
        var lastSession = 0
        private var pendingRestyle = false

        init(_ parent: MarkdownSourceTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            // Skip restyling and binding updates while an IME composition is marked.
            if tv.hasMarkedText() {
                pendingRestyle = true
                return
            }
            pendingRestyle = false
            let newText = tv.string
            if parent.text != newText {
                parent.text = newText
            }
            applyStyling(to: tv, text: newText)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            MarkdownSourceTextView.updateTypingAttributes(for: tv)
            if pendingRestyle && !tv.hasMarkedText() {
                pendingRestyle = false
                let newText = tv.string
                if parent.text != newText {
                    parent.text = newText
                }
                applyStyling(to: tv, text: newText)
            }
        }

        /// Attribute-only styling: characters, selection, scroll and undo history are untouched.
        func applyStyling(to textView: NSTextView, text: String) {
            guard let storage = textView.textStorage else { return }
            if textView.hasMarkedText() { return }
            guard storage.string == text else { return }

            let baseFont = NSFont.monospacedSystemFont(ofSize: MarkdownSourceTextView.baseFontSize, weight: .regular)
            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
            ]
            let lines = MarkdownSourceTokenizer.tokenize(text)

            storage.beginEditing()
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.setAttributes(baseAttributes, range: fullRange)

            var offset = 0
            for (lineIndex, line) in lines.enumerated() {
                let lineOffset = offset
                let heading = line.headingLevel
                let size = heading.map(MarkdownSourceTextView.headingFontSize) ?? MarkdownSourceTextView.baseFontSize
                let lineFont: NSFont = heading != nil
                    ? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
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
                                : NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
                        case .italic:
                            attrs[.font] = lineFont
                            attrs[.obliqueness] = 0.18
                        case .code:
                            attrs[.font] = lineFont
                            attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
                        case .mark:
                            attrs[.font] = lineFont
                            attrs[.foregroundColor] = NSColor.secondaryLabelColor
                        case .checkbox:
                            attrs[.font] = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
                            attrs[.foregroundColor] = NSColor.controlAccentColor
                        }
                        if !attrs.isEmpty {
                            storage.addAttributes(attrs, range: range)
                        }
                    }
                    offset += length
                }
                if heading != nil {
                    let style = NSMutableParagraphStyle()
                    style.minimumLineHeight = MarkdownSourceTextView.headingLineHeight(line.headingLevel ?? 6)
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
            MarkdownSourceTextView.updateTypingAttributes(for: textView)
        }
    }
}
#endif
