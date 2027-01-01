import Foundation

/// Shared quick-append todo helper (MC-7). Append format is `- [ ] <text>`.
public enum TodoAppend {
    public static let prefix = "- [ ] "
    public static let unchecked = "☐"
    public static let checked = "☑"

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

    /// Appends one task-list line, using a single newline separator when needed. Returns nil for empty input.
    public static func appendTodo(body: String, text: String) -> String? {
        guard let normalized = normalize(text) else { return nil }
        let line = prefix + normalized
        if body.isEmpty { return line }
        // CRLF is a single grapheme cluster in Swift, so check the final Unicode scalar.
        if body.unicodeScalars.last?.value == 10 { return body + line }
        return body + "\n" + line
    }

    /// True when a note's stored or derived title equals "todo" (case-insensitive).
    public static func hasTodoTitle(_ note: Note) -> Bool {
        let stored = note.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let derived = MarkdownNoteTitle.derive(from: note.body).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return stored == "todo" || derived == "todo"
    }

    public static func hasTodoTag(_ note: Note) -> Bool {
        note.tags.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "todo" }
    }

    /// Target resolution: newest note titled todo, else newest note tagged todo, else nil (create).
    public static func resolveTarget(in notes: [Note]) -> Note? {
        let ordered = notes.sorted { a, b in
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id < b.id
        }
        if let byTitle = ordered.first(where: { hasTodoTitle($0) }) { return byTitle }
        return ordered.first(where: { hasTodoTag($0) })
    }

    /// Converts leading task-list markers for Markdown preview rendering.
    public static func renderCheckboxMarker(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespaces)
        if normalized.hasPrefix("- [ ]") { return unchecked }
        if normalized.lowercased().hasPrefix("- [x]") { return checked }
        return nil
    }
}
