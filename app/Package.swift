// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "haas2me-app",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "haas2me-app", path: "Sources/haas2me-app")
    ]
)
