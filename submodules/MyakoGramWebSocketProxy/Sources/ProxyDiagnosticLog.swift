import Foundation
import Network

// Diagnostic recording is opt-in, memory-only, bounded and expires after five
// minutes. Only typed events, numeric fields and validated Telegram hosts enter
// the log. Never accept payloads, headers, arbitrary strings or NSError text.
enum ProxyDiagnosticStage: String {
    case listener, localHandshake, webSocketConnect, relayWrite, forwarding
    case clientRead, clientWrite, serverRead, serverWrite, dns, tcp, tls, http
}

enum ProxyDiagnosticEvent: String {
    case captureStarted, captureStopped, snapshot, listenerStarting, listenerReady
    case listenerFailed, clientAccepted, handshakeReceived, handshakeValid
    case attemptStarted, deadlineExpired, webSocketOpened, relaySent
    case firstClientData, firstServerData, operationFailed, connectionClosed
    case handshakeRejected, datacenterRejected, cryptoFailed, packetRejected
    case pathChanged, taskCompleted, metrics, metricsUnavailable
    case probeStarted, probeOpened, probeFailed, probeCancelled
}

enum ProxyDiagnosticField: String {
    case deadlineMs, elapsedMs, bytes, sentBytes, receivedBytes, dc, media, test
    case ready, clients, connected, started, finished, durationMs, reused
    case status, wifi, cellular, wired, other, expensive, constrained
    case httpStatus, closeCode, probe, preexisting
    case ipv4, ipv6, binaryProtocol
    case control, directIP, supportsIPv4, supportsIPv6, supportsDNS, httpSlots
}

struct ProxyDiagnosticContext {
    let connection: Int
    let attempt: Int
    let capture: Int
    let probe: Bool
}

final class ProxyDiagnosticLog {
    static let maximumEvents = 256
    static let maximumRetainedResults = 64
    private(set) var recording = false
    private(set) var capture = 0
    private var startedAt = ProcessInfo.processInfo.systemUptime
    private var lines: [String] = []
    private var dropped = 0
    private var retainedResults: [String: String] = [:]
    private var totals: [ProxyDiagnosticEvent: Int] = [:]
    private var seedAttempts = 0
    private var seedReplies = 0
    private var lastTimeout: (ProxyDiagnosticStage, Int, Int)?
    private var slowProbeMilliseconds: Int?

    func start() {
        self.capture += 1
        self.recording = true
        self.startedAt = ProcessInfo.processInfo.systemUptime
        self.lines.removeAll(keepingCapacity: true)
        self.dropped = 0
        self.retainedResults.removeAll(keepingCapacity: true)
        self.totals.removeAll(keepingCapacity: true)
        self.seedAttempts = 0
        self.seedReplies = 0
        self.lastTimeout = nil
        self.slowProbeMilliseconds = nil
        self.record(.captureStarted)
    }

    func stop() {
        self.record(.captureStopped)
        self.recording = false
    }

    func clear() {
        self.recording = false
        self.capture += 1
        self.lines.removeAll(keepingCapacity: false)
        self.dropped = 0
        self.retainedResults.removeAll(keepingCapacity: false)
        self.totals.removeAll(keepingCapacity: false)
        self.seedAttempts = 0
        self.seedReplies = 0
        self.lastTimeout = nil
        self.slowProbeMilliseconds = nil
    }

    static func safeHost(_ host: String?) -> String? {
        guard let host else { return nil }
        if host == "www.apple.com" { return host }
        for dc in 1...5 {
            for suffix in ["", "-1"] where host == "kws\(dc)\(suffix).web.telegram.org" { return host }
        }
        return nil
    }

    static func publicIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        guard bytes.count == 4, parts.count == 4 else { return false }
        for i in 0..<4 where parts[i] != Substring(String(bytes[i])) { return false }
        let a = bytes[0], b = bytes[1], c = bytes[2]
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) { return false }
        if a == 169 && b == 254 { return false }
        if a == 172 && (16...31).contains(b) { return false }
        if a == 192 && (b == 168 || (b == 0 && (c == 0 || c == 2))) { return false }
        if a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100)) { return false }
        if a == 203 && b == 0 && c == 113 { return false }
        return true
    }

    static func safeError(_ error: Error?) -> String {
        if let value = error as? NWError {
            switch value {
            case let .posix(code): return "POSIX(\(code.rawValue))"
            case let .dns(code): return "DNS(\(code))"
            case let .tls(code): return "TLS(\(code))"
            @unknown default: return "NW(other)"
            }
        }
        var current: NSError? = error.map { $0 as NSError }
        var result: [String] = []
        for _ in 0..<4 {
            guard let value = current else { break }
            let domain: String
            switch value.domain {
            case NSURLErrorDomain: domain = "URL"
            case NSPOSIXErrorDomain: domain = "POSIX"
            case NSOSStatusErrorDomain: domain = "OSStatus"
            case "kCFErrorDomainCFNetwork": domain = "CFNetwork"
            default: domain = "other"
            }
            result.append(domain == "other" ? domain : "\(domain)(\(value.code))")
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result.isEmpty ? "none" : result.joined(separator: ">")
    }

    func record(_ event: ProxyDiagnosticEvent, stage: ProxyDiagnosticStage = .listener, connection: Int = 0, attempt: Int = 0, host: String? = nil, fields: [ProxyDiagnosticField: Int] = [:], error: Error? = nil) {
        guard self.recording else { return }
        let milliseconds = max(0, Int((ProcessInfo.processInfo.systemUptime - self.startedAt) * 1000))
        var parts = ["t=\(milliseconds)ms", "c=\(connection)", "a=\(attempt)", event.rawValue, "stage=\(stage.rawValue)"]
        if let host = Self.safeHost(host) { parts.append("host=" + host) }
        for field in fields.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let value = fields[field] { parts.append("\(field.rawValue)=\(value)") }
        }
        if error != nil { parts.append("error=" + Self.safeError(error)) }
        if event == .deadlineExpired, fields[.probe] != 1 { self.lastTimeout = (stage, connection, attempt) }
        if event == .probeOpened, stage == .webSocketConnect, let elapsed = fields[.elapsedMs], elapsed > 5000 { self.slowProbeMilliseconds = elapsed }
        self.totals[event, default: 0] += 1
        if fields[.directIP] == 1 && fields[.probe] != 1 {
            if event == .attemptStarted { self.seedAttempts += 1 }
            if event == .firstServerData { self.seedReplies += 1 }
        }
        let line = parts.joined(separator: " ")
        // Repeated real connections can fill the recent-event ring in seconds.
        // Keep the bounded, one-shot probe results and latest path separately.
        // Keys come only from typed events/stages and the probe attempt number.
        if fields[.probe] == 1 || event == .pathChanged {
            let variant = fields[.httpStatus] == nil ? "timing" : "httpStatus"
            let key = "\(stage.rawValue).\(attempt).\(event.rawValue).\(variant).\(fields[.control] ?? 0).\(fields[.directIP] ?? 0)"
            if self.retainedResults[key] != nil || self.retainedResults.count < Self.maximumRetainedResults {
                self.retainedResults[key] = line
            }
        }
        if self.lines.count == Self.maximumEvents { self.lines.removeFirst(); self.dropped += 1 }
        self.lines.append(line)
    }

    func timing(stage: ProxyDiagnosticStage, start: Date?, end: Date?, reused: Bool, context: ProxyDiagnosticContext) {
        guard context.capture == self.capture else { return }
        var fields: [ProxyDiagnosticField: Int] = [.started: start == nil ? 0 : 1, .finished: end == nil ? 0 : 1, .reused: reused ? 1 : 0, .probe: context.probe ? 1 : 0]
        if let start, let end { fields[.durationMs] = max(0, Int(end.timeIntervalSince(start) * 1000)) }
        self.record(.metrics, stage: stage, connection: context.connection, attempt: context.attempt, fields: fields)
    }

    func report(russian: Bool) -> String {
        var summary: [String] = []
        if let (stage, connection, attempt) = self.lastTimeout {
            summary.append("last_application_deadline: stage=\(stage.rawValue) c=\(connection) a=\(attempt)")
            if stage == .localHandshake {
                summary.append(russian ? "Клиент не передал полный локальный заголовок за 15 с. Внешний WebSocket для ЭТОГО соединения ещё не запускался." : "The client did not supply its full local header within 15 s. No external WebSocket was started for THIS connection.")
            } else if stage == .webSocketConnect {
                summary.append(russian ? "WebSocket не открылся до лимита приложения. Это ещё не доказательство блокировки: ниже приведены доступные DNS/TCP/TLS/HTTP метрики." : "WebSocket did not open before the application deadline. This does not prove blocking; available DNS/TCP/TLS/HTTP metrics follow.")
            }
        } else {
            summary.append(russian ? "За запись не сработал таймер обычного соединения приложения. Системные ошибки и независимые пробы приведены ниже." : "No regular application connection timer expired in this recording. System errors and independent probes follow below.")
        }
        if let elapsed = self.slowProbeMilliseconds {
            summary.append(russian ? "Независимая WSS-проба открылась за \(elapsed) мс: больше обычного лимита 5000 мс. Лимит может быть слишком коротким для этой сети." : "An independent WSS probe opened in \(elapsed) ms, exceeding the normal 5000 ms deadline. That deadline may be too short for this network.")
        }
        summary.append(russian ? "started=0/finished=0 означает отсутствие системной метрики, а не доказанный отказ этапа. reused=1: соединение переиспользовано. c — номер соединения, a — попытка. probe=1: отдельная проверка без аккаунта; она не проверяет доставку сообщений. VPN автоматически не определяется." : "started=0/finished=0 means no system measurement, not a proven stage failure. reused=1 means connection reuse. c=connection, a=attempt. probe=1 is an independent check without account data, not a message delivery test. VPN is not detected automatically.")
        summary.append(russian ? "Проба DNS: status=0 — успех, ipv4/ipv6 — число адресов без самих IP. pathChanged: status=1 — сеть доступна, 0 — недоступна, 2 — требуется подключение. TCP-метрика connectStart/End может включать TLS. Независимые пробы могут использовать другой путь, чем системный HTTP-прокси; сравнивайте их с метриками реальной попытки." : "DNS probe: status=0 is success; ipv4/ipv6 count addresses without logging IPs. pathChanged: status=1 available, 0 unavailable, 2 requires connection. The TCP connectStart/End metric can encompass TLS. Independent probes may use a different path from a system HTTP proxy; compare them with actual task metrics.")
        let counts = self.totals.keys.sorted(by: { $0.rawValue < $1.rawValue }).map { "\($0.rawValue)=\(self.totals[$0] ?? 0)" }.joined(separator: " ")
        summary.append(russian ? "control=1 — контроль www.apple.com; directIP=1 — публичный адрес из конфигурации Telegram без DNS, с проверкой TLS по исходному имени. Сам IP не записывается. Адрес MTProto может не обслуживать WSS: отрицательная проба TLS по нему сама по себе не доказывает ошибку DNS." : "control=1 checks www.apple.com; directIP=1 uses a public address from Telegram configuration without DNS, verifying TLS against the original hostname. The IP is not logged. An MTProto address may not serve WSS; a failed TLS probe alone does not prove a DNS fault.")
        let milestones = "transport_totals: handshakes=\(self.totals[.handshakeValid] ?? 0) wss_opened=\(self.totals[.webSocketOpened] ?? 0) relay_sent=\(self.totals[.relaySent] ?? 0) first_server_data=\(self.totals[.firstServerData] ?? 0)"
        let seedCounts = "seed_wss_attempts=\(self.seedAttempts) seed_first_server_data=\(self.seedReplies)"
        let header = ["MyakoGram proxy diagnostics v2", "recording=\(self.recording) capture=\(self.capture) events=\(self.lines.count) dropped=\(self.dropped) retained=\(self.retainedResults.count)", "memory_only=true payloads=false keys=false account_ids=false", "normal_wss_deadline_ms=5000 local_header_deadline_ms=15000 dns_probe_deadline_ms=15000 transport_probe_deadline_ms=30000", milestones, seedCounts, "capture_totals: " + counts]
        let results = self.retainedResults.keys.sorted().compactMap { self.retainedResults[$0] }
        return (header + summary + ["--- retained independent probes and path ---"] + results + ["--- recent events ---"] + self.lines).joined(separator: "\n")
    }
}
