"""Exercise production proxy parsing/merge helpers with model fixtures only.

Does not connect to a proxy or bypass TLS; requires a Swift toolchain.
"""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SWIFT = shutil.which("swift")
ROOT = Path(__file__).resolve().parents[2]

@unittest.skipUnless(SWIFT, "Swift toolchain unavailable")
class ProxyBootstrapTests(unittest.TestCase):
    def test_ip_parsing_manual_preservation_and_fresh_probe_candidates(self):
        source = (ROOT / "submodules/TelegramCore/Sources/Network/AutomaticProxyBootstrap.swift").read_text(encoding="utf-8")
        helpers = source[source.index("private func automaticProxyHostIsIPAddress"):source.index("private func automaticProxyFetchSource")]
        helpers += source[source.index("private func automaticProxyParseServers"):source.index("private func automaticProxySortedAvailableServers")]
        screen = (ROOT / "submodules/SettingsUI/Sources/MyakoGramWebSocketProxyController.swift").read_text(encoding="utf-8")
        helpers += screen[screen.index("private func localProxySettingsUpdated"):screen.index("public func myakoGramWebSocketProxyController")]
        fixture = r"""
import Foundation
private let automaticProxyStoredServerLimit = 40
private let automaticProxyProbeServerLimit = 40
struct ProxyServerSettings: Hashable {
    enum Connection: Hashable { case mtp(secret: Data) }
    let host: String
    let port: Int32
    let connection: Connection
}
struct ProxySettings {
    var enabled = true
    var localWebSocketEnabled = false
    var localWebSocketFallback = true
    var localWebSocketAutomatic = true
    var localWebSocketServer: ProxyServerSettings? = nil
    var localWebSocketPreviousServer: ProxyServerSettings? = nil
    var autoConnectOnLaunch = false
    var servers: [ProxyServerSettings] = []
    var activeServer: ProxyServerSettings? = nil
    var automaticServers: [ProxyServerSettings] = []
}
struct MTProxySecret {
    static func parse(_ s: String) -> MTProxySecret? { s == String(repeating: "0", count: 32) ? MTProxySecret() : nil }
    func serialize() -> Data { Data(repeating: 0, count: 16) }
}
"""
        assertions = r"""
let secret = String(repeating: "0", count: 32)
let ipURL = "https://t.me/proxy?server=1.2.3.4&port=443&secret=" + secret
let domainURL = "tg://proxy?server=proxy.example.org&port=443&secret=" + secret
assert(automaticProxyParseServers(ipURL).count == 1)
assert(automaticProxyParseServers(domainURL).count == 1)
assert(automaticProxyParseServers(ipURL + "\n" + ipURL).count == 1)
for port in ["-2147483648", "-443", "0", "65536"] {
    assert(automaticProxyParseServers("https://t.me/proxy?server=1.2.3.4&port=" + port + "&secret=" + secret).isEmpty)
}
func server(_ n: Int) -> ProxyServerSettings { ProxyServerSettings(host: "p\(n).example.org", port: 443, connection: .mtp(secret: Data(repeating: 0, count: 16))) }
let manual = (0..<50).map { server($0) }
let fresh = (100..<140).map { server($0) }
let oldAutomatic = (200..<240).map { server($0) }
var settings = ProxySettings()
settings.servers = manual + oldAutomatic
settings.automaticServers = oldAutomatic
settings.activeServer = oldAutomatic[0]
let merged = automaticProxyReconcileServers(settings: settings, automaticServers: fresh)
assert(merged.enabled)
assert(merged.activeServer == settings.activeServer)
assert(manual.allSatisfy { merged.servers.contains($0) })
assert(merged.servers.contains(oldAutomatic[0]))
assert(!merged.servers.contains(oldAutomatic[1]))
assert(fresh.allSatisfy { merged.servers.contains($0) })
let overlap = automaticProxyReconcileServers(settings: settings, automaticServers: [manual[0]])
assert(!overlap.automaticServers.contains(manual[0])) // manual ownership preserved
settings.activeServer = automaticProxyParseServers(ipURL).first!
let withIP = automaticProxyReconcileServers(settings: settings, automaticServers: fresh)
assert(withIP.enabled && withIP.activeServer == settings.activeServer)
let candidates = automaticProxyProbeCandidates(settings: settings, fetched: fresh)
assert(candidates.count == 40)
assert(candidates.first == settings.activeServer)
assert(candidates.contains(fresh[0]))
assert(candidates.contains(manual[0]))
assert(Set(candidates).count == candidates.count)
let local = server(999)
settings.localWebSocketEnabled = true
let localCandidates = automaticProxyCandidatesWithLocal(settings: settings, fetched: fresh, local: local)
assert(localCandidates.count == 40 && localCandidates.first == local)
assert(Set(localCandidates).count == localCandidates.count)
settings.localWebSocketFallback = false
assert(automaticProxyCandidatesWithLocal(settings: settings, fetched: fresh, local: local) == [local])
assert(automaticProxyCandidatesWithLocal(settings: settings, fetched: fresh, local: nil).isEmpty)
settings.localWebSocketEnabled = false
assert(automaticProxyCandidatesWithLocal(settings: settings, fetched: fresh, local: local) == candidates)
// Restoring the previous route must respect manual removal and a direct route.
var routing = ProxySettings()
routing.servers = [manual[0], local]
routing.activeServer = local
routing.localWebSocketEnabled = true
routing.localWebSocketServer = local
routing.localWebSocketPreviousServer = manual[0]
let restored = localProxySettingsUpdated(routing, id: 0, enabled: false)
assert(restored.activeServer == manual[0] && restored.servers == [manual[0]])
routing.servers = [local] // the user removed the previous server
let removed = localProxySettingsUpdated(routing, id: 0, enabled: false)
assert(removed.activeServer == nil && !removed.enabled && removed.servers.isEmpty)
assert(removed.localWebSocketPreviousServer == nil)
var direct = ProxySettings()
direct.localWebSocketPreviousServer = manual[0] // stale older selection
let started = localProxySettingsUpdated(direct, id: 0, enabled: true)
assert(started.localWebSocketPreviousServer == nil && started.activeServer == nil)
print("Proxy helper checks passed")
"""
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "proxy-tests.swift"
            path.write_text(fixture + helpers + assertions, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

if __name__ == "__main__":
    unittest.main()
