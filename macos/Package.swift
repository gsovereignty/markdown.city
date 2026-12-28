// swift-tools-version:5.9
import PackageDescription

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
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("ENABLE_MODULE_ECDH", to: "1"),
                .define("ENABLE_MODULE_EXTRAKEYS", to: "1"),
                .define("ENABLE_MODULE_SCHNORRSIG", to: "1"),
            ]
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
