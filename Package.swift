// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Dropsight",
    platforms: [.macOS("14.2")],   // Core Audio process taps
    targets: [
        .target(name: "ShowCore"),
        // Ableton Link (GPLv2+, github.com/Ableton/link): tempo and beat shared by rekordbox, Serato, Ableton…
        .target(
            name: "AbletonLink", path: "Vendor/AbletonLink",
            exclude: ["link-include", "asio", "LICENSE-Link.md", "LICENSE-asio.txt", "README.md"],
            sources: ["src/abl_link.cpp"], publicHeadersPath: "public",
            cxxSettings: [
                .headerSearchPath("link-include"), .headerSearchPath("asio/include"), .headerSearchPath("public"),
                .define("LINK_PLATFORM_MACOSX", to: "1", .when(platforms: [.macOS])),
                .define("LINK_PLATFORM_LINUX", to: "1", .when(platforms: [.linux])), .define("LINK_PLATFORM_UNIX", to: "1"),
                .define("ASIO_STANDALONE", to: "1"), .define("ASIO_NO_TYPEID", to: "1"),
                .define("ASIO_VERSION_NAMESPACE", to: "link_asio_1_38_2"),
            ]),
        .executableTarget(name: "Dropsight", dependencies: ["ShowCore", "AbletonLink"]),
        .executableTarget(name: "ShowEval", dependencies: ["ShowCore"]),
        .testTarget(name: "ShowCoreTests", dependencies: ["ShowCore"]),
    ],
    cxxLanguageStandard: .cxx17
)
