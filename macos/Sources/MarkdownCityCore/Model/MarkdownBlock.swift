import Foundation

/// Block-aware markdown preview (headings, lists, code fences, quotes, rules, tables, inline styles).
/// SwiftUI's Text(AttributedString(markdown:)) drops block separation and newlines, so blocks are
/// parsed explicitly here, mirroring the Android MarkdownView renderer.
public enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case bullet(String)
    case numbered(String, String)
    case quote([String])
    case code(String)
    case table(MarkdownTable)
    case rule
    case spacer

    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.code(codeLines.joined(separator: "\n")))
            } else if trimmed.range(of: "^(---|\\*\\*\\*|___)\\s*$", options: .regularExpression) != nil {
                blocks.append(.rule)
                i += 1
            } else if line.range(of: "^(#{1,6})\\s+.*", options: .regularExpression) != nil {
                let level = line.prefix(while: { $0 == "#" }).count
                let text = String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level, text))
                i += 1
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("> ") || trimmed == ">" {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].range(of: "^\\s*>", options: .regularExpression) != nil {
                    var q = lines[i].replacingOccurrences(of: "^\\s*>", with: "", options: .regularExpression)
                    if q.hasPrefix(" ") { q.removeFirst() }
                    quoteLines.append(q)
                    i += 1
                }
                blocks.append(.quote(quoteLines))
            } else if let r = line.range(of: "^\\s*[-*+]\\s+", options: .regularExpression) {
                blocks.append(.bullet(String(line[r.upperBound...])))
                i += 1
            } else if let r = line.range(of: "^\\s*(\\d+)\\.\\s+", options: .regularExpression) {
                let full = String(line[r])
                let num = full.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                blocks.append(.numbered(num, String(line[r.upperBound...])))
                i += 1
            } else if let parsed = MarkdownTables.parseAt(lines: lines, start: i) {
                blocks.append(.table(parsed.table))
                i = parsed.nextIndex
            } else if trimmed.isEmpty {
                blocks.append(.spacer)
                i += 1
            } else {
                var para: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty
                        || isBlockStart(l)
                        || MarkdownTables.parseAt(lines: lines, start: i) != nil { break }
                    para.append(l)
                    i += 1
                }
                if para.isEmpty {
                    // Defensive: a line that looks like a block start but was not matched by any
                    // block branch must still advance so parsing always terminates.
                    para.append(lines[i])
                    i += 1
                }
                blocks.append(.paragraph(para.joined(separator: "\n")))
            }
        }
        return blocks
    }

    public static func isBlockStart(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") || t.hasPrefix("```") || t.hasPrefix("> ") { return true }
        if line.range(of: "^\\s*[-*+]\\s+", options: .regularExpression) != nil { return true }
        if line.range(of: "^\\s*\\d+\\.\\s+", options: .regularExpression) != nil { return true }
        if t.range(of: "^(---|\\*\\*\\*|___)\\s*$", options: .regularExpression) != nil { return true }
        return false
    }

    public static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let attr = try? AttributedString(markdown: text, options: options) {
            return attr
        }
        return AttributedString(text)
    }
}
