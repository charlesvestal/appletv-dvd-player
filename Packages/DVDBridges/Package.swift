// swift-tools-version: 6.0
import PackageDescription
import Foundation

let thirdParty = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../ThirdParty").standardizedFileURL.path

let package = Package(
    name: "DVDBridges",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "CFFmpegBridge", targets: ["CFFmpegBridge"]),
    ],
    targets: [
        .target(
            name: "CFFmpegBridge",
            dependencies: ["FFmpeg"],
            path: "CFFmpegBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-I\(thirdParty)/include"])]
        ),
        // A dynamic framework, as the LGPL prefers. Made by scripts/build-third-party.sh.
        .binaryTarget(name: "FFmpeg", path: "FFmpeg.xcframework"),
    ]
)
