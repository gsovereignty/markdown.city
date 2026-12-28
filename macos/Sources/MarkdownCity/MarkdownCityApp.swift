#if os(macOS)
import SwiftUI
import AppKit
import MarkdownCityCore

struct MarkdownCityApp: App {
    @StateObject private var model: AppModel

    init() {
        let dbPath = defaultDBPath()
        let m: AppModel
        do {
            m = try AppModel(dbPath: dbPath, clipboard: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            })
        } catch {
            fatalError("Failed to open store at \(dbPath): \(error)")
        }
        _model = StateObject(wrappedValue: m)
    }

    var body: some Scene {
        WindowGroup("Markdown City") {
            ContentView()
                .environmentObject(model)
        }
    }
}

@main
struct MarkdownCityMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let idx = args.firstIndex(of: "--cli") {
            let rest = Array(args[(idx + 1)...])
            CLI.run(rest)
            exit(0)
        }
        MarkdownCityApp.main()
    }
}

#else
import Foundation

@main
struct MarkdownCityIOSPlaceholder {
    static func main() {}
}
#endif
