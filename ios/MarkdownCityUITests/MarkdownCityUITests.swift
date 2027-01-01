import XCTest
import UIKit
import Darwin

class MarkdownCityUITestCase: XCTestCase {
    static let aliceNsec = "nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0"
    static let aliceNpub = "npub1r03r5k6yqyqu6zw28grzg8888yqxgzzrxa4at406jtxww0fs0zus38quyu"
    static let alicePairingPayload = "markdowncity://pair/v1?nsec=\(aliceNsec)&relay=ws%3A%2F%2F127.0.0.1%3A7777"
    static let bobNsec = "nsec1p00jww0mng7kdsf9gzn4zgs02v9vujg0ygxys90takx5v85ve0ts7u2kpy"
    static let bobNpub = "npub1e5d75df6at6hguy7eu3qyevzkqwkk7p5vlqprrw9hfh0gv9p5w7qymz3vw"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @discardableResult
    func launchApp(reset: Bool, autoSyncOnClose: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = XCUIApplication()
        var args = reset ? ["--ui-testing-reset"] : []
        if !autoSyncOnClose { args.append("--ui-testing-disable-auto-sync") }
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 30), "App did not reach the note list", file: file, line: line)
        return app
    }

    func anyElement(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label CONTAINS[c] %@", title)
        let button = app.buttons.matching(predicate).firstMatch
        if button.exists { return button }
        return app.staticTexts.matching(predicate).firstMatch
    }

    func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    func tapMenu(_ app: XCUIApplication, _ label: String, timeout: TimeInterval = 2) -> Bool {
        let item = app.menuItems[label]
        if item.waitForExistence(timeout: timeout) {
            item.tap()
            return true
        }
        let button = app.buttons[label]
        if button.waitForExistence(timeout: 0.8) && button.isHittable {
            button.tap()
            return true
        }
        return false
    }

    func pasteText(_ text: String, into element: XCUIElement, app: XCUIApplication) {
        UIPasteboard.general.string = text
        element.tap()
        element.press(forDuration: 1.0)
        if tapMenu(app, "Paste") { return }
        // Some empty fields don't surface the edit menu; fall back to typing.
        element.tap()
        element.typeText(text)
    }

    func replaceText(_ element: XCUIElement, with text: String, app: XCUIApplication) {
        func currentValue() -> String { (element.value as? String) ?? "" }
        func isCleared() -> Bool {
            let value = currentValue()
            if value.isEmpty { return true }
            // Empty XCUITest text fields report their placeholder as the value.
            if let placeholder = element.placeholderValue, value == placeholder { return true }
            return false
        }
        for attempt in 0..<5 {
            element.tap()
            // Give the text view time to become first responder before sending hardware select-all.
            Thread.sleep(forTimeInterval: 0.35 + Double(attempt) * 0.15)
            element.typeKey("a", modifierFlags: .command)
            Thread.sleep(forTimeInterval: 0.2)
            element.typeKey(XCUIKeyboardKey.delete, modifierFlags: [])
            Thread.sleep(forTimeInterval: 0.15)
            if !isCleared() && attempt >= 1 {
                // Fallback: move the caret to the end (Cmd+Down), then delete the remaining length.
                element.typeKey(XCUIKeyboardKey.downArrow, modifierFlags: .command)
                Thread.sleep(forTimeInterval: 0.2)
                let remaining = currentValue()
                let count = min(remaining.count + 8, 4000)
                if count > 0 {
                    element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
                    Thread.sleep(forTimeInterval: 0.15)
                }
            }
            if isCleared() {
                if !text.isEmpty { element.typeText(text) }
                Thread.sleep(forTimeInterval: 0.15)
                if currentValue() == text { return }
            }
        }
        XCTFail("replaceText could not replace text; final value: \(currentValue())")
    }

    func dismissKeyboard(_ app: XCUIApplication) {
        let done = app.buttons["keyboard-done-button"]
        if done.waitForExistence(timeout: 1.5) {
            done.tap()
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func waitForLabel(_ element: XCUIElement, toContain text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        var last = "<missing>"
        while Date() < deadline {
            if element.exists {
                last = element.label
                if last.contains(text) { return }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Expected element label to contain '\(text)', last: '\(last)'", file: file, line: line)
    }

    func tapSegment(_ app: XCUIApplication, _ label: String) {
        let segment = app.segmentedControls.buttons[label]
        if segment.waitForExistence(timeout: 3) {
            segment.tap()
            return
        }
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 3), "Segment '\(label)' not found")
        button.tap()
    }

    func dialogButton(_ app: XCUIApplication, _ label: String) -> XCUIElement? {
        let sheetButton = app.sheets.buttons[label]
        if sheetButton.exists { return sheetButton }
        let alertButton = app.alerts.buttons[label]
        if alertButton.exists { return alertButton }
        return nil
    }

    func waitForDialog(_ app: XCUIApplication, _ label: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if dialogButton(app, label) != nil { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTFail("Dialog button '\(label)' did not appear (sheets=\(app.sheets.count) alerts=\(app.alerts.count))", file: file, line: line)
    }

    func tapDialogButton(_ app: XCUIApplication, _ label: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let button = dialogButton(app, label), button.isHittable {
                button.tap()
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTFail("Dialog button '\(label)' not tappable (sheets=\(app.sheets.count) alerts=\(app.alerts.count))", file: file, line: line)
    }

    func tapButton(_ app: XCUIApplication, _ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier]
        guard button.waitForExistence(timeout: 5) else {
            XCTFail("Button '\(identifier)' missing", file: file, line: line)
            return
        }
        var attempts = 0
        while !button.isHittable && attempts < 4 {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.3)
            attempts += 1
        }
        button.tap()
    }

    func openSettings(_ app: XCUIApplication) {
        app.buttons["settings-button"].tap()
        XCTAssertTrue(app.buttons["settings-done-button"].waitForExistence(timeout: 10), "Settings sheet did not open")
    }

    func closeSettings(_ app: XCUIApplication) {
        dismissKeyboard(app)
        app.buttons["settings-done-button"].tap()
        XCTAssertTrue(app.buttons["settings-done-button"].waitForNonExistence(timeout: 8), "Settings sheet did not close")
    }

    func createNote(_ app: XCUIApplication, body markdown: String, tags: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["new-note-button"].tap()
        let bodyView = app.textViews["note-body"]
        XCTAssertTrue(bodyView.waitForExistence(timeout: 10), "Editor did not open in Edit mode", file: file, line: line)
        if let tags = tags {
            let tagsField = app.textFields["note-tags"]
            XCTAssertTrue(tagsField.waitForExistence(timeout: 5), file: file, line: line)
            pasteText(tags, into: tagsField, app: app)
        }
        pasteText(markdown, into: bodyView, app: app)
        dismissKeyboard(app)
        app.buttons["save-button"].tap()
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10), "Did not return to the note list", file: file, line: line)
    }
}

final class MarkdownCityUITests: MarkdownCityUITestCase {
    func testNoteLifecycleReaderTableDirtyGuardSearchDeleteAndPersistence() throws {
        var app = launchApp(reset: true)
        XCTAssertTrue(anyElement(app, "empty-list-state").waitForExistence(timeout: 10))
        attach(app, "01-empty-list")

        // Create a note in Edit mode.
        app.buttons["new-note-button"].tap()
        let body = app.textViews["note-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        let tagsField = app.textFields["note-tags"]
        XCTAssertTrue(tagsField.waitForExistence(timeout: 5))
        let markdown = "# Weekly Plan\n\nHello **world**\n\n| Item | Status |\n| --- | --- |\n| Milk | yes |\n| Bread | no |\n\n- first bullet\n\n> quoted line"
        pasteText("work, urgent", into: tagsField, app: app)
        pasteText(markdown, into: body, app: app)
        dismissKeyboard(app)
        attach(app, "02-edit-mode")
        app.buttons["save-button"].tap()

        // Reading mode renders markdown blocks and the GFM table.
        tapSegment(app, "Reading")
        XCTAssertTrue(anyElement(app, "markdown-reading").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Weekly Plan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Hello "].exists || app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "world")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Milk"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Bread"].exists)
        attach(app, "03-reading-table")

        // Back to the list.
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        let weeklyRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch
        XCTAssertTrue(weeklyRow.waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "status-label"), toContain: "Saved")
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")
        XCTAssertEqual(anyElement(app, "last-synced-label").label, "Last synced: Never")
        attach(app, "04-list-with-note")

        // Search by body text, then empty-result state, then restore.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Milk")
        XCTAssertTrue(weeklyRow.waitForExistence(timeout: 5))
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        search.typeText("zzz")
        XCTAssertTrue(app.staticTexts["No notes match your search"].waitForExistence(timeout: 5))
        attach(app, "05-search-empty")
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertTrue(weeklyRow.waitForExistence(timeout: 5))
        let cancelSearch = app.buttons["Cancel"]
        if cancelSearch.exists { cancelSearch.tap() }

        // Relaunch persistence.
        app.terminate()
        app = launchApp(reset: false)
        let persistedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch
        XCTAssertTrue(persistedRow.waitForExistence(timeout: 15))
        attach(app, "06-relaunch-persisted")

        // Existing notes open in Edit mode by default (MC-2).
        persistedRow.tap()
        XCTAssertTrue(app.textViews["note-body"].waitForExistence(timeout: 10), "existing note should open in Edit mode")

        // Dirty guard: Cancel keeps the editor, Save saves then leaves.
        tapSegment(app, "Edit")
        let tags2 = app.textFields["note-tags"]
        XCTAssertTrue(tags2.waitForExistence(timeout: 5))
        tags2.tap()
        tags2.typeText(", extra")
        dismissKeyboard(app)
        app.buttons["back-button"].tap()
        waitForDialog(app, "Discard Changes")
        attach(app, "07-unsaved-dialog")
        tapDialogButton(app, "Cancel")
        XCTAssertTrue(app.textFields["note-tags"].waitForExistence(timeout: 5))
        app.buttons["back-button"].tap()
        waitForDialog(app, "Discard Changes")
        tapDialogButton(app, "Save")
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch.waitForExistence(timeout: 10))

        // Saved tags are visible in Reading mode.
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch.tap()
        XCTAssertTrue(app.textViews["note-body"].waitForExistence(timeout: 10))
        tapSegment(app, "Reading")
        XCTAssertTrue(anyElement(app, "markdown-reading").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["#work #urgent #extra"].waitForExistence(timeout: 5))
        attach(app, "08-reading-tags")

        // Discard Changes leaves stored content untouched.
        tapSegment(app, "Edit")
        let body2 = app.textViews["note-body"]
        XCTAssertTrue(body2.waitForExistence(timeout: 5))
        replaceText(body2, with: "# Discard Me\n\nshould not save", app: app)
        dismissKeyboard(app)
        app.buttons["back-button"].tap()
        waitForDialog(app, "Discard Changes")
        tapDialogButton(app, "Discard Changes")
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Discard Me"].exists)

        // Edit and save a new heading-derived title.
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Weekly Plan")).firstMatch.tap()
        tapSegment(app, "Edit")
        let body3 = app.textViews["note-body"]
        XCTAssertTrue(body3.waitForExistence(timeout: 5))
        replaceText(body3, with: "# Updated Title\n\nUpdated body", app: app)
        dismissKeyboard(app)
        app.buttons["save-button"].tap()
        tapSegment(app, "Reading")
        XCTAssertTrue(app.staticTexts["Updated Title"].waitForExistence(timeout: 10))
        attach(app, "09-reading-updated-title")
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Updated Title")).firstMatch.waitForExistence(timeout: 10))

        // Delete with confirmation dialog queues a tombstone and empties the list.
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Updated Title")).firstMatch.tap()
        XCTAssertTrue(app.buttons["delete-button"].waitForExistence(timeout: 10))
        app.buttons["delete-button"].tap()
        waitForDialog(app, "Delete")
        attach(app, "10-delete-confirmation")
        tapDialogButton(app, "Delete")
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        XCTAssertTrue(anyElement(app, "empty-list-state").waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "status-label"), toContain: "Deleted")
        attach(app, "11-after-delete-empty")
    }

    func testSettingsIdentityRevealCopyImportWarningAndRelays() throws {
        let app = launchApp(reset: true)
        openSettings(app)
        let npubValue = anyElement(app, "npub-value")
        XCTAssertTrue(npubValue.waitForExistence(timeout: 10))
        let initialNpub = npubValue.label
        XCTAssertTrue(initialNpub.hasPrefix("npub1"))
        XCTAssertTrue(anyElement(app, "settings-status").waitForNonExistence(timeout: 1))
        attach(app, "12-settings-identity")

        app.buttons["copy-npub-button"].tap()
        waitForLabel(anyElement(app, "settings-status"), toContain: "npub copied to clipboard")
        app.buttons["reveal-nsec-button"].tap()
        let nsecValue = anyElement(app, "nsec-value")
        XCTAssertTrue(nsecValue.waitForExistence(timeout: 5))
        XCTAssertTrue(nsecValue.label.hasPrefix("nsec1"))
        app.buttons["copy-nsec-button"].tap()
        waitForLabel(anyElement(app, "settings-status"), toContain: "nsec copied to clipboard")
        app.buttons["reveal-nsec-button"].tap()
        XCTAssertTrue(nsecValue.waitForNonExistence(timeout: 5))

        // Invalid import shows inline error without changing identity.
        let importField = app.textFields["import-nsec-field"]
        pasteText("not-a-key", into: importField, app: app)
        dismissKeyboard(app)
        tapButton(app, "import-nsec-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Import failed")
        XCTAssertEqual(anyElement(app, "npub-value").label, initialNpub)

        // Valid import on a fresh database proceeds without a replacement warning.
        replaceText(importField, with: Self.aliceNsec, app: app)
        dismissKeyboard(app)
        tapButton(app, "import-nsec-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Identity imported:")
        XCTAssertEqual(anyElement(app, "npub-value").label, Self.aliceNpub)
        attach(app, "13-settings-imported-identity")
        closeSettings(app)

        // Create a local note so a later import requires confirmation.
        createNote(app, body: "# Local Note\n\nkeep me", tags: "local")
        openSettings(app)
        let importField2 = app.textFields["import-nsec-field"]
        XCTAssertTrue(importField2.waitForExistence(timeout: 5))
        pasteText(Self.bobNsec, into: importField2, app: app)
        dismissKeyboard(app)
        tapButton(app, "import-nsec-button")
        let alert = app.alerts["Import new identity?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Identity replacement warning alert did not appear")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 local note")).firstMatch.exists)
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 pending change")).firstMatch.exists)
        attach(app, "14-settings-import-warning")
        alert.buttons["Cancel"].tap()
        waitForLabel(anyElement(app, "settings-status"), toContain: "Identity import cancelled")
        XCTAssertEqual(anyElement(app, "npub-value").label, Self.aliceNpub)

        tapButton(app, "import-nsec-button")
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Import Identity"].tap()
        waitForLabel(anyElement(app, "settings-status"), toContain: "Identity imported:")
        XCTAssertEqual(anyElement(app, "npub-value").label, Self.bobNpub)

        // Relay editor: validation error, valid save, reset to the 10 defaults.
        let relaysEditor = app.textViews["relays-editor"]
        XCTAssertTrue(relaysEditor.waitForExistence(timeout: 5))
        replaceText(relaysEditor, with: "not a url", app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relay update failed")
        XCTAssertTrue(anyElement(app, "settings-status").label.contains("invalid relay URL"))
        attach(app, "15-settings-relay-validation-error")

        replaceText(relaysEditor, with: "ws://127.0.0.1:7777\nwss://relay.example.com", app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (2)")

        tapButton(app, "reset-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (10)")
        XCTAssertTrue(((relaysEditor.value as? String) ?? "").contains("wss://relay.ditto.pub"))
        attach(app, "16-settings-relays-reset")
        closeSettings(app)
    }

    func testOfflineSyncFailureDetailsRetryAndPending() throws {
        let app = launchApp(reset: true)
        openSettings(app)
        let relaysEditor = app.textViews["relays-editor"]
        XCTAssertTrue(relaysEditor.waitForExistence(timeout: 5))
        replaceText(relaysEditor, with: "ws://127.0.0.1:59999", app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (1)")
        attach(app, "17-settings-single-local-relay")
        closeSettings(app)

        createNote(app, body: "# Offline Note\n\nsaved locally", tags: "offline")
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")

        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Sync failed", timeout: 30)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")
        XCTAssertTrue(app.buttons["status-retry-button"].waitForExistence(timeout: 5))
        attach(app, "18-sync-failed-status")

        app.buttons["sync-details-button"].tap()
        XCTAssertTrue(app.buttons["sync-details-done-button"].waitForExistence(timeout: 10))
        let lastSynced = anyElement(app, "sync-details-last-synced")
        XCTAssertTrue(lastSynced.waitForExistence(timeout: 5))
        XCTAssertTrue(lastSynced.label.hasPrefix("Last synced:"))
        XCTAssertFalse(lastSynced.label.contains("Never"))
        XCTAssertTrue(anyElement(app, "sync-details-pending").label.contains("1 note pending"))
        waitForLabel(anyElement(app, "sync-details-summary"), toContain: "Sync failed: no relay reachable")
        let relayRow = anyElement(app, "relay-status-0")
        XCTAssertTrue(relayRow.waitForExistence(timeout: 5))
        XCTAssertTrue(relayRow.label.contains("Unreachable"), "relay row label: \(relayRow.label)")
        XCTAssertTrue(relayRow.label.contains("ws://127.0.0.1:59999"))
        attach(app, "19-sync-details-failure")

        let retry = app.buttons["sync-details-retry"]
        XCTAssertTrue(retry.exists)
        retry.tap()
        Thread.sleep(forTimeInterval: 0.5)
        let deadline = Date().addingTimeInterval(30)
        var reenabled = false
        while Date() < deadline {
            if retry.exists && retry.isEnabled {
                reenabled = true
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(reenabled, "Retry did not complete")
        XCTAssertTrue(anyElement(app, "sync-details-pending").label.contains("1 note pending"))
        waitForLabel(anyElement(app, "sync-details-summary"), toContain: "Sync failed: no relay reachable")
        app.buttons["sync-details-done-button"].tap()
        attach(app, "20-after-retry-list")

        // Offline relaunch: the local note, pending count and last-sync failure persist.
        app.terminate()
        let relaunched = launchApp(reset: false)
        XCTAssertTrue(relaunched.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Offline Note")).firstMatch.waitForExistence(timeout: 15))
        waitForLabel(anyElement(relaunched, "pending-count-label"), toContain: "1 note pending")
        let persistedSync = anyElement(relaunched, "last-synced-label")
        XCTAssertTrue(persistedSync.waitForExistence(timeout: 5))
        XCTAssertFalse(persistedSync.label.contains("Never"))
        waitForLabel(anyElement(relaunched, "status-label"), toContain: "Sync failed")
        attach(relaunched, "20b-offline-relaunch-pending")
    }

    func testIssuePlanDefaultEditSaveStateInboxAndSettingsToggles() throws {
        let app = launchApp(reset: true)

        // New notes open in Edit mode as an unsaved draft (MC-2/MC-3).
        app.buttons["new-note-button"].tap()
        let body = app.textViews["note-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10), "editor should open in Edit mode")
        XCTAssertFalse(anyElement(app, "save-state-label").exists, "blank new draft should not show a save-state chip")
        let saveButton = app.buttons["save-button"]
        XCTAssertFalse(saveButton.isEnabled, "blank new draft should disable Save")
        pasteText("# Issue Plan Note\n\n**bold** and *italic*", into: body, app: app)
        dismissKeyboard(app)
        let saveState = anyElement(app, "save-state-label")
        XCTAssertTrue(saveState.waitForExistence(timeout: 5))
        XCTAssertTrue(saveState.label.contains("Unsaved changes"), "dirty save state: " + saveState.label)
        XCTAssertTrue(saveButton.isEnabled)
        attach(app, "issue-01-editor-unsaved")
        saveButton.tap()
        waitForLabel(saveState, toContain: "Saved ✓")
        XCTAssertTrue(saveState.label.contains("queued for sync"), "saved save state: " + saveState.label)
        XCTAssertFalse(saveButton.isEnabled)
        attach(app, "issue-02-editor-saved-queued")
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))

        // Quick-append inbox from the list without opening it: plain text, no checkbox.
        let quickAdd = app.buttons["inbox-quick-add-button"]
        XCTAssertTrue(quickAdd.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["new-note-button"].exists)
        XCTAssertTrue(app.buttons["sync-button"].exists)
        quickAdd.tap()
        let inboxField = app.textFields["inbox-quick-add-field"]
        XCTAssertTrue(inboxField.waitForExistence(timeout: 5))
        inboxField.tap()
        inboxField.typeText("buy milk")
        app.buttons["inbox-quick-add-confirm"].tap()
        XCTAssertTrue(anyElement(app, "notes-list").waitForExistence(timeout: 5))
        let inboxRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "buy milk")).firstMatch
        XCTAssertTrue(inboxRow.waitForExistence(timeout: 10), "quick inbox should create/update the inbox note row")
        inboxRow.tap()
        let inboxBody = app.textViews["note-body"]
        XCTAssertTrue(inboxBody.waitForExistence(timeout: 10))
        let inboxValue = (inboxBody.value as? String) ?? ""
        XCTAssertTrue(inboxValue.contains("# inbox"), "inbox body: " + inboxValue)
        XCTAssertTrue(inboxValue.contains("buy milk"))
        XCTAssertFalse(inboxValue.contains("- [ ]"), "inbox append must not add a checkbox")
        attach(app, "issue-03-inbox-note-edit")
        tapSegment(app, "Reading")
        XCTAssertTrue(app.staticTexts["buy milk"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["☐"].exists)
        attach(app, "issue-04-inbox-note-reading")
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))

        // Settings toggle: opening existing notes in Reading mode when Edit-default is off.
        openSettings(app)
        let editToggle = app.switches["open-in-edit-toggle"]
        if !editToggle.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(editToggle.waitForExistence(timeout: 5))
        editToggle.tap()
        XCTAssertEqual(editToggle.value as? String, "0")
        let autoSyncToggle = app.switches["auto-sync-close-toggle"]
        XCTAssertTrue(autoSyncToggle.waitForExistence(timeout: 5))
        XCTAssertEqual(autoSyncToggle.value as? String, "0")
        attach(app, "issue-05-settings-toggles")
        closeSettings(app)
        let noteRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Issue Plan Note")).firstMatch
        XCTAssertTrue(noteRow.waitForExistence(timeout: 10))
        noteRow.tap()
        XCTAssertTrue(anyElement(app, "markdown-reading").waitForExistence(timeout: 10), "setting off should open Reading mode")
        attach(app, "issue-06-reading-mode-setting-off")
    }

    func testEmptyNewNoteIsNotSavedAndLeavesNothingToDelete() throws {
        let app = launchApp(reset: true)
        XCTAssertTrue(anyElement(app, "empty-list-state").waitForExistence(timeout: 10))

        app.buttons["new-note-button"].tap()
        let body = app.textViews["note-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        XCTAssertFalse(anyElement(app, "save-state-label").exists, "blank new note has no save-state chip")
        XCTAssertFalse(app.buttons["save-button"].isEnabled, "blank new note cannot be saved")
        XCTAssertFalse(app.buttons["delete-button"].isEnabled, "unsaved draft has nothing to delete")

        // Leaving the blank draft creates no note, no tombstone, and no pending change.
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        XCTAssertTrue(anyElement(app, "empty-list-state").waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")
        app.buttons["history-deleted-toggle"].tap()
        XCTAssertTrue(anyElement(app, "deleted-empty-state").waitForExistence(timeout: 10))
        app.buttons["history-deleted-toggle"].tap()
        XCTAssertTrue(anyElement(app, "empty-list-state").waitForExistence(timeout: 10))
    }

    func testNoteHistoryPreviewAndRestore() throws {
        let app = launchApp(reset: true)
        createNote(app, body: "# History One\n\nfirst body", tags: "hist")
        let oneRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "History One")).firstMatch
        XCTAssertTrue(oneRow.waitForExistence(timeout: 10))
        oneRow.tap()
        XCTAssertTrue(app.textViews["note-body"].waitForExistence(timeout: 10))

        // Second saved version.
        tapSegment(app, "Edit")
        let body2 = app.textViews["note-body"]
        XCTAssertTrue(body2.waitForExistence(timeout: 5))
        replaceText(body2, with: "# History Two\n\nsecond body", app: app)
        dismissKeyboard(app)
        app.buttons["save-button"].tap()
        tapSegment(app, "Reading")
        XCTAssertTrue(app.staticTexts["History Two"].waitForExistence(timeout: 10))

        // Third saved version.
        tapSegment(app, "Edit")
        let body3 = app.textViews["note-body"]
        XCTAssertTrue(body3.waitForExistence(timeout: 5))
        replaceText(body3, with: "# History Three\n\nthird body", app: app)
        dismissKeyboard(app)
        app.buttons["save-button"].tap()
        tapSegment(app, "Reading")
        XCTAssertTrue(app.staticTexts["History Three"].waitForExistence(timeout: 10))

        // Open history: newest version is listed first and marked Current.
        let historyButton = app.buttons["history-button"]
        XCTAssertTrue(historyButton.waitForExistence(timeout: 5))
        historyButton.tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        let versionRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-version-"))
        let newestRow = versionRows.element(boundBy: 0)
        XCTAssertTrue(newestRow.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(versionRows.count, 3) // create on first save + two edits
        XCTAssertTrue(newestRow.label.contains("History Three"), "Newest row label: \(newestRow.label)")
        XCTAssertTrue(newestRow.label.contains("Current"), "Newest row label: \(newestRow.label)")
        attach(app, "27-history-list")

        // Preview an older version and restore it.
        let olderRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "history-version-", "History One")).firstMatch
        XCTAssertTrue(olderRow.waitForExistence(timeout: 5))
        olderRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["History One"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["first body"].waitForExistence(timeout: 5))
        let restoreButton = app.buttons["history-restore-button"]
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 5))
        XCTAssertEqual(restoreButton.label, "Restore this version")
        XCTAssertTrue(restoreButton.isEnabled)
        attach(app, "28-history-preview-older")
        restoreButton.tap()
        XCTAssertTrue(app.buttons["history-close"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(anyElement(app, "markdown-reading").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["History One"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["first body"].waitForExistence(timeout: 5))
        attach(app, "29-history-restored")

        // Restored content is now the newest/current version and cannot be restored again.
        XCTAssertTrue(app.buttons["history-button"].waitForExistence(timeout: 5))
        app.buttons["history-button"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        let restoredRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-version-")).element(boundBy: 0)
        XCTAssertTrue(restoredRow.waitForExistence(timeout: 10))
        XCTAssertTrue(restoredRow.label.contains("History One"), "Restored row label: \(restoredRow.label)")
        XCTAssertTrue(restoredRow.label.contains("Current"), "Restored row label: \(restoredRow.label)")
        restoredRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        let currentButton = app.buttons["history-restore-button"]
        XCTAssertTrue(currentButton.waitForExistence(timeout: 5))
        XCTAssertEqual(currentButton.label, "Current version")
        XCTAssertFalse(currentButton.isEnabled)
        attach(app, "30-history-preview-current")
        app.buttons["history-preview-back"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        app.buttons["history-close"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["history-button"].waitForExistence(timeout: 5))
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "status-label"), toContain: "Restored version")
    }
}

final class QRAndRelayRoleUITests: MarkdownCityUITestCase {
    func testPairingQRCodeSheetAndRelayRoleValidation() throws {
        let app = launchApp(reset: true)
        openSettings(app)
        tapButton(app, "show-qr-button")
        XCTAssertTrue(app.buttons["qr-close-button"].waitForExistence(timeout: 10), "Pairing QR sheet did not open")
        XCTAssertTrue(anyElement(app, "qr-warning-text").waitForExistence(timeout: 5))
        attach(app, "31-pairing-qr-sheet")
        app.buttons["qr-close-button"].tap()
        XCTAssertTrue(app.buttons["qr-close-button"].waitForNonExistence(timeout: 8))

        let editor = app.textViews["relays-editor"]
        if !editor.waitForExistence(timeout: 3) || !editor.isHittable { app.swipeUp() }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        replaceText(editor, with: "wss://relay.example read", app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "write (outbox) relay is required")
        replaceText(editor, with: "wss://relay-a.example read\nwss://relay-b.example write", app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (2)")
        let value = (editor.value as? String) ?? ""
        XCTAssertTrue(value.contains("wss://relay-a.example read"), "editor value: \(value)")
        XCTAssertTrue(value.contains("wss://relay-b.example write"), "editor value: \(value)")
        attach(app, "32-relay-roles-saved")
        tapButton(app, "reset-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (10)")

        // Scan button opens the scanner; on simulator decline any camera permission prompt.
        tapButton(app, "scan-qr-button")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if app.alerts.buttons["Don't Allow"].waitForExistence(timeout: 2) {
            app.alerts.buttons["Don't Allow"].tap()
        } else if springboard.alerts.buttons["Don't Allow"].waitForExistence(timeout: 2) {
            springboard.alerts.buttons["Don't Allow"].tap()
        }
        XCTAssertTrue(app.buttons["scanner-close-button"].waitForExistence(timeout: 10), "Scanner sheet did not open")
        attach(app, "33-qr-scanner-sheet")
        app.buttons["scanner-close-button"].tap()
        XCTAssertTrue(app.buttons["scanner-close-button"].waitForNonExistence(timeout: 8))
        closeSettings(app)
    }
}

final class LocalRelayE2ETests: MarkdownCityUITestCase {
    private func localRelayReachable(port: UInt16 = 7777) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length)
            }
        }
        return result == 0
    }

    private func setRelay(_ app: XCUIApplication, _ url: String) {
        openSettings(app)
        let editor = app.textViews["relays-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        replaceText(editor, with: url, app: app)
        dismissKeyboard(app)
        tapButton(app, "save-relays-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Relays saved (1)")
        closeSettings(app)
    }

    func testCrossDeviceSyncWithLocalRelay() throws {
        try XCTSkipUnless(localRelayReachable(), "local relay not running on ws://127.0.0.1:7777")
        var app = launchApp(reset: true)
        openSettings(app)
        // Paste the exact pairing payload produced by the macOS host CLI: identity plus relay hint.
        let importField = app.textFields["import-nsec-field"]
        pasteText(Self.alicePairingPayload, into: importField, app: app)
        dismissKeyboard(app)
        tapButton(app, "import-nsec-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Identity imported:")
        XCTAssertEqual(anyElement(app, "npub-value").label, Self.aliceNpub)
        let editor = app.textViews["relays-editor"]
        if !editor.exists || !editor.isHittable { app.swipeUp() }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let relayValue = (editor.value as? String) ?? ""
        XCTAssertTrue(relayValue.contains("ws://127.0.0.1:7777"), "QR relay hint was not applied: \(relayValue)")
        attach(app, "20-e2e-qr-imported-relays")
        closeSettings(app)

        // 1) Fetch the note created on the macOS side before this test started.
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")
        let hostRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Host Note")).firstMatch
        XCTAssertTrue(hostRow.waitForExistence(timeout: 15), "Host note did not arrive from relay")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Host Gone")).firstMatch.exists,
                       "Host tombstone should not appear as an active note on iOS")
        attach(app, "21-e2e-host-note-fetched")
        app.buttons["sync-details-button"].tap()
        XCTAssertTrue(app.buttons["sync-details-done-button"].waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "sync-details-summary"), toContain: "Synced:")
        XCTAssertTrue(anyElement(app, "relay-status-0").waitForExistence(timeout: 5))
        XCTAssertTrue(anyElement(app, "relay-status-0").label.contains("OK"))
        attach(app, "22-e2e-sync-details-ok")
        app.buttons["sync-details-done-button"].tap()

        // 2) Create a note on iOS and publish it.
        createNote(app, body: "# iOS Note\n\ncreated on simulator", tags: "ios")
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")

        // 3) Edit the host note on iOS and publish it.
        hostRow.tap()
        XCTAssertTrue(app.textViews["note-body"].waitForExistence(timeout: 10))
        let body = app.textViews["note-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        replaceText(body, with: "# Host Note\n\nupdated from iOS", app: app)
        dismissKeyboard(app)
        app.buttons["save-button"].tap()
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")

        // 4) Create, publish, delete and publish the tombstone.
        createNote(app, body: "# iOS Temp\n\nshort lived", tags: "temp")
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")
        let tempRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "iOS Temp")).firstMatch
        XCTAssertTrue(tempRow.waitForExistence(timeout: 10))
        tempRow.tap()
        XCTAssertTrue(app.buttons["delete-button"].waitForExistence(timeout: 10))
        app.buttons["delete-button"].tap()
        waitForDialog(app, "Delete")
        tapDialogButton(app, "Delete")
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")

        // 5) Failed relay: pending outbox survives; fix relay and Retry publishes it.
        setRelay(app, "ws://127.0.0.1:59999")
        createNote(app, body: "# Retry Note\n\nqueued while relay down", tags: "retry")
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Sync failed", timeout: 30)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")
        XCTAssertTrue(app.buttons["status-retry-button"].waitForExistence(timeout: 5))
        attach(app, "23-e2e-failed-relay-pending")

        // Offline edit survives relaunch with its pending outbox; then retry against the fixed relay.
        app.terminate()
        app = launchApp(reset: false)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Retry Note")).firstMatch.waitForExistence(timeout: 15))
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "1 note pending")
        waitForLabel(anyElement(app, "status-label"), toContain: "Sync failed")
        setRelay(app, "ws://127.0.0.1:7777")
        app.buttons["status-retry-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")
        attach(app, "24-e2e-after-retry")

        // 6) A second sync is harmless (duplicate fetch/apply).
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")

        // 7) Relaunch persistence without reset.
        app.terminate()
        let relaunched = launchApp(reset: false)
        XCTAssertTrue(relaunched.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "iOS Note")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(relaunched.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Retry Note")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(relaunched.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Host Note")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(relaunched.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "iOS Temp")).firstMatch.exists)
        attach(relaunched, "25-e2e-relaunch-persisted")
    }
}


final class AgentToolingUITests: MarkdownCityUITestCase {
    private func localRelayReachable(port: UInt16 = 7777) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length)
            }
        }
        return result == 0
    }

    private func reveal(_ app: XCUIApplication, _ element: XCUIElement, maxSwipes: Int = 10) {
        var swipes = 0
        while (!element.exists || !element.isHittable) && swipes < maxSwipes {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.25)
            swipes += 1
        }
    }

    private func revealUpward(_ app: XCUIApplication, _ element: XCUIElement, maxSwipes: Int = 10) {
        var swipes = 0
        while (!element.exists || !element.isHittable) && swipes < maxSwipes {
            app.swipeDown()
            Thread.sleep(forTimeInterval: 0.25)
            swipes += 1
        }
    }

    private func anyWithPrefix(_ app: XCUIApplication, _ prefix: String, labelContaining text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", prefix, text)
        ).firstMatch
    }

    func testAgentHistoryRosterDeletedNoteAndForgetLabelRetention() throws {
        try XCTSkipUnless(localRelayReachable(), "local relay not running on ws://127.0.0.1:7777")
        let app = launchApp(reset: true)
        openSettings(app)
        let importField = app.textFields["import-nsec-field"]
        XCTAssertTrue(importField.waitForExistence(timeout: 10))
        pasteText(Self.alicePairingPayload, into: importField, app: app)
        dismissKeyboard(app)
        tapButton(app, "import-nsec-button")
        waitForLabel(anyElement(app, "settings-status"), toContain: "Identity imported:")
        XCTAssertEqual(anyElement(app, "npub-value").label, Self.aliceNpub)
        closeSettings(app)

        // Sync Writer-created agent operations and roster records from the local relay.
        app.buttons["sync-button"].tap()
        waitForLabel(anyElement(app, "status-label"), toContain: "Synced:", timeout: 45)
        waitForLabel(anyElement(app, "pending-count-label"), toContain: "0 notes pending")
        let relayNoteRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Agent Relay Note")).firstMatch
        XCTAssertTrue(relayNoteRow.waitForExistence(timeout: 15), "Agent Relay Note did not arrive")
        let revivedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Agent Revived Note")).firstMatch
        XCTAssertTrue(revivedRow.waitForExistence(timeout: 15), "Agent Revived Note did not arrive")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Agent Gone Note")).firstMatch.exists,
                       "deleted note must not appear as active")

        // Agents subsection, gate open with agent devices, forget keeps the label.
        openSettings(app)
        let agents = anyElement(app, "agents-roster")
        reveal(app, agents)
        XCTAssertTrue(agents.waitForExistence(timeout: 5), "Agents roster subsection missing")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "mcode (agent)")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "claude-code (agent)")).firstMatch.waitForExistence(timeout: 5))
        let gate = anyElement(app, "mc2-gate-status")
        revealUpward(app, gate)
        XCTAssertTrue(gate.waitForExistence(timeout: 5))
        waitForLabel(gate, toContain: "open")
        attach(app, "agent-01-agents-roster-open-gate")

        let forgetMc = app.buttons.matching(NSPredicate(format: "label == %@", "Forget mcode (agent)")).firstMatch
        reveal(app, forgetMc)
        XCTAssertTrue(forgetMc.waitForExistence(timeout: 5), "Forget action for mcode missing")
        forgetMc.tap()
        waitForDialog(app, "Forget")
        tapDialogButton(app, "Forget")
        attach(app, "agent-02-agent-forgotten")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Forget mcode (agent)")).firstMatch.waitForNonExistence(timeout: 5))
        // Forgetting removes the agent roster row from the gate; its label remains resolvable in History.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "mcode (agent)")).firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "claude-code (agent)")).firstMatch.waitForExistence(timeout: 5))
        let gateAfter = anyElement(app, "mc2-gate-status")
        revealUpward(app, gateAfter)
        waitForLabel(gateAfter, toContain: "open")
        closeSettings(app)

        // Agent history rows: actor, action, time, current/superseded, and unified diff.
        relayNoteRow.tap()
        XCTAssertTrue(app.textViews["note-body"].waitForExistence(timeout: 10))
        let historyButton = app.buttons["history-button"]
        XCTAssertTrue(historyButton.waitForExistence(timeout: 5))
        historyButton.tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        let versionRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-version-"))
        let newestRow = versionRows.element(boundBy: 0)
        XCTAssertTrue(newestRow.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(versionRows.count, 2)
        XCTAssertTrue(newestRow.label.contains("Agent Relay Note"), "newest row: \(newestRow.label)")
        XCTAssertTrue(newestRow.label.contains("Edited"), "newest row: \(newestRow.label)")
        XCTAssertTrue(newestRow.label.contains("Current"), "newest row: \(newestRow.label)")
        XCTAssertTrue(anyWithPrefix(app, "history-actor-", labelContaining: "claude-code (agent)").waitForExistence(timeout: 5))
        let olderRow = versionRows.matching(NSPredicate(format: "label CONTAINS[c] %@", "Created")).firstMatch
        XCTAssertTrue(olderRow.waitForExistence(timeout: 5), "older Created row missing")
        XCTAssertTrue(olderRow.label.contains("Superseded"), "older row: \(olderRow.label)")
        XCTAssertTrue(anyWithPrefix(app, "history-actor-", labelContaining: "mcode (agent)").waitForExistence(timeout: 5))
        attach(app, "agent-03-history-attribution-rows")

        // Diff toggle compares the current version with the preceding revision.
        newestRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        let diffToggle = app.buttons["history-diff-toggle"]
        XCTAssertTrue(diffToggle.waitForExistence(timeout: 5))
        diffToggle.tap()
        let diffLineAdded = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "+line two")).firstMatch
        let diffLineRemoved = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "-line one")).firstMatch
        XCTAssertTrue(diffLineAdded.waitForExistence(timeout: 5), "unified diff added line missing")
        XCTAssertTrue(diffLineRemoved.exists, "unified diff removed line missing")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "--- before")).firstMatch.exists)
        attach(app, "agent-04-history-unified-diff")

        // Older version preview still offers Restore.
        app.buttons["history-preview-back"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        olderRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        let restoreButton = app.buttons["history-restore-button"]
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 5))
        XCTAssertEqual(restoreButton.label, "Restore this version")
        XCTAssertTrue(restoreButton.isEnabled)
        app.buttons["history-preview-back"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        app.buttons["history-close"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForNonExistence(timeout: 10))
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))

        // Deleted note history is reachable and Resurrect restores it.
        let deletedToggle = app.buttons["history-deleted-toggle"]
        XCTAssertTrue(deletedToggle.waitForExistence(timeout: 5))
        deletedToggle.tap()
        XCTAssertTrue(anyElement(app, "deleted-notes-list").waitForExistence(timeout: 10))
        let deletedRow = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "deleted-note-", "Agent Gone Note")
        ).firstMatch
        XCTAssertTrue(deletedRow.waitForExistence(timeout: 10), "deleted note row missing")
        deletedRow.tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        let deletedRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-version-"))
        let deleteRow = deletedRows.element(boundBy: 0)
        XCTAssertTrue(deleteRow.waitForExistence(timeout: 10))
        XCTAssertTrue(deleteRow.label.contains("Deleted"), "delete row: \(deleteRow.label)")
        XCTAssertTrue(deleteRow.label.contains("Current"), "delete row: \(deleteRow.label)")
        XCTAssertTrue(anyWithPrefix(app, "history-actor-", labelContaining: "claude-code (agent)").waitForExistence(timeout: 5))
        deleteRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["This version deleted the note."].waitForExistence(timeout: 5))
        attach(app, "agent-05-deleted-history-preview")
        app.buttons["history-preview-back"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForExistence(timeout: 10))
        let putRow = deletedRows.matching(NSPredicate(format: "label CONTAINS[c] %@", "Created")).firstMatch
        XCTAssertTrue(putRow.waitForExistence(timeout: 5))
        XCTAssertTrue(anyWithPrefix(app, "history-actor-", labelContaining: "mcode (agent)").waitForExistence(timeout: 5))
        putRow.tap()
        XCTAssertTrue(anyElement(app, "history-preview-body").waitForExistence(timeout: 10))
        let resurrectButton = app.buttons["history-restore-button"]
        XCTAssertTrue(resurrectButton.waitForExistence(timeout: 5))
        XCTAssertEqual(resurrectButton.label, "Resurrect this version")
        XCTAssertTrue(resurrectButton.isEnabled)
        attach(app, "agent-06-deleted-history-resurrect-button")
        resurrectButton.tap()
        XCTAssertTrue(app.buttons["history-close"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(anyElement(app, "markdown-reading").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Agent Gone Note"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["gone body"].waitForExistence(timeout: 5))
        attach(app, "agent-07-resurrected-note")
        app.buttons["back-button"].tap()
        XCTAssertTrue(app.buttons["new-note-button"].waitForExistence(timeout: 10))
        // Switch the list back from Deleted notes to active notes.
        let toggleBack = app.buttons["history-deleted-toggle"]
        if toggleBack.exists { toggleBack.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Agent Gone Note")).firstMatch.waitForExistence(timeout: 10))
        waitForLabel(anyElement(app, "status-label"), toContain: "Restored version")
    }
}

