import Foundation
import Network
import Security
import Darwin

private struct ProxyTaskKey: Hashable {
    let session: ObjectIdentifier
    let task: Int
    init(_ session: URLSession, _ task: URLSessionTask) {
        self.session = ObjectIdentifier(session)
        self.task = task.taskIdentifier
    }
}

public struct LocalWebSocketProxyEndpoint: Equatable {
    public let port: Int32
    public let secret: Data
}

public struct LocalWebSocketProxyState: Equatable {
    public enum Phase: String { case stopped, starting, listening, connected, failed, suspended }
    public let phase: Phase
    public let activeConnections: Int
    // Time to establish the last TLS/WebSocket connection, not a Telegram RTT.
    public let handshakeMilliseconds: Int?
    public let lastFailure: LocalWebSocketProxyFailure?
    public let sentBytes: Int64
    public let receivedBytes: Int64
    // Public Telegram endpoints of currently open bridges, never account data.
    public var routes: [String] = []
}

// Fixed codes only. Never retain error descriptions, URLs, payloads or secrets.
public enum LocalWebSocketProxyFailure: String {
    case handshake, datacenter, crypto, packet, localRead, localWrite
    case timeout, dns, tls, network, upgrade, closed, webSocketRead, webSocketWrite
    case localHandshakeTimeout, webSocketTimeout

    static func classify(_ error: Error?, fallback: LocalWebSocketProxyFailure) -> LocalWebSocketProxyFailure {
        guard let error else { return fallback }
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return fallback }
        switch value.code {
        case NSURLErrorTimedOut: return .timeout
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .dns
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired: return .tls
        case NSURLErrorBadServerResponse: return .upgrade
        case NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed: return .network
        default: return fallback
        }
    }
}

// One process-local listener. No packet tunnel, external helper, remote worker,
// certificate override, background audio workaround or persistent traffic log.
public final class LocalWebSocketProxy: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let shared = LocalWebSocketProxy()
    private let queue = DispatchQueue(label: "MyakoGram.localWebSocketProxy", qos: .utility)
    private var listener: NWListener?
    private var endpoint: LocalWebSocketProxyEndpoint?
    private var clients: [UUID: LocalWebSocketBridge] = [:]
    private var observer: ((LocalWebSocketProxyState, LocalWebSocketProxyEndpoint?) -> Void)?
    private var state = LocalWebSocketProxyState(phase: .stopped, activeConnections: 0, handshakeMilliseconds: nil, lastFailure: nil, sentBytes: 0, receivedBytes: 0)
    private var lastFailure: LocalWebSocketProxyFailure?
    private var sentBytes: Int64 = 0
    private var receivedBytes: Int64 = 0
    private var statisticsUpdate: DispatchWorkItem?
    private let diagnosticLog = ProxyDiagnosticLog()
    private let datacenterRoutes = DatacenterWebSocketRoutes()
    private var diagnosticSequence = 0
    private var diagnosticContexts: [ProxyTaskKey: ProxyDiagnosticContext] = [:]
    private var diagnosticContextOrder: [ProxyTaskKey] = []
    private var diagnosticExpiry: DispatchWorkItem?
    private var diagnosticPath: NWPathMonitor?
    private var routePath: NWPathMonitor?
    private var diagnosticProbeStarted = false
    private var diagnosticProbes: [ProxyTaskKey: (URLSessionWebSocketTask, DispatchWorkItem, TimeInterval)] = [:]
    private var diagnosticSession: URLSession?
    private var diagnosticDatacenterIPs: [Int: [String]] = [:]
    private var diagnosticConnections: [UUID: (NWConnection, DispatchWorkItem)] = [:]
    private var diagnosticDNSTimeout: DispatchWorkItem?
    private var diagnosticDNSInFlight = false
    private lazy var session: URLSession = {
        return URLSession(configuration: LocalWebSocketProxy.sessionConfiguration(diagnostic: false), delegate: self, delegateQueue: nil)
    }()

    private static func sessionConfiguration(diagnostic: Bool) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = diagnostic ? 25 : 12
        configuration.timeoutIntervalForResource = diagnostic ? 30 : 24 * 60 * 60
        // The listener admits at most 16 clients. Do not silently queue some of
        // them behind URLSession's default six HTTP/1.1 connections per host.
        configuration.httpMaximumConnectionsPerHost = diagnostic ? 2 : 16
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }

    public func observe(_ observer: @escaping (LocalWebSocketProxyState, LocalWebSocketProxyEndpoint?) -> Void) {
        self.queue.async {
            self.observer = observer
            observer(self.state, self.endpoint)
        }
    }

    public func start() {
        self.queue.async { self.startOnQueue() }
    }

    public func setDatacenterSeeds(_ addresses: [Int: [String]], testing: Bool) {
        self.queue.async { self.datacenterRoutes.configure(addresses, testing: testing) }
    }

    public func beginDiagnostics(russian: Bool, datacenterId: Int? = nil, datacenterIPs: [Int: [String]] = [:], testing: Bool = false, completion: @escaping (String) -> Void) {
        self.queue.async {
            self.stopDiagnosticCapture()
            self.diagnosticLog.start()
            self.diagnosticProbeStarted = false
            self.diagnosticDatacenterIPs = datacenterIPs.filter { (1...5).contains($0.key) }.mapValues { Array($0.filter(ProxyDiagnosticLog.publicIPv4).prefix(1)) }
            self.diagnosticSession = URLSession(configuration: Self.sessionConfiguration(diagnostic: true), delegate: self, delegateQueue: nil)
            self.diagnosticLog.record(.snapshot, fields: [.httpSlots: self.session.configuration.httpMaximumConnectionsPerHost])
            self.startDiagnosticConnection(host: "www.apple.com", tls: false, control: true)
            self.startDiagnosticConnection(host: "www.apple.com", tls: true, control: true)
            if let dc = datacenterId, (1...5).contains(dc) {
                self.diagnosticProbeStarted = true
                self.startDiagnosticBatch(host: "kws\(dc).web.telegram.org", path: testing ? "/apiws_test" : "/apiws")
            }
            self.diagnosticLog.record(.snapshot, fields: [.ready: self.endpoint == nil ? 0 : 1, .clients: self.clients.count])
            for bridge in self.clients.values {
                bridge.diagnosticSnapshot()
                if let task = bridge.webSocket {
                    self.rememberTask(task, connection: bridge.diagnosticId, attempt: bridge.diagnosticAttempt, session: bridge.taskSession)
                }
            }
            let monitor = NWPathMonitor()
            let capture = self.diagnosticLog.capture
            self.diagnosticPath = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self, self.diagnosticLog.capture == capture else { return }
                let status: Int
                switch path.status { case .satisfied: status = 1; case .unsatisfied: status = 0; case .requiresConnection: status = 2; @unknown default: status = -1 }
                self.diagnosticLog.record(.pathChanged, fields: [.status: status, .wifi: path.usesInterfaceType(.wifi) ? 1 : 0, .cellular: path.usesInterfaceType(.cellular) ? 1 : 0, .wired: path.usesInterfaceType(.wiredEthernet) ? 1 : 0, .other: path.usesInterfaceType(.other) ? 1 : 0, .expensive: path.isExpensive ? 1 : 0, .constrained: path.isConstrained ? 1 : 0, .supportsIPv4: path.supportsIPv4 ? 1 : 0, .supportsIPv6: path.supportsIPv6 ? 1 : 0, .supportsDNS: path.supportsDNS ? 1 : 0])
            }
            monitor.start(queue: self.queue)
            let expiry = DispatchWorkItem { [weak self] in self?.stopDiagnosticCapture() }
            self.diagnosticExpiry = expiry
            self.queue.asyncAfter(deadline: .now() + 300, execute: expiry)
            completion(self.diagnosticLog.report(russian: russian))
        }
    }

    public func diagnosticReport(russian: Bool, completion: @escaping (String) -> Void) {
        self.queue.async {
            self.diagnosticLog.record(.snapshot, fields: [.ready: self.endpoint == nil ? 0 : 1, .clients: self.clients.count])
            for bridge in self.clients.values { bridge.diagnosticSnapshot() }
            completion(self.diagnosticLog.report(russian: russian))
        }
    }

    public func clearDiagnostics() {
        self.queue.async {
            self.stopDiagnosticCapture()
            self.diagnosticLog.clear()
        }
    }

    private func stopDiagnosticCapture() {
        self.diagnosticExpiry?.cancel()
        self.diagnosticExpiry = nil
        self.diagnosticPath?.cancel()
        self.diagnosticPath = nil
        self.diagnosticDNSTimeout?.cancel()
        self.diagnosticDNSTimeout = nil
        for (_, (connection, timeout)) in self.diagnosticConnections {
            timeout.cancel()
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        self.diagnosticConnections.removeAll()
        for (key, (task, timeout, _)) in self.diagnosticProbes {
            timeout.cancel()
            self.diagnosticLog.record(.probeCancelled, stage: .webSocketConnect, attempt: self.diagnosticContexts[key]?.attempt ?? 0, host: task.originalRequest?.url?.host, fields: [.probe: 1])
            task.cancel(with: .goingAway, reason: nil)
        }
        self.diagnosticProbes.removeAll()
        self.diagnosticSession?.invalidateAndCancel()
        self.diagnosticSession = nil
        self.diagnosticDatacenterIPs.removeAll()
        self.diagnosticLog.stop()
    }

    private func rememberTask(_ task: URLSessionWebSocketTask, connection: Int, attempt: Int, probe: Bool = false, session: URLSession? = nil) {
        let id = ProxyTaskKey(session ?? self.session, task)
        if self.diagnosticContexts[id] == nil { self.diagnosticContextOrder.append(id) }
        self.diagnosticContexts[id] = ProxyDiagnosticContext(connection: connection, attempt: attempt, capture: self.diagnosticLog.capture, probe: probe)
        while self.diagnosticContextOrder.count > 256 {
            self.diagnosticContexts.removeValue(forKey: self.diagnosticContextOrder.removeFirst())
        }
        if !probe, self.diagnosticLog.recording, !self.diagnosticProbeStarted, let host = ProxyDiagnosticLog.safeHost(task.originalRequest?.url?.host) {
            self.diagnosticProbeStarted = true
            self.startDiagnosticBatch(host: host, path: task.originalRequest?.url?.path == "/apiws_test" ? "/apiws_test" : "/apiws")
        }
    }

    private func startDiagnosticBatch(host: String, path: String) {
        let primary = host.replacingOccurrences(of: "-1.web.telegram.org", with: ".web.telegram.org")
        self.startDiagnosticDNS(host: primary)
        self.startDiagnosticConnection(host: primary, tls: false)
        self.startDiagnosticConnection(host: primary, tls: true)
        if let dc = Int(primary.dropFirst(3).prefix(1)), let ip = self.diagnosticDatacenterIPs[dc]?.first {
            self.startDiagnosticConnection(host: primary, tls: false, ip: ip)
            self.startDiagnosticConnection(host: primary, tls: true, ip: ip)
        }
        self.startDiagnosticProbe(host: primary, path: path, attempt: 1)
        self.startDiagnosticProbe(host: primary.replacingOccurrences(of: ".web.telegram.org", with: "-1.web.telegram.org"), path: path, attempt: 2)
    }

    private func startDiagnosticDNS(host: String) {
        guard !self.diagnosticDNSInFlight else {
            self.diagnosticLog.record(.snapshot, stage: .dns, fields: [.probe: 1, .preexisting: 1])
            return
        }
        self.diagnosticDNSInFlight = true
        let capture = self.diagnosticLog.capture
        let startedAt = ProcessInfo.processInfo.systemUptime
        self.diagnosticLog.record(.probeStarted, stage: .dns, host: host, fields: [.probe: 1, .deadlineMs: 15000])
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.diagnosticLog.capture == capture else { return }
            self.diagnosticDNSTimeout = nil
            self.diagnosticLog.record(.deadlineExpired, stage: .dns, host: host, fields: [.probe: 1, .deadlineMs: 15000])
        }
        self.diagnosticDNSTimeout = timeout
        self.queue.asyncAfter(deadline: .now() + 15, execute: timeout)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            hints.ai_protocol = IPPROTO_TCP
            var addresses: UnsafeMutablePointer<addrinfo>?
            let result = getaddrinfo(host, "443", &hints, &addresses)
            var ipv4 = 0
            var ipv6 = 0
            var current = addresses
            for _ in 0..<64 {
                guard let address = current else { break }
                if address.pointee.ai_family == AF_INET { ipv4 += 1 }
                if address.pointee.ai_family == AF_INET6 { ipv6 += 1 }
                current = address.pointee.ai_next
            }
            if let addresses { freeaddrinfo(addresses) }
            let fields: [ProxyDiagnosticField: Int] = [.probe: 1, .status: Int(result), .ipv4: ipv4, .ipv6: ipv6, .elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))]
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.diagnosticDNSInFlight = false
                guard self.diagnosticLog.capture == capture, self.diagnosticDNSTimeout != nil else { return }
                self.diagnosticDNSTimeout?.cancel()
                self.diagnosticDNSTimeout = nil
                self.diagnosticLog.record(result == 0 ? .probeOpened : .probeFailed, stage: .dns, host: host, fields: fields)
            }
        }
    }

    private func startDiagnosticConnection(host: String, tls: Bool, ip: String? = nil, control: Bool = false) {
        guard ProxyDiagnosticLog.safeHost(host) != nil else { return }
        if let ip, !ProxyDiagnosticLog.publicIPv4(ip) { return }
        let options: NWProtocolTLS.Options?
        if tls {
            let value = NWProtocolTLS.Options()
            // Explicit SNI; default system certificate/hostname verification.
            sec_protocol_options_set_tls_server_name(value.securityProtocolOptions, host)
            options = value
        } else { options = nil }
        let parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        let connection = NWConnection(host: NWEndpoint.Host(ip ?? host), port: 443, using: parameters)
        let id = UUID()
        let capture = self.diagnosticLog.capture
        let stage: ProxyDiagnosticStage = tls ? .tls : .tcp
        let startedAt = ProcessInfo.processInfo.systemUptime
        let base: [ProxyDiagnosticField: Int] = [.probe: 1, .deadlineMs: 30000, .control: control ? 1 : 0, .directIP: ip == nil ? 0 : 1]
        self.diagnosticLog.record(.probeStarted, stage: stage, host: host, fields: base)
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let (connection, _) = self.diagnosticConnections.removeValue(forKey: id) else { return }
            var fields = base
            fields[.elapsedMs] = max(0, Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))
            self.diagnosticLog.record(.deadlineExpired, stage: stage, host: host, fields: fields)
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        self.diagnosticConnections[id] = (connection, timeout)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.diagnosticLog.capture == capture, self.diagnosticConnections[id] != nil else { return }
            let elapsed = max(0, Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))
            var fields = base
            fields[.elapsedMs] = elapsed
            switch state {
            case .ready:
                self.diagnosticLog.record(.probeOpened, stage: stage, host: host, fields: fields)
            case let .failed(error):
                self.diagnosticLog.record(.probeFailed, stage: stage, host: host, fields: fields, error: error)
            case let .waiting(error):
                self.diagnosticLog.record(.operationFailed, stage: stage, host: host, fields: fields, error: error)
                return
            default: return
            }
            self.diagnosticConnections.removeValue(forKey: id)?.1.cancel()
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        self.queue.asyncAfter(deadline: .now() + 30, execute: timeout)
        connection.start(queue: self.queue)
    }

    private func startDiagnosticProbe(host: String, path: String, attempt: Int) {
        guard ProxyDiagnosticLog.safeHost(host) != nil, let session = self.diagnosticSession, let url = URL(string: "wss://\(host)\(path)") else { return }
        let task = session.webSocketTask(with: url, protocols: ["binary"])
        self.rememberTask(task, connection: 0, attempt: attempt, probe: true, session: session)
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishDiagnosticProbe(task, session: session, opened: false, error: URLError(.timedOut), deadline: true)
        }
        self.diagnosticProbes[ProxyTaskKey(session, task)] = (task, timeout, ProcessInfo.processInfo.systemUptime)
        self.diagnosticLog.record(.probeStarted, stage: .webSocketConnect, attempt: attempt, host: host, fields: [.probe: 1, .deadlineMs: 30000])
        self.queue.asyncAfter(deadline: .now() + 30, execute: timeout)
        task.resume()
    }

    private func finishDiagnosticProbe(_ task: URLSessionWebSocketTask, session: URLSession, opened: Bool, error: Error? = nil, deadline: Bool = false) {
        let key = ProxyTaskKey(session, task)
        guard let (_, timeout, start) = self.diagnosticProbes.removeValue(forKey: key), let context = self.diagnosticContexts[key] else { return }
        timeout.cancel()
        let fields: [ProxyDiagnosticField: Int] = [.probe: 1, .elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1000)), .deadlineMs: 30000]
        self.diagnosticLog.record(deadline ? .deadlineExpired : (opened ? .probeOpened : .probeFailed), stage: .webSocketConnect, attempt: context.attempt, host: task.originalRequest?.url?.host, fields: fields, error: error)
        // A probe never sends an MTProto header, account data or message payload.
        task.cancel(with: .goingAway, reason: nil)
    }

    public func stop(suspended: Bool = false) {
        self.queue.async {
            self.routePath?.cancel()
            self.routePath = nil
            self.datacenterRoutes.clearRejected()
            self.listener?.cancel()
            self.listener = nil
            for client in Array(self.clients.values) { client.close() }
            self.clients.removeAll()
            self.endpoint = nil
            self.datacenterRoutes.resetPreferences()
            self.stopDiagnosticCapture()
            self.statisticsUpdate?.cancel()
            self.statisticsUpdate = nil
            self.publish(suspended ? .suspended : .stopped)
        }
    }

    private func startOnQueue() {
        guard self.listener == nil else { return }
        self.datacenterRoutes.clearRejected()
        self.diagnosticLog.record(.listenerStarting)
        self.lastFailure = nil
        self.sentBytes = 0
        self.receivedBytes = 0
        var secretBytes = Data(count: 16)
        let randomStatus = secretBytes.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { self.publish(.failed); return }
        let secret = secretBytes
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            self.routePath?.cancel()
            let routeMonitor = NWPathMonitor()
            self.routePath = routeMonitor
            routeMonitor.pathUpdateHandler = { [weak self, weak routeMonitor] _ in
                guard let self, let routeMonitor, self.routePath === routeMonitor else { return }
                self.datacenterRoutes.clearRejected()
            }
            routeMonitor.start(queue: self.queue)
            self.publish(.starting)
            listener.stateUpdateHandler = { [weak self, weak listener] value in
                guard let self, let listener, self.listener === listener else { return }
                switch value {
                case .ready:
                    guard let port = listener.port else { self.failListener(); return }
                    self.endpoint = LocalWebSocketProxyEndpoint(port: Int32(port.rawValue), secret: Data([0xdd]) + secret)
                    self.diagnosticLog.record(.listenerReady)
                    self.publish(.listening)
                case .failed: self.failListener()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.clients.count < 16 else { connection.cancel(); return }
                let id = UUID()
                self.diagnosticSequence += 1
                let diagnosticId = self.diagnosticSequence
                self.diagnosticLog.record(.clientAccepted, stage: .localHandshake, connection: diagnosticId)
                let bridge = LocalWebSocketBridge(connection: connection, secret: secret, session: self.session, queue: self.queue, routeBook: self.datacenterRoutes, diagnostics: self.diagnosticLog, diagnosticId: diagnosticId, taskStarted: { [weak self] session, task, attempt in
                    self?.rememberTask(task, connection: diagnosticId, attempt: attempt, session: session)
                }, opened: { [weak self] milliseconds in
                    self?.publish(.connected, milliseconds: milliseconds)
                }, failed: { [weak self] failure in
                    guard let self else { return }
                    self.lastFailure = failure
                    self.publish(self.state.phase, milliseconds: self.state.handshakeMilliseconds)
                }, transferred: { [weak self] sent, received in
                    guard let self else { return }
                    self.sentBytes += Int64(sent)
                    self.receivedBytes += Int64(received)
                    self.scheduleStatisticsUpdate()
                }, closed: { [weak self] in
                    guard let self else { return }
                    self.clients.removeValue(forKey: id)
                    if self.listener != nil {
                        let connected = self.clients.values.contains(where: { $0.isConnected })
                        self.publish(connected ? .connected : .listening, milliseconds: self.state.handshakeMilliseconds)
                    }
                })
                self.clients[id] = bridge
                self.publish(self.state.phase, milliseconds: self.state.handshakeMilliseconds)
                bridge.start()
            }
            listener.start(queue: self.queue)
        } catch {
            self.diagnosticLog.record(.listenerFailed, error: error)
            self.publish(.failed)
        }
    }

    private func failListener() {
        self.routePath?.cancel()
        self.routePath = nil
        self.datacenterRoutes.clearRejected()
        self.diagnosticLog.record(.listenerFailed)
        self.listener?.cancel()
        self.listener = nil
        self.endpoint = nil
        for client in Array(self.clients.values) { client.close() }
        self.publish(.failed)
    }

    private func publish(_ phase: LocalWebSocketProxyState.Phase, milliseconds: Int? = nil) {
        self.state = LocalWebSocketProxyState(phase: phase, activeConnections: self.clients.count, handshakeMilliseconds: milliseconds, lastFailure: self.lastFailure, sentBytes: self.sentBytes, receivedBytes: self.receivedBytes, routes: Array(Set(self.clients.values.compactMap { $0.activeRouteDescription })).sorted())
        self.observer?(self.state, self.endpoint)
    }

    private func scheduleStatisticsUpdate() {
        guard self.statisticsUpdate == nil else { return }
        let update = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.statisticsUpdate = nil
            self.publish(self.state.phase, milliseconds: self.state.handshakeMilliseconds)
        }
        self.statisticsUpdate = update
        self.queue.asyncAfter(deadline: .now() + 0.5, execute: update)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let host = ProxyDiagnosticLog.safeHost(challenge.protectionSpace.host) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let key = ProxyTaskKey(session, task)
        self.queue.async { [weak self] in
            guard let self else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let context = self.diagnosticLog.recording ? self.diagnosticContexts[key] : nil
            let isRealAttempt = self.clients.values.contains { $0.webSocket === task }
            let routeGeneration = self.datacenterRoutes.rejectionGeneration
            guard context != nil || isRealAttempt else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            // Evaluate for diagnosis only. The session independently applies its normal
            // certificate, hostname and App Transport Security checks afterwards.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var trustError: CFError?
                let valid = SecTrustEvaluateWithError(trust, &trustError)
                let certificates: [SecCertificate]
                if #available(iOS 15.0, macOS 12.0, *) {
                    certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
                } else {
                    certificates = (0..<SecTrustGetCertificateCount(trust)).compactMap { SecTrustGetCertificateAtIndex(trust, $0) }
                }
                let fingerprint = certificates.first.map { Handshake.sha256(SecCertificateCopyData($0) as Data) }
                let errorCode = trustError.map { CFErrorGetCode($0) }
                let certificateCount = certificates.count
                guard let self else { completionHandler(.performDefaultHandling, nil); return }
                self.queue.async { [weak self] in
                    if let self {
                        if let context, context.capture == self.diagnosticLog.capture {
                            self.diagnosticLog.recordTrust(context: context, host: host, fingerprint: fingerprint,
                                                           certificateCount: certificateCount, valid: valid, errorCode: errorCode)
                        }
                        if !valid, errorCode == Int(errSecHostNameMismatch), routeGeneration == self.datacenterRoutes.rejectionGeneration {
                            self.clients.values.first(where: { $0.webSocket === task })?.recordHostnameMismatch(task: task, host: host)
                        }
                    }
                    completionHandler(.performDefaultHandling, nil)
                }
            }
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol negotiatedProtocol: String?) {
        self.queue.async {
            if self.diagnosticProbes[ProxyTaskKey(session, webSocketTask)] != nil {
                self.finishDiagnosticProbe(webSocketTask, session: session, opened: true)
                return
            }
            self.clients.values.first(where: { $0.webSocket === webSocketTask })?.didOpen()
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        self.queue.async {
            if self.diagnosticProbes[ProxyTaskKey(session, webSocketTask)] != nil {
                self.finishDiagnosticProbe(webSocketTask, session: session, opened: false)
                return
            }
            if let context = self.diagnosticContexts[ProxyTaskKey(session, webSocketTask)], context.capture == self.diagnosticLog.capture, !context.probe {
                self.diagnosticLog.record(.connectionClosed, stage: .forwarding, connection: context.connection, attempt: context.attempt, fields: [.closeCode: closeCode.rawValue])
            }
            self.clients.values.first(where: { $0.webSocket === webSocketTask })?.failedToConnect()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.queue.async {
            if let context = self.diagnosticContexts[ProxyTaskKey(session, task)], context.capture == self.diagnosticLog.capture {
                self.diagnosticLog.record(.taskCompleted, stage: .webSocketConnect, connection: context.connection, attempt: context.attempt, fields: [.probe: context.probe ? 1 : 0], error: error)
            }
            if let task = task as? URLSessionWebSocketTask, self.diagnosticProbes[ProxyTaskKey(session, task)] != nil {
                self.finishDiagnosticProbe(task, session: session, opened: false, error: error)
                return
            }
            self.clients.values.first(where: { $0.webSocket === task })?.failedToConnect(error: error)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.queue.async {
            guard let context = self.diagnosticContexts[ProxyTaskKey(session, task)], context.capture == self.diagnosticLog.capture else { return }
            if metrics.transactionMetrics.isEmpty {
                self.diagnosticLog.record(.metricsUnavailable, stage: .webSocketConnect, connection: context.connection, attempt: context.attempt, fields: [.probe: context.probe ? 1 : 0])
            }
            for value in metrics.transactionMetrics.prefix(4) {
                self.diagnosticLog.timing(stage: .dns, start: value.domainLookupStartDate, end: value.domainLookupEndDate, reused: value.isReusedConnection, context: context)
                self.diagnosticLog.timing(stage: .tcp, start: value.connectStartDate, end: value.connectEndDate, reused: value.isReusedConnection, context: context)
                self.diagnosticLog.timing(stage: .tls, start: value.secureConnectionStartDate, end: value.secureConnectionEndDate, reused: value.isReusedConnection, context: context)
                self.diagnosticLog.timing(stage: .http, start: value.requestStartDate, end: value.responseStartDate, reused: value.isReusedConnection, context: context)
                if let response = value.response as? HTTPURLResponse {
                    self.diagnosticLog.record(.metrics, stage: .http, connection: context.connection, attempt: context.attempt, fields: [.probe: context.probe ? 1 : 0, .httpStatus: response.statusCode])
                }
            }
        }
    }

    // Never redirect an obfuscated transport to a different host. TLS uses the
    // system's default trust/hostname checks; no authentication delegate exists.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        self.queue.async {
            if let context = self.diagnosticContexts[ProxyTaskKey(session, task)], context.capture == self.diagnosticLog.capture {
                self.diagnosticLog.record(.operationFailed, stage: .http, connection: context.connection, attempt: context.attempt, fields: [.probe: context.probe ? 1 : 0, .httpStatus: response.statusCode])
            }
        }
        completionHandler(nil)
    }
}

private final class LocalWebSocketBridge {
    let connection: NWConnection
    private let secret: Data
    private let session: URLSession
    private let queue: DispatchQueue
    private let opened: (Int) -> Void
    private let failed: (LocalWebSocketProxyFailure) -> Void
    private let transferred: (Int, Int) -> Void
    private let closed: () -> Void
    private let diagnostics: ProxyDiagnosticLog?
    let diagnosticId: Int
    var diagnosticAttempt: Int { return self.attempt }
    private let taskStarted: (URLSession, URLSessionWebSocketTask, Int) -> Void
    private var diagnosticStage: ProxyDiagnosticStage = .localHandshake
    private var stageStartedAt = ProcessInfo.processInfo.systemUptime
    private var totalSent = 0
    private var totalReceived = 0
    private var sawClientData = false
    private var sawServerData = false
    private var crypto: CryptoCtx?
    private var splitter: MsgSplitter?
    private var relayInit = Data()
    private let routeBook: DatacenterWebSocketRoutes
    private var destination: DatacenterWebSocketDestination?
    private var routes: [DatacenterWebSocketRoute] = []
    private var currentRoute: DatacenterWebSocketRoute?
    private var tunnel: DatacenterWebSocketTunnel?
    private var tunnelSession: URLSession?
    var taskSession: URLSession { return self.tunnelSession ?? self.session }
    private var path = "/apiws"
    private var attempt = 0
    private var startedAt = Date()
    private var didSendHandshake = false
    private var isClosed = false
    private var timeout: DispatchWorkItem?
    private(set) var webSocket: URLSessionWebSocketTask?
    var isConnected: Bool { return self.didSendHandshake && !self.isClosed }
    var activeRouteDescription: String? {
        guard self.isConnected, let route = self.currentRoute else { return nil }
        return route.host + " → " + (route.address ?? "DNS")
    }

    init(connection: NWConnection, secret: Data, session: URLSession, queue: DispatchQueue, routeBook: DatacenterWebSocketRoutes = DatacenterWebSocketRoutes(), diagnostics: ProxyDiagnosticLog? = nil, diagnosticId: Int = 0, taskStarted: @escaping (URLSession, URLSessionWebSocketTask, Int) -> Void = { _, _, _ in }, opened: @escaping (Int) -> Void, failed: @escaping (LocalWebSocketProxyFailure) -> Void, transferred: @escaping (Int, Int) -> Void, closed: @escaping () -> Void) {
        self.connection = connection
        self.secret = secret
        self.session = session
        self.queue = queue
        self.routeBook = routeBook
        self.opened = opened
        self.failed = failed
        self.transferred = transferred
        self.closed = closed
        self.diagnostics = diagnostics
        self.diagnosticId = diagnosticId
        self.taskStarted = taskStarted
    }

    private func record(_ event: ProxyDiagnosticEvent, stage: ProxyDiagnosticStage? = nil, fields: [ProxyDiagnosticField: Int] = [:], error: Error? = nil) {
        var fields = fields
        if self.currentRoute?.address != nil { fields[.directIP] = 1 }
        if self.currentRoute?.address == "149.154.167.220" { fields[.sharedAddress] = 1 }
        if self.currentRoute?.tls12Only == true { fields[.tls12Only] = 1 }
        if self.currentRoute?.splitTLS == true { fields[.splitTLS] = 1 }
        self.diagnostics?.record(event, stage: stage ?? self.diagnosticStage, connection: self.diagnosticId, attempt: self.attempt, host: self.currentRoute?.host, fields: fields, error: error)
    }

    func diagnosticSnapshot() {
        self.record(.snapshot, fields: [.connected: self.isConnected ? 1 : 0, .elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - self.stageStartedAt) * 1000)), .sentBytes: self.totalSent, .receivedBytes: self.totalReceived, .preexisting: 1])
    }

    func start() {
        self.connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case let .failed(error): self.record(.operationFailed, stage: .clientRead, error: error); self.close(failure: .localRead)
            case .cancelled: self.close()
            default: break
            }
        }
        self.connection.start(queue: self.queue)
        self.setTimeout()
        self.connection.receive(minimumIncompleteLength: 64, maximumLength: 64) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            self.record(.handshakeReceived, fields: [.bytes: data?.count ?? 0], error: error)
            guard error == nil, !complete, let data else { self.close(failure: .localRead); return }
            guard let handshake = Handshake.tryHandshake(handshake: data, secret: self.secret) else { self.record(.handshakeRejected); self.close(failure: .handshake); return }
            var dc = handshake.dcId
            if dc >= 10000 { dc -= 10000; self.path = "/apiws_test" }
            guard (1...5).contains(dc) || dc == 203 else { self.record(.datacenterRejected); self.close(failure: .datacenter); return }
            self.record(.handshakeValid, fields: [.dc: dc, .media: handshake.isMedia ? 1 : 0, .test: self.path == "/apiws_test" ? 1 : 0])
            let destination = DatacenterWebSocketDestination(dc: dc, media: handshake.isMedia, testing: self.path == "/apiws_test")
            self.destination = destination
            self.routes = self.routeBook.candidates(destination)
            do {
                self.relayInit = try Handshake.generateRelayInit(protoTag: handshake.protoTag, dcIdx: handshake.isMedia ? -dc : dc)
                self.crypto = try Handshake.buildCryptoCtx(clientDecPrekeyIv: handshake.clientDecPrekeyIv, secret: self.secret, relayInit: self.relayInit)
                let proto = handshake.protoTag == ProtocolConstants.protoTagAbridged ? ProtocolConstants.protoAbridgedInt : (handshake.protoTag == ProtocolConstants.protoTagIntermediate ? ProtocolConstants.protoIntermediateInt : ProtocolConstants.protoPaddedIntermediateInt)
                self.splitter = MsgSplitter(proto: proto)
                self.connectNextRoute()
            } catch { self.record(.cryptoFailed); self.close(failure: .crypto) }
        }
    }

    private func connectNextRoute() {
        guard !self.isClosed, !self.didSendHandshake, self.attempt < self.routes.count else { self.close(); return }
        self.cancelWebSocket()
        var selected: DatacenterWebSocketRoute?
        while self.attempt < self.routes.count {
            let candidate = self.routes[self.attempt]
            self.attempt += 1
            self.currentRoute = candidate
            if self.routeBook.isRejected(candidate, testing: self.destination?.testing ?? false) {
                self.record(.routeSkipped, fields: [.status: 1])
            } else {
                selected = candidate
                break
            }
        }
        guard let route = selected else { self.close(); return }
        self.currentRoute = route
        guard let url = URL(string: "wss://\(route.host)\(self.path)") else { self.close(); return }
        self.startedAt = Date()
        self.diagnosticStage = .webSocketConnect
        self.stageStartedAt = ProcessInfo.processInfo.systemUptime
        self.record(.attemptStarted, fields: [.deadlineMs: 5000])
        self.setTimeout(webSocketAttempt: true)
        if let address = route.address {
            guard #available(iOS 17.0, macOS 14.0, *),
                  let tunnel = DatacenterWebSocketTunnel(host: route.host, address: address, queue: self.queue, splitTLS: route.splitTLS) else {
                self.failedToConnect(error: URLError(.cannotConnectToHost))
                return
            }
            self.tunnel = tunnel
            if self.diagnostics?.recording == true { tunnel.enableSNIDiagnostics() }
            let tunnelAttempt = self.attempt
            let tunnelCapture = self.diagnostics?.capture
            tunnel.onDiagnostic = { [weak self, weak tunnel] step, error in
                guard let self, let tunnel, self.tunnel === tunnel, self.attempt == tunnelAttempt, self.diagnostics?.capture == tunnelCapture else { return }
                self.record(.tunnelState, stage: .tcp, fields: [.tunnelStep: step], error: error)
            }
            tunnel.start { [weak self, weak tunnel] port in
                guard let self, let tunnel, self.tunnel === tunnel, !self.isClosed else { return }
                guard let port else { self.failedToConnect(error: URLError(.cannotConnectToHost)); return }
                self.tunnelSession = tunnel.session(on: port, basedOn: self.session, tls12Only: route.tls12Only)
                self.startWebSocket(url)
            }
        } else {
            self.startWebSocket(url)
        }
    }

    private func startWebSocket(_ url: URL) {
        let session = self.taskSession
        let task = session.webSocketTask(with: url, protocols: ["binary"])
        task.maximumMessageSize = ProtocolConstants.maximumBufferedBytes
        self.webSocket = task
        self.taskStarted(session, task, self.attempt)
        task.resume()
    }

    func recordHostnameMismatch(task: URLSessionTask, host: String) {
        guard self.webSocket === task, let route = self.currentRoute,
              route.host.caseInsensitiveCompare(host) == .orderedSame,
              let destination = self.destination else { return }
        self.routeBook.rejectHostnameMismatch(route, testing: destination.testing)
    }

    private func cancelWebSocket() {
        self.webSocket?.cancel(with: .goingAway, reason: nil)
        self.webSocket = nil
        self.tunnelSession?.invalidateAndCancel()
        self.tunnelSession = nil
        self.tunnel?.stop()
        self.tunnel = nil
    }

    func didOpen() {
        guard !self.isClosed, !self.didSendHandshake, let task = self.webSocket else { return }
        self.didSendHandshake = true
        self.timeout?.cancel()
        self.opened(max(0, Int(Date().timeIntervalSince(self.startedAt) * 1000)))
        self.record(.webSocketOpened, fields: [.elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - self.stageStartedAt) * 1000))])
        self.diagnosticStage = .relayWrite
        self.stageStartedAt = ProcessInfo.processInfo.systemUptime
        task.send(.data(self.relayInit)) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed else { return }
                if error != nil { self.record(.operationFailed, error: error); self.close(failure: .classify(error, fallback: .webSocketWrite)); return }
                self.record(.relaySent, fields: [.bytes: self.relayInit.count])
                self.diagnosticStage = .forwarding
                self.stageStartedAt = ProcessInfo.processInfo.systemUptime
                self.readClient()
                self.readWebSocket()
            }
        }
    }

    func failedToConnect(error: Error? = nil) {
        guard !self.isClosed else { return }
        self.record(.operationFailed, fields: [.elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - self.stageStartedAt) * 1000))], error: error)
        let failure = LocalWebSocketProxyFailure.classify(error, fallback: self.didSendHandshake ? .closed : .upgrade)
        self.failed(failure)
        if self.didSendHandshake { self.close() } else { self.connectNextRoute() }
    }

    private func readClient() {
        guard !self.isClosed else { return }
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            if error != nil { self.record(.operationFailed, stage: .clientRead, error: error) }
            guard error == nil else { self.close(failure: .localRead); return }
            if complete { self.close(); return }
            guard let crypto = self.crypto, let splitter = self.splitter else { self.close(failure: .crypto); return }
            guard let data, !data.isEmpty else { self.close(); return }
            if !self.sawClientData { self.sawClientData = true; self.record(.firstClientData, stage: .clientRead, fields: [.bytes: data.count]) }
            do {
                // Only transport obfuscation is translated. Telegram message and
                // call E2E ciphertext is neither decrypted nor inspected here.
                let plain = try crypto.cltDec.update(data)
                let relay = try crypto.tgEnc.update(plain)
                let packets = try splitter.split(relay, plain: plain)
                self.sendPackets(packets, index: 0)
            } catch { self.record(.packetRejected); self.close(failure: .packet) }
        }
    }

    private func sendPackets(_ packets: [Data], index: Int) {
        guard !self.isClosed, let task = self.webSocket else { return }
        guard index < packets.count else { self.readClient(); return }
        task.send(.data(packets[index])) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed else { return }
                if error != nil { self.record(.operationFailed, stage: .serverWrite, error: error); self.close(failure: .classify(error, fallback: .webSocketWrite)) }
                else {
                    self.totalSent += packets[index].count
                    self.transferred(packets[index].count, 0)
                    self.sendPackets(packets, index: index + 1)
                }
            }
        }
    }

    private func readWebSocket() {
        guard !self.isClosed, let task = self.webSocket else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed, let crypto = self.crypto else { return }
                let data: Data
                switch result {
                case let .success(.data(value)): data = value
                case let .failure(error): self.record(.operationFailed, stage: .serverRead, error: error); self.close(failure: .classify(error, fallback: .webSocketRead)); return
                default: self.close(failure: .webSocketRead); return
                }
                if data.isEmpty { self.readWebSocket(); return }
                if !self.sawServerData {
                    self.sawServerData = true
                    self.record(.firstServerData, stage: .serverRead, fields: [.bytes: data.count])
                    if let destination = self.destination, let route = self.currentRoute {
                        self.routeBook.receivedData(on: route, for: destination)
                    }
                }
                do {
                    let output = try crypto.cltEnc.update(crypto.tgDec.update(data))
                    self.connection.send(content: output, completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        guard !self.isClosed else { return }
                        if error != nil { self.record(.operationFailed, stage: .clientWrite, error: error); self.close(failure: .localWrite) }
                        else {
                            self.totalReceived += data.count
                            self.transferred(0, data.count)
                            self.readWebSocket()
                        }
                    })
                } catch { self.record(.cryptoFailed, stage: .clientWrite); self.close(failure: .crypto) }
            }
        }
    }

    private func setTimeout(webSocketAttempt: Bool = false) {
        self.timeout?.cancel()
        let attempt = self.attempt
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosed, self.attempt == attempt, !self.didSendHandshake else { return }
            self.record(.deadlineExpired, stage: webSocketAttempt ? .webSocketConnect : .localHandshake, fields: [.deadlineMs: webSocketAttempt ? 5000 : 15000, .elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - self.stageStartedAt) * 1000))])
            if webSocketAttempt {
                self.failed(.webSocketTimeout)
                self.connectNextRoute()
            } else { self.close(failure: .localHandshakeTimeout) }
        }
        self.timeout = timeout
        self.queue.asyncAfter(deadline: .now() + (webSocketAttempt ? 5 : 15), execute: timeout)
    }

    func close(failure: LocalWebSocketProxyFailure? = nil) {
        guard !self.isClosed else { return }
        self.isClosed = true
        self.record(.connectionClosed, fields: [.sentBytes: self.totalSent, .receivedBytes: self.totalReceived, .elapsedMs: max(0, Int((ProcessInfo.processInfo.systemUptime - self.stageStartedAt) * 1000))])
        if let failure { self.failed(failure) }
        self.timeout?.cancel()
        self.connection.stateUpdateHandler = nil
        self.connection.cancel()
        self.cancelWebSocket()
        self.crypto = nil
        self.splitter = nil
        self.closed()
    }
}
