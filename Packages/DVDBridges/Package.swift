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
            path: "CFFmpegBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-I\(thirdParty)/include"])],
            linkerSettings: [
                // A package cannot tell the tvOS device from the simulator, so the Xcode
                // project sets the library path for tvOS.
                .unsafeFlags(["-L\(thirdParty)/lib/macosx"], .when(platforms: [.macOS])),
                .linkedLibrary("avfilter"),
                .linkedLibrary("avcodec"),
                .linkedLibrary("swresample"),
                .linkedLibrary("swscale"),
                .linkedLibrary("avutil"),
                .linkedLibrary("z"),
                .linkedLibrary("bz2"),
                .linkedLibrary("iconv"),
            ]
        ),
    ]
)
