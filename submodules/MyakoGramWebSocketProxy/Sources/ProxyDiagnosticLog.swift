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
    case probeStarted, probeOpened, probeFailed, probeCancelled, tunnelState, routeSkipped
}

enum ProxyDiagnosticField: String {
    case deadlineMs, elapsedMs, bytes, sentBytes, receivedBytes, dc, media, test
    case ready, clients, connected, started, finished, durationMs, reused
    case status, wifi, cellular, wired, other, expensive, constrained
    case httpStatus, closeCode, probe, preexisting, tunnelStep
    case ipv4, ipv6, binaryProtocol
    case control, directIP, sharedAddress, tls12Only, splitTLS, supportsIPv4, supportsIPv6, supportsDNS, httpSlots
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
    private var trustResults: [String: String] = [:]
    private var sniResults: [String: String] = [:]
    private var totals: [ProxyDiagnosticEvent: Int] = [:]
    private var seedAttempts = 0
    private var seedReplies = 0
    private var sharedReplies: [String: Int] = [:]
    private var lastTimeout: (ProxyDiagnosticStage, Int, Int)?
    private var slowProbeMilliseconds: Int?

    func start() {
        self.capture += 1
        self.recording = true
        self.startedAt = ProcessInfo.processInfo.systemUptime
        self.lines.removeAll(keepingCapacity: true)
        self.dropped = 0
        self.retainedResults.removeAll(keepingCapacity: true)
        self.trustResults.removeAll(keepingCapacity: true)
        self.sniResults.removeAll(keepingCapacity: true)
        self.totals.removeAll(keepingCapacity: true)
        self.seedAttempts = 0
        self.seedReplies = 0
        self.sharedReplies.removeAll()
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
        self.trustResults.removeAll(keepingCapacity: false)
        self.sniResults.removeAll(keepingCapacity: false)
        self.totals.removeAll(keepingCapacity: false)
        self.seedAttempts = 0
        self.seedReplies = 0
        self.sharedReplies.removeAll()
        self.lastTimeout = nil
        self.slowProbeMilliseconds = nil
    }

    static func safeHost(_ host: String?) -> String? {
        guard let host else { return nil }
        if host == "www.apple.com" { return host }
        let officialNames = ["pluto", "venus", "aurora", "vesta", "flora"]
        for dc in 1...5 {
            for suffix in ["", "-1"] {
                if host == "kws\(dc)\(suffix).web.telegram.org" { return host }
                if host == "\(officialNames[dc - 1])\(suffix).web.telegram.org" { return host }
            }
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
        if event == .firstServerData, fields[.sharedAddress] == 1, let host = Self.safeHost(host) {
            self.sharedReplies[host, default: 0] += 1
        }
        let line = parts.joined(separator: " ")
        if event == .tunnelState, let step = fields[.tunnelStep], (19...22).contains(step),
           let host = Self.safeHost(host) {
            let key = "\(connection).\(attempt).\(host)"
            if self.sniResults[key] != nil || self.sniResults.count < 64 { self.sniResults[key] = line }
        }
        // Repeated real connections can fill the recent-event ring in seconds.
        // Keep the bounded, one-shot probe results and latest path separately.
        // Keys come only from typed events/stages and the probe attempt number.
        if fields[.probe] == 1 || event == .pathChanged || event == .tunnelState {
            let variant = fields[.httpStatus] == nil ? "timing" : "httpStatus"
            let key = "\(stage.rawValue).\(attempt).\(event.rawValue).\(variant).\(fields[.control] ?? 0).\(fields[.directIP] ?? 0).\(event == .tunnelState ? (Self.safeHost(host) ?? "") : "").\(fields[.tunnelStep] ?? 0).\(fields[.tls12Only] ?? 0).\(fields[.splitTLS] ?? 0)"
            if self.retainedResults[key] != nil || self.retainedResults.count < Self.maximumRetainedResults {
                self.retainedResults[key] = line
            }
        }
        if self.lines.count == Self.maximumEvents { self.lines.removeFirst(); self.dropped += 1 }
        self.lines.append(line)
    }

    // Only a certificate digest and numeric trust result are retained, never DER or names.
    func recordTrust(context: ProxyDiagnosticContext, host: String?, fingerprint: Data?, certificateCount: Int, valid: Bool, errorCode: Int?) {
        guard self.recording, context.capture == self.capture, let host = Self.safeHost(host) else { return }
        let digest: String
        if let fingerprint, fingerprint.count == 32 {
            digest = fingerprint.map { String(format: "%02x", $0) }.joined()
        } else {
            digest = "unavailable"
        }
        let key = "\(context.connection).\(context.attempt).\(host)"
        guard self.trustResults[key] != nil || self.trustResults.count < 32 else { return }
        let code = errorCode.map { String($0) } ?? "none"
        self.trustResults[key] = "c=\(context.connection) a=\(context.attempt) host=\(host) probe=\(context.probe ? 1 : 0) certs=\(certificateCount) trust_valid=\(valid ? 1 : 0) trust_error=\(code) leaf_sha256=\(digest)"
    }

    func timing(stage: ProxyDiagnosticStage, start: Date?, end: Date?, reused: Bool, context: ProxyDiagnosticContext) {
        guard context.capture == self.capture else { return }
        var fields: [ProxyDiagnosticField: Int] = [.started: start == nil ? 0 : 1, .finished: end == nil ? 0 : 1, .reused: reused ? 1 : 0, .probe: context.probe ? 1 : 0]
        if let start, let end { fields[.durationMs] = max(0, Int(end.timeIntervalSince(start) * 1000)) }
        self.record(.metrics, stage: stage, connection: context.connection, attempt: context.attempt, fields: fields)
    }

    func report(russian: Bool) -> String {
        var summary: [String] = []
        summary.append(russian ? "SNI: tunnelStep=19 — имя совпало с адресом подключения; 20 — другое имя; 21 — имя отсутствует; 22 — определить не удалось. Проверяется только первый TLS ClientHello на локальном туннеле; содержимое и посторонние имена не сохраняются. routeSkipped: status=1 — пара имя/IP временно пропущена после подтверждённого несовпадения сертификата." : "SNI tunnelStep: 19=expected hostname, 20=different hostname, 21=no hostname, 22=unavailable. Only the first ClientHello in a local tunnel is inspected; payloads and unrelated names are not stored. routeSkipped status=1 temporarily skips a host/IP pair after a confirmed hostname mismatch.")
        summary.append(russian ? "tunnelStep: 1=локальный порт готов, 2=ошибка порта, 3=клиент принят, 4=ошибка CONNECT, 5=CONNECT отклонён, 6=CONNECT принят, 7=TCP к адресу открыт, 8=ожидание TCP, 9=ошибка TCP, 10=получены данные от адреса, 11=получены данные от клиента, 12/13=ошибка чтения от адреса/клиента, 14/15=закрытие от адреса/клиента, 16/17=ошибка отправки к адресу/клиенту, 18=начальный TLS-запрос разделён. Это не содержит содержимое соединения." : "tunnelStep: 1=listener ready, 2=listener error, 3=client accepted, 4=CONNECT read error, 5=CONNECT rejected, 6=CONNECT accepted, 7=upstream ready, 8=upstream waiting, 9=upstream error, 10=upstream data, 11=client data, 12/13=upstream/client read error, 14/15=upstream/client EOF, 16/17=upstream/client send error, 18=ClientHello split. No payloads are logged.")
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
        summary.append(russian ? "sharedAddress=1 — реальная попытка через публичный адрес 149.154.167.220. firstServerData подтверждает данные сервера, а самопроверка дополнительно сверяет ответ и nonce." : "sharedAddress=1 marks a real attempt through public IP 149.154.167.220. firstServerData indicates server data; the self-test also verifies the reply and nonce.")
        summary.append(russian ? "tls12Only=1 — отдельная попытка с TLS 1.2 и штатной проверкой сертификата; splitTLS=1 — отдельная попытка с раздельной отправкой начального TLS-запроса без изменения его байтов." : "tls12Only=1 marks a separate TLS 1.2 attempt; splitTLS=1 marks a separate attempt splitting the initial TLS request without changing its bytes.")
        let milestones = "transport_totals: handshakes=\(self.totals[.handshakeValid] ?? 0) wss_opened=\(self.totals[.webSocketOpened] ?? 0) relay_sent=\(self.totals[.relaySent] ?? 0) first_server_data=\(self.totals[.firstServerData] ?? 0)"
        let seedCounts = "seed_wss_attempts=\(self.seedAttempts) seed_first_server_data=\(self.seedReplies)"
        let sharedCounts = self.sharedReplies.keys.sorted().map { "\($0)=\(self.sharedReplies[$0] ?? 0)" }.joined(separator: " ")
        let header = ["MyakoGram proxy diagnostics v2", "recording=\(self.recording) capture=\(self.capture) events=\(self.lines.count) dropped=\(self.dropped) retained=\(self.retainedResults.count)", "memory_only=true payloads=false keys=false account_ids=false", "normal_wss_deadline_ms=5000 local_header_deadline_ms=15000 dns_probe_deadline_ms=15000 transport_probe_deadline_ms=30000", milestones, seedCounts, "shared_server_data: " + sharedCounts, "capture_totals: " + counts]
        let results = self.retainedResults.keys.sorted().compactMap { self.retainedResults[$0] }
        let trust = self.trustResults.keys.sorted().compactMap { self.trustResults[$0] }
        summary.append(russian ? "Сертификаты: отпечаток SHA-256 и отдельный результат системной оценки, без содержимого сертификата. Если записи нет, сведения не были зафиксированы; это не указывает причину. Окончательное решение о соединении остаётся за iOS." : "Certificates: SHA-256 fingerprint and a separate system trust evaluation, without certificate contents. A missing entry means the information was not recorded and does not establish a cause. iOS makes the final connection decision.")
        var reportLines = header
        reportLines.append(contentsOf: summary)
        reportLines.append("--- certificate trust observations ---")
        reportLines.append(contentsOf: trust)
        reportLines.append("--- observed TLS SNI ---")
        reportLines.append(contentsOf: self.sniResults.keys.sorted().compactMap { self.sniResults[$0] })
        reportLines.append("--- retained probes, path and tunnel events ---")
        reportLines.append(contentsOf: results)
        reportLines.append("--- recent events ---")
        reportLines.append(contentsOf: self.lines)
        return reportLines.joined(separator: "\n")
    }
}
