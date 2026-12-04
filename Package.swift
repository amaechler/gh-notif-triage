// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GHNotifTriage",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "GHNotifTriage", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
