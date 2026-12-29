// swift-tools-version:5.9
import Foundation
import PackageDescription

func sanitizedCommit(_ raw: String?) -> String? {
    guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    let ok = s.count == 40 && s.unicodeScalars.allSatisfy { scalar in
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 97 && v <= 102)
    }
    return ok ? s : nil
}

func detectGitCommit() -> String {
    let env = ProcessInfo.processInfo.environment
    if let c = sanitizedCommit(env["MC_GIT_COMMIT"]) ?? sanitizedCommit(env["GIT_COMMIT"]) { return c }
    let pkgDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "rev-parse", "HEAD"]
    process.currentDirectoryURL = pkgDir
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do { try process.run() } catch { return "unknown" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, let s = String(data: data, encoding: .utf8) else { return "unknown" }
    return sanitizedCommit(s) ?? "unknown"
}

func sanitizedVersionName() -> String {
    let raw = ProcessInfo.processInfo.environment["MC_VERSION_NAME"] ?? "1.0.0"
    let cleaned = String(raw.unicodeScalars.filter { scalar in
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 46 || v == 45 || v == 95
    })
    return cleaned.isEmpty ? "1.0.0" : cleaned
}

let gitCommit = detectGitCommit()
let buildVersionName = sanitizedVersionName()
let buildVersionCode = Int(ProcessInfo.processInfo.environment["MC_VERSION_CODE"] ?? "") ?? 1
let buildDefines: [CSetting] = [
    .define("MC_GIT_COMMIT", to: "\"\(gitCommit)\""),
    .define("MC_BUILD_VERSION_NAME", to: "\"\(buildVersionName)\""),
    .define("MC_BUILD_VERSION_CODE", to: "\(buildVersionCode)"),
]

let package = Package(
    name: "MarkdownCity",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "MarkdownCityCore", targets: ["MarkdownCityCore"]),
        .executable(name: "MarkdownCity", targets: ["MarkdownCity"]),
    ],
    targets: [
        .target(
            name: "CSecp256k1",
            path: "Sources/CSecp256k1",
            exclude: ["vendor/COPYING", "vendor/PIN.md"],
            sources: [
                "vendor/src/secp256k1.c",
                "vendor/src/precomputed_ecmult.c",
                "vendor/src/precomputed_ecmult_gen.c",
                "build_info.c",
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("ENABLE_MODULE_ECDH", to: "1"),
                .define("ENABLE_MODULE_EXTRAKEYS", to: "1"),
                .define("ENABLE_MODULE_SCHNORRSIG", to: "1"),
            ] + buildDefines
        ),
        .target(
            name: "MarkdownCityCore",
            dependencies: ["CSecp256k1"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "MarkdownCity",
            dependencies: ["MarkdownCityCore"]
        ),
        .testTarget(
            name: "MarkdownCityCoreTests",
            dependencies: ["MarkdownCityCore"]
        ),
    ]
)
