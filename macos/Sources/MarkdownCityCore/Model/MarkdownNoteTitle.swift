import Foundation

/// Derives a display title from markdown content: first heading, else the first non-empty line.
public enum MarkdownNoteTitle {
    public static func derive(from body: String) -> String {
        let lines = normalizedLines(body)
        guard let idx = titleLineIndex(lines) else { return "" }
        return headingText(lines[idx]) ?? lines[idx].trimmingCharacters(in: .whitespaces)
    }

    /// Title shown in lists: markdown heading first, then the stored title, then "(Untitled)".
    public static func displayTitle(body: String, storedTitle: String) -> String {
        let derived = derive(from: body)
        if !derived.isEmpty { return derived }
        return storedTitle.isEmpty ? "(Untitled)" : storedTitle
    }

    /// Remaining body text for list snippets, with the line used as the title removed.
    public static func snippet(from body: String) -> String {
        let lines = normalizedLines(body)
        let titleIndex = titleLineIndex(lines)
        return lines.enumerated()
            .filter { index, line in
                index != titleIndex && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .map { $0.element.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
    }

    private static func normalizedLines(_ body: String) -> [String] {
        body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func titleLineIndex(_ lines: [String]) -> Int? {
        if let heading = lines.firstIndex(where: { headingText($0) != nil }) { return heading }
        return lines.firstIndex { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func headingText(_ line: String) -> String? {
        let chars = Array(line)
        var hashes = 0
        while hashes < chars.count && chars[hashes] == "#" { hashes += 1 }
        guard (1...6).contains(hashes), hashes < chars.count, chars[hashes].isWhitespace else { return nil }
        var text = String(chars.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? nil : text
    }
}
