# Apple TV Unencrypted Network DVD Playback Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a tvOS app that opens unencrypted DVD sources over the network (`VIDEO_TS` folder or `.iso`) and provides full DVD behavior: menus, extras, audio/subtitle track switching, and multi-angle playback.

**Architecture:** Keep all DVD parsing, navigation, demux/decode, and transport in a Swift package (`DVDPlaybackCore`) with C/ObjC++ bridges to `libdvdnav`, `libdvdread`, and FFmpeg. The tvOS app layer stays thin: source selection, player chrome, and remote-control input mapped to DVD navigation commands. Network sources are normalized into seekable readers so both `VIDEO_TS` and ISO can use one navigation pipeline.

**Tech Stack:** Swift 6, tvOS UIKit, XcodeGen, Swift Package Manager, XCTest, ObjC++, `libdvdnav`, `libdvdread`, FFmpeg (`libavformat`, `libavcodec`, `libavutil`, `libswresample`, `libswscale`), MetalKit, AVAudioEngine.

## Constraints and Non-Goals

- Scope is unencrypted discs only (no CSS, no `libdvdcss`).
- MVP network transport is HTTP/HTTPS with byte-range support.
- SMB/NFS discovery is out of scope for MVP; add after core playback is stable.
- Minimum target: tvOS 18.0.

## Repo Layout (target)

- `project.yml`
- `Apps/AppleTVDVDPlayer/Sources/...`
- `Apps/AppleTVDVDPlayer/Resources/Info.plist`
- `Packages/DVDPlaybackCore/Package.swift`
- `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/...`
- `Packages/DVDPlaybackCore/Sources/CDVDNavBridge/...`
- `Packages/DVDPlaybackCore/Sources/CFFmpegBridge/...`
- `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/...`
- `scripts/build-third-party.sh`
- `scripts/bootstrap-fixtures.sh`

## Skills To Apply During Execution

- `@superpowers:test-driven-development`
- `@superpowers:verification-before-completion`
- `@superpowers:requesting-code-review`

### Task 1: Scaffold `DVDPlaybackCore` and URI parsing

**Files:**
- Create: `Packages/DVDPlaybackCore/Package.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/DVDSourceURL.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDSourceURLTests.swift`

**Step 1: Write the failing test**

```swift
import XCTest
@testable import DVDPlaybackCore

final class DVDSourceURLTests: XCTestCase {
    func testParsesVideoTSNetworkURL() throws {
        let parsed = try DVDSourceURL.parse("dvd+http://media.local/MY_DISC/VIDEO_TS/")
        XCTAssertEqual(parsed.kind, .videoTSDirectory)
        XCTAssertEqual(parsed.baseURL.absoluteString, "http://media.local/MY_DISC/VIDEO_TS/")
    }

    func testParsesISOURL() throws {
        let parsed = try DVDSourceURL.parse("dvd+https://media.local/MY_DISC.iso")
        XCTAssertEqual(parsed.kind, .iso)
    }
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDSourceURLTests -v`
Expected: FAIL with unresolved `DVDSourceURL`.

**Step 3: Write minimal implementation**

```swift
public enum DVDSourceKind { case videoTSDirectory, iso }

public struct DVDSourceURL {
    public let kind: DVDSourceKind
    public let baseURL: URL

    public static func parse(_ raw: String) throws -> DVDSourceURL {
        guard raw.hasPrefix("dvd+") else { throw URLError(.badURL) }
        let stripped = String(raw.dropFirst(4))
        guard let url = URL(string: stripped) else { throw URLError(.badURL) }
        return DVDSourceURL(kind: url.pathExtension.lowercased() == "iso" ? .iso : .videoTSDirectory, baseURL: url)
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDSourceURLTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: scaffold dvd core package and source url parser"
```

### Task 2: Add seekable HTTP range reader with block cache

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/SeekableDataSource.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/HTTPRangeDataSource.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/HTTPRangeDataSourceTests.swift`

**Step 1: Write the failing test**

```swift
func testReadsExactByteRangeAndCachesBlock() async throws {
    let source = HTTPRangeDataSource(url: URL(string: "https://example.test/disc.iso")!,
                                     session: .mocked(rangeMap: [0..<2048: Data(repeating: 0xAB, count: 2048)]),
                                     blockSize: 2048)
    let first = try await source.read(offset: 0, length: 2048)
    let second = try await source.read(offset: 0, length: 2048)

    XCTAssertEqual(first.count, 2048)
    XCTAssertEqual(first, second)
    XCTAssertEqual(source.stats.networkFetches, 1)
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter HTTPRangeDataSourceTests/testReadsExactByteRangeAndCachesBlock -v`
Expected: FAIL with missing type/properties.

**Step 3: Write minimal implementation**

```swift
public protocol SeekableDataSource: Sendable {
    func read(offset: Int64, length: Int) async throws -> Data
}

public actor HTTPRangeDataSource: SeekableDataSource {
    private var cache: [Int64: Data] = [:]
    public private(set) var stats = Stats(networkFetches: 0)
    // init(url:session:blockSize:)

    public func read(offset: Int64, length: Int) async throws -> Data {
        if let cached = cache[offset] { return cached }
        let fetched = try await fetchRange(offset: offset, length: length)
        cache[offset] = fetched
        stats.networkFetches += 1
        return fetched
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter HTTPRangeDataSourceTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add seekable http range datasource with cache"
```

### Task 3: Build `VIDEO_TS` file resolver over HTTP

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/VideoTSCatalog.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/VideoTSDataSource.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/VideoTSCatalogTests.swift`

**Step 1: Write the failing test**

```swift
func testDiscoversRequiredIFOAndVOBFiles() async throws {
    let html = """
    <a href=\"VIDEO_TS.IFO\"></a>
    <a href=\"VIDEO_TS.VOB\"></a>
    <a href=\"VTS_01_0.IFO\"></a>
    <a href=\"VTS_01_1.VOB\"></a>
    """
    let catalog = try VideoTSCatalog.fromDirectoryListing(base: URL(string: "https://media.local/MOVIE/VIDEO_TS/")!, html: html)
    XCTAssertTrue(catalog.contains("VIDEO_TS.IFO"))
    XCTAssertTrue(catalog.contains("VTS_01_1.VOB"))
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter VideoTSCatalogTests -v`
Expected: FAIL with missing `VideoTSCatalog`.

**Step 3: Write minimal implementation**

```swift
public struct VideoTSCatalog {
    public let files: [String: URL]

    public static func fromDirectoryListing(base: URL, html: String) throws -> VideoTSCatalog {
        let names = html
            .components(separatedBy: "href=\"")
            .dropFirst()
            .compactMap { $0.split(separator: "\"").first.map(String.init) }
            .filter { $0.uppercased().hasSuffix(".IFO") || $0.uppercased().hasSuffix(".VOB") }
        let map = Dictionary(uniqueKeysWithValues: names.map { ($0.uppercased(), base.appendingPathComponent($0)) })
        return VideoTSCatalog(files: map)
    }

    public func contains(_ name: String) -> Bool { files[name.uppercased()] != nil }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter VideoTSCatalogTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add video_ts catalog discovery for network folders"
```

### Task 4: Add ISO stream adapter for `libdvdread`/`libdvdnav`

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Source/ISODataSource.swift`
- Create: `Packages/DVDPlaybackCore/Sources/CDVDNavBridge/include/CDVDNavBridge.h`
- Create: `Packages/DVDPlaybackCore/Sources/CDVDNavBridge/CDVDNavBridge.mm`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/ISODataSourceTests.swift`

**Step 1: Write the failing test**

```swift
func testReadsLogicalSectorsFromISOReader() async throws {
    let iso = ISODataSource(reader: MockSeekableDataSource(sectors: [16: Data(repeating: 0x01, count: 2048)]))
    let sector = try await iso.readSector(16)
    XCTAssertEqual(sector.count, 2048)
    XCTAssertEqual(sector.first, 0x01)
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter ISODataSourceTests -v`
Expected: FAIL with unresolved `ISODataSource`.

**Step 3: Write minimal implementation**

```swift
public struct ISODataSource {
    private let reader: SeekableDataSource
    public init(reader: SeekableDataSource) { self.reader = reader }

    public func readSector(_ lba: Int64) async throws -> Data {
        try await reader.read(offset: lba * 2048, length: 2048)
    }
}
```

```objective-c++
// CDVDNavBridge exposes callback-based stream creation so libdvdnav can read ISO sectors
int cdvdnav_open_iso_stream(void *context, cdvdnav_callbacks callbacks);
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter ISODataSourceTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add iso datasource and dvdnav stream bridge skeleton"
```

### Task 5: Integrate DVD navigation state machine (menus, titles, angles)

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Nav/DVDNavigationEvent.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Nav/DVDNavigator.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDNavigatorTests.swift`

**Step 1: Write the failing test**

```swift
func testMapsDvdnavAngleChangeEvent() {
    let event = DVDNavigator.translate(rawEvent: .angleChange(newAngle: 2, angleCount: 3))
    XCTAssertEqual(event, .angleChanged(current: 2, total: 3))
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDNavigatorTests -v`
Expected: FAIL with missing translator.

**Step 3: Write minimal implementation**

```swift
public enum DVDNavigationEvent: Equatable {
    case menuFrameReady
    case titleChanged(Int)
    case chapterChanged(Int)
    case angleChanged(current: Int, total: Int)
    case audioStreamChanged(Int)
    case subpictureStreamChanged(Int)
}

public enum DVDNavigator {
    public static func translate(rawEvent: RawDVDNavEvent) -> DVDNavigationEvent {
        switch rawEvent {
        case let .angleChange(newAngle, angleCount):
            return .angleChanged(current: newAngle, total: angleCount)
        }
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDNavigatorTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add dvd navigation event mapping"
```

### Task 6: Add FFmpeg decode pipeline (MPEG-2 video, AC3 audio, SPU)

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/CFFmpegBridge/include/CFFmpegBridge.h`
- Create: `Packages/DVDPlaybackCore/Sources/CFFmpegBridge/CFFmpegBridge.mm`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Decode/DVDDecoder.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/DVDDecoderTests.swift`

**Step 1: Write the failing test**

```swift
func testDecodesSingleMPEG2PacketToVideoFrame() throws {
    let decoder = DVDDecoder.makeForTests()
    let frame = try decoder.decodeVideoPacket(.fixture("mpeg2_packet.bin"))
    XCTAssertEqual(frame.width, 720)
    XCTAssertEqual(frame.height, 480)
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDDecoderTests -v`
Expected: FAIL with missing decoder bridge.

**Step 3: Write minimal implementation**

```swift
public final class DVDDecoder {
    public func decodeVideoPacket(_ packet: Data) throws -> VideoFrame {
        try FFmpegBridge.decodeMPEG2(packet)
    }

    public func decodeAudioPacket(_ packet: Data) throws -> PCMFrame {
        try FFmpegBridge.decodeAC3(packet)
    }

    public func decodeSubpicturePacket(_ packet: Data) throws -> SubpictureOverlay {
        try FFmpegBridge.decodeDVDSPU(packet)
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter DVDDecoderTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add ffmpeg decoder bridge for dvd streams"
```

### Task 7: Implement playback session and remote command mapping

**Files:**
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Playback/PlaybackSession.swift`
- Create: `Packages/DVDPlaybackCore/Sources/DVDPlaybackCore/Playback/RemoteCommand.swift`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/PlaybackSessionTests.swift`

**Step 1: Write the failing test**

```swift
func testMenuSelectCommandDispatchesActivateButton() async throws {
    let nav = MockNavigator()
    let session = PlaybackSession(navigator: nav, decoder: .mock)

    try await session.handleRemoteCommand(.select)

    XCTAssertEqual(nav.lastCommand, .activateButton)
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter PlaybackSessionTests -v`
Expected: FAIL with missing `PlaybackSession.handleRemoteCommand`.

**Step 3: Write minimal implementation**

```swift
public enum RemoteCommand { case up, down, left, right, select, menu }

public final class PlaybackSession {
    public func handleRemoteCommand(_ command: RemoteCommand) async throws {
        switch command {
        case .select: try await navigator.send(.activateButton)
        case .up: try await navigator.send(.up)
        case .down: try await navigator.send(.down)
        case .left: try await navigator.send(.left)
        case .right: try await navigator.send(.right)
        case .menu: try await navigator.send(.menuCall)
        }
    }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter PlaybackSessionTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore
git commit -m "feat: add playback session remote command mapping"
```

### Task 8: Build tvOS app shell and player UI integration

**Files:**
- Create: `project.yml`
- Create: `Apps/AppleTVDVDPlayer/Sources/AppDelegate.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/SceneDelegate.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/UI/SourcePickerViewController.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/UI/PlayerViewController.swift`
- Create: `Apps/AppleTVDVDPlayer/Sources/UI/TrackMenuViewController.swift`
- Create: `Apps/AppleTVDVDPlayer/Resources/Info.plist`
- Test: `Apps/AppleTVDVDPlayerTests/PlayerIntegrationTests.swift`

**Step 1: Write the failing test**

```swift
func testSelectingISOStartsPlaybackSession() throws {
    let coordinator = AppCoordinator(sessionFactory: .mock)
    coordinator.openSource("dvd+https://media.local/movie.iso")
    XCTAssertTrue(coordinator.didPresentPlayer)
}
```

**Step 2: Run test to verify it fails**

Run: `xcodegen generate && xcodebuild -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayerTests -destination 'platform=tvOS Simulator,name=Apple TV' test`
Expected: FAIL with missing coordinator/view wiring.

**Step 3: Write minimal implementation**

```swift
final class AppCoordinator {
    func openSource(_ raw: String) {
        guard let source = try? DVDSourceURL.parse(raw) else { return }
        let player = PlayerViewController.make(source: source)
        rootNavController.pushViewController(player, animated: true)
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
git commit -m "feat: add tvos app shell and dvd player entry flow"
```

### Task 9: Add fixtures and end-to-end coverage for menus, extras, audio, angles

**Files:**
- Create: `Tests/Fixtures/README.md`
- Create: `scripts/bootstrap-fixtures.sh`
- Create: `Packages/DVDPlaybackCore/Tests/DVDPlaybackCoreTests/E2EDiscBehaviorTests.swift`

**Step 1: Write the failing test**

```swift
func testDiscSupportsMenuToExtrasFlowAndAngleSwitch() async throws {
    let harness = try await DiscHarness.openFixture("sample_menu_angles")
    try await harness.navigateToExtras()
    try await harness.switchAngle(to: 2)

    XCTAssertEqual(await harness.currentAngle(), 2)
    XCTAssertEqual(await harness.currentDomain(), .title)
}
```

**Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter E2EDiscBehaviorTests -v`
Expected: FAIL with missing harness/fixture wiring.

**Step 3: Write minimal implementation**

```swift
struct DiscHarness {
    static func openFixture(_ name: String) async throws -> DiscHarness { ... }
    func navigateToExtras() async throws { ... }
    func switchAngle(to angle: Int) async throws { ... }
    func currentAngle() async -> Int { ... }
    func currentDomain() async -> DVDDomain { ... }
}
```

**Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/DVDPlaybackCore --filter E2EDiscBehaviorTests -v`
Expected: PASS.

**Step 5: Commit**

```bash
git add Packages/DVDPlaybackCore/Tests scripts/bootstrap-fixtures.sh Tests/Fixtures/README.md
git commit -m "test: add end-to-end dvd behavior fixtures and coverage"
```

### Task 10: Production hardening and release gate

**Files:**
- Create: `scripts/build-third-party.sh`
- Create: `scripts/ci-verify.sh`
- Create: `docs/architecture/network-dvd-pipeline.md`
- Modify: `README.md`

**Step 1: Write the failing verification script**

```bash
#!/usr/bin/env bash
set -euo pipefail
swift test --package-path Packages/DVDPlaybackCore
xcodegen generate
xcodebuild -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayer -destination 'platform=tvOS Simulator,name=Apple TV' build
```

Add an assertion in CI that this script exists and is executable.

**Step 2: Run verification to confirm current failure points**

Run: `bash scripts/ci-verify.sh`
Expected: FAIL until all dependencies and app wiring are complete.

**Step 3: Finalize implementation gaps and documentation**

- Ensure `scripts/build-third-party.sh` builds universal static libs for `appletvos` and `appletvsimulator`.
- Document source URL format in `README.md`:
  - `dvd+https://host/path/VIDEO_TS/`
  - `dvd+https://host/path/movie.iso`
- Document unsupported cases (encrypted CSS discs).

**Step 4: Re-run full verification**

Run: `bash scripts/ci-verify.sh`
Expected: PASS for package tests and tvOS simulator build.

**Step 5: Commit**

```bash
git add scripts docs README.md
git commit -m "chore: add build verification pipeline and architecture docs"
```

## Validation Checklist Before Declaring Done

- `swift test --package-path Packages/DVDPlaybackCore` passes.
- tvOS app builds on simulator.
- Menu navigation works with Siri Remote directional/select/menu.
- Audio track switching and angle switching work on at least one fixture disc.
- Extras title can be opened from menu and played to completion.
- No CSS/decryption code present.

## Risks and Mitigations

- FFmpeg + dvdnav integration complexity:
  - Mitigation: keep bridging layer thin and heavily covered by unit tests.
- Network jitter causing menu/input lag:
  - Mitigation: block cache and prefetch around current NAV packet position.
- tvOS memory pressure with SD video + overlays:
  - Mitigation: bounded frame queues and immediate drop policy for stale decoded frames.

