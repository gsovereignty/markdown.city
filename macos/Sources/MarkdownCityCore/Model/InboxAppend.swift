import Foundation

/// Shared quick-append inbox helper. Appends plain text (no checkbox) to the inbox note.
public enum InboxAppend {
    public static let heading = "# inbox"
    public static let noteTitle = "inbox"

    /// Normalizes quick-add input: trim, collapse newlines/blank lines to single spaces, reject empty.
    public static func normalize(_ text: String) -> String? {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let joined = unified.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Appends one plain-text line, using a single newline separator when needed. Returns nil for empty input.
    public static func appendItem(body: String, text: String) -> String? {
        guard let normalized = normalize(text) else { return nil }
        if body.isEmpty { return normalized }
        // CRLF is a single grapheme cluster in Swift, so check the final Unicode scalar.
        if body.unicodeScalars.last?.value == 10 { return body + normalized }
        return body + "\n" + normalized
    }

    /// True when a note's stored or derived title equals "inbox" (case-insensitive).
    public static func hasInboxTitle(_ note: Note) -> Bool {
        let stored = note.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let derived = MarkdownNoteTitle.derive(from: note.body).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return stored == "inbox" || derived == "inbox"
    }

    public static func hasInboxTag(_ note: Note) -> Bool {
        note.tags.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "inbox" }
    }

    /// Target resolution: newest note titled inbox, else newest note tagged inbox, else nil (create).
    public static func resolveTarget(in notes: [Note]) -> Note? {
        let ordered = notes.sorted { a, b in
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id < b.id
        }
        if let byTitle = ordered.first(where: { hasInboxTitle($0) }) { return byTitle }
        return ordered.first(where: { hasInboxTag($0) })
    }
}
