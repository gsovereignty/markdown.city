import SwiftUI
import UIKit
import MarkdownCityCore

@main
struct MarkdownCityIOSApp: App {
    @StateObject private var model: AppModel

    init() {
        let dbPath = defaultIOSDBPath()
        #if DEBUG
        // UI-test hook: start from a clean sandbox database when explicitly requested.
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-reset") {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + suffix)
            }
        }
        #endif
        do {
            let m = try AppModel(dbPath: dbPath, clipboard: { text in
                UIPasteboard.general.string = text
            })
            _model = StateObject(wrappedValue: m)
        } catch {
            fatalError("Failed to open store at \(dbPath): \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NotesListView()
                .environmentObject(model)
        }
    }
}
