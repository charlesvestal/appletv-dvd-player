import Foundation

// MARK: - Model

public struct SMBServer: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let host: String

    public init(id: String, name: String, host: String) {
        self.id = id
        self.name = name
        self.host = host
    }
}

// MARK: - Transport protocol

public protocol BrowserTransport: AnyObject {
    var onServerFound: ((SMBServer) -> Void)? { get set }
    var onServerLost: ((String) -> Void)? { get set }
    func start()
    func stop()
}

// MARK: - Browser (ObservableObject)

@MainActor
public final class SMBServerBrowser: ObservableObject {
    @Published public private(set) var discoveredServers: [SMBServer] = []

    private let transport: BrowserTransport

    public init(transport: BrowserTransport) {
        self.transport = transport
        transport.onServerFound = { [weak self] server in
            guard let self else { return }
            // A server can appear on several network interfaces.
            self.discoveredServers.removeAll { $0.id == server.id }
            self.discoveredServers.append(server)
        }
        transport.onServerLost = { [weak self] serverId in
            self?.discoveredServers.removeAll { $0.id == serverId }
        }
    }

    public func startBrowsing() {
        transport.start()
    }

    public func stopBrowsing() {
        transport.stop()
    }
}

// MARK: - Production transport (Network.framework + dnssd)

#if canImport(Network)
import Network
import dnssd

public final class NWBrowserTransport: BrowserTransport, @unchecked Sendable {
    public var onServerFound: ((SMBServer) -> Void)?
    public var onServerLost: ((String) -> Void)?

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "smb.browser")

    public init() {}

    public func start() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: params)

        browser.stateUpdateHandler = { state in
            switch state {
            case .failed(let error):
                print("NWBrowser failed: \(error)")
            default:
                break
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, changes in
            guard let self else { return }
            for change in changes {
                switch change {
                case .added(let result):
                    self.handleResultAdded(result)
                case .removed(let result):
                    self.handleResultRemoved(result)
                default:
                    break
                }
            }
        }

        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func handleResultAdded(_ result: NWBrowser.Result) {
        guard case let .service(name, type, domain, _) = result.endpoint else { return }
        // The host name stays the same when the address of the server changes.
        Self.resolve(name: name, type: type, domain: domain, queue: queue) { [weak self] host in
            let server = SMBServer(id: name, name: name, host: host ?? "\(name).local")
            DispatchQueue.main.async { self?.onServerFound?(server) }
        }
    }

    private func handleResultRemoved(_ result: NWBrowser.Result) {
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onServerLost?(name)
        }
    }

    /// Find the host name of a service. Calls back once, with nil if there is no answer.
    private static func resolve(name: String, type: String, domain: String, queue: DispatchQueue,
                                completion: @escaping @Sendable (String?) -> Void) {
        final class Request {
            var service: DNSServiceRef?
            var completion: ((String?) -> Void)?
            func finish(_ host: String?) {
                completion?(host)
                completion = nil
                if let service { DNSServiceRefDeallocate(service) }
                service = nil
            }
        }
        let request = Request()
        request.completion = completion
        let callback: DNSServiceResolveReply = { _, _, _, error, _, host, _, _, _, context in
            guard let context else { return }
            var name = error == kDNSServiceErr_NoError ? host.map { String(cString: $0) } : nil
            if name?.hasSuffix(".") == true { name?.removeLast() }
            Unmanaged<Request>.fromOpaque(context).takeUnretainedValue().finish(name)
        }
        let error = DNSServiceResolve(&request.service, 0, 0, name, type, domain, callback,
                                      Unmanaged.passUnretained(request).toOpaque())
        guard error == kDNSServiceErr_NoError, let service = request.service else { return request.finish(nil) }
        DNSServiceSetDispatchQueue(service, queue)
        // This also keeps the request alive until the callback cannot come any more.
        nonisolated(unsafe) let pending = request
        queue.asyncAfter(deadline: .now() + 5) { pending.finish(nil) }
    }
}
#endif
