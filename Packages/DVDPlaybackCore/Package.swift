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
        .package(path: "../DVDBridges"),
    ],
    targets: [
        .target(
            name: "DVDPlaybackCore",
            dependencies: [
                "DVDKit",
                .product(name: "CFFmpegBridge", package: "DVDBridges",
                         condition: .when(platforms: [.macOS])),
            ],
            path: "Sources/DVDPlaybackCore",
            exclude: ["Render/DVDShaders.metal"],
            swiftSettings: [.define("HAS_FFMPEG_BRIDGE", .when(platforms: [.macOS]))]
        ),
        .testTarget(
            name: "DVDPlaybackCoreTests",
            dependencies: ["DVDPlaybackCore"]
        ),
    ]
)
