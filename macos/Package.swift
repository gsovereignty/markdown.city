// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MarkdownCity",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MarkdownCityCore", targets: ["MarkdownCityCore"]),
        .executable(name: "MarkdownCity", targets: ["MarkdownCity"]),
    ],
    targets: [
        .systemLibrary(name: "CSecp256k1", path: "Sources/CSecp256k1"),
        .target(
            name: "MarkdownCityCore",
            dependencies: ["CSecp256k1"],
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libsecp256k1.a", "-lsqlite3"])]
        ),
        .executableTarget(
            name: "MarkdownCity",
            dependencies: ["MarkdownCityCore"],
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libsecp256k1.a"])]
        ),
        .testTarget(
            name: "MarkdownCityCoreTests",
            dependencies: ["MarkdownCityCore"],
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libsecp256k1.a"])]
        ),
    ]
)
