// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Veil",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Veil", targets: ["Veil"]),
    ],
    targets: [
        // Pure logic: crypto, wire format, invite codes, Slack title parsing.
        // No AppKit, so it is unit-testable on its own.
        .target(name: "VeilCore"),
        // The menu bar app: Accessibility scanning, overlay, composer, settings.
        .executableTarget(name: "Veil", dependencies: ["VeilCore"]),
        .testTarget(name: "VeilCoreTests", dependencies: ["VeilCore"]),
    ]
)
