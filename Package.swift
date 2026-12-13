// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "haipaki",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "haipaki", targets: ["haipaki"]),
    ],
    targets: [
        // The key-handling state machine. It uses no Apple frameworks, so its
        // tests also run on Linux.
        .target(name: "HaipakiCore"),
        // The macOS event tap, hidutil and config around the core.
        .executableTarget(
            name: "haipaki",
            dependencies: ["HaipakiCore"],
            // The C callbacks of CoreGraphics and IOKit are written in the
            // Swift 5 style; the core uses Swift 6 strict concurrency.
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HaipakiCoreTests",
            dependencies: ["HaipakiCore"]
        ),
    ]
)
