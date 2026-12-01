// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ResourcePill",
    platforms: [.macOS("26.0")],
    targets: [.executableTarget(name: "ResourcePill", path: "Sources/ResourcePill", swiftSettings: [.swiftLanguageMode(.v5)])]
)
