// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
        .library(name: "DVDNetwork", targets: ["DVDNetwork"]),
    ],
    dependencies: [
        .package(path: "../DVDKit"),
        .package(path: "../DVDBridges"),
        .package(url: "https://github.com/amosavian/AMSMB2", from: "4.0.3"),
    ],
    targets: [
        .target(
            name: "DVDPlaybackCore",
            dependencies: ["DVDKit", .product(name: "CFFmpegBridge", package: "DVDBridges")]
        ),
        // Reads discs from SMB shares.
        .target(name: "DVDNetwork", dependencies: ["DVDPlaybackCore", "DVDKit", "AMSMB2"]),
        .testTarget(name: "DVDPlaybackCoreTests", dependencies: ["DVDPlaybackCore", "DVDNetwork"]),
    ]
)
