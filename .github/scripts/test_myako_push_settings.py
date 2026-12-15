"""Check real notification settings against Apple SDKs, without real credentials."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MODEL = ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramPushSettings.swift"
CONTROLLER = ROOT / "submodules/SettingsUI/Sources/MyakoGramPushSettingsController.swift"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Apple SDK/Swift unavailable")
class MyakoPushSettingsTests(unittest.TestCase):
    def test_validation_and_preferences_do_not_serialize_code(self):
        # Compile the actual Security calls, but never access the runner's
        # Keychain. All sample codes are synthetic and never sent anywhere.
        assertions = r'''
assert(MyakoGramPushSettings.normalizedOrigin(" HTTPS://EXAMPLE.COM/ \n") == "https://example.com")
assert(MyakoGramPushSettings.normalizedOrigin("https://example.com:8443") == "https://example.com:8443")
for invalid in ["http://example.com", "javascript:alert(1)", "myakogram://open", "https://", "https://user@example.com", "https://user:pass@example.com", "https://example.com/path", "https://example.com/?code=secret", "https://example.com/#secret", "https://example.com:0", "https://example.com:65536"] {
    assert(MyakoGramPushSettings.normalizedOrigin(invalid) == nil, "Invalid origin accepted")
}
let synthetic = String(repeating: "A", count: 32)
assert(MyakoGramPushCodeStore.normalizedCode(" \n" + synthetic + "\n") == synthetic)
assert(MyakoGramPushCodeStore.normalizedCode(String(repeating: "_-012abc", count: 4)) != nil)
for invalid in ["", String(repeating: "A", count: 23), String(repeating: "A", count: 201), "PAIRING_CODE=" + synthetic, "https://example.com/" + synthetic, synthetic + "\n" + synthetic, synthetic + "💜", synthetic + "=", synthetic + " other"] {
    assert(MyakoGramPushCodeStore.normalizedCode(invalid) == nil, "Invalid code accepted")
}
let settings = MyakoGramPushSettings(siteOrigin: "https://example.com/")
let encoded = try JSONEncoder().encode(settings)
let object = try JSONSerialization.jsonObject(with: encoded) as! [String: String]
assert(object == ["siteOrigin": "https://example.com"])
assert(!String(data: encoded, encoding: .utf8)!.contains(synthetic))
let decoded = try JSONDecoder().decode(MyakoGramPushSettings.self, from: encoded)
assert(decoded == settings)
let key = "MyakoGramPushSettings.v1"
let previous = UserDefaults.standard.object(forKey: key)
defer {
    if let previous { UserDefaults.standard.set(previous, forKey: key) }
    else { UserDefaults.standard.removeObject(forKey: key) }
}
settings.save()
assert(MyakoGramPushSettings.current == settings)
UserDefaults.standard.set(Data("broken".utf8), forKey: key)
assert(MyakoGramPushSettings.current.siteOrigin == MyakoGramPushSettings.defaultOrigin)
UserDefaults.standard.set(Data(#"{"siteOrigin":"http://example.com/?code=secret"}"#.utf8), forKey: key)
assert(MyakoGramPushSettings.current.siteOrigin == MyakoGramPushSettings.defaultOrigin)
print("MyakoPush settings checks passed (no Keychain writes or network)")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "main.swift"
            path.write_text(MODEL.read_text(encoding="utf-8") + "\n" + assertions, encoding="utf-8")
            executable = Path(temp) / "push-settings-check"
            result = subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", str(path), "-o", str(executable)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_iphone_sdk_model_typecheck_and_ui_parse(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, str(MODEL)], capture_output=True, text=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Parsing does not resolve Telegram modules; Bazel checks their types.
        result = subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", "-swift-version", "5", str(CONTROLLER)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
