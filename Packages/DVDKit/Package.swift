// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDKit",
    platforms: [.tvOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "DVDKit", targets: ["DVDKit"]),
    ],
    targets: [
        .target(
            name: "DVDKit",
            path: "Sources/DVDKit"
        ),
        .testTarget(
            name: "DVDKitTests",
            dependencies: ["DVDKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
