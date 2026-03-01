import Foundation

#if HAS_DVD_BRIDGES

/// Real DVD navigator backed by libdvdnav via the CDVDNavBridge C API.
/// Reads DVD data from a SeekableDataSource (e.g. SMB, ISO file).
public final class LiveDVDNavigator: DVDNavigatorProtocol, @unchecked Sendable {
    private let handle: OpaquePointer
    private let blockBuffer: UnsafeMutablePointer<UInt8>
    private let dataSource: any SeekableDataSource
    private let lock = NSLock()

    // Bridging context passed to dvdnav stream callbacks
    private final class BridgeContext {
        let dataSource: any SeekableDataSource
        var currentOffset: UInt64 = 0

        init(dataSource: any SeekableDataSource) {
            self.dataSource = dataSource
        }
    }

    private let bridgeContext: BridgeContext
    // Prevent context from being deallocated while dvdnav holds a pointer to it
    private let contextPointer: UnsafeMutableRawPointer

    public init(dataSource: any SeekableDataSource) throws {
        self.dataSource = dataSource
        self.bridgeContext = BridgeContext(dataSource: dataSource)
        self.contextPointer = Unmanaged.passRetained(bridgeContext).toOpaque()

        var callbacks = CDVDNavStreamCallbacks(
            context: contextPointer,
            seek: { ctx, offset in
                guard let ctx else { return -1 }
                let bridge = Unmanaged<BridgeContext>.fromOpaque(ctx).takeUnretainedValue()
                bridge.currentOffset = offset
                return 0
            },
            read: { ctx, buffer, count in
                guard let ctx, let buffer else { return -1 }
                let bridge = Unmanaged<BridgeContext>.fromOpaque(ctx).takeUnretainedValue()
                // Synchronous read - dvdnav requires synchronous I/O
                let semaphore = DispatchSemaphore(value: 0)
                var readData: Data?
                Task {
                    readData = try? await bridge.dataSource.read(offset: Int64(bridge.currentOffset), length: Int(count))
                    semaphore.signal()
                }
                semaphore.wait()
                guard let data = readData else { return -1 }
                data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: min(data.count, Int(count)))
                bridge.currentOffset += UInt64(data.count)
                return Int32(data.count)
            }
        )

        guard let h = cdvdnav_open(callbacks) else {
            Unmanaged<BridgeContext>.fromOpaque(contextPointer).release()
            throw DVDNavigatorError.openFailed
        }
        self.handle = h
        self.blockBuffer = .allocate(capacity: 2048)
    }

    deinit {
        cdvdnav_close(handle)
        blockBuffer.deallocate()
        Unmanaged<BridgeContext>.fromOpaque(contextPointer).release()
    }

    public func send(_ command: DVDRemoteCommand) async throws {
        lock.lock()
        defer { lock.unlock() }

        let result: Int32
        switch command {
        case .up:     result = cdvdnav_upper_button(handle)
        case .down:   result = cdvdnav_lower_button(handle)
        case .left:   result = cdvdnav_left_button(handle)
        case .right:  result = cdvdnav_right_button(handle)
        case .select: result = cdvdnav_activate_button(handle)
        case .menu:   result = cdvdnav_call_menu(handle)
        }
        if result != 0 {
            throw DVDNavigatorError.commandFailed(command)
        }
    }

    public func setAngle(_ angle: Int) async throws {
        lock.lock()
        defer { lock.unlock() }

        if cdvdnav_set_angle(handle, Int32(angle)) != 0 {
            throw DVDNavigatorError.angleFailed
        }
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        lock.lock()
        defer { lock.unlock() }

        var current: Int32 = 0
        var count: Int32 = 0
        if cdvdnav_get_angle_info(handle, &current, &count) != 0 {
            throw DVDNavigatorError.angleFailed
        }
        return (Int(current), Int(count))
    }

    public func nextEvent() async throws -> DVDNavigationEvent {
        lock.lock()
        defer { lock.unlock() }

        var event: Int32 = 0
        var len: Int32 = 0
        if cdvdnav_get_next_block(handle, blockBuffer, &event, &len) != 0 {
            throw DVDNavigatorError.readFailed
        }
        return DVDNavigationEvent.from(rawEvent: event, length: len)
    }

    /// Get the raw block data from the last nextEvent() call (when event was .block).
    /// The data is only valid until the next call to nextEvent().
    public func lastBlockData() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return Data(bytes: blockBuffer, count: 2048)
    }

    public func stillSkip() throws {
        lock.lock()
        defer { lock.unlock() }
        cdvdnav_still_skip(handle)
    }

    public func waitSkip() throws {
        lock.lock()
        defer { lock.unlock() }
        cdvdnav_wait_skip(handle)
    }

    public var isInMenu: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cdvdnav_is_domain_menu(handle) != 0
    }
}
#endif

public enum DVDNavigatorError: Error {
    case openFailed
    case commandFailed(DVDRemoteCommand)
    case angleFailed
    case readFailed
}
