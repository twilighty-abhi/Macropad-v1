// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CutPad",
    platforms: [.macOS(.v14)],
    targets: [
        // Mac system services: key names, meeting/mic monitor, host actions, browser tabs.
        // Owned by the "system" work stream. Public API is fixed in Stubs-contract below.
        .target(name: "CutPadSystem", path: "Sources/CutPadSystem"),
        // The app: menu bar + editor window, device link, profile store, sync.
        .executableTarget(name: "CutPad", dependencies: ["CutPadSystem"], path: "Sources/CutPad",
                          resources: [.copy("Resources/profiles.default.json")]),
    ],
    swiftLanguageVersions: [.v5]
)
