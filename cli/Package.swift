// swift-tools-version:5.10
// `cutpad`: command-line client and MCP server for CutPad.app's control socket (spec §9).
// Foundation only; no dependency on the app package.
import PackageDescription

let package = Package(
    name: "cutpad",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "cutpad", targets: ["cutpad"])],
    targets: [
        .executableTarget(name: "cutpad", path: "Sources/cutpad"),
    ],
    swiftLanguageVersions: [.v5]
)
