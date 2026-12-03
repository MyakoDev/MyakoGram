"""Check APNs environment parsing with synthetic profiles, without iOS."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SWIFT = shutil.which("swift")
ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(SWIFT, "Swift toolchain unavailable")
class PushEnvironmentTests(unittest.TestCase):
    def test_signed_profile_environments_and_missing_capability(self):
        source = (ROOT / "submodules/TelegramUI/Sources/MyakoGramPushEnvironment.swift").read_text(encoding="utf-8")
        assertions = r'''
func profile(_ environment: String?) throws -> Data {
    var entitlements: [String: String] = [:]
    if let environment { entitlements["aps-environment"] = environment }
    let data = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": entitlements], format: .xml, options: 0)
    return Data([0x30, 0x82, 0xff]) + data + Data([0, 0xff])
}
let development = try profile("development")
let production = try profile("production")
let missing = try profile(nil)
let invalid = try profile("invalid")
assert(myakoGramPushEnvironment(profileData: development) == "development")
assert(myakoGramPushEnvironment(profileData: production) == "production")
assert(myakoGramPushEnvironment(profileData: missing) == nil)
assert(myakoGramPushEnvironment(profileData: invalid) == nil)
assert(myakoGramPushEnvironment(profileData: nil) == nil)
assert(myakoGramPushEnvironment(profileData: Data("broken <?xml".utf8)) == nil)
print("APNs profile parsing checks passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "push-tests.swift"
            path.write_text(source + "\n" + assertions, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
