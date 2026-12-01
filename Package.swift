// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WLEDShow",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ShowCore"),
        .executableTarget(name: "WLEDShow", dependencies: ["ShowCore"]),
        .testTarget(name: "ShowCoreTests", dependencies: ["ShowCore"]),
    ]
)
