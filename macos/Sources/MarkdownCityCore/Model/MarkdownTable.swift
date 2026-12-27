import Foundation

/// Column alignment parsed from a GFM pipe-table delimiter row.
public enum MarkdownTableAlignment: Equatable {
    case left
    case center
    case right
}

/// A parsed GitHub-flavoured markdown pipe table. Rows are normalised to `columnCount` cells.
public struct MarkdownTable: Equatable {
    public let header: [String]
    public let alignments: [MarkdownTableAlignment]
    public let rows: [[String]]

    public var columnCount: Int { header.count }

    public init(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]]) {
        self.header = header
        self.alignments = alignments
        self.rows = rows
    }
}

public struct ParsedMarkdownTable: Equatable {
    public let table: MarkdownTable
    public let nextIndex: Int

    public init(table: MarkdownTable, nextIndex: Int) {
        self.table = table
        self.nextIndex = nextIndex
    }
}

/// Deterministic GFM pipe-table parser mirroring the Android `MarkdownTables` implementation.
public enum MarkdownTables {
    private static let delimiterPattern = "^:?-+:?$"
    private static let headingPattern = "^#{1,6}\\s+"
    private static let rulePattern = "^(---|\\*\\*\\*|___)\\s*$"
    private static let bulletPattern = "^\\s*[-*+]\\s+"
    private static let numberedPattern = "^\\s*\\d+\\.\\s+"

    /// Parses a pipe table starting at `start` when `lines[start]` is a header row followed by a
    /// delimiter row (e.g. `|---|---|`) with the same number of cells. Returns the table and the
    /// index of the first line after it, or nil when the lines are not a table.
    public static func parseAt(lines: [String], start: Int) -> ParsedMarkdownTable? {
        guard start >= 0, start + 1 < lines.count else { return nil }
        let headerLine = lines[start]
        let delimiterLine = lines[start + 1]
        guard headerLine.contains("|"), delimiterLine.contains("|") else { return nil }
        let header = splitRow(headerLine)
        let delimiter = splitRow(delimiterLine)
        guard !header.isEmpty, delimiter.count == header.count else { return nil }
        guard delimiter.allSatisfy({ matches(delimiterPattern, $0) }) else { return nil }
        let alignments: [MarkdownTableAlignment] = delimiter.map { cell in
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left && right { return .center }
            if right { return .right }
            return .left
        }
        var rows: [[String]] = []
        var i = start + 2
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) || !line.contains("|") || isOtherBlockStart(line) { break }
            let cells = splitRow(line)
            rows.append((0..<header.count).map { col in col < cells.count ? cells[col] : "" })
            i += 1
        }
        let table = MarkdownTable(header: header, alignments: alignments, rows: rows)
        return ParsedMarkdownTable(table: table, nextIndex: i)
    }

    /// Splits one table row into trimmed cells, handling optional outer pipes and escaped `\|`.
    public static func splitRow(_ line: String) -> [String] {
        var chars = Array(line.trimmingCharacters(in: .whitespaces))
        if chars.first == "|" { chars.removeFirst() }
        if chars.last == "|" && !isEscaped(chars, chars.count - 1) { chars.removeLast() }
        var cells: [String] = []
        var cell = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                cell.append("|")
                i += 2
                continue
            }
            if ch == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(ch)
            }
            i += 1
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isEscaped(_ chars: [Character], _ index: Int) -> Bool {
        var backslashes = 0
        var i = index - 1
        while i >= 0 && chars[i] == "\\" {
            backslashes += 1
            i -= 1
        }
        return backslashes % 2 == 1
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isOtherBlockStart(_ line: String) -> Bool {
        let trimmedStart = String(line.drop(while: { $0.isWhitespace }))
        let trimmed = trimmedStart.trimmingCharacters(in: .whitespaces)
        return trimmedStart.hasPrefix("```") ||
            matches(headingPattern, trimmedStart) ||
            matches(rulePattern, trimmed) ||
            trimmedStart.hasPrefix("> ") || trimmed == ">" ||
            matches(bulletPattern, line) ||
            matches(numberedPattern, line)
    }
}
