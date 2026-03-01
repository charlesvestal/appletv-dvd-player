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
            self?.discoveredServers.append(server)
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
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        resolveService(result: result, name: name)
    }

    private func handleResultRemoved(_ result: NWBrowser.Result) {
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onServerLost?(name)
        }
    }

    private func resolveService(result: NWBrowser.Result, name: String) {
        let connection = NWConnection(to: result.endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let endpoint = connection.currentPath?.remoteEndpoint,
                   case let .hostPort(host, _) = endpoint {
                    let hostString: String
                    switch host {
                    case .name(let hostname, _):
                        hostString = hostname
                    case .ipv4(let addr):
                        hostString = "\(addr)"
                    case .ipv6(let addr):
                        hostString = "\(addr)"
                    @unknown default:
                        hostString = name
                    }
                    let server = SMBServer(id: name, name: name, host: hostString)
                    DispatchQueue.main.async {
                        self?.onServerFound?(server)
                    }
                }
                connection.cancel()
            case .failed:
                // Fall back to using the service name as host
                let server = SMBServer(id: name, name: name, host: "\(name).local")
                DispatchQueue.main.async { [weak self] in
                    self?.onServerFound?(server)
                }
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }
}
#endif
