#if os(macOS)
import Foundation

/// Default macOS database location: ~/Library/Application Support/MarkdownCity/markdowncity.sqlite.
/// MC_DB_PATH overrides it (used by CLI/E2E scripts and tests).
func defaultDBPath() -> String {
    if let env = ProcessInfo.processInfo.environment["MC_DB_PATH"], !env.isEmpty { return env }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return home + "/Library/Application Support/MarkdownCity/markdowncity.sqlite"
}
#endif
