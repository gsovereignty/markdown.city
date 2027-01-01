import Foundation

/// Lossless Markdown source tokens for live-styled editing (mirrors web/src/core/model/sourceTokens.ts).
/// Joining every token's text (and line breaks) always reproduces the input exactly.
public enum MarkdownSourceTokenKind: String, Equatable {
    case plain
    case bold
    case italic
    case code
    case mark
    case checkbox
}

public struct MarkdownSourceToken: Equatable {
    public var kind: MarkdownSourceTokenKind
    public var text: String

    public init(kind: MarkdownSourceTokenKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct MarkdownSourceLine: Equatable {
    public var headingLevel: Int?
    public var tokens: [MarkdownSourceToken]

    public init(headingLevel: Int?, tokens: [MarkdownSourceToken]) {
        self.headingLevel = headingLevel
        self.tokens = tokens
    }
}

public enum MarkdownSourceTokenizer {
    private static let escapable: Set<Character> = ["\\", "`", "*", "_", "{", "}", "[", "]", "(", ")", "#", "+", "-", ".", "!"]

    public static func tokenize(_ source: String) -> [MarkdownSourceLine] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [MarkdownSourceLine] = []
        var fence: (char: Character, length: Int)? = nil

        for line in lines {
            let chars = Array(line)
            if let currentFence = fence {
                if let m = fenceMatch(chars),
                   m.char == currentFence.char,
                   m.length >= currentFence.length,
                   m.rest.allSatisfy({ $0.isWhitespace }) {
                    fence = nil
                }
                out.append(MarkdownSourceLine(headingLevel: nil, tokens: line.isEmpty ? [] : [MarkdownSourceToken(kind: .plain, text: line)]))
                continue
            }
            if let m = fenceMatch(chars) {
                fence = (m.char, m.length)
                out.append(MarkdownSourceLine(headingLevel: nil, tokens: line.isEmpty ? [] : [MarkdownSourceToken(kind: .plain, text: line)]))
                continue
            }
            if let heading = headingMatch(chars) {
                let marker = String(chars[0..<heading.markerLength])
                let rest = String(chars[heading.markerLength...])
                var tokens: [MarkdownSourceToken] = [MarkdownSourceToken(kind: .mark, text: marker)]
                tokens.append(contentsOf: tokenizeInline(rest))
                out.append(MarkdownSourceLine(headingLevel: heading.level, tokens: tokens))
                continue
            }
            if let checkbox = checkboxMatch(chars) {
                var tokens: [MarkdownSourceToken] = []
                if checkbox.markerStart > 0 {
                    tokens.append(MarkdownSourceToken(kind: .plain, text: String(chars[0..<checkbox.markerStart])))
                }
                tokens.append(MarkdownSourceToken(kind: .checkbox, text: String(chars[checkbox.markerStart..<checkbox.markerEnd])))
                let rest = String(chars[checkbox.markerEnd...])
                tokens.append(contentsOf: tokenizeInline(rest))
                out.append(MarkdownSourceLine(headingLevel: nil, tokens: tokens))
                continue
            }
            out.append(MarkdownSourceLine(headingLevel: nil, tokens: tokenizeInline(line)))
        }
        return out
    }

    /// Reconstructs the exact original source from tokens.
    public static func joined(_ lines: [MarkdownSourceLine]) -> String {
        lines.map { line in line.tokens.map(\.text).joined() }.joined(separator: "\n")
    }

    private static func foreachLine(_ line: String) -> [Character] { Array(line) }

    private static func fenceMatch(_ chars: [Character]) -> (char: Character, length: Int, rest: [Character])? {
        var i = 0
        while i < chars.count && i < 3 && chars[i] == " " { i += 1 }
        guard i < chars.count, chars[i] == "`" || chars[i] == "~" else { return nil }
        let ch = chars[i]
        var run = 0
        while i + run < chars.count && chars[i + run] == ch { run += 1 }
        guard run >= 3 else { return nil }
        return (ch, run, Array(chars[(i + run)...]))
    }

    private static func headingMatch(_ chars: [Character]) -> (level: Int, markerLength: Int)? {
        var i = 0
        while i < chars.count && i < 3 && chars[i] == " " { i += 1 }
        var hashes = 0
        while i + hashes < chars.count && chars[i + hashes] == "#" { hashes += 1 }
        guard (1...6).contains(hashes) else { return nil }
        let next = i + hashes
        if next < chars.count && chars[next] != " " && chars[next] != "\t" && chars[next] != "\r" { return nil }
        return (hashes, next)
    }

    /// Recognizes an unchecked/checked task-list marker at line start: optional 0-3 spaces then "- [ ]"/"- [x]".
    private static func checkboxMatch(_ chars: [Character]) -> (markerStart: Int, markerEnd: Int)? {
        var i = 0
        while i < chars.count && i < 3 && chars[i] == " " { i += 1 }
        let start = i
        guard i + 4 < chars.count else { return nil }
        guard chars[i] == "-", chars[i + 1] == " ", chars[i + 2] == "[" else { return nil }
        let mark = chars[i + 3]
        guard mark == " " || mark == "x" || mark == "X", chars[i + 4] == "]" else { return nil }
        let end = i + 5
        if end < chars.count {
            let after = chars[end]
            if after != " " && after != "\t" && after != "\r" { return nil }
        }
        return (start, end)
    }

    private static func tokenizeInline(_ text: String) -> [MarkdownSourceToken] {
        let chars = Array(text)
        var tokens: [MarkdownSourceToken] = []
        var plain = ""
        func flushPlain() {
            if !plain.isEmpty {
                tokens.append(MarkdownSourceToken(kind: .plain, text: plain))
                plain = ""
            }
        }
        func isAlnum(_ c: Character) -> Bool {
            guard let s = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return false }
            return (s.value >= 48 && s.value <= 57) || (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
        }
        func isSpace(_ c: Character) -> Bool { c.isWhitespace }
        func findPair(_ delim: Character, from: Int) -> Int? {
            var j = from
            while j + 1 < chars.count {
                if chars[j] == delim && chars[j + 1] == delim { return j }
                j += 1
            }
            return nil
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if ch == "\\", i + 1 < chars.count, escapable.contains(chars[i + 1]) {
                plain.append(ch)
                plain.append(chars[i + 1])
                i += 2
                continue
            }

            if ch == "`" {
                var run = 1
                while i + run < chars.count && chars[i + run] == "`" { run += 1 }
                let delimiter = String(repeating: "`", count: run)
                var close = -1
                var search = i + run
                while search < chars.count {
                    guard let idx = chars[search...].firstIndex(of: "`") else { break }
                    var closeRun = 1
                    while idx + closeRun < chars.count && chars[idx + closeRun] == "`" { closeRun += 1 }
                    if closeRun == run {
                        close = idx
                        break
                    }
                    search = idx + closeRun
                }
                if close != -1 {
                    let content = String(chars[(i + run)..<close])
                    if !content.isEmpty {
                        flushPlain()
                        tokens.append(MarkdownSourceToken(kind: .mark, text: delimiter))
                        tokens.append(MarkdownSourceToken(kind: .code, text: content))
                        tokens.append(MarkdownSourceToken(kind: .mark, text: delimiter))
                        i = close + run
                        continue
                    }
                }
                plain += delimiter
                i += run
                continue
            }

            if (ch == "*" || ch == "_"), i + 1 < chars.count, chars[i + 1] == ch {
                let delim = String(repeating: ch, count: 2)
                let before: Character? = i == 0 ? nil : chars[i - 1]
                let canOpen = ch == "*" || !(before.map(isAlnum) ?? false)
                let close = canOpen ? findPair(ch, from: i + 2) : nil
                if let close = close, close > i + 2 {
                    let content = String(chars[(i + 2)..<close])
                    let after: Character? = close + 2 < chars.count ? chars[close + 2] : nil
                    let validClose = ch == "*" || !(after.map(isAlnum) ?? false)
                    if validClose && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        flushPlain()
                        tokens.append(MarkdownSourceToken(kind: .mark, text: delim))
                        tokens.append(MarkdownSourceToken(kind: .bold, text: content))
                        tokens.append(MarkdownSourceToken(kind: .mark, text: delim))
                        i = close + 2
                        continue
                    }
                }
                plain += delim
                i += 2
                continue
            }

            if ch == "*" || ch == "_" {
                let delim = ch
                let before: Character? = i == 0 ? nil : chars[i - 1]
                let canOpen = delim == "*" || !(before.map(isAlnum) ?? false)
                if canOpen, i + 1 < chars.count, !isSpace(chars[i + 1]), chars[i + 1] != delim {
                    var close = -1
                    var j = i + 1
                    while j < chars.count {
                        if chars[j] == "\\" && j + 1 < chars.count {
                            j += 2
                            continue
                        }
                        if chars[j] == delim {
                            if !isSpace(chars[j - 1]), j != i + 1 {
                                let next: Character? = j + 1 < chars.count ? chars[j + 1] : nil
                                if delim != "_" || !(next.map(isAlnum) ?? false) {
                                    close = j
                                    break
                                }
                            }
                        }
                        j += 1
                    }
                    if close != -1 {
                        let content = String(chars[(i + 1)..<close])
                        if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            flushPlain()
                            tokens.append(MarkdownSourceToken(kind: .mark, text: String(delim)))
                            tokens.append(MarkdownSourceToken(kind: .italic, text: content))
                            tokens.append(MarkdownSourceToken(kind: .mark, text: String(delim)))
                            i = close + 1
                            continue
                        }
                    }
                }
                plain.append(ch)
                i += 1
                continue
            }

            plain.append(ch)
            i += 1
        }
        flushPlain()
        return tokens
    }
}
