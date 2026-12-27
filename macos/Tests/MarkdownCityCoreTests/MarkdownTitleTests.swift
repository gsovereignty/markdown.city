import XCTest
@testable import MarkdownCityCore

final class MarkdownTitleTests: XCTestCase {
    func testDerivesHeadingAsTitleAndRemovesItFromSnippet() {
        let body = "# Direction 4\n\n**Data collected:** today\nMore details"
        XCTAssertEqual(MarkdownNoteTitle.derive(from: body), "Direction 4")
        XCTAssertEqual(MarkdownNoteTitle.snippet(from: body), "**Data collected:** today More details")
        XCTAssertEqual(MarkdownNoteTitle.displayTitle(body: body, storedTitle: "stored title"), "Direction 4")
    }

    func testFallsBackToFirstNonEmptyLineWhenNoHeading() {
        let body = "\nFirst line of the note\nsecond line"
        XCTAssertEqual(MarkdownNoteTitle.derive(from: body), "First line of the note")
        XCTAssertEqual(MarkdownNoteTitle.snippet(from: body), "second line")
    }

    func testHandlesWindowsLineEndingsAndClosingHashes() {
        XCTAssertEqual(MarkdownNoteTitle.derive(from: "Intro\r\n\r\n## Heading ##\r\nbody"), "Heading")
        XCTAssertEqual(MarkdownNoteTitle.snippet(from: "Intro\r\n\r\n## Heading ##\r\nbody"), "Intro body")
    }

    func testEmptyBodyFallsBackToStoredTitleOrUntitled() {
        XCTAssertEqual(MarkdownNoteTitle.derive(from: ""), "")
        XCTAssertEqual(MarkdownNoteTitle.snippet(from: ""), "")
        XCTAssertEqual(MarkdownNoteTitle.displayTitle(body: "", storedTitle: "Stored"), "Stored")
        XCTAssertEqual(MarkdownNoteTitle.displayTitle(body: "", storedTitle: ""), "(Untitled)")
    }
}
