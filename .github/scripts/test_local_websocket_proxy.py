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
            let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
            let bridge = LocalWebSocketBridge(connection: connection, secret: Data(count: 16), session: session, queue: queue, opened: { _ in fatalError("No live server expected") }, failed: { failures.append($0) }, transferred: { _, _ in }, closed: { closedCount += 1 })
            bridge.domains = ["first.invalid", "second.invalid"]
            bridge.connectNextDomain()
            let firstTask = bridge.webSocket
            assert(bridge.attempt == 1 && !bridge.isClosed)
            bridge.timeout!.perform()
            assert(bridge.attempt == 2 && !bridge.isClosed && bridge.webSocket !== firstTask)
            bridge.timeout!.perform()
            assert(bridge.isClosed && closedCount == 1 && failures == [.timeout, .timeout])
            bridge.failedToConnect(error: URLError(.cannotFindHost))
            assert(closedCount == 1 && failures.count == 2)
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


if __name__ == "__main__":
    unittest.main()
