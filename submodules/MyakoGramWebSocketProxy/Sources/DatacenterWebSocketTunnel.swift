import CFNetwork
import Foundation
import Network

struct DatacenterWebSocketRoute: Equatable {
    let host: String
    let address: String?

    init(_ host: String, address: String? = nil) {
        self.host = host
        self.address = address
    }
}

struct DatacenterWebSocketDestination: Hashable {
    let dc: Int
    let media: Bool
    let testing: Bool
}

// Accessed only on the local proxy queue. Production and test DCs have separate seeds.
final class DatacenterWebSocketRoutes {
    private var seeds: [Bool: [Int: [String]]] = [:]
    private var preferred: [DatacenterWebSocketDestination: DatacenterWebSocketRoute] = [:]

    func configure(_ addresses: [Int: [String]], testing: Bool) {
        self.seeds[testing] = addresses.mapValues { Array($0.filter(ProxyDiagnosticLog.publicIPv4).prefix(2)) }
    }

    func candidates(_ destination: DatacenterWebSocketDestination, allowSeeds: (String) -> Bool = DatacenterWebSocketTunnel.canUseSeedAddresses) -> [DatacenterWebSocketRoute] {
        let hostDC = destination.dc == 203 ? 2 : destination.dc
        guard (1...5).contains(hostDC) else { return [] }
        let primary = "kws\(hostDC)\(destination.media ? "-1" : "").web.telegram.org"
        let alternate = "kws\(hostDC)\(destination.media ? "" : "-1").web.telegram.org"
        var routes = [DatacenterWebSocketRoute(primary)]
        if let ips = self.seeds[destination.testing]?[hostDC], !ips.isEmpty, allowSeeds(primary) {
            // DC2 has a second seed on a different network. Try it before the usual seed.
            for ip in ips.reversed() {
                let route = DatacenterWebSocketRoute(primary, address: ip)
                if !routes.contains(route) { routes.append(route) }
            }
        }
        routes.append(DatacenterWebSocketRoute(alternate))
        if let route = self.preferred[destination], let index = routes.firstIndex(of: route) {
            routes.remove(at: index)
            routes.insert(route, at: 0)
        }
        return routes
    }

    func receivedData(on route: DatacenterWebSocketRoute, for destination: DatacenterWebSocketDestination) {
        self.preferred[destination] = route
    }

    func resetPreferences() {
        self.preferred.removeAll()
    }
}

// A one-use CONNECT tunnel on loopback. The upstream IP is selected from TelegramCore's
// seed list before listening. URLSession still owns the TLS handshake, the hostname,
// the WebSocket framing and certificate verification from end to end.
final class DatacenterWebSocketTunnel {
    private let queue: DispatchQueue
    private let host: String
    private let upstream: NWConnection
    private let listener: NWListener
    private var client: NWConnection?
    private var stopped = false

    convenience init?(host: String, address: String, queue: DispatchQueue) {
        guard ProxyDiagnosticLog.safeHost(host) == host, host != "www.apple.com",
              ProxyDiagnosticLog.publicIPv4(address), let ip = IPv4Address(address) else { return nil }
        self.init(host: host, upstream: NWConnection(host: .ipv4(ip), port: 443, using: .tcp), queue: queue)
    }

    private init?(host: String, upstream: NWConnection, queue: DispatchQueue) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        self.host = host
        self.queue = queue
        self.upstream = upstream
    }

    static func canUseSeedAddresses(for host: String) -> Bool {
        guard #available(iOS 17.0, macOS 14.0, *) else { return false }
        guard let url = URL(string: "https://\(host)/apiws"),
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let entries = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              !entries.isEmpty else { return false }
        return entries.allSatisfy { ($0[kCFProxyTypeKey as String] as? String) == (kCFProxyTypeNone as String) }
    }

    @available(iOS 17.0, macOS 14.0, *)
    func session(on port: NWEndpoint.Port, basedOn base: URLSession) -> URLSession {
        let configuration = base.configuration
        configuration.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))]
        return URLSession(configuration: configuration, delegate: base.delegate, delegateQueue: base.delegateQueue)
    }

    func start(onReady: @escaping (NWEndpoint.Port?) -> Void) {
        self.listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.listener.stateUpdateHandler = nil
                onReady(self.listener.port)
            case .failed: self.stop(); onReady(nil)
            default: break
            }
        }
        self.listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.client == nil else { connection.cancel(); return }
            self.client = connection
            self.listener.stateUpdateHandler = nil
            self.listener.cancel()
            connection.start(queue: self.queue)
            self.readConnect(from: connection, prefix: Data())
        }
        self.listener.start(queue: self.queue)
    }

    static func accepts(_ header: Data, host: String) -> Bool {
        guard let end = header.range(of: Data([13, 10])),
              let line = String(data: header[..<end.lowerBound], encoding: .ascii) else { return false }
        let target = "CONNECT \(host):443 HTTP/"
        return line == target + "1.1" || line == target + "1.0"
    }

    private func readConnect(from client: NWConnection, prefix: Data) {
        guard !self.stopped, prefix.count < 8192 else { self.stop(); return }
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192 - prefix.count) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            guard error == nil, !complete, let data, !data.isEmpty else { self.stop(); return }
            let header = prefix + data
            guard let end = header.range(of: Data([13, 10, 13, 10])) else {
                self.readConnect(from: client, prefix: header)
                return
            }
            guard Self.accepts(header, host: self.host) else { self.stop(); return }
            let initialData = Data(header[end.upperBound...])
            self.upstream.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.upstream.stateUpdateHandler = nil
                    client.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        guard error == nil else { self.stop(); return }
                        self.pump(from: self.upstream, to: client)
                        if initialData.isEmpty {
                            self.pump(from: client, to: self.upstream)
                        } else {
                            self.forward(initialData, complete: false, from: client, to: self.upstream)
                        }
                    })
                case .failed: self.stop()
                default: break
                }
            }
            self.upstream.start(queue: self.queue)
        }
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            guard error == nil, complete || data?.isEmpty == false else { self.stop(); return }
            self.forward(data, complete: complete, from: source, to: destination)
        }
    }

    private func forward(_ data: Data?, complete: Bool, from source: NWConnection, to destination: NWConnection) {
        destination.send(content: data, contentContext: complete ? .finalMessage : .defaultMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            if error != nil { self.stop() }
            else if !complete { self.pump(from: source, to: destination) }
        })
    }

    func stop() {
        guard !self.stopped else { return }
        self.stopped = true
        self.listener.stateUpdateHandler = nil
        self.listener.newConnectionHandler = nil
        self.listener.cancel()
        self.upstream.stateUpdateHandler = nil
        self.upstream.cancel()
        self.client?.cancel()
    }
}
