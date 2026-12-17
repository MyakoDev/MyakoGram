"""Run native transport checks on macOS, with real Apple frameworks and no secrets."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "submodules/MyakoGramWebSocketProxy/Sources"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "Apple SDK/Swift unavailable")
class LocalProxyTests(unittest.TestCase):
    def test_ios_sdk_typecheck(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-target", "arm64-apple-ios13.0", "-sdk", sdk] + [str(p) for p in sorted(SOURCES.glob("*.swift"))], capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_datacenter_address_api_import_and_typecheck(self):
        # Type-check the actual UI helper against the production ObjC address
        # headers and exact MTContext selector, without building SettingsUI.
        screen = (ROOT / "submodules/SettingsUI/Sources/MyakoGramWebSocketProxyController.swift").read_text(encoding="utf-8")
        helper = screen[screen.index("private func localProxyDiagnosticDatacenterIPs"):screen.index("private func localProxyLicenseController")]
        headers = ROOT / "submodules/MtProtoKit/PublicHeaders/MtProtoKit"
        context = (headers / "MTContext.h").read_text(encoding="utf-8")
        selector = next(line for line in context.splitlines() if "enumerateAddressSetsForDatacenters:" in line)
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            header = '#import <Foundation/Foundation.h>\n'
            for name in ["MTDatacenterAddress.h", "MTDatacenterAddressSet.h"]:
                header += '#import "' + (headers / name).as_posix() + '"\n'
            header += '@interface MTContext : NSObject\n' + selector + '\n@end\n'
            (directory / "Types.h").write_text(header, encoding="utf-8")
            (directory / "module.modulemap").write_text('module DiagnosticTypes { header "Types.h" export * }\n', encoding="utf-8")
            path = directory / "check.swift"
            path.write_text("import Foundation\nimport DiagnosticTypes\n" + helper, encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-target", "arm64-apple-ios13.0", "-sdk", sdk, "-I", str(directory), str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_crypto_and_fragmented_transport(self):
        production = "\n".join((SOURCES / name).read_text(encoding="utf-8") for name in ["Protocol.swift", "AesCtr.swift", "Handshake.swift", "MsgSplitter.swift"])
        checks = r'''
func hex(_ s: String) -> Data {
    let bytes = Array(s.utf8)
    return Data(stride(from: 0, to: bytes.count, by: 2).map { UInt8(String(bytes: bytes[$0..<$0+2], encoding: .utf8)!, radix: 16)! })
}
// NIST SP 800-38A, F.5.5 AES-256 CTR. Independent expected ciphertext.
let cipher = try AesCtr(key: hex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4"), iv: hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"))
let nistOutput = try cipher.update(hex("6bc1bee22e409f96e93d7e117393172a"))
assert(nistOutput == hex("601ec313775789a5b7a7f504bbf3d228"))
let secret = Data(repeating: 0x42, count: 16)
var header = Data((0..<64).map { UInt8($0 + 1) })
header.replaceSubrange(56..<60, with: ProtocolConstants.protoTagSecure)
header[60] = 2; header[61] = 0
let client = try AesCtr(key: Handshake.sha256(header.subdata(in: 8..<40) + secret), iv: header.subdata(in: 40..<56))
let encrypted = try client.update(header)
header.replaceSubrange(56..<64, with: encrypted.suffix(8))
let handshake = Handshake.tryHandshake(handshake: header, secret: secret)!
assert(handshake.dcId == 2 && !handshake.isMedia)
assert(Handshake.tryHandshake(handshake: Data(repeating: 0, count: 63), secret: secret) == nil)
assert(Handshake.tryHandshake(handshake: header, secret: Data(repeating: 0x43, count: 16)) == nil)
let relay = try Handshake.generateRelayInit(protoTag: handshake.protoTag, dcIdx: 2)
let crypto = try Handshake.buildCryptoCtx(clientDecPrekeyIv: handshake.clientDecPrekeyIv, secret: secret, relayInit: relay)
let splitter = try MsgSplitter(relayInit: relay, proto: ProtocolConstants.protoPaddedIntermediateInt)
let plain = Data([4,0,0,0, 1,2,3,4, 4,0,0,0, 5,6,7,8])
let clientCiphertext = try client.update(plain)
let translated = try crypto.tgEnc.update(crypto.cltDec.update(clientCiphertext))
let first = try splitter.split(Data(translated.prefix(3)))
let rest = try splitter.split(Data(translated.dropFirst(3)))
assert(first.isEmpty && rest.count == 2 && rest.map { $0.count } == [8,8])
let efficientSplitter = MsgSplitter(proto: ProtocolConstants.protoPaddedIntermediateInt)
let efficientFirst = try efficientSplitter.split(Data(translated.prefix(3)), plain: Data(plain.prefix(3)))
let efficientRest = try efficientSplitter.split(Data(translated.dropFirst(3)), plain: Data(plain.dropFirst(3)))
assert(efficientFirst == first && efficientRest == rest)
do { _ = try efficientSplitter.split(Data([0]), plain: Data()); fatalError("Mismatched plaintext accepted") } catch LocalProxyProtocolError.invalidPacket { }
do { _ = try efficientSplitter.split(Data([0])); fatalError("Decoder mode changed") } catch LocalProxyProtocolError.invalidPacket { }
do { _ = try splitter.split(Data([0]), plain: Data([0])); fatalError("Legacy decoder mode changed") } catch LocalProxyProtocolError.invalidPacket { }
for proto in [ProtocolConstants.protoAbridgedInt, ProtocolConstants.protoIntermediateInt, ProtocolConstants.protoPaddedIntermediateInt] {
    let initData = try Handshake.generateRelayInit(protoTag: ProtocolConstants.protoTagSecure, dcIdx: 4)
    let legacy = try MsgSplitter(relayInit: initData, proto: proto)
    let efficient = MsgSplitter(proto: proto)
    let enc = try AesCtr(key: initData.subdata(in: 8..<40), iv: initData.subdata(in: 40..<56))
    _ = try enc.update(ProtocolConstants.zero64)
    var transport = Data()
    var lengths: [Int] = []
    for length in [4, 16, 512, 4096, 32768, 262144] {
        var frame = Data()
        if proto == ProtocolConstants.protoAbridgedInt {
            let words = length / 4
            if words < 127 { frame.append(UInt8(words)) }
            else { frame.append(contentsOf: [0x7f, UInt8(words & 255), UInt8((words >> 8) & 255), UInt8((words >> 16) & 255)]) }
        } else {
            frame.append(contentsOf: [UInt8(length & 255), UInt8((length >> 8) & 255), UInt8((length >> 16) & 255), 0])
        }
        frame.append(Data(repeating: 0x5c, count: length))
        transport.append(frame)
        lengths.append(frame.count)
    }
    let encryptedTransport = try enc.update(transport)
    var before: [Data] = [], after: [Data] = []
    let fragments = [1, 2, 3, 7, 63, 1024, 32768, 65536]
    var offset = 0, fragment = 0
    while offset < transport.count {
        let end = min(transport.count, offset + fragments[fragment % fragments.count])
        let part = encryptedTransport.subdata(in: offset..<end)
        before.append(contentsOf: try legacy.split(part))
        after.append(contentsOf: try efficient.split(part, plain: transport.subdata(in: offset..<end)))
        offset = end; fragment += 1
    }
    assert(before == after && after.map { $0.count } == lengths)
    assert(after.reduce(Data(), +) == encryptedTransport)
    assert(legacy.flush().isEmpty && efficient.flush().isEmpty)
}
// Verify both translated directions against independent client/server CTRs.
let serverDecryptor = try AesCtr(key: relay.subdata(in: 8..<40), iv: relay.subdata(in: 40..<56))
let serverHeader = try serverDecryptor.update(relay)
assert(serverHeader.subdata(in: 56..<60) == ProtocolConstants.protoTagSecure)
let serverPlain = try serverDecryptor.update(translated)
assert(serverPlain == plain)
let reversedRelay = Data(relay.subdata(in: 8..<56).reversed())
let serverEncryptor = try AesCtr(key: Data(reversedRelay.prefix(32)), iv: Data(reversedRelay.suffix(16)))
let reversedClient = Data(header.subdata(in: 8..<56).reversed())
let clientDecryptor = try AesCtr(key: Handshake.sha256(Data(reversedClient.prefix(32)) + secret), iv: Data(reversedClient.suffix(16)))
let reply = Data([7,0,0,0, 9,8,7,6,5,4,3])
let serverCiphertext = try serverEncryptor.update(reply)
var receivedReply = Data()
for byte in serverCiphertext {
    let translatedReply = try crypto.cltEnc.update(crypto.tgDec.update(Data([byte])))
    receivedReply.append(try clientDecryptor.update(translatedReply))
}
assert(receivedReply == reply)
let oversize = try Handshake.generateRelayInit(protoTag: handshake.protoTag, dcIdx: 2)
let badSplitter = try MsgSplitter(relayInit: oversize, proto: ProtocolConstants.protoPaddedIntermediateInt)
do { _ = try badSplitter.split(Data(count: ProtocolConstants.maximumBufferedBytes + 1)); fatalError("Unbounded packet accepted") } catch LocalProxyProtocolError.invalidPacket { }
print("AES vector, proxy handshake and bounded packet splitting passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "transport-checks.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_timeout_retries_alternate_and_safe_failure_codes(self):
        production = "\n".join(p.read_text(encoding="utf-8") for p in sorted(SOURCES.glob("*.swift")))
        checks = r'''
// This extension exercises the production timeout closure without waiting or
// connecting to Telegram. .invalid is reserved and never names a real server.
extension LocalWebSocketBridge {
    static func checkTimeoutRetry() {
        let queue = DispatchQueue(label: "proxy.timeout.test")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        queue.sync {
            var failures: [LocalWebSocketProxyFailure] = []
            var closedCount = 0
            let log = ProxyDiagnosticLog()
            log.start()
            let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
            let bridge = LocalWebSocketBridge(connection: connection, secret: Data(count: 16), session: session, queue: queue, diagnostics: log, diagnosticId: 7, opened: { _ in fatalError("No live server expected") }, failed: { failures.append($0) }, transferred: { _, _ in }, closed: { closedCount += 1 })
            bridge.routes = [DatacenterWebSocketRoute("first.invalid"), DatacenterWebSocketRoute("second.invalid")]
            bridge.connectNextRoute()
            let firstTask = bridge.webSocket
            assert(bridge.attempt == 1 && !bridge.isClosed)
            bridge.timeout!.perform()
            assert(bridge.attempt == 2 && !bridge.isClosed && bridge.webSocket !== firstTask)
            bridge.timeout!.perform()
            assert(bridge.isClosed && closedCount == 1 && failures == [.webSocketTimeout, .webSocketTimeout])
            let externalReport = log.report(russian: false)
            assert(externalReport.contains("stage=webSocketConnect c=7 a=2"))
            assert(externalReport.contains("a=1 deadlineExpired stage=webSocketConnect"))
            assert(externalReport.contains("a=2 deadlineExpired stage=webSocketConnect"))
            assert(!externalReport.contains("first.invalid"))
            bridge.failedToConnect(error: URLError(.cannotFindHost))
            assert(closedCount == 1 && failures.count == 2)
            let local = LocalWebSocketBridge(connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp), secret: Data(count: 16), session: session, queue: queue, diagnostics: log, diagnosticId: 8, opened: { _ in fatalError("No WebSocket expected") }, failed: { failures.append($0) }, transferred: { _, _ in }, closed: {})
            local.setTimeout()
            local.timeout!.perform()
            assert(local.isClosed && local.attempt == 0 && local.webSocket == nil)
            assert(failures.last == .localHandshakeTimeout)
            assert(log.report(russian: false).contains("stage=localHandshake c=8 a=0"))
        }
    }
}
LocalWebSocketBridge.checkTimeoutRetry()
assert(LocalWebSocketProxyFailure.classify(URLError(.cannotFindHost), fallback: .upgrade) == .dns)
assert(LocalWebSocketProxyFailure.classify(URLError(.serverCertificateUntrusted), fallback: .upgrade) == .tls)
assert(LocalWebSocketProxyFailure.classify(URLError(.networkConnectionLost), fallback: .closed) == .network)
assert(LocalWebSocketProxyFailure.classify(URLError(.badServerResponse), fallback: .closed) == .upgrade)
// Untrusted descriptions/domains must never become UI diagnostics.
let arbitrary = NSError(domain: "private-value", code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "sensitive-value"])
assert(LocalWebSocketProxyFailure.classify(arbitrary, fallback: .webSocketRead) == .webSocketRead)
print("Alternate hostname retry and fixed failure codes passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "proxy-timeout-checks.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_diagnostic_privacy_bounds_and_unknown_metrics(self):
        production = (SOURCES / "ProxyDiagnosticLog.swift").read_text(encoding="utf-8")
        checks = r'''
let log = ProxyDiagnosticLog()
log.record(.clientAccepted)
assert(log.report(russian: false).contains("events=0")) // disabled by default
log.start()
let nested = NSError(domain: NSPOSIXErrorDomain, code: 60, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_KEY_VALUE"])
let error = NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSUnderlyingErrorKey: nested, NSLocalizedDescriptionKey: "PRIVATE_MESSAGE_VALUE", NSURLErrorFailingURLStringErrorKey: "https://secret.example/?token=PRIVATE_TOKEN_VALUE"])
log.record(.operationFailed, stage: .webSocketConnect, host: "secret.example", error: error)
let safe = log.report(russian: false)
assert(safe.contains("URL(-1001)>POSIX(60)"))
assert(!safe.contains("PRIVATE_") && !safe.contains("secret.example"))
assert(ProxyDiagnosticLog.safeHost("kws2.web.telegram.org") != nil)
assert(ProxyDiagnosticLog.safeHost("kws2-1.web.telegram.org") != nil)
assert(ProxyDiagnosticLog.safeHost("www.apple.com") != nil)
assert(ProxyDiagnosticLog.publicIPv4("149.154.167.91"))
for ip in ["127.0.0.1", "10.0.0.1", "172.16.0.1", "192.168.1.1", "169.254.1.1", "100.64.0.1", "198.18.0.1", "192.0.2.1", "224.0.0.1", "0.0.0.0", "example.org", "::1", "149.154.167.091"] {
    assert(!ProxyDiagnosticLog.publicIPv4(ip))
}
for host in ["kws2.web.telegram.org.evil", "kws2.web.telegram.org@evil", "kws2.web.telegram.org?secret=x", "192.0.2.1"] {
    assert(ProxyDiagnosticLog.safeHost(host) == nil)
}
let context = ProxyDiagnosticContext(connection: 1, attempt: 2, capture: log.capture, probe: false)
log.timing(stage: .dns, start: nil, end: nil, reused: true, context: context)
assert(log.report(russian: false).contains("stage=dns finished=0 probe=0 reused=1 started=0"))
log.timing(stage: .tls, start: Date(timeIntervalSince1970: 0), end: nil, reused: false, context: context)
assert(log.report(russian: false).contains("stage=tls finished=0 probe=0 reused=0 started=1"))
log.record(.probeOpened, stage: .webSocketConnect, fields: [.probe: 1, .elapsedMs: 6200])
assert(log.report(russian: false).contains("exceeding the normal 5000 ms deadline"))
log.record(.probeOpened, stage: .dns, fields: [.probe: 1, .status: 0, .ipv4: 1, .elapsedMs: 19])
log.record(.deadlineExpired, stage: .tcp, fields: [.probe: 1, .deadlineMs: 15000])
log.record(.deadlineExpired, stage: .tls, fields: [.probe: 1, .deadlineMs: 15000])
for _ in 0..<2000 { log.record(.handshakeValid) }
assert(log.report(russian: false).contains("events=256"))
assert(!log.report(russian: false).contains("dropped=0"))
let flooded = log.report(russian: false)
let retainedParts = flooded.components(separatedBy: "--- retained probes, path and tunnel events ---")
assert(retainedParts.count == 2, "Retained diagnostic section is missing")
let retained = retainedParts[1].components(separatedBy: "--- recent events ---")[0]
assert(retained.contains("probeOpened stage=dns elapsedMs=19 ipv4=1 probe=1 status=0"))
assert(retained.contains("deadlineExpired stage=tcp deadlineMs=15000 probe=1"))
assert(retained.contains("deadlineExpired stage=tls deadlineMs=15000 probe=1"))
assert(flooded.contains("handshakeValid=2000"))
assert(flooded.contains("wss_opened=0"))
log.record(.attemptStarted, stage: .webSocketConnect, fields: [.directIP: 1])
log.record(.firstServerData, stage: .serverRead, fields: [.directIP: 1])
log.record(.probeStarted, stage: .tcp, fields: [.directIP: 1, .probe: 1])
assert(log.report(russian: false).contains("seed_wss_attempts=1 seed_first_server_data=1"))
assert(!flooded.contains("PRIVATE_") && !flooded.contains("secret.example"))
log.record(.probeOpened, stage: .tcp, host: "www.apple.com", fields: [.probe: 1, .control: 1, .directIP: 0])
log.record(.probeOpened, stage: .tcp, host: "kws2.web.telegram.org", fields: [.probe: 1, .control: 0, .directIP: 1])
let variants = log.report(russian: false)
assert(variants.contains("host=www.apple.com control=1 directIP=0 probe=1"))
assert(variants.contains("host=kws2.web.telegram.org control=0 directIP=1 probe=1"))
for attempt in 1...100 { log.record(.probeFailed, stage: .webSocketConnect, attempt: attempt, fields: [.probe: 1]) }
assert(log.report(russian: false).contains("retained=64"))
log.stop()
let stopped = log.report(russian: false)
log.record(.operationFailed)
assert(log.report(russian: false) == stopped)
log.start()
let restarted = log.report(russian: false)
log.timing(stage: .dns, start: nil, end: nil, reused: false, context: context)
assert(log.report(russian: false) == restarted) // ignore old capture callbacks
log.clear()
assert(log.report(russian: false).contains("recording=false") && log.report(russian: false).contains("events=0"))
assert(log.report(russian: false).contains("retained=0"))
print("Diagnostic opt-in, bounds, privacy and missing metrics checks passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "diagnostic-checks.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_sni_observation_and_retention(self):
        production = "\n".join((SOURCES / name).read_text(encoding="utf-8") for name in (
            "ProxyDiagnosticLog.swift", "TLSClientHelloObserver.swift",
        ))
        checks = r'''
func hello(_ host: String?) -> Data {
    let name = Array((host ?? "").utf8)
    var extensions: [UInt8] = []
    if host != nil {
        let entry = [UInt8(0), UInt8(name.count >> 8), UInt8(name.count & 255)] + name
        let list = [UInt8(entry.count >> 8), UInt8(entry.count & 255)] + entry
        extensions = [0, 0, UInt8(list.count >> 8), UInt8(list.count & 255)] + list
    }
    let body = [UInt8(3), 3] + Array(repeating: UInt8(0), count: 32) + [0, 0, 2, 0x13, 1, 1, 0, UInt8(extensions.count >> 8), UInt8(extensions.count & 255)] + extensions
    let handshake = [UInt8(1), UInt8(body.count >> 16), UInt8((body.count >> 8) & 255), UInt8(body.count & 255)] + body
    return Data([22, 3, 3, UInt8(handshake.count >> 8), UInt8(handshake.count & 255)] + handshake)
}
let host = "kws3.web.telegram.org"
let record = hello(host)
var observer = TLSClientHelloObserver()
assert(observer.receive(Data(record.prefix(13)), complete: false, expectedHost: host) == nil)
assert(observer.receive(Data(record.dropFirst(13)), complete: false, expectedHost: host) == 19)
var different = TLSClientHelloObserver()
assert(different.receive(hello("telegram.org"), complete: false, expectedHost: host) == 20)
var missing = TLSClientHelloObserver()
assert(missing.receive(hello(nil), complete: false, expectedHost: host) == 21)
var malformed = TLSClientHelloObserver()
assert(malformed.receive(Data([22, 3, 3, 255, 255]), complete: false, expectedHost: host) == 22)
let log = ProxyDiagnosticLog()
log.start()
log.record(.tunnelState, stage: .tcp, connection: 1, attempt: 2, host: host, fields: [.tunnelStep: 19])
for _ in 0..<300 { log.record(.snapshot) }
assert(log.report(russian: false).contains("host=kws3.web.telegram.org tunnelStep=19"))
log.clear()
assert(!log.report(russian: false).contains("host=kws3.web.telegram.org tunnelStep=19"))
print("SNI observation and bounded retention passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "sni-checks.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_seed_routes_and_urlsession_connect_tunnel(self):
        production = "\n".join((SOURCES / name).read_text(encoding="utf-8") for name in (
            "ProxyDiagnosticLog.swift", "TLSClientHelloObserver.swift", "DatacenterWebSocketTunnel.swift",
        ))
        checks = r'''
let book = DatacenterWebSocketRoutes()
let dc2 = DatacenterWebSocketDestination(dc: 2, media: false, testing: false)
let media = DatacenterWebSocketDestination(dc: 2, media: true, testing: false)
let test = DatacenterWebSocketDestination(dc: 2, media: false, testing: true)
let first = DatacenterWebSocketRoute("kws2.web.telegram.org")
let second = DatacenterWebSocketRoute("kws2-1.web.telegram.org")
let seed = DatacenterWebSocketRoute(first.host, address: "95.161.76.100")
book.configure([2: ["127.0.0.1", "149.154.167.50", "95.161.76.100"]], testing: false)
assert(book.candidates(dc2, allowSeeds: { _ in true }) == [first, seed, DatacenterWebSocketRoute(first.host, address: "149.154.167.50"), second])
assert(book.candidates(test, allowSeeds: { _ in true }) == [first, second])
book.configure([2: ["149.154.167.40"]], testing: true)
assert(book.candidates(test, allowSeeds: { _ in true })[1].address == "149.154.167.40")
book.receivedData(on: seed, for: dc2)
assert(book.candidates(dc2, allowSeeds: { _ in true }).first == seed)
assert(book.candidates(dc2, allowSeeds: { _ in false }) == [first, second])
assert(book.candidates(media, allowSeeds: { _ in true }).first == second)
assert(book.candidates(DatacenterWebSocketDestination(dc: 203, media: false, testing: false), allowSeeds: { _ in true }).first == first)
assert(book.candidates(DatacenterWebSocketDestination(dc: 6, media: false, testing: false), allowSeeds: { _ in true }).isEmpty)
book.resetPreferences()
assert(book.candidates(dc2, allowSeeds: { _ in true }).first == first)

// The validated shared endpoint remains preferred for DC2/DC4, never remapping DC3.
book.configure([2: ["149.154.167.50", "95.161.76.100", "149.154.167.220"],
                3: ["149.154.175.100", "149.154.167.220"],
                4: ["149.154.167.91", "149.154.167.220"]], testing: false)
let dc3 = DatacenterWebSocketDestination(dc: 3, media: false, testing: false)
let dc4 = DatacenterWebSocketDestination(dc: 4, media: false, testing: false)
let shared2 = DatacenterWebSocketRoute("kws2.web.telegram.org", address: "149.154.167.220")
let shared3 = DatacenterWebSocketRoute("kws3.web.telegram.org", address: "149.154.167.220")
let shared4 = DatacenterWebSocketRoute("kws4.web.telegram.org", address: "149.154.167.220")
assert(book.candidates(dc2, allowSeeds: { _ in true })[1] == shared2)
assert(book.candidates(dc3, allowSeeds: { _ in true })[1] == shared3)
assert(book.candidates(dc4, allowSeeds: { _ in true })[1] == shared4)
book.rejectHostnameMismatch(shared3, testing: false, now: 100)
assert(book.isRejected(DatacenterWebSocketRoute(shared3.host, address: shared3.address, tls12Only: true), testing: false, now: 101))
assert(!book.isRejected(shared2, testing: false, now: 101))
assert(!book.isRejected(shared4, testing: false, now: 101))
assert(!book.isRejected(shared3, testing: true, now: 101))
assert(!book.isRejected(shared3, testing: false, now: 160))
book.rejectHostnameMismatch(shared3, testing: false, now: 200)
book.clearRejected()
assert(!book.isRejected(shared3, testing: false, now: 201))

func accepts(_ line: String) -> Bool {
    DatacenterWebSocketTunnel.accepts(Data((line + "\r\n\r\n").utf8), host: first.host)
}
assert(accepts("CONNECT kws2.web.telegram.org:443 HTTP/1.1"))
for invalid in ["CONNECT 127.0.0.1:443 HTTP/1.1", "CONNECT kws2.web.telegram.org:80 HTTP/1.1",
                "CONNECT kws2.web.telegram.org.evil:443 HTTP/1.1", "GET / HTTP/1.1"] {
    assert(!accepts(invalid))
}
let tunnelTestQueue = DispatchQueue(label: "datacenter-tunnel-test")
assert(DatacenterWebSocketTunnel(host: first.host, address: "127.0.0.1", queue: tunnelTestQueue) == nil)
assert(DatacenterWebSocketTunnel(host: "www.apple.com", address: "95.161.76.100", queue: tunnelTestQueue) == nil)

extension DatacenterWebSocketTunnel {
    // Test the production relay, with its upstream replaced only in this test
    // by a local TCP listener. No external DNS, server or CA is needed.
    @available(macOS 14.0, *)
    static func checkWebSocketConnect() throws {
        let host = "myakogram-upstream.invalid"
        let hello = DispatchSemaphore(value: 0)
        let rejected = DispatchSemaphore(value: 0)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        let base = URLSession(configuration: .ephemeral)
        var tunnel: DatacenterWebSocketTunnel?
        var session: URLSession?
        server.newConnectionHandler = { connection in
            connection.start(queue: tunnelTestQueue)
            connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { header, _, _, _ in
                guard let header, header.count == 5, header[0] == 22 else { fatalError("Expected TLS ClientHello") }
                let length = Int(header[3]) * 256 + Int(header[4])
                assert((1...16384).contains(length))
                connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, _ in
                    assert(data?.range(of: Data(host.utf8)) != nil, "TLS must retain the original DNS hostname")
                    hello.signal()
                    connection.cancel()
                }
            }
        }
        server.stateUpdateHandler = { state in
            guard case .ready = state, let port = server.port else { return }
            let upstream = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            let relay = DatacenterWebSocketTunnel(host: host, upstream: upstream, queue: tunnelTestQueue, splitTLS: false)!
            tunnel = relay
            relay.start { port in
                guard let port else { fatalError("Local CONNECT listener failed") }
                let routed = relay.session(on: port, basedOn: base)
                session = routed
                assert(base.configuration.proxyConfigurations.isEmpty)
                let task = routed.webSocketTask(with: URL(string: "wss://\(host)/apiws")!, protocols: ["binary"])
                task.resume()
                task.receive { result in
                    if case .success = result { fatalError("A peer without TLS must not open WSS") }
                    rejected.signal()
                }
            }
        }
        server.start(queue: tunnelTestQueue)
        assert(hello.wait(timeout: .now() + 8) == .success)
        assert(rejected.wait(timeout: .now() + 8) == .success)
        tunnelTestQueue.sync {
            tunnel?.stop()
            session?.invalidateAndCancel()
            base.invalidateAndCancel()
            server.stateUpdateHandler = nil
            server.newConnectionHandler = nil
            server.cancel()
        }
    }
}
if #available(macOS 14.0, *) { try DatacenterWebSocketTunnel.checkWebSocketConnect() }
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "dc-tunnel.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_native_loopback_handshake_and_late_metrics(self):
        production = "\n".join(p.read_text(encoding="utf-8") for p in sorted(SOURCES.glob("*.swift")))
        checks = r'''
// Real Network.framework loopback I/O; no Telegram or external network needed.
let queue = DispatchQueue(label: "proxy.loopback.test")
let ready = DispatchSemaphore(value: 0)
let closed = DispatchSemaphore(value: 0)
let log = ProxyDiagnosticLog()
let session = URLSession(configuration: .ephemeral)
let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let listener = try NWListener(using: parameters)
private var bridge: LocalWebSocketBridge?
var failure: LocalWebSocketProxyFailure?
queue.sync {
    log.start()
    listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
    listener.newConnectionHandler = { connection in
        let value = LocalWebSocketBridge(connection: connection, secret: Data(count: 16), session: session, queue: queue, diagnostics: log, diagnosticId: 1, opened: { _ in fatalError("Invalid header must not reach WSS") }, failed: { failure = $0 }, transferred: { _, _ in }, closed: { closed.signal() })
        bridge = value
        value.start()
    }
    listener.start(queue: queue)
}
assert(ready.wait(timeout: .now() + 5) == .success)
let port = queue.sync { listener.port! }
let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
client.stateUpdateHandler = { state in
    if case .ready = state {
        client.send(content: Data(count: 64), completion: .contentProcessed { error in assert(error == nil) })
    }
}
client.start(queue: queue)
assert(closed.wait(timeout: .now() + 5) == .success)
queue.sync {
    assert(failure == .handshake)
    let report = log.report(russian: false)
    assert(report.contains("handshakeReceived stage=localHandshake bytes=64"))
    assert(!report.contains("attemptStarted"))
    bridge?.close()
}
client.cancel()
listener.cancel()
session.invalidateAndCancel()
// Metrics can arrive after the bridge has already been removed on cancellation.
extension LocalWebSocketProxy {
    static func checkLateMetrics() {
        let owner = LocalWebSocketProxy()
        let session = owner.session
        let other = URLSession(configuration: Self.sessionConfiguration(diagnostic: true), delegate: owner, delegateQueue: nil)
        let task = session.webSocketTask(with: URL(string: "wss://kws2.web.telegram.org/apiws")!, protocols: ["binary"])
        let otherTask = other.webSocketTask(with: URL(string: "wss://kws2.web.telegram.org/apiws")!, protocols: ["binary"])
        assert(session.configuration.httpMaximumConnectionsPerHost == 16)
        assert(other.configuration.httpMaximumConnectionsPerHost == 2)
        assert(other.configuration.timeoutIntervalForRequest == 25)
        assert(ProxyTaskKey(session, task) != ProxyTaskKey(other, task))
        owner.queue.sync {
            owner.diagnosticLog.start()
            owner.rememberTask(task, connection: 3, attempt: 2, probe: true, session: session)
            owner.rememberTask(otherTask, connection: 4, attempt: 1, probe: true, session: other)
            assert(owner.diagnosticContexts.count == 2)
            assert(owner.clients.isEmpty)
        }
        owner.urlSession(session, task: task, didFinishCollecting: URLSessionTaskMetrics())
        owner.urlSession(other, task: otherTask, didFinishCollecting: URLSessionTaskMetrics())
        owner.queue.sync {
            let report = owner.diagnosticLog.report(russian: false)
            assert(report.contains("c=3 a=2 metricsUnavailable"))
            assert(report.contains("c=4 a=1 metricsUnavailable"))
            owner.stopDiagnosticCapture()
        }
        task.cancel(with: .goingAway, reason: nil)
        otherTask.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        other.invalidateAndCancel()
    }
}
LocalWebSocketProxy.checkLateMetrics()
print("Native local handshake and late metrics attribution passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "loopback-checks.swift"
            path.write_text(production + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
