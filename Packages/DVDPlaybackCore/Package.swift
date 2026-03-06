// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
    ],
    dependencies: [
        .package(path: "../DVDKit"),
    ],
    targets: [
        .target(
            name: "DVDPlaybackCore",
            dependencies: ["DVDKit"],
            path: "Sources/DVDPlaybackCore",
            exclude: ["Render/DVDShaders.metal"]
        ),
        .testTarget(
            name: "DVDPlaybackCoreTests",
            dependencies: ["DVDPlaybackCore"]
        ),
    ]
)
