import XCTest
import MarkdownCityCore

final class MarkdownBlockTests: XCTestCase {
    func testHeadingsParagraphsSpacersAndRules() {
        let md = "# Title\n\nFirst line\nsecond line\n\n---\n## Sub heading"
        let blocks = MarkdownBlock.parse(md)
        XCTAssertEqual(blocks, [
            .heading(1, "Title"),
            .spacer,
            .paragraph("First line\nsecond line"),
            .spacer,
            .rule,
            .heading(2, "Sub heading"),
        ])
    }

    func testListsAndQuotes() {
        let md = "- one\n* two\n+ three\n12. twelve\n> quoted one\n> quoted two"
        XCTAssertEqual(MarkdownBlock.parse(md), [
            .bullet("one"),
            .bullet("two"),
            .bullet("three"),
            .numbered("12", "twelve"),
            .quote(["quoted one", "quoted two"]),
        ])
    }

    func testCodeFenceAndUnterminatedFence() {
        let md = "Before\n```swift\nlet x = 1\n# not a heading\n```\nAfter"
        XCTAssertEqual(MarkdownBlock.parse(md), [
            .paragraph("Before"),
            .code("let x = 1\n# not a heading"),
            .paragraph("After"),
        ])
        XCTAssertEqual(MarkdownBlock.parse("```\nline1\nline2"), [.code("line1\nline2")])
    }

    func testTableBlockIsParsedWithAlignmentAndRows() {
        let md = "Intro\n\n| Name | Count | Note |\n| :--- | ---: | :---: |\n| a | 1 | x |\n| b | 22 | y |\n\nOutro"
        let blocks = MarkdownBlock.parse(md)
        XCTAssertEqual(blocks.count, 5)
        guard case .table(let table) = blocks[2] else { return XCTFail("expected table, got \(blocks[2])") }
        XCTAssertEqual(table.header, ["Name", "Count", "Note"])
        XCTAssertEqual(table.alignments, [.left, .right, .center])
        XCTAssertEqual(table.rows, [["a", "1", "x"], ["b", "22", "y"]])
        XCTAssertEqual(blocks[4], .paragraph("Outro"))
    }

    func testNonHeadingHashLineTerminatesAsParagraph() {
        // Regression: a line starting with "#" that is not a heading must not hang parsing.
        let blocks = MarkdownBlock.parse("#hashtag not a heading\nnext line")
        XCTAssertEqual(blocks, [.paragraph("#hashtag not a heading"), .paragraph("next line")])
        let single = MarkdownBlock.parse("#hashtag")
        XCTAssertEqual(single, [.paragraph("#hashtag")])
    }

    func testInlineMarkdownFormatting() {
        let attr = MarkdownBlock.inline("**bold** and *italic* and `code` and ~~strike~~ and [link](https://example.com)")
        XCTAssertEqual(String(attr.characters), "bold and italic and code and strike and link")
        let plain = MarkdownBlock.inline("plain text")
        XCTAssertEqual(String(plain.characters), "plain text")
    }

    func testCRLFNormalisation() {
        let blocks = MarkdownBlock.parse("# Title\r\n\r\nbody")
        XCTAssertEqual(blocks, [.heading(1, "Title"), .spacer, .paragraph("body")])
    }
}
