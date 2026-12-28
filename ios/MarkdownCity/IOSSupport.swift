import Foundation

/// Default iOS database location inside the app sandbox:
/// `<Application Support>/MarkdownCity/markdowncity.sqlite`.
/// `MC_DB_PATH` overrides it (used by UI tests and E2E automation).
func defaultIOSDBPath() -> String {
    if let env = ProcessInfo.processInfo.environment["MC_DB_PATH"], !env.isEmpty { return env }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("MarkdownCity", isDirectory: true)
        .appendingPathComponent("markdowncity.sqlite").path
}
