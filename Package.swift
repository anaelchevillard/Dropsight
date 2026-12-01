// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WLEDShow",
    platforms: [.macOS("14.2")],   // Core Audio process taps
    targets: [
        .target(name: "ShowCore"),
        .executableTarget(name: "WLEDShow", dependencies: ["ShowCore"]),
        .executableTarget(name: "ShowEval", dependencies: ["ShowCore"]),
        .testTarget(name: "ShowCoreTests", dependencies: ["ShowCore"]),
    ]
)
