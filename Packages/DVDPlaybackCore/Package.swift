// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/amosavian/AMSMB2", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "DVDPlaybackCore",
            dependencies: [
                .product(name: "AMSMB2", package: "AMSMB2"),
            ],
            path: "Sources/DVDPlaybackCore"
        ),
        .testTarget(name: "DVDPlaybackCoreTests", dependencies: ["DVDPlaybackCore"]),
        .target(
            name: "CDVDNavBridge",
            path: "Sources/CDVDNavBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I../../../ThirdParty/include"]),
            ],
            linkerSettings: [
                .linkedLibrary("dvdnav"),
                .linkedLibrary("dvdread"),
                .unsafeFlags(["-L../../../ThirdParty/lib/appletvsimulator"]),
            ]
        ),
        .target(
            name: "CFFmpegBridge",
            path: "Sources/CFFmpegBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I../../../ThirdParty/include"]),
            ],
            linkerSettings: [
                .linkedLibrary("avformat"),
                .linkedLibrary("avcodec"),
                .linkedLibrary("avutil"),
                .linkedLibrary("swresample"),
                .linkedLibrary("swscale"),
                .unsafeFlags(["-L../../../ThirdParty/lib/appletvsimulator"]),
            ]
        ),
    ]
)
