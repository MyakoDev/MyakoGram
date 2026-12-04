import Foundation
import Network
import Security

public struct LocalWebSocketProxyEndpoint: Equatable {
    public let port: Int32
    public let secret: Data
}

public struct LocalWebSocketProxyState: Equatable {
    public enum Phase: String { case stopped, starting, listening, connected, failed, suspended }
    public let phase: Phase
    // Time to establish the last TLS/WebSocket connection, not a Telegram RTT.
    public let handshakeMilliseconds: Int?
    public let lastFailure: LocalWebSocketProxyFailure?
    public let sentBytes: Int64
    public let receivedBytes: Int64
}

// Fixed codes only. Never retain error descriptions, URLs, payloads or secrets.
public enum LocalWebSocketProxyFailure: String {
    case handshake, datacenter, crypto, packet, localRead, localWrite
    case timeout, dns, tls, network, upgrade, closed, webSocketRead, webSocketWrite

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
    private var state = LocalWebSocketProxyState(phase: .stopped, handshakeMilliseconds: nil, lastFailure: nil, sentBytes: 0, receivedBytes: 0)
    private var lastFailure: LocalWebSocketProxyFailure?
    private var sentBytes: Int64 = 0
    private var receivedBytes: Int64 = 0
    private var statisticsUpdate: DispatchWorkItem?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    public func observe(_ observer: @escaping (LocalWebSocketProxyState, LocalWebSocketProxyEndpoint?) -> Void) {
        self.queue.async {
            self.observer = observer
            observer(self.state, self.endpoint)
        }
    }

    public func start() {
        self.queue.async { self.startOnQueue() }
    }

    public func stop(suspended: Bool = false) {
        self.queue.async {
            self.listener?.cancel()
            self.listener = nil
            for client in Array(self.clients.values) { client.close() }
            self.clients.removeAll()
            self.endpoint = nil
            self.statisticsUpdate?.cancel()
            self.statisticsUpdate = nil
            self.publish(suspended ? .suspended : .stopped)
        }
    }

    private func startOnQueue() {
        guard self.listener == nil else { return }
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
            self.publish(.starting)
            listener.stateUpdateHandler = { [weak self, weak listener] value in
                guard let self, let listener, self.listener === listener else { return }
                switch value {
                case .ready:
                    guard let port = listener.port else { self.failListener(); return }
                    self.endpoint = LocalWebSocketProxyEndpoint(port: Int32(port.rawValue), secret: Data([0xdd]) + secret)
                    self.publish(.listening)
                case .failed: self.failListener()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.clients.count < 16 else { connection.cancel(); return }
                let id = UUID()
                let bridge = LocalWebSocketBridge(connection: connection, secret: secret, session: self.session, queue: self.queue, opened: { [weak self] milliseconds in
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
                bridge.start()
            }
            listener.start(queue: self.queue)
        } catch { self.publish(.failed) }
    }

    private func failListener() {
        self.listener?.cancel()
        self.listener = nil
        self.endpoint = nil
        for client in Array(self.clients.values) { client.close() }
        self.publish(.failed)
    }

    private func publish(_ phase: LocalWebSocketProxyState.Phase, milliseconds: Int? = nil) {
        self.state = LocalWebSocketProxyState(phase: phase, handshakeMilliseconds: milliseconds, lastFailure: self.lastFailure, sentBytes: self.sentBytes, receivedBytes: self.receivedBytes)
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

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol negotiatedProtocol: String?) {
        self.queue.async {
            self.clients.values.first(where: { $0.webSocket === webSocketTask })?.didOpen()
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        self.queue.async {
            self.clients.values.first(where: { $0.webSocket === webSocketTask })?.failedToConnect()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.queue.async {
            self.clients.values.first(where: { $0.webSocket === task })?.failedToConnect(error: error)
        }
    }

    // Never redirect an obfuscated transport to a different host. TLS uses the
    // system's default trust/hostname checks; no authentication delegate exists.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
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
    private var crypto: CryptoCtx?
    private var splitter: MsgSplitter?
    private var relayInit = Data()
    private var domains: [String] = []
    private var path = "/apiws"
    private var attempt = 0
    private var startedAt = Date()
    private var didSendHandshake = false
    private var isClosed = false
    private var timeout: DispatchWorkItem?
    private(set) var webSocket: URLSessionWebSocketTask?
    var isConnected: Bool { return self.didSendHandshake && !self.isClosed }

    init(connection: NWConnection, secret: Data, session: URLSession, queue: DispatchQueue, opened: @escaping (Int) -> Void, failed: @escaping (LocalWebSocketProxyFailure) -> Void, transferred: @escaping (Int, Int) -> Void, closed: @escaping () -> Void) {
        self.connection = connection
        self.secret = secret
        self.session = session
        self.queue = queue
        self.opened = opened
        self.failed = failed
        self.transferred = transferred
        self.closed = closed
    }

    func start() {
        self.connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        self.connection.start(queue: self.queue)
        self.setTimeout()
        self.connection.receive(minimumIncompleteLength: 64, maximumLength: 64) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            guard error == nil, !complete, let data else { self.close(failure: .localRead); return }
            guard let handshake = Handshake.tryHandshake(handshake: data, secret: self.secret) else { self.close(failure: .handshake); return }
            var dc = handshake.dcId
            if dc >= 10000 { dc -= 10000; self.path = "/apiws_test" }
            guard (1...5).contains(dc) || dc == 203 else { self.close(failure: .datacenter); return }
            let domainDc = dc == 203 ? 2 : dc
            self.domains = handshake.isMedia ? ["kws\(domainDc)-1.web.telegram.org", "kws\(domainDc).web.telegram.org"] : ["kws\(domainDc).web.telegram.org", "kws\(domainDc)-1.web.telegram.org"]
            do {
                self.relayInit = try Handshake.generateRelayInit(protoTag: handshake.protoTag, dcIdx: handshake.isMedia ? -dc : dc)
                self.crypto = try Handshake.buildCryptoCtx(clientDecPrekeyIv: handshake.clientDecPrekeyIv, secret: self.secret, relayInit: self.relayInit)
                let proto = handshake.protoTag == ProtocolConstants.protoTagAbridged ? ProtocolConstants.protoAbridgedInt : (handshake.protoTag == ProtocolConstants.protoTagIntermediate ? ProtocolConstants.protoIntermediateInt : ProtocolConstants.protoPaddedIntermediateInt)
                self.splitter = try MsgSplitter(relayInit: self.relayInit, proto: proto)
                self.connectNextDomain()
            } catch { self.close(failure: .crypto) }
        }
    }

    private func connectNextDomain() {
        guard !self.isClosed, self.attempt < self.domains.count else { self.close(); return }
        let domain = self.domains[self.attempt]
        self.attempt += 1
        guard let url = URL(string: "wss://\(domain)\(self.path)") else { self.close(); return }
        self.webSocket?.cancel(with: .goingAway, reason: nil)
        self.startedAt = Date()
        let task = self.session.webSocketTask(with: url, protocols: ["binary"])
        task.maximumMessageSize = ProtocolConstants.maximumBufferedBytes
        self.webSocket = task
        // A timed-out first hostname must not starve the alternate hostname.
        self.setTimeout(webSocketAttempt: true)
        task.resume()
    }

    func didOpen() {
        guard !self.isClosed, !self.didSendHandshake, let task = self.webSocket else { return }
        self.didSendHandshake = true
        self.timeout?.cancel()
        self.opened(max(0, Int(Date().timeIntervalSince(self.startedAt) * 1000)))
        task.send(.data(self.relayInit)) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed else { return }
                if error != nil { self.close(failure: .classify(error, fallback: .webSocketWrite)); return }
                self.readClient()
                self.readWebSocket()
            }
        }
    }

    func failedToConnect(error: Error? = nil) {
        guard !self.isClosed else { return }
        let failure = LocalWebSocketProxyFailure.classify(error, fallback: self.didSendHandshake ? .closed : .upgrade)
        self.failed(failure)
        if self.didSendHandshake { self.close() } else { self.connectNextDomain() }
    }

    private func readClient() {
        guard !self.isClosed else { return }
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            guard error == nil else { self.close(failure: .localRead); return }
            if complete { self.close(); return }
            guard let crypto = self.crypto, let splitter = self.splitter else { self.close(failure: .crypto); return }
            guard let data, !data.isEmpty else { self.close(); return }
            do {
                // Only transport obfuscation is translated. Telegram message and
                // call E2E ciphertext is neither decrypted nor inspected here.
                let packets = try splitter.split(crypto.tgEnc.update(crypto.cltDec.update(data)))
                self.sendPackets(packets, index: 0)
            } catch { self.close(failure: .packet) }
        }
    }

    private func sendPackets(_ packets: [Data], index: Int) {
        guard !self.isClosed, let task = self.webSocket else { return }
        guard index < packets.count else { self.readClient(); return }
        task.send(.data(packets[index])) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed else { return }
                if error != nil { self.close(failure: .classify(error, fallback: .webSocketWrite)) }
                else {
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
                case let .failure(error): self.close(failure: .classify(error, fallback: .webSocketRead)); return
                default: self.close(failure: .webSocketRead); return
                }
                if data.isEmpty { self.readWebSocket(); return }
                do {
                    let output = try crypto.cltEnc.update(crypto.tgDec.update(data))
                    self.connection.send(content: output, completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        guard !self.isClosed else { return }
                        if error != nil { self.close(failure: .localWrite) }
                        else {
                            self.transferred(0, data.count)
                            self.readWebSocket()
                        }
                    })
                } catch { self.close(failure: .crypto) }
            }
        }
    }

    private func setTimeout(webSocketAttempt: Bool = false) {
        self.timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosed else { return }
            if webSocketAttempt { self.failedToConnect(error: URLError(.timedOut)) }
            else { self.close(failure: .timeout) }
        }
        self.timeout = timeout
        self.queue.asyncAfter(deadline: .now() + (webSocketAttempt ? 5 : 15), execute: timeout)
    }

    func close(failure: LocalWebSocketProxyFailure? = nil) {
        guard !self.isClosed else { return }
        self.isClosed = true
        if let failure { self.failed(failure) }
        self.timeout?.cancel()
        self.connection.stateUpdateHandler = nil
        self.connection.cancel()
        self.webSocket?.cancel(with: .goingAway, reason: nil)
        self.webSocket = nil
        self.crypto = nil
        self.splitter = nil
        self.closed()
    }
}
