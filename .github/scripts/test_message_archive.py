"""Exercise the production archive batch with minimal Telegram model fixtures.

This checks selection/version/delete rules, not Keychain, AES or UIKit.
"""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SWIFT = shutil.which("swift")
ROOT = Path(__file__).resolve().parents[2]

@unittest.skipUnless(SWIFT, "Swift toolchain unavailable")
class ArchiveTests(unittest.TestCase):
    def test_batch_consent_versions_deletion_and_exclusions(self):
        source = (ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramMessageArchive.swift").read_text(encoding="utf-8")
        models = source[source.index("public struct MyakoGramArchiveVersion"):source.index("private struct ArchiveEnvelope")]
        batch = source[source.index("final class MyakoGramArchiveBatch"):source.index("// A live local projection.")]
        fixture = r"""
import Foundation
public struct PeerId: Equatable {
    var namespace: Int32
    var value: Int64
    init(_ value: Int64) { self.namespace = 0; self.value = value }
    init(namespace: Int32, value: Int64) { self.namespace = namespace; self.value = value }
    func toInt64() -> Int64 { value }
}
struct MessageId { var peerId: PeerId; var namespace: Int32; var id: Int32 }
enum Namespaces { enum Message { static let Cloud: Int32 = 0 }; enum Peer { static let CloudUser: Int32 = 0; static let CloudGroup: Int32 = 1; static let CloudChannel: Int32 = 2 } }
struct Flags: OptionSet { let rawValue: Int; static let Incoming = Flags(rawValue: 1); static let CopyProtected = Flags(rawValue: 2); static let copyProtectionEnabled = Flags(rawValue: 4) }
class Peer { var debugDisplayTitle: String { "Sender / Chat" } }
class TelegramGroup: Peer { var flags: Flags = [] }
class TelegramChannel: Peer { var flags: Flags = [] }
class AutoremoveTimeoutMessageAttribute {}
class AutoclearTimeoutMessageAttribute {}
class TelegramMediaAction {}
enum StoreMessageId { case Id(MessageId), Partial }
struct StoreMessage { var id: StoreMessageId; var attributes: [Any] = []; var flags: Flags = [.Incoming]; var text = "original"; var media: [Any] = []; var authorId: PeerId? = PeerId(3); var timestamp: Int32 = 123; var threadId: Int64? = nil }
struct ValueBoxKey { let value: String; init(_ s: String) { self.value = s } }
private struct ArchiveEnvelope: Codable { var enabled: Bool }
private let archiveKey = ValueBoxKey("fixture")
private let archiveDiagnosticsKey = ValueBoxKey("fixture-diagnostics")
class PreferencesEntry {
    let data: Data
    init?<T: Encodable>(_ value: T?) { guard let value, let data = try? JSONEncoder().encode(value) else { return nil }; self.data = data }
    func get<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder().decode(type, from: data) }
}
class Transaction {
    var values: [String: PreferencesEntry] = [archiveKey.value: PreferencesEntry(ArchiveEnvelope(enabled: true))!]
    func getPeer(_ id: PeerId) -> Peer? { Peer() }
    func getMessage(_ id: MessageId) -> StoreMessage? { nil }
    func getPreferencesEntry(key: ValueBoxKey) -> PreferencesEntry? { values[key.value] }
    func setPreferencesEntry(key: ValueBoxKey, value: PreferencesEntry?) { values[key.value] = value }
}
var writeSucceeds = true
var persisted = MyakoGramArchiveState()
func myakoGramArchiveRead(transaction: Transaction, accountId: Int64) -> MyakoGramArchiveState? { persisted }
@discardableResult func myakoGramArchiveWrite(transaction: Transaction, accountId: Int64, state: MyakoGramArchiveState) -> Bool { guard writeSucceeds else { return false }; persisted = state; return true }
"""
        assertions = r"""
let transaction = Transaction()
let id = MessageId(peerId: PeerId(1), namespace: 0, id: 100)
var message = StoreMessage(id: .Id(id))
assert(persisted.enabled) // new user-authorized default
persisted.enabled = false
var batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush()
assert(persisted.records.isEmpty) // explicitly disabled
persisted.enabled = true
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush()
assert(persisted.records.isEmpty) // no participant consent
persisted.chats["1"] = "Chat"
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.capture(message)
message.text = "edited 👋"
batch.capture(message); batch.delete([id]); batch.flush()
assert(persisted.records.count == 1)
assert(persisted.records[0].versions.map { $0.text } == ["original", "edited 👋"])
assert(persisted.records[0].deletedAt != nil)
message.id = .Id(MessageId(peerId: PeerId(1), namespace: 0, id: 101))
message.attributes = [AutoremoveTimeoutMessageAttribute()]
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
message.attributes = [AutoclearTimeoutMessageAttribute()]
batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
message.attributes = []; message.flags = [.Incoming, .CopyProtected]
batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
message.flags = []; batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
message.flags = [.Incoming]; message.id = .Id(MessageId(peerId: PeerId(namespace: 99, value: 1), namespace: 0, id: 101))
batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
message.id = .Id(MessageId(peerId: PeerId(1), namespace: 0, id: 101)); message.media = [TelegramMediaAction()]
batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
persisted.enabled = false
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
message.media = []; batch.capture(message); batch.flush(); assert(persisted.records.count == 1)
// Failures are visible to the UI without discarding the previous archive.
persisted.enabled = true
writeSucceeds = false
message.text = "unsaved text"
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush()
let failure = transaction.getPreferencesEntry(key: archiveDiagnosticsKey)!.get(MyakoGramArchiveDiagnostics.self)!
assert(failure.lastOutcome == "write-failed")
assert(persisted.records.count == 1)
writeSucceeds = true
batch.flush()
let success = transaction.getPreferencesEntry(key: archiveDiagnosticsKey)!.get(MyakoGramArchiveDiagnostics.self)!
assert(success.lastOutcome == "saved")
assert(persisted.records.count == 2)
batch.flush()
assert(transaction.getPreferencesEntry(key: archiveDiagnosticsKey)!.get(MyakoGramArchiveDiagnostics.self) == success)
// Old v1 state decodes without enabling the new global mode or dropping records.
let oldJSON = "{\"enabled\":true,\"chats\":{\"1\":\"Chat\"},\"records\":[]}".data(using: .utf8)!
let migrated = try! JSONDecoder().decode(MyakoGramArchiveState.self, from: oldJSON)
assert(!migrated.allChats && migrated.includesChat("1") && !migrated.includesChat("2"))
persisted.allChats = true
message.id = .Id(MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, value: 20), namespace: 0, id: 200))
message.text = "channel post"; message.attributes = []; message.media = []
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush()
assert(persisted.records.count == 3) // no manual chat selection
message.id = .Id(MessageId(peerId: PeerId(21), namespace: 0, id: 201))
message.text = "bot reply"
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush()
assert(persisted.records.count == 4)
persisted.excludedChats["22"] = "Excluded"
message.id = .Id(MessageId(peerId: PeerId(22), namespace: 0, id: 202))
batch = MyakoGramArchiveBatch(transaction: transaction, accountId: 10)
batch.capture(message); batch.flush(); assert(persisted.records.count == 4)
message.id = .Id(MessageId(peerId: PeerId(namespace: 99, value: 23), namespace: 0, id: 203))
batch.capture(message); batch.flush(); assert(persisted.records.count == 4)
message.id = .Id(MessageId(peerId: PeerId(24), namespace: 0, id: 204))
message.attributes = [AutoclearTimeoutMessageAttribute()]
batch.capture(message); batch.flush(); assert(persisted.records.count == 4)
message.attributes = []; message.flags = [.Incoming, .CopyProtected]
batch.capture(message); batch.flush(); assert(persisted.records.count == 4)
print("Archive batch rules and failure reporting passed")
"""
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "archive-tests.swift"
            path.write_text(fixture + models + batch + assertions, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

if __name__ == "__main__":
    unittest.main()
