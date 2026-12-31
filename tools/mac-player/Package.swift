// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "dvdplay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/DVDPlaybackCore"),
        .package(path: "../../Packages/DVDKit"),
    ],
    targets: [
        .executableTarget(name: "dvdplay", dependencies: ["DVDPlaybackCore", "DVDKit"]),
    ]
)
