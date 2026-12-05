import CFNetwork
import Foundation
import Network

struct DatacenterWebSocketRoute: Equatable {
    let host: String
    let address: String?
    let tls12Only: Bool
    let splitTLS: Bool

    init(_ host: String, address: String? = nil, tls12Only: Bool = false, splitTLS: Bool = false) {
        self.host = host
        self.address = address
        self.tls12Only = tls12Only
        self.splitTLS = splitTLS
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
    private struct RejectedPair: Hashable { let host: String; let address: String; let testing: Bool }
    private var rejected: [RejectedPair: TimeInterval] = [:]
    private let rejectionTTL: TimeInterval = 60
    private(set) var rejectionGeneration = 0

    func rejectHostnameMismatch(_ route: DatacenterWebSocketRoute, testing: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let address = route.address else { return }
        self.rejected = self.rejected.filter { $0.value > now }
        guard self.rejected.count < 128 else { return }
        self.rejected[RejectedPair(host: route.host.lowercased(), address: address, testing: testing)] = now + rejectionTTL
    }

    func isRejected(_ route: DatacenterWebSocketRoute, testing: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let address = route.address else { return false }
        self.rejected = self.rejected.filter { $0.value > now }
        return (self.rejected[RejectedPair(host: route.host.lowercased(), address: address, testing: testing)] ?? 0) > now
    }

    func clearRejected() { self.rejected.removeAll(); self.rejectionGeneration &+= 1 }

    func configure(_ addresses: [Int: [String]], testing: Bool) {
        self.seeds[testing] = addresses.mapValues { Array($0.filter(ProxyDiagnosticLog.publicIPv4).prefix(3)) }
    }

    func candidates(_ destination: DatacenterWebSocketDestination, allowSeeds: (String) -> Bool = DatacenterWebSocketTunnel.canUseSeedAddresses) -> [DatacenterWebSocketRoute] {
        let hostDC = destination.dc == 203 ? 2 : destination.dc
        guard (1...5).contains(hostDC) else { return [] }
        let primary = "kws\(hostDC)\(destination.media ? "-1" : "").web.telegram.org"
        let alternate = "kws\(hostDC)\(destination.media ? "" : "-1").web.telegram.org"
        let officialNames = ["pluto", "venus", "aurora", "vesta", "flora"]
        let namedHost = "\(officialNames[hostDC - 1])\(destination.media ? "-1" : "").web.telegram.org"
        var routes = [DatacenterWebSocketRoute(primary)]
        if let ips = self.seeds[destination.testing]?[hostDC], !ips.isEmpty, allowSeeds(primary) {
            // Later entries are tested first. Keep the primary hostname as the first route.
            for ip in ips.reversed() {
                let route = DatacenterWebSocketRoute(primary, address: ip)
                if !routes.contains(route) { routes.append(route) }
                if ip == "149.154.167.220", [1, 3, 5].contains(hostDC) {
                    let splitRoute = DatacenterWebSocketRoute(primary, address: ip, splitTLS: true)
                    if !routes.contains(splitRoute) { routes.append(splitRoute) }
                    let tls12Route = DatacenterWebSocketRoute(primary, address: ip, tls12Only: true)
                    if !routes.contains(tls12Route) { routes.append(tls12Route) }
                }
                if ip == "149.154.167.220", allowSeeds(namedHost) {
                    let namedRoute = DatacenterWebSocketRoute(namedHost, address: ip)
                    if !routes.contains(namedRoute) { routes.append(namedRoute) }
                }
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

// Buffers only the first TLS record, with a strict size bound. The outgoing
// bytes are preserved; an absent/incomplete ClientHello is forwarded unchanged.
struct ClientHelloSplitter {
    enum Decision {
        case wait
        case forward(Data, splitAt: Int?)
    }
    private var buffer = Data()
    private let maxRecordSize = 18432

    mutating func receive(_ data: Data?, complete: Bool, host: String) -> Decision {
        if let data { self.buffer.append(data) }
        if self.buffer.count < 5 {
            return complete ? self.finish(host: host, recordLength: nil) : .wait
        }
        guard self.buffer[0] == 22 else { return self.finish(host: host, recordLength: nil) }
        let length = (Int(self.buffer[3]) << 8) | Int(self.buffer[4])
        guard length >= 4, length <= self.maxRecordSize else { return self.finish(host: host, recordLength: nil) }
        let total = 5 + length
        if self.buffer.count < total {
            return complete ? self.finish(host: host, recordLength: nil) : .wait
        }
        return self.finish(host: host, recordLength: total)
    }

    private mutating func finish(host: String, recordLength: Int?) -> Decision {
        let data = self.buffer
        self.buffer = Data()
        guard let recordLength, data.count >= recordLength, data[5] == 1,
              let name = host.data(using: .utf8), name.count > 1,
              let range = data.subdata(in: 0..<recordLength).range(of: name) else {
            return .forward(data, splitAt: nil)
        }
        return .forward(data, splitAt: range.lowerBound + name.count / 2)
    }
}

// A one-use CONNECT tunnel on loopback. The upstream IP is selected from TelegramCore's
// seed list before listening. URLSession still owns the TLS handshake, the hostname,
// the WebSocket framing and certificate verification from end to end.
final class DatacenterWebSocketTunnel {
    private let queue: DispatchQueue
    private let host: String
    private let splitTLS: Bool
    private var inspectedClientHello = false
    private var clientHello = ClientHelloSplitter()
    private var sniObserver: TLSClientHelloObserver?
    private let upstream: NWConnection
    private let listener: NWListener
    private var client: NWConnection?
    private var stopped = false
    // Typed phases and numeric errors only: never record data or CONNECT headers.
    var onDiagnostic: ((Int, NWError?) -> Void)?
    func enableSNIDiagnostics() { self.sniObserver = TLSClientHelloObserver() }
    private var sawClientData = false
    private var sawUpstreamData = false

    convenience init?(host: String, address: String, queue: DispatchQueue, splitTLS: Bool = false) {
        guard ProxyDiagnosticLog.safeHost(host) == host, host != "www.apple.com",
              ProxyDiagnosticLog.publicIPv4(address), let ip = IPv4Address(address) else { return nil }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = splitTLS
        let parameters = NWParameters(tls: nil, tcp: tcp)
        self.init(host: host, upstream: NWConnection(host: .ipv4(ip), port: 443, using: parameters), queue: queue, splitTLS: splitTLS)
    }

    private init?(host: String, upstream: NWConnection, queue: DispatchQueue, splitTLS: Bool) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        self.host = host
        self.splitTLS = splitTLS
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
    func session(on port: NWEndpoint.Port, basedOn base: URLSession, tls12Only: Bool = false) -> URLSession {
        let configuration = base.configuration
        configuration.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))]
        if tls12Only {
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
            configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
        }
        return URLSession(configuration: configuration, delegate: base.delegate, delegateQueue: base.delegateQueue)
    }

    func start(onReady: @escaping (NWEndpoint.Port?) -> Void) {
        self.listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.listener.stateUpdateHandler = nil
                self.onDiagnostic?(1, nil)
                onReady(self.listener.port)
            case let .failed(error): self.onDiagnostic?(2, error); self.stop(); onReady(nil)
            default: break
            }
        }
        self.listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.client == nil else { connection.cancel(); return }
            self.onDiagnostic?(3, nil)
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
            guard error == nil, !complete, let data, !data.isEmpty else { self.onDiagnostic?(4, error); self.stop(); return }
            let header = prefix + data
            guard let end = header.range(of: Data([13, 10, 13, 10])) else {
                self.readConnect(from: client, prefix: header)
                return
            }
            guard Self.accepts(header, host: self.host) else { self.onDiagnostic?(5, nil); self.stop(); return }
            self.onDiagnostic?(6, nil)
            let initialData = Data(header[end.upperBound...])
            self.upstream.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.onDiagnostic?(7, nil)
                    self.upstream.stateUpdateHandler = nil
                    client.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        guard error == nil else { self.stop(); return }
                        self.pump(from: self.upstream, to: client)
                        if initialData.isEmpty {
                            self.pump(from: client, to: self.upstream)
                        } else {
                            self.sawClientData = true
                            self.onDiagnostic?(11, nil)
                            self.forward(initialData, complete: false, from: client, to: self.upstream)
                        }
                    })
                case let .waiting(error): self.onDiagnostic?(8, error)
                case let .failed(error): self.onDiagnostic?(9, error); self.stop()
                default: break
                }
            }
            self.upstream.start(queue: self.queue)
        }
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            let fromUpstream = source === self.upstream
            if let error { self.onDiagnostic?(fromUpstream ? 12 : 13, error); self.stop(); return }
            if data?.isEmpty == false {
                if fromUpstream && !self.sawUpstreamData { self.sawUpstreamData = true; self.onDiagnostic?(10, nil) }
                if !fromUpstream && !self.sawClientData { self.sawClientData = true; self.onDiagnostic?(11, nil) }
            }
            if complete { self.onDiagnostic?(fromUpstream ? 14 : 15, nil) }
            guard complete || data?.isEmpty == false else { self.stop(); return }
            self.forward(data, complete: complete, from: source, to: destination)
        }
    }

    private func forward(_ data: Data?, complete: Bool, from source: NWConnection, to destination: NWConnection) {
        if destination === self.upstream, self.sniObserver != nil {
            if let result = self.sniObserver?.receive(data, complete: complete, expectedHost: self.host) {
                self.sniObserver = nil
                self.onDiagnostic?(result, nil)
            }
        }
        if self.splitTLS, destination === self.upstream, !self.inspectedClientHello {
            switch self.clientHello.receive(data, complete: complete, host: self.host) {
            case .wait:
                self.pump(from: source, to: destination)
                return
            case let .forward(buffer, splitAt):
                self.inspectedClientHello = true
                if let splitAt, splitAt > 0, splitAt < buffer.count {
                    self.onDiagnostic?(18, nil)
                    let first = buffer.subdata(in: 0..<splitAt)
                    let second = buffer.subdata(in: splitAt..<buffer.count)
                    destination.send(content: first, completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        if let error { self.onDiagnostic?(16, error); self.stop(); return }
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                            guard let self, !self.stopped else { return }
                            self.forward(second, complete: complete, from: source, to: destination)
                        }
                    })
                    return
                }
                self.forward(buffer, complete: complete, from: source, to: destination)
                return
            }
        }
        destination.send(content: data, contentContext: complete ? .finalMessage : .defaultMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            if let error { self.onDiagnostic?(destination === self.upstream ? 16 : 17, error); self.stop() }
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
