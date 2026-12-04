// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Crate",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Crate", targets: ["Crate"]),
    ],
    dependencies: [
        // In-app updates. Pinned: update signing keys and appcast format depend on it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(
            name: "CrateCore",
            path: "Sources/CrateCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Crate",
            dependencies: ["CrateCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Crate",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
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
