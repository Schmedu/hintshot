// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Hintshot",
    platforms: [.macOS(.v14)],
    targets: [
        // Screenshot → words, phrases, icons; hint codes; copy-text logic. No UI.
        .target(
            name: "HintshotCore",
            path: "Sources/HintshotCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The menu bar app: hotkey, screen capture, overlay, clicks.
        .executableTarget(
            name: "Hintshot",
            dependencies: ["HintshotCore"],
            path: "Sources/Hintshot",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HintshotCoreTests",
            dependencies: ["HintshotCore"],
            path: "Tests/HintshotCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
