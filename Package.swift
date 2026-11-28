// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Crate",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Crate", targets: ["Crate"]),
    ],
    targets: [
        .target(
            name: "CrateCore",
            path: "Sources/CrateCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Crate",
            dependencies: ["CrateCore"],
            path: "Sources/Crate"
        ),
        .executableTarget(
            name: "crate-cli",
            dependencies: ["CrateCore"],
            path: "Sources/crate-cli"
        ),
        .testTarget(
            name: "CrateCoreTests",
            dependencies: ["CrateCore"],
            path: "Tests/CrateCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
