# Apple TV SMB Network DVD Playback Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a tvOS app that discovers DVD sources on local SMB shares (VIDEO_TS folders or ISOs), provides full DVD behavior: menus, extras, audio/subtitle track switching, multi-angle playback, and renders video via Metal.

**Architecture:** A `DVDPlaybackCore` Swift package handles all DVD parsing, SMB transport, navigation, demux/decode, and A/V output. It uses AMSMB2 (Swift wrapper around libsmb2) for SMB2/3 file access, ObjC++ bridges to `libdvdnav`/`libdvdread` for DVD navigation, and FFmpeg for MPEG-2/AC3/SPU decoding. The tvOS app layer is thin: an SMB network browser for source selection, player chrome, and Siri Remote input mapped to DVD navigation commands. A `SeekableDataSource` protocol abstracts file I/O so both VIDEO_TS directories and ISO images share one navigation pipeline.

**Tech Stack:** Swift 6, tvOS 18 UIKit, XcodeGen, Swift Package Manager, XCTest, ObjC++, AMSMB2, Network.framework (NWBrowser), `libdvdnav`, `libdvdread`, FFmpeg (`libavformat`, `libavcodec`, `libavutil`, `libswresample`, `libswscale`), MetalKit, AVAudioEngine.

---

## Constraints and Non-Goals

- Scope is unencrypted discs only (no CSS, no `libdvdcss`).
- MVP network transport is SMB only. HTTP/NFS/AFP are out of scope.
- Minimum target: tvOS 18.0.
- AMSMB2 is LGPL (via libsmb2) — must be dynamically linked for App Store distribution. SPM handles this automatically since AMSMB2's Package.swift uses `.dynamic` library type.

## Repo Layout (target)

```
project.yml
Apps/AppleTVDVDPlayer/Sources/...
Apps/AppleTVDVDPlayer/Resources/Info.plist
Packages/DVDPlaybackCore/Package.swift
Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/...
Packages/DVDPlaybackCore/Sources/CDVDNavBridge/...
Packages/DVDPlaybackCore/Sources/CFFmpegBridge/...
Packages/DVDPlaybackCore/Sources/MetalShaders/...
Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/...
ThirdParty/include/...
ThirdParty/lib/appletvos/...
ThirdParty/lib/appletvsimulator/...
scripts/build-third-party.sh
scripts/bootstrap-fixtures.sh
scripts/ci-verify.sh
```

## Skills To Apply During Execution

- `@superpowers:test-driven-development`
- `@superpowers:verification-before-completion`
- `@superpowers:requesting-code-review`

---

### Task 1: Scaffold `DVDPlaybackCore` and DVD source model

**Files:**
- Create: `Packages/DVDPlaybackCore/Package.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/DVDSource.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDSourceTests.swift`

**Step 1: Write the failing test**

```swift
// DVDSourceTests.swift
import XCTest
@testable import DVDPlaybackCore

final class DVDSourceTests: XCTestCase {
    func testParsesVideoTSDirectorySMBURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Movies/MY_DISC/VIDEO_TS/")!)
        XCTAssertEqual(source.kind, .videoTSDirectory)
        XCTAssertEqual(source.host, "nas.local")
        XCTAssertEqual(source.share, "Movies")
        XCTAssertEqual(source.path, "MY_DISC/VIDEO_TS/")
    }

    func testParsesISOFileSMBURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Media/MY_DISC.iso")!)
        XCTAssertEqual(source.kind, .iso)
        XCTAssertEqual(source.host, "nas.local")
        XCTAssertEqual(source.share, "Media")
        XCTAssertEqual(source.path, "MY_DISC.iso")
    }

    func testRejectsNonSMBScheme() {
        XCTAssertThrowsError(try DVDSource(url: URL(string: "https://example.com/disc.iso")!))
    }

    func testExtractsCredentials() throws {
        let source = try DVDSource(url: URL(string: "smb://user:pass@nas.local/Share/disc.iso")!)
        XCTAssertEqual(source.user, "user")
        XCTAssertEqual(source.password, "pass")
    }

    func testServerURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Movies/disc.iso")!)
        XCTAssertEqual(source.serverURL.absoluteString, "smb://nas.local")
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDSourceTests -v`
Expected: FAIL with unresolved `DVDSource`.

**Step 3: Write minimal implementation**

```swift
// Package.swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
    ],
    targets: [
        .target(name: "DVDPlaybackCore", path: "Sources/DVDPlaybackCore"),
        .testTarget(name: "DVDPlaybackCoreTests", dependencies: ["DVDPlaybackCore"]),
    ]
)
```

```swift
// DVDSource.swift
import Foundation

public enum DVDSourceKind: Equatable, Sendable {
    case videoTSDirectory
    case iso
}

public struct DVDSource: Equatable, Sendable {
    public let kind: DVDSourceKind
    public let host: String
    public let share: String
    public let path: String
    public let user: String?
    public let password: String?

    public var serverURL: URL {
        URL(string: "smb://\(host)")!
    }

    public init(url: URL) throws {
        guard url.scheme == "smb" else {
            throw DVDSourceError.unsupportedScheme(url.scheme ?? "nil")
        }
        guard let host = url.host, !host.isEmpty else {
            throw DVDSourceError.missingHost
        }

        self.host = host
        self.user = url.user
        self.password = url.password

        // Path components: first is share name, rest is path within share
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2 else {
            throw DVDSourceError.invalidPath(url.path)
        }

        self.share = components[0]
        self.path = components.dropFirst().joined(separator: "/")
            + (url.path.hasSuffix("/") ? "/" : "")

        if url.pathExtension.lowercased() == "iso" {
            self.kind = .iso
        } else if url.path.uppercased().contains("VIDEO_TS") {
            self.kind = .videoTSDirectory
        } else {
            throw DVDSourceError.unrecognizedFormat(url.path)
        }
    }
}

public enum DVDSourceError: Error {
    case unsupportedScheme(String)
    case missingHost
    case invalidPath(String)
    case unrecognizedFormat(String)
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDSourceTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: scaffold dvd core package and smb source model"
```

---

### Task 2: Cross-compile third-party C libraries for tvOS

**Files:**
- Create: `scripts/build-third-party.sh`
- Create: `ThirdParty/.gitkeep`

This task produces static libraries and headers for `libdvdread`, `libdvdnav`, and FFmpeg, targeting both `appletvos` (arm64) and `appletvsimulator` (arm64). These are needed by Tasks 7 and 9.

**Step 1: Write the failing verification test**

```bash
#!/usr/bin/env bash
# scripts/verify-third-party.sh
set -euo pipefail
for lib in dvdread dvdnav avformat avcodec avutil swresample swscale; do
    for platform in appletvos appletvsimulator; do
        if [ ! -f "ThirdParty/lib/${platform}/lib${lib}.a" ]; then
            echo "MISSING: ThirdParty/lib/${platform}/lib${lib}.a"
            exit 1
        fi
    done
done
echo "All third-party libraries present."
```

**Step 2: Run verification to confirm it fails**

Run: `bash scripts/verify-third-party.sh`
Expected: FAIL with MISSING libraries.

**Step 3: Write the build script**

```bash
#!/usr/bin/env bash
# scripts/build-third-party.sh
# Cross-compiles libdvdread, libdvdnav, and FFmpeg for tvOS (appletvos + appletvsimulator).
# Outputs to ThirdParty/lib/<platform>/ and ThirdParty/include/.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="${ROOT_DIR}/.build-third-party"
OUTPUT_DIR="${ROOT_DIR}/ThirdParty"

TVOS_MIN="18.0"
PLATFORMS=("appletvos" "appletvsimulator")

mkdir -p "$BUILD_DIR" "$OUTPUT_DIR/include"
for p in "${PLATFORMS[@]}"; do mkdir -p "$OUTPUT_DIR/lib/$p"; done

# --- Clone sources ---
cd "$BUILD_DIR"
[ -d libdvdread ] || git clone --depth 1 https://code.videolan.org/videolan/libdvdread.git
[ -d libdvdnav ]  || git clone --depth 1 https://code.videolan.org/videolan/libdvdnav.git
[ -d FFmpeg ]      || git clone --depth 1 --branch release/7.1 https://github.com/FFmpeg/FFmpeg.git

for PLATFORM in "${PLATFORMS[@]}"; do
    if [ "$PLATFORM" = "appletvos" ]; then
        SDK="appletvos"
        ARCH="arm64"
    else
        SDK="appletvsimulator"
        ARCH="arm64"
    fi

    SDKPATH=$(xcrun --sdk "$SDK" --show-sdk-path)
    CC=$(xcrun --sdk "$SDK" --find clang)
    CFLAGS="-arch $ARCH -isysroot $SDKPATH -mtvos-version-min=$TVOS_MIN -fembed-bitcode"
    PREFIX="$BUILD_DIR/install/$PLATFORM"
    mkdir -p "$PREFIX"

    # --- libdvdread ---
    cd "$BUILD_DIR/libdvdread"
    make clean 2>/dev/null || true
    autoreconf -if
    ./configure --host=aarch64-apple-darwin --prefix="$PREFIX" \
        --disable-shared --enable-static --without-libdvdcss \
        CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="-arch $ARCH -isysroot $SDKPATH"
    make -j"$(sysctl -n hw.ncpu)" && make install

    # --- libdvdnav ---
    cd "$BUILD_DIR/libdvdnav"
    make clean 2>/dev/null || true
    autoreconf -if
    PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" \
    ./configure --host=aarch64-apple-darwin --prefix="$PREFIX" \
        --disable-shared --enable-static \
        CC="$CC" CFLAGS="$CFLAGS -I$PREFIX/include" \
        LDFLAGS="-arch $ARCH -isysroot $SDKPATH -L$PREFIX/lib"
    make -j"$(sysctl -n hw.ncpu)" && make install

    # --- FFmpeg (minimal DVD decode) ---
    cd "$BUILD_DIR/FFmpeg"
    make clean 2>/dev/null || true
    ./configure \
        --prefix="$PREFIX" \
        --enable-cross-compile --target-os=darwin --arch=aarch64 \
        --cc="$CC" \
        --extra-cflags="$CFLAGS" \
        --extra-ldflags="-arch $ARCH -isysroot $SDKPATH" \
        --sysroot="$SDKPATH" \
        --disable-programs --disable-doc --disable-network \
        --disable-everything \
        --enable-decoder=mpeg2video,ac3,dts,dvdsub \
        --enable-demuxer=mpeg2ps,mpeg2video \
        --enable-parser=mpeg2video,ac3,dvdsub \
        --enable-protocol=file \
        --enable-swresample --enable-swscale \
        --disable-shared --enable-static \
        --disable-securetransport --disable-audiotoolbox --disable-videotoolbox
    make -j"$(sysctl -n hw.ncpu)" && make install

    # --- Copy outputs ---
    for lib in dvdread dvdnav avformat avcodec avutil swresample swscale; do
        cp "$PREFIX/lib/lib${lib}.a" "$OUTPUT_DIR/lib/$PLATFORM/"
    done
done

# --- Copy headers (same for both platforms) ---
FIRST_PREFIX="$BUILD_DIR/install/appletvos"
cp -R "$FIRST_PREFIX/include/dvdread" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/dvdnav" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/libavformat" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/libavcodec" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/libavutil" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/libswresample" "$OUTPUT_DIR/include/"
cp -R "$FIRST_PREFIX/include/libswscale" "$OUTPUT_DIR/include/"

echo "=== Third-party build complete ==="
```

**Step 4: Run build and verify**

Run: `bash scripts/build-third-party.sh && bash scripts/verify-third-party.sh`
Expected: Build succeeds and verification PASSES. Note: first run takes 10-20 minutes.

**Step 5: Commit**

```bash
git add scripts/build-third-party.sh scripts/verify-third-party.sh ThirdParty/.gitkeep
echo "ThirdParty/lib/" >> .gitignore
echo "ThirdParty/include/" >> .gitignore
echo ".build-third-party/" >> .gitignore
git add .gitignore
git commit -m "feat: add third-party build script for tvos (dvdnav, ffmpeg)"
```

---

### Task 3: SMB server discovery with NWBrowser

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/SMB/SMBServerBrowser.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/SMBServerBrowserTests.swift`

**Step 1: Write the failing test**

```swift
// SMBServerBrowserTests.swift
import XCTest
@testable import DVDPlaybackCore

final class SMBServerBrowserTests: XCTestCase {
    func testCollectsDiscoveredServers() async throws {
        let mock = MockBrowserTransport()
        let browser = SMBServerBrowser(transport: mock)
        browser.startBrowsing()

        mock.simulateServerFound(name: "MyNAS", host: "mynas.local")
        mock.simulateServerFound(name: "MediaPC", host: "mediapc.local")

        let servers = browser.discoveredServers
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[0].name, "MyNAS")
        XCTAssertEqual(servers[1].name, "MediaPC")
    }

    func testRemovesLostServer() async throws {
        let mock = MockBrowserTransport()
        let browser = SMBServerBrowser(transport: mock)
        browser.startBrowsing()

        mock.simulateServerFound(name: "MyNAS", host: "mynas.local")
        mock.simulateServerLost(name: "MyNAS")

        XCTAssertTrue(browser.discoveredServers.isEmpty)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter SMBServerBrowserTests -v`
Expected: FAIL with missing types.

**Step 3: Write minimal implementation**

```swift
// SMBServerBrowser.swift
import Foundation
import Network

public struct SMBServer: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let host: String
}

public protocol BrowserTransport: AnyObject {
    var onServerFound: ((SMBServer) -> Void)? { get set }
    var onServerLost: ((String) -> Void)? { get set }
    func start()
    func stop()
}

@MainActor
public final class SMBServerBrowser: ObservableObject {
    @Published public private(set) var discoveredServers: [SMBServer] = []
    private let transport: BrowserTransport

    public init(transport: BrowserTransport) {
        self.transport = transport
        transport.onServerFound = { [weak self] server in
            self?.discoveredServers.append(server)
        }
        transport.onServerLost = { [weak self] name in
            self?.discoveredServers.removeAll { $0.name == name }
        }
    }

    public func startBrowsing() { transport.start() }
    public func stopBrowsing() { transport.stop() }
}

/// Production transport using NWBrowser + DNSServiceResolve
public final class NWBrowserTransport: BrowserTransport {
    private var browser: NWBrowser?
    public var onServerFound: ((SMBServer) -> Void)?
    public var onServerLost: ((String) -> Void)?

    public init() {}

    public func start() {
        let params = NWParameters()
        params.includePeerToPeer = false
        browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: params)
        browser?.browseResultsChangedHandler = { [weak self] _, changes in
            for change in changes {
                switch change {
                case .added(let result):
                    if case .service(let name, _, _, _) = result.endpoint {
                        self?.resolveAndNotify(name: name, result: result)
                    }
                case .removed(let result):
                    if case .service(let name, _, _, _) = result.endpoint {
                        self?.onServerLost?(name)
                    }
                default: break
                }
            }
        }
        browser?.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func resolveAndNotify(name: String, result: NWBrowser.Result) {
        // Use dns_sd.h DNSServiceResolve to get hostname
        if case .service(let svcName, let type, let domain, _) = result.endpoint {
            var sdRef: DNSServiceRef?
            let context = Unmanaged.passRetained(ResolveContext(name: svcName, callback: onServerFound))
            DNSServiceResolve(&sdRef, 0, 0, svcName, type, domain, resolveCallback, context.toOpaque())
            if let ref = sdRef {
                DNSServiceProcessResult(ref)
                DNSServiceRefDeallocate(ref)
            }
        }
    }
}

private class ResolveContext {
    let name: String
    let callback: ((SMBServer) -> Void)?
    init(name: String, callback: ((SMBServer) -> Void)?) {
        self.name = name
        self.callback = callback
    }
}

private func resolveCallback(
    _ sdRef: DNSServiceRef?, _ flags: DNSServiceFlags, _ interfaceIndex: UInt32,
    _ errorCode: DNSServiceErrorType, _ fullname: UnsafePointer<CChar>?,
    _ hosttarget: UnsafePointer<CChar>?, _ port: UInt16,
    _ txtLen: UInt16, _ txtRecord: UnsafePointer<UInt8>?, _ context: UnsafeMutableRawPointer?
) {
    guard errorCode == kDNSServiceErr_NoError, let hosttarget, let context else { return }
    let ctx = Unmanaged<ResolveContext>.fromOpaque(context).takeRetainedValue()
    let host = String(cString: hosttarget)
    let server = SMBServer(id: ctx.name, name: ctx.name, host: host)
    ctx.callback?(server)
}
```

```swift
// In test file, add mock:
final class MockBrowserTransport: BrowserTransport {
    var onServerFound: ((SMBServer) -> Void)?
    var onServerLost: ((String) -> Void)?
    func start() {}
    func stop() {}

    func simulateServerFound(name: String, host: String) {
        onServerFound?(SMBServer(id: name, name: name, host: host))
    }
    func simulateServerLost(name: String) {
        onServerLost?(name)
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter SMBServerBrowserTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add smb server discovery via nwbrowser"
```

---

### Task 4: SMB seekable data source with AMSMB2

**Files:**
- Modify: `Packages/DVDPlaybackCore/Package.swift` (add AMSMB2 dependency)
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/SeekableDataSource.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/SMB/SMBDataSource.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/SMBDataSourceTests.swift`

**Step 1: Write the failing test**

```swift
// SMBDataSourceTests.swift
import XCTest
@testable import DVDPlaybackCore

final class SMBDataSourceTests: XCTestCase {
    func testReadsDataAtOffset() async throws {
        let mock = MockSMBClient()
        mock.fileContents["movie.iso"] = Data(repeating: 0xAB, count: 4096)
        let source = SMBDataSource(client: mock, path: "movie.iso")

        let chunk = try await source.read(offset: 2048, length: 2048)
        XCTAssertEqual(chunk.count, 2048)
        XCTAssertEqual(chunk.first, 0xAB)
    }

    func testReportsFileSize() async throws {
        let mock = MockSMBClient()
        mock.fileContents["movie.iso"] = Data(count: 8_000_000)
        let source = SMBDataSource(client: mock, path: "movie.iso")

        let size = try await source.fileSize()
        XCTAssertEqual(size, 8_000_000)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter SMBDataSourceTests -v`
Expected: FAIL with missing types.

**Step 3: Write minimal implementation**

Update `Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DVDPlaybackCore",
    platforms: [.tvOS(.v18)],
    products: [
        .library(name: "DVDPlaybackCore", targets: ["DVDPlaybackCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/amosavian/AMSMB2", from: "3.0.0"),
    ],
    targets: [
        .target(name: "DVDPlaybackCore", dependencies: [
            .product(name: "AMSMB2", package: "AMSMB2"),
        ], path: "Sources/DVDPlaybackCore"),
        .testTarget(name: "DVDPlaybackCoreTests", dependencies: ["DVDPlaybackCore"]),
    ]
)
```

```swift
// SeekableDataSource.swift
import Foundation

public protocol SeekableDataSource: Sendable {
    func read(offset: Int64, length: Int) async throws -> Data
    func fileSize() async throws -> Int64
}
```

```swift
// SMBDataSource.swift
import Foundation
import AMSMB2

public protocol SMBClientProtocol: Sendable {
    func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data
    func attributesOfItem(atPath path: String) async throws -> [URLResourceKey: any Sendable]
}

extension SMB2Manager: @retroactive @unchecked Sendable {}
extension SMB2Manager: SMBClientProtocol {
    public func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data {
        try await contents(atPath: path, range: range, progress: nil)
    }
}

public final class SMBDataSource: SeekableDataSource {
    private let client: SMBClientProtocol
    private let path: String

    public init(client: SMBClientProtocol, path: String) {
        self.client = client
        self.path = path
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        let start = UInt64(offset)
        let end = start + UInt64(length)
        return try await client.contents(atPath: path, range: start..<end)
    }

    public func fileSize() async throws -> Int64 {
        let attrs = try await client.attributesOfItem(atPath: path)
        guard let size = (attrs[.fileSizeKey] as? NSNumber)?.int64Value else {
            throw DVDSourceError.invalidPath(path)
        }
        return size
    }
}
```

```swift
// In test file, add mock:
final class MockSMBClient: SMBClientProtocol, @unchecked Sendable {
    var fileContents: [String: Data] = [:]

    func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data {
        guard let data = fileContents[path] else { throw URLError(.fileDoesNotExist) }
        guard let range else { return data }
        let start = Int(range.lowerBound)
        let end = min(Int(range.upperBound), data.count)
        return data.subdata(in: start..<end)
    }

    func attributesOfItem(atPath path: String) async throws -> [URLResourceKey: any Sendable] {
        guard let data = fileContents[path] else { throw URLError(.fileDoesNotExist) }
        return [.fileSizeKey: NSNumber(value: data.count)]
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter SMBDataSourceTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add seekable smb datasource with amsmb2"
```

---

### Task 5: VIDEO_TS catalog from SMB directory listing

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/VideoTSCatalog.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/VideoTSCatalogTests.swift`

**Step 1: Write the failing test**

```swift
// VideoTSCatalogTests.swift
import XCTest
@testable import DVDPlaybackCore

final class VideoTSCatalogTests: XCTestCase {
    func testDiscoversIFOAndVOBFiles() throws {
        let entries: [VideoTSCatalog.FileEntry] = [
            .init(name: "VIDEO_TS.IFO", size: 12288),
            .init(name: "VIDEO_TS.VOB", size: 163840),
            .init(name: "VTS_01_0.IFO", size: 32768),
            .init(name: "VTS_01_1.VOB", size: 1_073_741_824),
            .init(name: ".DS_Store", size: 4096),
        ]
        let catalog = VideoTSCatalog(entries: entries)

        XCTAssertTrue(catalog.contains("VIDEO_TS.IFO"))
        XCTAssertTrue(catalog.contains("VTS_01_1.VOB"))
        XCTAssertFalse(catalog.contains(".DS_Store"))
        XCTAssertEqual(catalog.ifoFiles.count, 2)
        XCTAssertEqual(catalog.vobFiles.count, 2)
    }

    func testIsCaseInsensitive() throws {
        let entries: [VideoTSCatalog.FileEntry] = [
            .init(name: "video_ts.ifo", size: 12288),
        ]
        let catalog = VideoTSCatalog(entries: entries)
        XCTAssertTrue(catalog.contains("VIDEO_TS.IFO"))
    }

    func testParsesFromSMBDirectoryListing() async throws {
        let mock = MockSMBClient()
        mock.directoryListings["MOVIE/VIDEO_TS"] = [
            "VIDEO_TS.IFO": 12288,
            "VIDEO_TS.VOB": 163840,
            "VTS_01_0.IFO": 32768,
            "VTS_01_1.VOB": 1_073_741_824,
        ]
        let catalog = try await VideoTSCatalog.fromSMBDirectory(
            client: mock, path: "MOVIE/VIDEO_TS"
        )
        XCTAssertEqual(catalog.ifoFiles.count, 2)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter VideoTSCatalogTests -v`
Expected: FAIL with missing `VideoTSCatalog`.

**Step 3: Write minimal implementation**

```swift
// VideoTSCatalog.swift
import Foundation

public struct VideoTSCatalog: Sendable {
    public struct FileEntry: Sendable {
        public let name: String
        public let size: Int64
        public init(name: String, size: Int64) { self.name = name; self.size = size }
    }

    private let files: [String: FileEntry]  // uppercased name -> entry

    public var ifoFiles: [FileEntry] {
        files.values.filter { $0.name.uppercased().hasSuffix(".IFO") }
    }

    public var vobFiles: [FileEntry] {
        files.values.filter { $0.name.uppercased().hasSuffix(".VOB") }
    }

    public init(entries: [FileEntry]) {
        let dvdFiles = entries.filter {
            let upper = $0.name.uppercased()
            return upper.hasSuffix(".IFO") || upper.hasSuffix(".VOB") || upper.hasSuffix(".BUP")
        }
        self.files = Dictionary(uniqueKeysWithValues: dvdFiles.map { ($0.name.uppercased(), $0) })
    }

    public func contains(_ name: String) -> Bool {
        files[name.uppercased()] != nil
    }

    public static func fromSMBDirectory(
        client: SMBDirectoryListable, path: String
    ) async throws -> VideoTSCatalog {
        let items = try await client.contentsOfDirectory(atPath: path)
        let entries = items.compactMap { item -> FileEntry? in
            guard let name = item[.nameKey] as? String,
                  let size = (item[.fileSizeKey] as? NSNumber)?.int64Value else { return nil }
            return FileEntry(name: name, size: size)
        }
        return VideoTSCatalog(entries: entries)
    }
}

public protocol SMBDirectoryListable: Sendable {
    func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]]
}
```

```swift
// Add to mock in test file:
extension MockSMBClient: SMBDirectoryListable {
    var directoryListings: [String: [String: Int64]] {
        get { _directoryListings }
        set { _directoryListings = newValue }
    }

    func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]] {
        guard let listing = _directoryListings[path] else { return [] }
        return listing.map { name, size in
            [.nameKey: name, .fileSizeKey: NSNumber(value: size)]
        }
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter VideoTSCatalogTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add video_ts catalog from smb directory listing"
```

---

### Task 6: ISO data source (sector-level reads)

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/ISODataSource.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/ISODataSourceTests.swift`

**Step 1: Write the failing test**

```swift
// ISODataSourceTests.swift
import XCTest
@testable import DVDPlaybackCore

final class ISODataSourceTests: XCTestCase {
    func testReadsLogicalSectorFromISO() async throws {
        let backingData = Data(repeating: 0x00, count: 2048 * 17)
            + Data(repeating: 0xCD, count: 2048)  // sector 17
        let mock = MockSeekableDataSource(data: backingData)
        let iso = ISODataSource(reader: mock)

        let sector = try await iso.readSector(17)
        XCTAssertEqual(sector.count, 2048)
        XCTAssertEqual(sector.first, 0xCD)
    }

    func testReadsMultipleSectors() async throws {
        let backingData = Data(repeating: 0xAB, count: 2048 * 100)
        let mock = MockSeekableDataSource(data: backingData)
        let iso = ISODataSource(reader: mock)

        let data = try await iso.readSectors(offset: 10, count: 5)
        XCTAssertEqual(data.count, 2048 * 5)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter ISODataSourceTests -v`
Expected: FAIL with missing `ISODataSource`.

**Step 3: Write minimal implementation**

```swift
// ISODataSource.swift
import Foundation

public struct ISODataSource: Sendable {
    public static let sectorSize = 2048
    private let reader: SeekableDataSource

    public init(reader: SeekableDataSource) {
        self.reader = reader
    }

    public func readSector(_ lba: Int64) async throws -> Data {
        try await reader.read(offset: lba * Int64(Self.sectorSize), length: Self.sectorSize)
    }

    public func readSectors(offset lba: Int64, count: Int) async throws -> Data {
        try await reader.read(offset: lba * Int64(Self.sectorSize), length: count * Self.sectorSize)
    }
}
```

```swift
// Add to test helpers:
final class MockSeekableDataSource: SeekableDataSource, @unchecked Sendable {
    let data: Data

    init(data: Data) { self.data = data }

    func read(offset: Int64, length: Int) async throws -> Data {
        let start = Int(offset)
        let end = min(start + length, data.count)
        guard start < data.count else { return Data() }
        return data.subdata(in: start..<end)
    }

    func fileSize() async throws -> Int64 { Int64(data.count) }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter ISODataSourceTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add iso sector-level data source"
```

---

### Task 7: libdvdnav ObjC++ bridge and Swift navigator

**Depends on:** Task 2 (third-party libs must be built).

**Files:**
- Modify: `Packages/DVDPlaybackCore/Package.swift` (add CDVDNavBridge target)
- Create: `Packages/DVDPlaybackCore/Sources/CDVDNavBridge/include/CDVDNavBridge.h`
- Create: `Packages/DVDPlaybackCore/Sources/CDVDNavBridge/CDVDNavBridge.mm`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Nav/DVDNavigationEvent.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Nav/DVDNavigator.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDNavigatorTests.swift`

**Step 1: Write the failing test**

```swift
// DVDNavigatorTests.swift
import XCTest
@testable import DVDPlaybackCore

final class DVDNavigatorTests: XCTestCase {
    func testTranslatesBlockOKEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 0, length: 2048)
        XCTAssertEqual(event, .block)
    }

    func testTranslatesStopEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 8, length: 0)
        XCTAssertEqual(event, .stop)
    }

    func testTranslatesStillFrameEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 2, length: 4)
        if case .stillFrame = event {} else { XCTFail("Expected stillFrame") }
    }

    func testTranslatesHopChannel() {
        let event = DVDNavigationEvent.from(rawEvent: 12, length: 0)
        XCTAssertEqual(event, .hopChannel)
    }

    func testRemoteCommandMapping() {
        XCTAssertEqual(DVDRemoteCommand.up.dvdnavAction, "upper_button_select")
        XCTAssertEqual(DVDRemoteCommand.down.dvdnavAction, "lower_button_select")
        XCTAssertEqual(DVDRemoteCommand.left.dvdnavAction, "left_button_select")
        XCTAssertEqual(DVDRemoteCommand.right.dvdnavAction, "right_button_select")
        XCTAssertEqual(DVDRemoteCommand.select.dvdnavAction, "button_activate")
        XCTAssertEqual(DVDRemoteCommand.menu.dvdnavAction, "menu_call")
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDNavigatorTests -v`
Expected: FAIL with missing types.

**Step 3: Write minimal implementation**

Update `Package.swift` — add the CDVDNavBridge target:

```swift
// Add to targets array in Package.swift:
.target(
    name: "CDVDNavBridge",
    path: "Sources/CDVDNavBridge",
    publicHeadersPath: "include",
    cSettings: [
        .headerSearchPath("../../../ThirdParty/include"),
    ],
    linkerSettings: [
        .linkedLibrary("dvdnav"),
        .linkedLibrary("dvdread"),
        .unsafeFlags(["-L../../../ThirdParty/lib/appletvsimulator"]),
    ]
),
// Update DVDPlaybackCore target dependencies:
.target(name: "DVDPlaybackCore", dependencies: [
    "CDVDNavBridge",
    .product(name: "AMSMB2", package: "AMSMB2"),
], path: "Sources/DVDPlaybackCore"),
```

```objc
// CDVDNavBridge.h
#pragma once
#include <stdint.h>

typedef struct CDVDNavHandle CDVDNavHandle;

/// Callback for reading bytes from the DVD source.
typedef struct {
    void *context;
    int (*seek)(void *context, uint64_t offset);
    int (*read)(void *context, void *buffer, int count);
} CDVDNavStreamCallbacks;

CDVDNavHandle *cdvdnav_open(CDVDNavStreamCallbacks callbacks);
void cdvdnav_close(CDVDNavHandle *handle);

/// Returns raw event type in *outEvent, block data in buf (2048 bytes), length in *outLen.
int cdvdnav_get_next_block(CDVDNavHandle *handle, uint8_t *buf,
                           int32_t *outEvent, int32_t *outLen);

/// Navigation commands
int cdvdnav_upper_button(CDVDNavHandle *handle);
int cdvdnav_lower_button(CDVDNavHandle *handle);
int cdvdnav_left_button(CDVDNavHandle *handle);
int cdvdnav_right_button(CDVDNavHandle *handle);
int cdvdnav_activate_button(CDVDNavHandle *handle);
int cdvdnav_call_menu(CDVDNavHandle *handle);
int cdvdnav_still_skip(CDVDNavHandle *handle);
int cdvdnav_wait_skip(CDVDNavHandle *handle);

/// Stream info
int cdvdnav_get_angle_info(CDVDNavHandle *handle, int32_t *current, int32_t *count);
int cdvdnav_set_angle(CDVDNavHandle *handle, int32_t angle);
int8_t cdvdnav_get_active_audio(CDVDNavHandle *handle);
int8_t cdvdnav_get_active_spu(CDVDNavHandle *handle);
int cdvdnav_is_domain_menu(CDVDNavHandle *handle);
```

```objc
// CDVDNavBridge.mm
#import "CDVDNavBridge.h"
#import <dvdnav/dvdnav.h>

struct CDVDNavHandle {
    dvdnav_t *nav;
};

static int stream_seek(void *p_stream, uint64_t i_pos) {
    CDVDNavStreamCallbacks *cb = (CDVDNavStreamCallbacks *)p_stream;
    return cb->seek(cb->context, i_pos);
}

static int stream_read(void *p_stream, void *buffer, int i_read) {
    CDVDNavStreamCallbacks *cb = (CDVDNavStreamCallbacks *)p_stream;
    return cb->read(cb->context, buffer, i_read);
}

CDVDNavHandle *cdvdnav_open(CDVDNavStreamCallbacks callbacks) {
    CDVDNavHandle *handle = (CDVDNavHandle *)calloc(1, sizeof(CDVDNavHandle));

    // Store callbacks on heap so they outlive this call
    CDVDNavStreamCallbacks *heapCB = (CDVDNavStreamCallbacks *)malloc(sizeof(CDVDNavStreamCallbacks));
    *heapCB = callbacks;

    dvdnav_stream_cb stream_cb = {
        .pf_seek = stream_seek,
        .pf_read = stream_read,
        .pf_readv = NULL,
    };

    if (dvdnav_open_stream(&handle->nav, heapCB, &stream_cb) != DVDNAV_STATUS_OK) {
        free(heapCB);
        free(handle);
        return NULL;
    }

    dvdnav_set_readahead_flag(handle->nav, 1);
    dvdnav_set_PGC_positioning_flag(handle->nav, 1);
    dvdnav_set_region_mask(handle->nav, 0x00);
    dvdnav_menu_language_select(handle->nav, (char *)"en");
    dvdnav_audio_language_select(handle->nav, (char *)"en");
    dvdnav_spu_language_select(handle->nav, (char *)"en");

    return handle;
}

void cdvdnav_close(CDVDNavHandle *handle) {
    if (!handle) return;
    dvdnav_close(handle->nav);
    free(handle);
}

int cdvdnav_get_next_block(CDVDNavHandle *handle, uint8_t *buf,
                           int32_t *outEvent, int32_t *outLen) {
    return dvdnav_get_next_block(handle->nav, buf, outEvent, outLen) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_upper_button(CDVDNavHandle *handle) {
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_upper_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_lower_button(CDVDNavHandle *handle) {
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_lower_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_left_button(CDVDNavHandle *handle) {
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_left_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_right_button(CDVDNavHandle *handle) {
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_right_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_activate_button(CDVDNavHandle *handle) {
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_button_activate(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_call_menu(CDVDNavHandle *handle) {
    return dvdnav_menu_call(handle->nav, DVD_MENU_Root) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_still_skip(CDVDNavHandle *handle) {
    return dvdnav_still_skip(handle->nav) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_wait_skip(CDVDNavHandle *handle) {
    return dvdnav_wait_skip(handle->nav) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_get_angle_info(CDVDNavHandle *handle, int32_t *current, int32_t *count) {
    return dvdnav_get_angle_info(handle->nav, current, count) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_set_angle(CDVDNavHandle *handle, int32_t angle) {
    return dvdnav_angle_change(handle->nav, angle) == DVDNAV_STATUS_OK ? 0 : -1;
}

int8_t cdvdnav_get_active_audio(CDVDNavHandle *handle) {
    return dvdnav_get_active_audio_stream(handle->nav);
}

int8_t cdvdnav_get_active_spu(CDVDNavHandle *handle) {
    return dvdnav_get_active_spu_stream(handle->nav);
}

int cdvdnav_is_domain_menu(CDVDNavHandle *handle) {
    return dvdnav_is_domain_vmgm(handle->nav) || dvdnav_is_domain_vtsm(handle->nav);
}
```

```swift
// DVDNavigationEvent.swift
import Foundation

// Raw event constants matching libdvdnav's dvdnav_events.h
public enum DVDNavRawEvent: Int32 {
    case blockOK = 0, nop = 1, stillFrame = 2
    case spuStreamChange = 3, audioStreamChange = 4
    case vtsChange = 5, cellChange = 6, navPacket = 7
    case stop = 8, highlight = 9, spuClutChange = 10
    case hopChannel = 12, wait = 13
}

public enum DVDNavigationEvent: Equatable {
    case block
    case nop
    case stillFrame(seconds: Int)  // 0xFF = infinite
    case spuStreamChange
    case audioStreamChange
    case vtsChange
    case cellChange
    case navPacket
    case stop
    case highlight
    case spuClutChange
    case hopChannel
    case wait

    public static func from(rawEvent: Int32, length: Int32) -> DVDNavigationEvent {
        switch DVDNavRawEvent(rawValue: rawEvent) {
        case .blockOK: return .block
        case .nop: return .nop
        case .stillFrame: return .stillFrame(seconds: Int(length))
        case .spuStreamChange: return .spuStreamChange
        case .audioStreamChange: return .audioStreamChange
        case .vtsChange: return .vtsChange
        case .cellChange: return .cellChange
        case .navPacket: return .navPacket
        case .stop: return .stop
        case .highlight: return .highlight
        case .spuClutChange: return .spuClutChange
        case .hopChannel: return .hopChannel
        case .wait: return .wait
        case .none: return .nop
        }
    }
}

public enum DVDRemoteCommand {
    case up, down, left, right, select, menu

    public var dvdnavAction: String {
        switch self {
        case .up: return "upper_button_select"
        case .down: return "lower_button_select"
        case .left: return "left_button_select"
        case .right: return "right_button_select"
        case .select: return "button_activate"
        case .menu: return "menu_call"
        }
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDNavigatorTests -v`
Expected: PASS. Note: the event mapping tests are pure Swift and don't need the C library.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add libdvdnav bridge and navigation event mapping"
```

---

### Task 8: FFmpeg decode pipeline (MPEG-2 video, AC3 audio, DVD SPU)

**Depends on:** Task 2 (third-party libs must be built).

**Files:**
- Modify: `Packages/DVDPlaybackCore/Package.swift` (add CFFmpegBridge target)
- Create: `Packages/DVDPlaybackCore/Sources/CFFmpegBridge/include/CFFmpegBridge.h`
- Create: `Packages/DVDPlaybackCore/Sources/CFFmpegBridge/CFFmpegBridge.m`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Decode/DecodedFrames.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Decode/DVDDecoder.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDDecoderTests.swift`

**Step 1: Write the failing test**

```swift
// DVDDecoderTests.swift
import XCTest
@testable import DVDPlaybackCore

final class DVDDecoderTests: XCTestCase {
    func testVideoFramePropertiesArePopulated() {
        let frame = VideoFrame(width: 720, height: 480, data: Data(count: 720 * 480 * 3 / 2),
                               pts: 90000, isNV12: true)
        XCTAssertEqual(frame.width, 720)
        XCTAssertEqual(frame.height, 480)
        XCTAssertTrue(frame.isNV12)
    }

    func testAudioFramePropertiesArePopulated() {
        let frame = AudioFrame(samples: Data(count: 4096), sampleRate: 48000,
                               channels: 2, pts: 90000)
        XCTAssertEqual(frame.sampleRate, 48000)
        XCTAssertEqual(frame.channels, 2)
    }

    func testDecoderProtocolExists() {
        // Verify the protocol can be mocked
        let mock = MockDecoder()
        XCTAssertNotNil(mock)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDDecoderTests -v`
Expected: FAIL with missing types.

**Step 3: Write minimal implementation**

Add CFFmpegBridge to `Package.swift`:

```swift
.target(
    name: "CFFmpegBridge",
    path: "Sources/CFFmpegBridge",
    publicHeadersPath: "include",
    cSettings: [
        .headerSearchPath("../../../ThirdParty/include"),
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
// Update DVDPlaybackCore dependencies:
.target(name: "DVDPlaybackCore", dependencies: [
    "CDVDNavBridge", "CFFmpegBridge",
    .product(name: "AMSMB2", package: "AMSMB2"),
], path: "Sources/DVDPlaybackCore"),
```

```objc
// CFFmpegBridge.h
#pragma once
#include <stdint.h>

typedef struct CFFDecoder CFFDecoder;
typedef struct CFFVideoFrame {
    int width, height;
    uint8_t *nv12Data;     // Y plane followed by interleaved UV plane
    int nv12DataSize;
    int64_t pts;
} CFFVideoFrame;

typedef struct CFFAudioFrame {
    float *samples;        // interleaved float32
    int sampleCount;
    int sampleRate;
    int channels;
    int64_t pts;
} CFFAudioFrame;

CFFDecoder *cffdecoder_create(void);
void cffdecoder_destroy(CFFDecoder *dec);
int cffdecoder_send_video_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts);
int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame);
int cffdecoder_send_audio_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts);
int cffdecoder_recv_audio_frame(CFFDecoder *dec, CFFAudioFrame *outFrame);
void cffdecoder_flush(CFFDecoder *dec);
void cffdecoder_free_video_frame(CFFVideoFrame *frame);
void cffdecoder_free_audio_frame(CFFAudioFrame *frame);
```

```swift
// DecodedFrames.swift
import Foundation

public struct VideoFrame: Sendable {
    public let width: Int
    public let height: Int
    public let data: Data      // NV12: Y plane + interleaved UV plane
    public let pts: Int64      // 90kHz PTS
    public let isNV12: Bool

    public init(width: Int, height: Int, data: Data, pts: Int64, isNV12: Bool) {
        self.width = width; self.height = height
        self.data = data; self.pts = pts; self.isNV12 = isNV12
    }
}

public struct AudioFrame: Sendable {
    public let samples: Data   // float32 interleaved
    public let sampleRate: Int
    public let channels: Int
    public let pts: Int64

    public init(samples: Data, sampleRate: Int, channels: Int, pts: Int64) {
        self.samples = samples; self.sampleRate = sampleRate
        self.channels = channels; self.pts = pts
    }
}

public protocol DVDDecoderProtocol: Sendable {
    func decodeVideoPacket(_ data: Data, pts: Int64) throws -> VideoFrame?
    func decodeAudioPacket(_ data: Data, pts: Int64) throws -> AudioFrame?
    func flush()
}
```

```swift
// DVDDecoder.swift
import Foundation
import CFFmpegBridge

public final class DVDDecoder: DVDDecoderProtocol, @unchecked Sendable {
    private let handle: OpaquePointer

    public init() {
        handle = cffdecoder_create()
    }

    deinit { cffdecoder_destroy(handle) }

    public func decodeVideoPacket(_ data: Data, pts: Int64) throws -> VideoFrame? {
        let result = data.withUnsafeBytes { buf in
            cffdecoder_send_video_packet(handle, buf.baseAddress?.assumingMemoryBound(to: UInt8.self), Int32(data.count), pts)
        }
        guard result >= 0 else { return nil }

        var raw = CFFVideoFrame()
        guard cffdecoder_recv_video_frame(handle, &raw) >= 0 else { return nil }
        defer { cffdecoder_free_video_frame(&raw) }

        let frameData = Data(bytes: raw.nv12Data, count: Int(raw.nv12DataSize))
        return VideoFrame(width: Int(raw.width), height: Int(raw.height),
                         data: frameData, pts: raw.pts, isNV12: true)
    }

    public func decodeAudioPacket(_ data: Data, pts: Int64) throws -> AudioFrame? {
        let result = data.withUnsafeBytes { buf in
            cffdecoder_send_audio_packet(handle, buf.baseAddress?.assumingMemoryBound(to: UInt8.self), Int32(data.count), pts)
        }
        guard result >= 0 else { return nil }

        var raw = CFFAudioFrame()
        guard cffdecoder_recv_audio_frame(handle, &raw) >= 0 else { return nil }
        defer { cffdecoder_free_audio_frame(&raw) }

        let byteCount = Int(raw.sampleCount) * Int(raw.channels) * MemoryLayout<Float>.size
        let samples = Data(bytes: raw.samples, count: byteCount)
        return AudioFrame(samples: samples, sampleRate: Int(raw.sampleRate),
                         channels: Int(raw.channels), pts: raw.pts)
    }

    public func flush() { cffdecoder_flush(handle) }
}
```

```swift
// Test mock:
final class MockDecoder: DVDDecoderProtocol, @unchecked Sendable {
    func decodeVideoPacket(_ data: Data, pts: Int64) throws -> VideoFrame? { nil }
    func decodeAudioPacket(_ data: Data, pts: Int64) throws -> AudioFrame? { nil }
    func flush() {}
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDDecoderTests -v`
Expected: PASS (data structure tests pass; CFFmpegBridge.m implementation is deferred to integration).

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add ffmpeg decoder bridge and frame types"
```

---

### Task 9: Metal video renderer (YCbCr to RGB)

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Render/DVDVideoRenderer.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Render/DVDShaders.metal`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDVideoRendererTests.swift`

**Step 1: Write the failing test**

```swift
// DVDVideoRendererTests.swift
import XCTest
@testable import DVDPlaybackCore

final class DVDVideoRendererTests: XCTestCase {
    func testCreatesPixelBufferFromNV12Frame() throws {
        // 4x2 NV12: Y plane (4x2=8 bytes) + UV plane (4x1=4 bytes)
        let yPlane = Data(repeating: 0x80, count: 8)
        let uvPlane = Data(repeating: 0x80, count: 4)
        let frame = VideoFrame(width: 4, height: 2, data: yPlane + uvPlane,
                               pts: 0, isNV12: true)

        let pixelBuffer = try DVDVideoRenderer.createPixelBuffer(from: frame)
        XCTAssertEqual(CVPixelBufferGetWidth(pixelBuffer), 4)
        XCTAssertEqual(CVPixelBufferGetHeight(pixelBuffer), 2)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixelBuffer),
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDVideoRendererTests -v`
Expected: FAIL with missing `DVDVideoRenderer`.

**Step 3: Write minimal implementation**

```swift
// DVDVideoRenderer.swift
import Foundation
import CoreVideo
import MetalKit

public final class DVDVideoRenderer {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    public let metalView: MTKView

    public init(device: MTLDevice? = nil) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else {
            throw RendererError.noMetalDevice
        }
        self.device = device
        self.commandQueue = device.makeCommandQueue()!

        let library = try device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexPassthrough")
        descriptor.fragmentFunction = library.makeFunction(name: "fragmentYCbCrToRGB")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)

        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)

        metalView = MTKView(frame: .zero, device: device)
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = false
        metalView.colorPixelFormat = .bgra8Unorm
    }

    public static func createPixelBuffer(from frame: VideoFrame) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            frame.width, frame.height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw RendererError.pixelBufferCreationFailed
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        let ySize = frame.width * frame.height
        let uvSize = frame.width * (frame.height / 2)

        if let yDest = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            frame.data.copyBytes(to: yDest.assumingMemoryBound(to: UInt8.self), from: 0..<ySize)
        }
        if let uvDest = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            frame.data.copyBytes(to: uvDest.assumingMemoryBound(to: UInt8.self), from: ySize..<(ySize + uvSize))
        }

        return buffer
    }

    public func render(frame: VideoFrame) throws {
        let pixelBuffer = try Self.createPixelBuffer(from: frame)
        guard let cache = textureCache else { return }

        var yTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .r8Unorm, frame.width, frame.height, 0, &yTex)

        var uvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .rg8Unorm, frame.width / 2, frame.height / 2, 1, &uvTex)

        guard let yTexture = yTex.flatMap(CVMetalTextureGetTexture),
              let uvTexture = uvTex.flatMap(CVMetalTextureGetTexture),
              let drawable = metalView.currentDrawable,
              let rpd = metalView.currentRenderPassDescriptor else { return }

        let cmdBuf = commandQueue.makeCommandBuffer()!
        let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd)!
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(uvTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

public enum RendererError: Error {
    case noMetalDevice
    case pixelBufferCreationFailed
}
```

```metal
// DVDShaders.metal
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex VertexOut vertexPassthrough(uint vid [[vertex_id]]) {
    float4 positions[] = {
        float4(-1, -1, 0, 1), float4( 1, -1, 0, 1),
        float4(-1,  1, 0, 1), float4( 1,  1, 0, 1)
    };
    float2 texCoords[] = {
        float2(0, 1), float2(1, 1),
        float2(0, 0), float2(1, 0)
    };
    VertexOut out;
    out.position = positions[vid];
    out.texCoord = texCoords[vid];
    return out;
}

fragment float4 fragmentYCbCrToRGB(
    VertexOut in [[stage_in]],
    texture2d<float, access::sample> textureY   [[texture(0)]],
    texture2d<float, access::sample> textureCbCr [[texture(1)]]
) {
    constexpr sampler s(filter::linear);
    float y = textureY.sample(s, in.texCoord).r;
    float2 cbcr = textureCbCr.sample(s, in.texCoord).rg;

    // BT.601 video-range matrix
    float4x4 ycbcrToRGB = float4x4(
        float4(+1.1644, +1.1644, +1.1644, +0.0),
        float4(+0.0000, -0.3918, +2.0172, +0.0),
        float4(+1.5960, -0.8130, +0.0000, +0.0),
        float4(-0.8708, +0.5296, -1.0811, +1.0)
    );
    return ycbcrToRGB * float4(y, cbcr.x, cbcr.y, 1.0);
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDVideoRendererTests -v`
Expected: PASS (pixel buffer creation test works without GPU).

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add metal video renderer with bt601 ycbcr shader"
```

---

### Task 10: AVAudioEngine audio output

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Audio/DVDAudioOutput.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDAudioOutputTests.swift`

**Step 1: Write the failing test**

```swift
// DVDAudioOutputTests.swift
import XCTest
@testable import DVDPlaybackCore

final class DVDAudioOutputTests: XCTestCase {
    func testAcceptsAudioFrame() throws {
        let output = MockAudioOutput()
        let frame = AudioFrame(samples: Data(count: 4096), sampleRate: 48000,
                               channels: 2, pts: 90000)
        output.enqueue(frame)
        XCTAssertEqual(output.queuedFrameCount, 1)
    }

    func testDropsFramesWhenQueueFull() throws {
        let output = MockAudioOutput(maxQueueSize: 2)
        for i in 0..<5 {
            output.enqueue(AudioFrame(samples: Data(count: 1024), sampleRate: 48000,
                                      channels: 2, pts: Int64(i * 90000)))
        }
        XCTAssertEqual(output.queuedFrameCount, 2)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDAudioOutputTests -v`
Expected: FAIL with missing types.

**Step 3: Write minimal implementation**

```swift
// DVDAudioOutput.swift
import Foundation
import AVFoundation

public protocol AudioOutputProtocol {
    func enqueue(_ frame: AudioFrame)
    var queuedFrameCount: Int { get }
    func start() throws
    func stop()
}

public final class DVDAudioOutput: AudioOutputProtocol {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var queue: [AudioFrame] = []
    private let maxQueueSize: Int
    private let lock = NSLock()

    public var queuedFrameCount: Int {
        lock.lock(); defer { lock.unlock() }
        return queue.count
    }

    public init(maxQueueSize: Int = 30) {
        self.maxQueueSize = maxQueueSize
        engine.attach(playerNode)
    }

    public func enqueue(_ frame: AudioFrame) {
        lock.lock(); defer { lock.unlock() }
        if queue.count >= maxQueueSize { queue.removeFirst() }
        queue.append(frame)
    }

    public func start() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        try engine.start()
        playerNode.play()
        scheduleBuffers()
    }

    public func stop() {
        playerNode.stop()
        engine.stop()
    }

    private func scheduleBuffers() {
        // Drain queue into AVAudioPCMBuffers on a background task
        Task { [weak self] in
            while let self, self.engine.isRunning {
                guard let frame = self.dequeue() else {
                    try? await Task.sleep(for: .milliseconds(5))
                    continue
                }
                let format = AVAudioFormat(standardFormatWithSampleRate: Double(frame.sampleRate),
                                           channels: AVAudioChannelCount(frame.channels))!
                let sampleCount = frame.samples.count / (frame.channels * MemoryLayout<Float>.size)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                                     frameCapacity: AVAudioFrameCount(sampleCount)) else { continue }
                buffer.frameLength = AVAudioFrameCount(sampleCount)
                frame.samples.withUnsafeBytes { src in
                    memcpy(buffer.floatChannelData![0], src.baseAddress!, frame.samples.count)
                }
                self.playerNode.scheduleBuffer(buffer)
            }
        }
    }

    private func dequeue() -> AudioFrame? {
        lock.lock(); defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }
}

// Test mock
final class MockAudioOutput: AudioOutputProtocol {
    private var queue: [AudioFrame] = []
    private let maxQueueSize: Int
    var queuedFrameCount: Int { queue.count }

    init(maxQueueSize: Int = 30) { self.maxQueueSize = maxQueueSize }

    func enqueue(_ frame: AudioFrame) {
        if queue.count >= maxQueueSize { queue.removeFirst() }
        queue.append(frame)
    }
    func start() throws {}
    func stop() {}
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDAudioOutputTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add avaudioengine audio output with bounded queue"
```

---

### Task 11: Playback session tying navigator, decoder, and renderer

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Playback/PlaybackSession.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/PlaybackSessionTests.swift`

**Step 1: Write the failing test**

```swift
// PlaybackSessionTests.swift
import XCTest
@testable import DVDPlaybackCore

final class PlaybackSessionTests: XCTestCase {
    func testSelectCommandCallsActivateButton() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockDecoder(),
                                       audioOutput: MockAudioOutput())
        try await session.handleRemoteCommand(.select)
        XCTAssertEqual(nav.lastCommand, .select)
    }

    func testMenuCommandCallsMenuCall() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockDecoder(),
                                       audioOutput: MockAudioOutput())
        try await session.handleRemoteCommand(.menu)
        XCTAssertEqual(nav.lastCommand, .menu)
    }

    func testAngleSwitchDelegates() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockDecoder(),
                                       audioOutput: MockAudioOutput())
        try await session.switchAngle(to: 2)
        XCTAssertEqual(nav.lastAngle, 2)
    }
}

final class MockNavigator: @unchecked Sendable {
    var lastCommand: DVDRemoteCommand?
    var lastAngle: Int?

    func send(_ command: DVDRemoteCommand) { lastCommand = command }
    func setAngle(_ angle: Int) { lastAngle = angle }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter PlaybackSessionTests -v`
Expected: FAIL with missing `PlaybackSession`.

**Step 3: Write minimal implementation**

```swift
// PlaybackSession.swift
import Foundation

public final class PlaybackSession {
    private let navigator: any DVDNavigatorProtocol
    private let decoder: any DVDDecoderProtocol
    private let audioOutput: any AudioOutputProtocol

    public init(navigator: any DVDNavigatorProtocol, decoder: any DVDDecoderProtocol,
                audioOutput: any AudioOutputProtocol) {
        self.navigator = navigator
        self.decoder = decoder
        self.audioOutput = audioOutput
    }

    public func handleRemoteCommand(_ command: DVDRemoteCommand) async throws {
        try await navigator.send(command)
    }

    public func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }
}

public protocol DVDNavigatorProtocol: Sendable {
    func send(_ command: DVDRemoteCommand) async throws
    func setAngle(_ angle: Int) async throws
}
```

```swift
// Update MockNavigator in test to conform:
extension MockNavigator: DVDNavigatorProtocol {
    func send(_ command: DVDRemoteCommand) async throws { lastCommand = command }
    func setAngle(_ angle: Int) async throws { lastAngle = angle }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter PlaybackSessionTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add playback session with remote command dispatch"
```

---

### Task 12: tvOS app shell, source picker, and player UI

**Files:**
- Create: `project.yml`
- Create: `Apps/AppleTVDVDPlayer/Sources/AppDelegate.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/SceneDelegate.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/UI/SourcePickerViewController.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/UI/PlayerViewController.swift`
- Create: `Apps/AppleTVDVDPlayer/Resources/Info.plist`

**Step 1: Write the failing test**

```swift
// Apps/AppleTVDVDPlayerTests/AppCoordinatorTests.swift
import XCTest
@testable import AppleTVDVDPlayer
import DVDPlaybackCore

final class AppCoordinatorTests: XCTestCase {
    func testSelectingSourcePresentsPlayer() {
        let coordinator = AppCoordinator.forTesting()
        let source = try! DVDSource(url: URL(string: "smb://nas.local/Movies/disc.iso")!)
        coordinator.didSelectSource(source)
        XCTAssertTrue(coordinator.didPresentPlayer)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `xcodegen generate && xcodebuild -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayerTests -destination 'platform=tvOS Simulator,name=Apple TV' test`
Expected: FAIL with missing files.

**Step 3: Write minimal implementation**

```yaml
# project.yml
name: AppleTVDVDPlayer
options:
  bundleIdPrefix: com.example.dvdplayer
  deploymentTarget:
    tvOS: "18.0"
packages:
  DVDPlaybackCore:
    path: Packages/DVDPlaybackCore
targets:
  AppleTVDVDPlayer:
    type: application
    platform: tvOS
    sources:
      - Apps/AppleTVDVDPlayer/Sources
    resources:
      - Apps/AppleTVDVDPlayer/Resources
    dependencies:
      - package: DVDPlaybackCore
    info:
      path: Apps/AppleTVDVDPlayer/Resources/Info.plist
    settings:
      base:
        INFOPLIST_FILE: Apps/AppleTVDVDPlayer/Resources/Info.plist
  AppleTVDVDPlayerTests:
    type: bundle.unit-test
    platform: tvOS
    sources:
      - Apps/AppleTVDVDPlayerTests
    dependencies:
      - target: AppleTVDVDPlayer
```

```xml
<!-- Info.plist -->
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSBonjourServices</key>
    <array>
        <string>_smb._tcp</string>
    </array>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Discovers DVD sources on your local network.</string>
</dict>
</plist>
```

```swift
// AppDelegate.swift
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
    }
}
```

```swift
// SceneDelegate.swift
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    var coordinator: AppCoordinator?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let nav = UINavigationController()
        coordinator = AppCoordinator(navigationController: nav)
        coordinator?.start()
        window.rootViewController = nav
        window.makeKeyAndVisible()
        self.window = window
    }
}
```

```swift
// SourcePickerViewController.swift
import UIKit
import DVDPlaybackCore

final class SourcePickerViewController: UIViewController {
    private let browser = SMBServerBrowser(transport: NWBrowserTransport())
    var onSourceSelected: ((DVDSource) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Select DVD Source"
        browser.startBrowsing()
    }
}
```

```swift
// PlayerViewController.swift
import UIKit
import DVDPlaybackCore

final class PlayerViewController: UIViewController {
    private let source: DVDSource

    init(source: DVDSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            switch press.type {
            case .upArrow:    handleCommand(.up)
            case .downArrow:  handleCommand(.down)
            case .leftArrow:  handleCommand(.left)
            case .rightArrow: handleCommand(.right)
            case .select:     handleCommand(.select)
            case .menu:       handleCommand(.menu)
            default: super.pressesBegan(presses, with: event)
            }
        }
    }

    private func handleCommand(_ cmd: DVDRemoteCommand) {
        // Dispatched to PlaybackSession in later integration
    }
}
```

```swift
// AppCoordinator (in Sources/AppCoordinator.swift)
import UIKit
import DVDPlaybackCore

final class AppCoordinator {
    private let navigationController: UINavigationController
    private(set) var didPresentPlayer = false

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
    }

    static func forTesting() -> AppCoordinator {
        AppCoordinator(navigationController: UINavigationController())
    }

    func start() {
        let picker = SourcePickerViewController()
        picker.onSourceSelected = { [weak self] source in self?.didSelectSource(source) }
        navigationController.viewControllers = [picker]
    }

    func didSelectSource(_ source: DVDSource) {
        let player = PlayerViewController(source: source)
        navigationController.pushViewController(player, animated: true)
        didPresentPlayer = true
    }
}
```

**Step 4: Run test to verify it passes**

Run: `xcodegen generate && xcodebuild -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayerTests -destination 'platform=tvOS Simulator,name=Apple TV' test`
Expected: PASS.

**Step 5: Commit**

```bash
git add project.yml Apps
git commit -m "feat: add tvos app shell with smb source picker and player"
```

---

### Task 13: E2E test fixtures and disc behavior coverage

**Files:**
- Create: `scripts/bootstrap-fixtures.sh`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/Helpers/DiscHarness.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/E2EDiscBehaviorTests.swift`

**Step 1: Write the failing test**

```swift
// E2EDiscBehaviorTests.swift
import XCTest
@testable import DVDPlaybackCore

final class E2EDiscBehaviorTests: XCTestCase {
    func testOpenISOAndReachMenuDomain() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_menu")
        try await harness.pumpUntilDomain(.menu, maxBlocks: 500)
        XCTAssertTrue(await harness.isInMenu())
    }

    func testNavigateMenuAndStartTitle() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_menu")
        try await harness.pumpUntilDomain(.menu, maxBlocks: 500)
        try await harness.sendCommand(.select)
        try await harness.pumpUntilDomain(.title, maxBlocks: 100)
        XCTAssertTrue(await harness.isInTitle())
    }

    func testAngleSwitchDuringPlayback() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_angles")
        try await harness.pumpUntilDomain(.title, maxBlocks: 500)
        try await harness.switchAngle(to: 2)
        let info = try await harness.angleInfo()
        XCTAssertEqual(info.current, 2)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter E2EDiscBehaviorTests -v`
Expected: FAIL with missing `DiscHarness`.

**Step 3: Write minimal implementation**

```bash
#!/usr/bin/env bash
# scripts/bootstrap-fixtures.sh
# Downloads or generates test DVD ISO fixtures for E2E tests.
# Requires dvdauthor and mkisofs/genisoimage.
set -euo pipefail
FIXTURE_DIR="Packages/DVDPlaybackCore/Tests/Fixtures"
mkdir -p "$FIXTURE_DIR"

# Generate a minimal DVD ISO with a menu using dvdauthor
# (Requires: ffmpeg, dvdauthor, mkisofs installed via Homebrew)
if [ ! -f "$FIXTURE_DIR/sample_menu.iso" ]; then
    TMPDIR=$(mktemp -d)
    # Create 5 seconds of NTSC color bars
    ffmpeg -y -f lavfi -i "smptebars=duration=5:size=720x480:rate=29.97" \
           -target ntsc-dvd "$TMPDIR/title.mpg"
    # Create dvdauthor XML
    cat > "$TMPDIR/dvd.xml" <<'XML'
<dvdauthor dest="$TMPDIR/dvd">
  <vmgm><menus><pgc><vob file="title.mpg"/><button>jump title 1;</button></pgc></menus></vmgm>
  <titleset><titles><pgc><vob file="title.mpg"/></pgc></titles></titleset>
</dvdauthor>
XML
    dvdauthor -o "$TMPDIR/dvd" -x "$TMPDIR/dvd.xml"
    mkisofs -dvd-video -o "$FIXTURE_DIR/sample_menu.iso" "$TMPDIR/dvd"
    rm -rf "$TMPDIR"
    echo "Created sample_menu.iso"
fi

echo "Fixtures ready in $FIXTURE_DIR"
```

```swift
// DiscHarness.swift
import Foundation
@testable import DVDPlaybackCore

final class DiscHarness {
    enum Domain { case menu, title, unknown }

    private let navigator: DVDNavigatorProtocol
    private var currentDomain: Domain = .unknown

    static func open(fixtureName: String) async throws -> DiscHarness {
        let fixtureURL = Bundle.module.url(forResource: fixtureName, withExtension: "iso",
                                            subdirectory: "Fixtures")
        guard let url = fixtureURL else {
            throw NSError(domain: "DiscHarness", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Fixture \(fixtureName).iso not found"])
        }
        // Open via local file SeekableDataSource (for testing, not SMB)
        let data = try Data(contentsOf: url)
        let source = MockSeekableDataSource(data: data)
        let navigator = try await LiveDVDNavigator(dataSource: source)
        return DiscHarness(navigator: navigator)
    }

    init(navigator: DVDNavigatorProtocol) {
        self.navigator = navigator
    }

    func pumpUntilDomain(_ target: Domain, maxBlocks: Int) async throws {
        // Pump the navigator event loop until we reach the desired domain
        for _ in 0..<maxBlocks {
            let event = try await navigator.nextEvent()
            if case .vtsChange = event { updateDomain() }
            if case .stop = event { break }
            if domainMatches(target) { return }
        }
    }

    func sendCommand(_ cmd: DVDRemoteCommand) async throws {
        try await navigator.send(cmd)
    }

    func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }

    func angleInfo() async throws -> (current: Int, total: Int) {
        try await navigator.getAngleInfo()
    }

    func isInMenu() async -> Bool { currentDomain == .menu }
    func isInTitle() async -> Bool { currentDomain == .title }

    private func updateDomain() {
        // Query navigator for current domain
    }
    private func domainMatches(_ target: Domain) -> Bool { currentDomain == target }
}
```

**Step 4: Run test to verify it passes**

Run: `bash scripts/bootstrap-fixtures.sh && swift test --package-path Packages/DVDPlaybackCore --filter E2EDiscBehaviorTests -v`
Expected: PASS (requires dvdauthor and mkisofs to generate fixture ISOs).

**Step 5: Commit**

```bash
git add scripts/bootstrap-fixtures.sh Packages/DVDPlaybackCore/Tests
git commit -m "test: add e2e disc behavior fixtures and harness"
```

---

### Task 14: CI verification pipeline and documentation

**Files:**
- Create: `scripts/ci-verify.sh`
- Modify: `project.yml` (if needed)

**Step 1: Write the failing verification script**

```bash
#!/usr/bin/env bash
# scripts/ci-verify.sh
set -euo pipefail
echo "=== Verifying third-party libraries ==="
bash scripts/verify-third-party.sh

echo "=== Running package tests ==="
swift test --package-path Packages/DVDPlaybackCore

echo "=== Generating Xcode project ==="
xcodegen generate

echo "=== Building tvOS app for simulator ==="
xcodebuild -project AppleTVDVDPlayer.xcodeproj \
    -scheme AppleTVDVDPlayer \
    -destination 'platform=tvOS Simulator,name=Apple TV' \
    build

echo "=== All checks passed ==="
```

**Step 2: Run to confirm current failure points**

Run: `bash scripts/ci-verify.sh`
Expected: FAIL until all prior tasks are complete.

**Step 3: Fix any remaining gaps and verify**

Address build errors, missing imports, or wiring issues surfaced by the full build.

**Step 4: Re-run full verification**

Run: `bash scripts/ci-verify.sh`
Expected: PASS for package tests and tvOS simulator build.

**Step 5: Commit**

```bash
git add scripts/ci-verify.sh
git commit -m "chore: add ci verification pipeline"
```

---

## Validation Checklist Before Declaring Done

- [ ] `swift test --package-path Packages/DVDPlaybackCore` passes.
- [ ] tvOS app builds on simulator via `xcodebuild`.
- [ ] SMB browser discovers servers on local network.
- [ ] Can browse shares and navigate to a VIDEO_TS folder or ISO.
- [ ] Menu navigation works with Siri Remote directional/select/menu.
- [ ] Audio track switching and angle switching work on at least one fixture disc.
- [ ] Video renders via Metal with correct colors (BT.601).
- [ ] Audio plays via AVAudioEngine without dropouts.
- [ ] No CSS/decryption code present.

## Risks and Mitigations

| Risk | Mitigation |
|------|-----------|
| FFmpeg + dvdnav cross-compile complexity | Keep bridging layers thin; verify builds early (Task 2) before writing Swift wrappers. |
| AMSMB2 LGPL licensing | Must be dynamically linked. SPM handles this automatically. Document in README. |
| SMB latency causing playback stutter | AMSMB2 range reads are fast on LAN; add read-ahead buffer around current NAV packet position if needed. |
| tvOS memory pressure with SD video + overlays | Bounded frame queues (Task 10) and immediate drop policy for stale decoded frames. |
| NWBrowser not finding servers | Some NAS boxes don't advertise `_smb._tcp`. Add manual IP entry as fallback in future iteration. |
| dvdauthor/mkisofs availability for fixtures | Document Homebrew install in bootstrap script. Consider checking in small fixture ISOs if < 5MB. |
