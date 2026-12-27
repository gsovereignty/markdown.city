import XCTest
@testable import MarkdownCityCore

final class MarkdownTableTests: XCTestCase {
    func testParsesPipeTableFromImportedNoteAndStopsAtBlankLine() {
        let lines = [
            "| Time | Action | Owner | Success signal |",
            "|---|---|---|---|",
            "| Before join | One-line promise | Founder | Visitor can decide |",
            "| Day 0 | Welcome message | Greeter/bot | % completing first action |",
            "",
            "Following paragraph",
        ]
        let parsed = MarkdownTables.parseAt(lines: lines, start: 0)
        XCTAssertNotNil(parsed)
        let table = parsed!.table
        XCTAssertEqual(table.header, ["Time", "Action", "Owner", "Success signal"])
        XCTAssertEqual(table.alignments, [.left, .left, .left, .left])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[1], ["Day 0", "Welcome message", "Greeter/bot", "% completing first action"])
        XCTAssertEqual(parsed!.nextIndex, 4)
    }

    func testParsesAlignmentRowAndNormalisesShortAndLongRows() {
        let lines = [
            "| Left | Center | Right |",
            "|:---|:---:|---:|",
            "| a | **bold** | 1 |",
            "| b | c | d | ignored |",
        ]
        let table = MarkdownTables.parseAt(lines: lines, start: 0)!.table
        XCTAssertEqual(table.alignments, [.left, .center, .right])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0], ["a", "**bold**", "1"])
        XCTAssertEqual(table.rows[1], ["b", "c", "d"])
    }

    func testSplitRowHandlesOuterPipesEscapedPipesAndEmptyCells() {
        XCTAssertEqual(MarkdownTables.splitRow("| a | b |"), ["a", "b"])
        XCTAssertEqual(MarkdownTables.splitRow("a | b"), ["a", "b"])
        XCTAssertEqual(MarkdownTables.splitRow("| a \\| b | c |"), ["a | b", "c"])
        XCTAssertEqual(MarkdownTables.splitRow("| a || c |"), ["a", "", "c"])
        XCTAssertEqual(MarkdownTables.splitRow("| a | b \\|"), ["a", "b |"])
        XCTAssertEqual(MarkdownTables.splitRow("| active-30d | 1,609 |"), ["active-30d", "1,609"])
    }

    func testRejectsNonTablesAndMissingDelimiter() {
        XCTAssertNil(MarkdownTables.parseAt(lines: ["plain text"], start: 0))
        XCTAssertNil(MarkdownTables.parseAt(lines: ["a | b"], start: 0))
        XCTAssertNil(MarkdownTables.parseAt(lines: ["| a | b |", "---"], start: 0))
        XCTAssertNil(MarkdownTables.parseAt(lines: ["| a | b |", "| --- |"], start: 0))
        XCTAssertNil(MarkdownTables.parseAt(lines: ["| a | b |", "| --- | nope |"], start: 0))
        XCTAssertNil(MarkdownTables.parseAt(lines: ["| a | b |", "|---|---|"], start: 1))
    }

    func testParsesEmptyTableAndRespectsStartOffset() {
        let lines = [
            "Intro",
            "| Col |",
            "|---|",
            "| value |",
        ]
        XCTAssertNil(MarkdownTables.parseAt(lines: lines, start: 0))
        let parsed = MarkdownTables.parseAt(lines: lines, start: 1)!
        XCTAssertEqual(parsed.table.header, ["Col"])
        XCTAssertEqual(parsed.table.rows, [["value"]])
        XCTAssertEqual(parsed.nextIndex, 4)
    }

    func testTableEndsAtOtherBlockStarts() {
        let lines = [
            "| H1 | H2 |",
            "|---|---|",
            "| a | b |",
            "## Next heading",
            "| c | d |",
        ]
        let parsed = MarkdownTables.parseAt(lines: lines, start: 0)!
        XCTAssertEqual(parsed.table.rows.count, 1)
        XCTAssertEqual(parsed.nextIndex, 3)
    }

    func testHeaderOnlyTableAndEscapedTrailingPipe() {
        let headerOnly = MarkdownTables.parseAt(lines: ["| A | B |", "| --- | ---: |"], start: 0)!
        XCTAssertEqual(headerOnly.table.header, ["A", "B"])
        XCTAssertEqual(headerOnly.table.alignments, [.left, .right])
        XCTAssertTrue(headerOnly.table.rows.isEmpty)
        XCTAssertEqual(headerOnly.nextIndex, 2)

        let escaped = MarkdownTables.parseAt(lines: ["| A | B |", "|---|---|", "| x \\| y | z |"], start: 0)!
        XCTAssertEqual(escaped.table.rows, [["x | y", "z"]])
    }
}
