// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
    ],
    targets: [
        .target(name: "DVDPlaybackCore", path: "Sources/DVDPlaybackCore"),
        .testTarget(name: "DVDPlaybackCoreTests", dependencies: ["DVDPlaybackCore"]),
    ]
)
