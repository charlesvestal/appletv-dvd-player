// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Resolve ThirdParty paths relative to this package
let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let thirdPartyRoot = packageDir + "/../../ThirdParty"

let package = Package(
    name: "DVDBridges",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "CDVDNavBridge", targets: ["CDVDNavBridge"]),
        .library(name: "CFFmpegBridge", targets: ["CFFmpegBridge"]),
    ],
    targets: [
        .target(
            name: "CDVDNavBridge",
            path: "CDVDNavBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(thirdPartyRoot)/include"]),
            ],
            linkerSettings: [
                .linkedLibrary("dvdnav"),
                .linkedLibrary("dvdread"),
            ]
        ),
        .target(
            name: "CFFmpegBridge",
            path: "CFFmpegBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(thirdPartyRoot)/include"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(thirdPartyRoot)/lib/macosx"], .when(platforms: [.macOS])),
                .linkedLibrary("z"),
                .linkedLibrary("bz2"),
                .linkedLibrary("iconv"),
                .linkedLibrary("avformat"),
                .linkedLibrary("avcodec"),
                .linkedLibrary("avutil"),
                .linkedLibrary("swresample"),
                .linkedLibrary("swscale"),
            ]
        ),
    ]
)
