import SwiftUI
import MarkdownCityCore

struct MarkdownCityApp: App {
    @StateObject private var model: AppModel

    init() {
        let dbPath = defaultDBPath()
        let m: AppModel
        do {
            m = try AppModel(dbPath: dbPath)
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
