// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OMPUsage",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "OMPUsage", path: "Sources"),
        .testTarget(name: "OMPUsageTests", dependencies: ["OMPUsage"], path: "Tests"),
    ]
)
