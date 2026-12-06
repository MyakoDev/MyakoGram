"""Run the real isolated store and typecheck UIKit editors before the full build."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "submodules/SettingsUI/Sources"
SWIFT = shutil.which("swift")


@unittest.skipUnless(SWIFT, "Swift toolchain unavailable")
class LocalDemoStoreTests(unittest.TestCase):
    def run_swift(self, fixture):
        with tempfile.TemporaryDirectory() as temp:
            script = Path(temp) / "main.swift"
            script.write_text((SOURCES / "LocalDemoStore.swift").read_text(encoding="utf-8") + fixture, encoding="utf-8")
            result = subprocess.run([SWIFT, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_persistence_identity_replies_media_and_complete_deletion(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
var chat = LocalDemoChat()
chat.firstName = "Demo"; chat.lastName = "Profile"
chat.username = "local_name"; chat.displayId = "123456789"
chat.bio = "About"; chat.status = "Online"
let photo = root.appendingPathComponent("source")
try Data([1, 2, 3, 4]).write(to: photo)
let token = try store.importFile(photo, ext: "jpg")
chat.avatar = token
var incoming = LocalDemoMessage()
incoming.text = "Incoming"; incoming.outgoing = false
incoming.attachment = token; incoming.date = Date(timeIntervalSince1970: 1234567890)
var outgoing = LocalDemoMessage()
outgoing.text = "Outgoing"; outgoing.read = false
outgoing.replyTo = incoming.id; outgoing.reaction = "👍"
chat.messages = [incoming, outgoing]
try store.update { $0.append(chat) }
let reopened = try LocalDemoStore(directory: root)
assert(reopened.chats == [chat])
assert(reopened.chats[0].id != LocalDemoChat().id)
assert(reopened.chats[0].displayId == "123456789") // display only; UUID identity
let copied = try Data(contentsOf: reopened.file(token))
assert(copied == Data([1, 2, 3, 4]))
try reopened.update { $0[0].messages[1].text = "Edited"; $0[0].messages[1].read = true }
let edited = try LocalDemoStore(directory: root)
assert(edited.chats[0].messages[1].text == "Edited")
var removed: [String] = []
reopened.removedFile = { removed.append($0) }
try reopened.update { $0.removeAll() }
assert(reopened.chats.isEmpty && removed == [token])
let removedURL = try reopened.file(token)
assert(!fm.fileExists(atPath: removedURL.path))
let deleted = try LocalDemoStore(directory: root)
assert(deleted.chats.isEmpty)
''')

    def test_invalid_paths_corruption_and_failed_write_preserve_data(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
for token in ["../secret", "/tmp/file.jpg", "x.jpg", UUID().uuidString + ".jpg/../../x", UUID().uuidString + ".exe"] {
    do { _ = try store.file(token); fatalError("accepted invalid path") } catch {}
}
var original = LocalDemoChat(); original.firstName = "Preserved"
try store.update { $0.append(original) }
let metadata = root.appendingPathComponent("chats.json")
let bytes = try Data(contentsOf: metadata)
// Atomic replacement cannot overwrite a directory; in-memory state stays unchanged.
try fm.removeItem(at: metadata)
try fm.createDirectory(at: metadata, withIntermediateDirectories: false)
try Data([1]).write(to: metadata.appendingPathComponent("blocker"))
do { try store.update { $0.removeAll() }; fatalError("unexpected save success") } catch {}
assert(store.chats == [original])
try fm.removeItem(at: metadata)
try bytes.write(to: metadata)
let restored = try LocalDemoStore(directory: root)
assert(restored.chats == [original])
try Data("invalid-json".utf8).write(to: metadata)
do { _ = try LocalDemoStore(directory: root); fatalError("accepted corrupt metadata") } catch {}
let corruptBytes = try Data(contentsOf: metadata)
assert(corruptBytes == Data("invalid-json".utf8))
''')

    def test_limits_and_orphan_cleanup(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
do { try store.update { chats in for _ in 0..<101 { chats.append(LocalDemoChat()) } }; fatalError("limit ignored") } catch {}
assert(store.chats.isEmpty)
let empty = root.appendingPathComponent("empty")
try Data().write(to: empty)
do { _ = try store.importFile(empty, ext: "jpg"); fatalError("empty accepted") } catch {}
let source = root.appendingPathComponent("source")
try Data([1]).write(to: source)
let orphan = try store.importFile(source, ext: "mov")
store.cleanup()
let orphanURL = try store.file(orphan)
assert(!fm.fileExists(atPath: orphanURL.path))
assert(fm.fileExists(atPath: source.path)) // never removes arbitrary filenames
''')


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "iPhoneOS SDK requires macOS")
class LocalDemoEditorTypes(unittest.TestCase):
    def test_iphoneos_editor_types_and_availability(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk,
                                 str(SOURCES / "LocalDemoStore.swift"), str(SOURCES / "LocalDemoForm.swift")], capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
