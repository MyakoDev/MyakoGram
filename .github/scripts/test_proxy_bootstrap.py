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
    def test_local_launch_setting_migration_and_roundtrip(self):
        source = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_ProxySettings.swift").read_text(encoding="utf-8").replace("import Postbox", "")
        keys = (ROOT / "submodules/TelegramCore/Sources/TelegramEngine/Utils/StringCodingKey.swift").read_text(encoding="utf-8")
        checks = r'''
let defaults = ProxySettings.defaultSettings
assert(!defaults.localWebSocketEnabled && !defaults.localWebSocketAutoConnectOnLaunch && !defaults.localWebSocketFallback)
let legacy = Data(#"{"enabled":1,"servers":[],"localWebSocketEnabled":true}"#.utf8)
var migrated = try JSONDecoder().decode(ProxySettings.self, from: legacy)
assert(migrated.localWebSocketEnabled && migrated.localWebSocketAutoConnectOnLaunch)
assert(!migrated.autoConnectOnLaunch) // the existing external setting is independent
migrated.localWebSocketAutoConnectOnLaunch = false
migrated.autoConnectOnLaunch = true
let bytes = try JSONEncoder().encode(migrated)
let reopened = try JSONDecoder().decode(ProxySettings.self, from: bytes)
assert(reopened == migrated && !reopened.localWebSocketAutoConnectOnLaunch && reopened.autoConnectOnLaunch)
let oldDisabled = Data(#"{"servers":[]}"#.utf8)
let disabled = try JSONDecoder().decode(ProxySettings.self, from: oldDisabled)
assert(!disabled.localWebSocketEnabled && !disabled.localWebSocketAutoConnectOnLaunch)
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "settings.swift"
            path.write_text(source + keys + checks, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_ip_parsing_manual_preservation_and_fresh_probe_candidates(self):
        source = (ROOT / "submodules/TelegramCore/Sources/Network/AutomaticProxyBootstrap.swift").read_text(encoding="utf-8")
        helpers = source[source.index("private func automaticProxyHostIsIPAddress"):source.index("private func automaticProxyFetchSource")]
        helpers += source[source.index("private func automaticProxyParseServers"):source.index("private func automaticProxySortedAvailableServers")]
        screen = (ROOT / "submodules/SettingsUI/Sources/MyakoGramWebSocketProxyController.swift").read_text(encoding="utf-8")
        helpers += screen[screen.index("private func localProxySettingsUpdated"):screen.index("public func myakoGramWebSocketProxyController")]
        settings = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_ProxySettings.swift").read_text(encoding="utf-8")
        helpers += settings[settings.index("public extension ProxySettings {"):].replace("public extension ProxySettings", "extension ProxySettings")
        network = (ROOT / "submodules/TelegramCore/Sources/Network/Network.swift").read_text(encoding="utf-8")
        helpers += network[network.index("public enum ConnectionStatus:"):network.index("public func legacy_unarchiveDeprecated")]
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
    var localWebSocketAutoConnectOnLaunch = false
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
assert(!started.localWebSocketAutomatic) // explicit selection pins the local mode
assert(!started.localWebSocketFallback) // fallback requires a separate opt-in
let onLaunch = localProxySettingsUpdated(started, id: 7, enabled: true)
assert(onLaunch.localWebSocketAutoConnectOnLaunch)
assert(!localProxySettingsUpdated(onLaunch, id: 7, enabled: false).localWebSocketAutoConnectOnLaunch)
let noFallback = localProxySettingsUpdated(routing, id: 2, enabled: false)
assert(!noFallback.localWebSocketFallback && noFallback.activeServer == local)
// A local TCP socket must not masquerade as an external Telegram connection.
let localOnline = ConnectionStatus.online(proxyAddress: "127.0.0.1")
assert(localProxyConnectionText(localOnline, localSelected: true, webSocketConnected: false, ru: true) == "Telegram: нет соединения через встроенный прокси")
assert(localProxyConnectionText(localOnline, localSelected: true, webSocketConnected: false, ru: false) == "Telegram: no connection through built-in proxy")
assert(localProxyConnectionText(localOnline, localSelected: true, webSocketConnected: true, ru: true) == "Telegram: WebSocket открыт")
assert(localProxyConnectionText(.online(proxyAddress: nil), localSelected: true, webSocketConnected: true, ru: false) == "Telegram: switching to built-in proxy")
assert(localProxyConnectionText(.updating(proxyAddress: "127.0.0.1"), localSelected: true, webSocketConnected: true, ru: true) == "Telegram: синхронизация")
assert(localProxyConnectionText(.online(proxyAddress: "manual.example.org"), localSelected: false, webSocketConnected: false, ru: false) == "Telegram: connected")
assert(localProxyConnectionText(.connecting(proxyAddress: nil, proxyHasConnectionIssues: false), localSelected: false, webSocketConnected: false, ru: false) == "Telegram: connecting")
assert(localProxyConnectionText(.waitingForNetwork, localSelected: true, webSocketConnected: false, ru: true) == "Telegram: ожидание сети")
print("Proxy helper checks passed")
"""
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "proxy-tests.swift"
            path.write_text(fixture + helpers + assertions, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

if __name__ == "__main__":
    unittest.main()
