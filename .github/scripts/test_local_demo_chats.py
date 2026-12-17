"""Run the real isolated store and typecheck UIKit editors before the full build."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SWIFT = shutil.which("swift")


def swift_fragment(source, marker, opening="{", closing="}"):
    start = source.index(marker)
    first = source.index(opening, start)
    depth = 1
    for index in range(first + 1, len(source)):
        depth += (source[index] == opening) - (source[index] == closing)
        if depth == 0:
            return source[start:index + 1]
    raise ValueError("Unterminated Swift fragment: " + marker)


@unittest.skipUnless(SWIFT, "Swift toolchain unavailable")
class LocalDemoStoreTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "AVFoundation runtime requires macOS")
    def test_still_video_has_original_duration_no_audio_and_small_payload(self):
        writer = (ROOT / "submodules/TelegramUI/Sources/LocalChatStillVideo.swift").read_text(encoding="utf-8")
        self.run_swift(writer + r'''
let bitmap = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
bitmap.setFillColor(CGColor(gray: 0.5, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
let picture = bitmap.makeImage()!
var completed = false
var output: URL?
let writer = LocalChatStillVideoWriter { url in output = url; completed = true }
writer.start(image: picture, duration: 123.4)
let deadline = Date().addingTimeInterval(15)
while !completed && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
assert(completed && output != nil)
let path = output!
defer { try? FileManager.default.removeItem(at: path) }
let asset = AVURLAsset(url: path)
assert(abs(CMTimeGetSeconds(asset.duration) - 123.4) < 0.2)
assert(asset.tracks(withMediaType: .audio).isEmpty)
assert(!asset.tracks(withMediaType: .video).isEmpty)
let size = try FileManager.default.attributesOfItem(atPath: path.path)[.size] as! NSNumber
assert(size.intValue < 80 * 1024)
withExtendedLifetime(writer) {}
''')

    def test_import_draft_merge_keeps_identity_replies_reservations_and_cancel(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
let source = root.appendingPathComponent("source.jpg")
try Data([1, 2, 3]).write(to: source)
let token = try store.importFile(source, ext: "jpg", reserve: true)
let storedPath = try store.file(token).path
var draft = LocalDemoChat(); let uuid = draft.id
var first = LocalDemoMessage(); first.importedPeer = 42; first.importedMessage = 1; first.attachments = [token]; first.lightweightMedia = true
try draft.appendImportedMessages([first])
assert(store.chats.isEmpty && draft.id == uuid && draft.messages.count == 1)
var duplicate = first; duplicate.id = UUID()
var reply = LocalDemoMessage(); reply.importedPeer = 42; reply.importedMessage = 2; reply.replyTo = duplicate.id
try draft.appendImportedMessages([duplicate, reply])
assert(draft.messages.count == 2 && draft.messages.first(where: { $0.id == reply.id })?.replyTo == first.id)
let before = draft
do { try draft.appendImportedMessages((0..<5000).map { _ in LocalDemoMessage() }); assertionFailure("capacity") } catch {}
assert(draft == before && FileManager.default.fileExists(atPath: storedPath))
try store.update { $0 = [draft] }
store.releaseFiles([token])
assert(FileManager.default.fileExists(atPath: storedPath))
let restored = try LocalDemoStore(directory: root).chats[0]
assert(restored.messages.first(where: { $0.id == first.id })?.lightweightMedia == true)
try store.update { $0.removeAll() }
assert(!FileManager.default.fileExists(atPath: storedPath))
''')

    def test_profile_progress_counts_completed_work_only(self):
        progress = (ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalImportProgress.swift").read_text(encoding="utf-8")
        self.run_swift(progress + r'''
var p = LocalProfileImportProgress(includePublications: true)
assert(p.percent == 0)
var previous = 0
for stage in LocalProfileImportProgress.Stage.allCases where stage != .save {
    p.complete(stage); assert(p.percent >= previous && p.percent < 100)
    let before = p.percent; p.complete(stage); assert(p.percent == before); previous = before
}
assert(p.percent < 100); p.complete(.save); assert(p.percent == 100)
var noPosts = LocalProfileImportProgress(includePublications: false)
noPosts.complete(.publications); assert(noPosts.percent == 0)
for stage in LocalProfileImportProgress.Stage.allCases { noPosts.complete(stage) }
assert(noPosts.percent == 100)
''')

    def test_snow_modes_and_named_synthetic_avatar_gradient(self):
        snow = (ROOT / "submodules/TelegramUI/Sources/MyakoGramSnowView.swift").read_text(encoding="utf-8")
        avatar = (ROOT / "submodules/AvatarNode/Sources/AvatarNode.swift").read_text(encoding="utf-8")
        # UIKit imports this overlay in the app; the standalone host fixture must too.
        self.run_swift("import CoreGraphics\n" + swift_fragment(snow, "func myakoGramSnowRegion") + "\n" + swift_fragment(avatar, "func avatarPlaceholderColorIndex") + r'''
let screen = CGRect(x: 0, y: 0, width: 393, height: 852)
let island = myakoGramSnowRegion(bounds: screen, fullWidth: false, topInset: 59)
assert(island.midX == screen.midX && island.width <= 220 && island.maxY < 150 && screen.contains(island))
assert(myakoGramSnowRegion(bounds: screen, fullWidth: true, topInset: 59) == screen)
assert(myakoGramSnowRegion(bounds: .zero, fullWidth: false, topInset: 59) == .zero)
assert(avatarPlaceholderColorIndex(id: 12345, emptyNamespace: true) == 12345)
assert(avatarPlaceholderColorIndex(id: -1, emptyNamespace: true) == -1)
assert(avatarPlaceholderColorIndex(id: nil, emptyNamespace: false) == -1)
assert(avatarPlaceholderColorIndex(id: -123, emptyNamespace: false) == 123)
''')
    def test_push_chat_target_rejects_malformed_and_overflowing_identifiers(self):
        target = (ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramPushChatTarget.swift").read_text(encoding="utf-8")
        self.run_swift(target + r'''
let good = MyakoGramPushChatTarget(url: URL(string: "myakogram://open?account=9007199254740993&user=42&message=12")!, scheme: "myakogram")!
assert(good.account == 9007199254740993 && good.user == 42 && good.message == 12)
for value in ["account=1&user=0", "account=1&user=-1", "account=1&user=01", "account=1&user=2&user=3", "account=1&user=2&message=2147483648", "account=1&user=72057594037927936", "account=9223372036854775808&user=2", "account=1&user=2&url=https://evil.invalid"] {
    assert(MyakoGramPushChatTarget(url: URL(string: "myakogram://open?" + value)!, scheme: "myakogram") == nil)
}
for value in ["tg://open?account=1&user=2", "myakogram://open/path?account=1&user=2", "myakogram://name@open?account=1&user=2", "myakogram://open:443?account=1&user=2", "myakogram://open?account=1&user=2#fragment"] {
    assert(MyakoGramPushChatTarget(url: URL(string: value)!, scheme: "myakogram") == nil)
}
''')

    def test_import_metadata_does_not_replace_local_identity_and_capacity_failure_is_atomic(self):
        self.run_swift(r'''
let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let store = try LocalDemoStore(directory: directory)
var chat = LocalDemoChat(); let id = chat.id
var imported = LocalDemoMessage(); imported.importedPeer = 42; imported.importedMessage = 100
imported.text = "snapshot"; imported.read = true
chat.messages = [imported]
try store.update { $0 = [chat] }
let restored = try LocalDemoStore(directory: directory).chats[0]
assert(restored.id == id && restored.messages[0].id == imported.id)
assert(restored.messages[0].importedPeer == 42 && restored.messages[0].importedMessage == 100)
let before = try Data(contentsOf: directory.appendingPathComponent("chats.json"))
do { try store.update { $0[0].messages += (0..<5000).map { _ in LocalDemoMessage() } }; assertionFailure("capacity must fail") } catch {}
assert(store.chats[0].messages.count == 1)
let after = try Data(contentsOf: directory.appendingPathComponent("chats.json"))
assert(after == before)
''')

    def run_swift(self, fixture):
        with tempfile.TemporaryDirectory() as temp:
            script = Path(temp) / "main.swift"
            script.write_text((ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalChats.swift").read_text(encoding="utf-8") + fixture, encoding="utf-8")
            result = subprocess.run([SWIFT, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_premium_reaction_uses_real_media_accessor(self):
        media = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_TelegramMediaFile.swift").read_text(encoding="utf-8")
        menu = (ROOT / "submodules/TelegramUI/Sources/LocalChatMessageMenu.swift").read_text(encoding="utf-8")
        custom_case = next(line.strip() for line in media.splitlines() if line.strip().startswith("case CustomEmoji("))
        accessor = media[media.index("public struct Accessor:"):]
        extension = media[media.index("public extension TelegramMediaFile.Accessor") :]
        assignment = next(line.strip() for line in menu.splitlines() if "record.reaction = file" in line)
        # Use the production constructor, property body, attribute shape and
        # assignment. Only the unused flatbuffer representation is substituted.
        fixture = r'''
public struct StickerPackReference {}
enum Attribute {
    case Animated
''' + custom_case + r'''
}
public struct TelegramCore_TelegramMediaFileAttribute_CustomEmoji { let alt: String }
public enum AttributeKind { case telegrammediafileattributeCustomemoji }
public struct BufferAttribute {
    let valueType: AttributeKind = .telegrammediafileattributeCustomemoji
    func value<T>(type: T.Type) -> T? { nil }
}
public struct TelegramCore_TelegramMediaFile {
    let attributesCount: Int32 = 0
    func attributes(at: Int32) -> BufferAttribute? { nil }
}
public final class TelegramMediaFile {
    let attributes: [Attribute]
    init(_ attributes: [Attribute]) { self.attributes = attributes }
    public struct Accessor {
        let _wrappedFile: TelegramMediaFile?
        let _wrapped: TelegramCore_TelegramMediaFile?
        let _wrappedData: Data?
''' + swift_fragment(accessor, "public init(_ wrapped: TelegramMediaFile)") + "\n" + swift_fragment(extension, "var customEmojiAlt:") + r'''
    }
}
struct ReactionRecord { var reaction = "" }
func selectedReaction(_ file: TelegramMediaFile?) -> String {
    var record = ReactionRecord()
''' + assignment + r'''
    return record.reaction
}
assert(selectedReaction(nil).isEmpty)
assert(selectedReaction(TelegramMediaFile([.Animated])).isEmpty)
let emoji = TelegramMediaFile([.Animated, .CustomEmoji(isPremium: true, isSingleColor: false, alt: "❤️‍🔥", packReference: nil)])
assert(selectedReaction(emoji) == "❤️‍🔥")
'''
        self.run_swift(fixture)

    def test_local_reaction_actor_matches_opposite_message_author(self):
        render = (ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalChatRendering.swift").read_text(encoding="utf-8")
        model = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_ReactionsMessageAttribute.swift").read_text(encoding="utf-8")
        recent = model[model.index("public struct RecentPeer:"):]
        # Actual production constructors and helper, with unrelated Postbox
        # serialization omitted. No account or network is instantiated.
        fixture = r'''
public typealias PeerId = Int64
public struct MessageReaction {
    public enum Reaction: Equatable { case builtin(String), custom(Int64) }
    var value: Reaction; var count: Int32; var chosenOrder: Int?
''' + swift_fragment(model, "public init(value: Reaction, count:") + r'''
}
public final class ReactionsMessageAttribute {
    public struct RecentPeer {
        var value: MessageReaction.Reaction; var isLarge: Bool; var isUnseen: Bool
        var isMy: Bool; var peerId: PeerId; var timestamp: Int32?
''' + swift_fragment(recent, "public init(value: MessageReaction.Reaction,") + r'''
    }
    public struct TopPeer {}
    let canViewList: Bool; let isTags: Bool; let reactions: [MessageReaction]
    let recentPeers: [RecentPeer]; let topPeers: [TopPeer]
''' + swift_fragment(model, "public init(canViewList:") + "\n}\n"
        fixture += swift_fragment(render, "private func localChatReactionAttribute(") + r'''
for outgoing in [false, true] {
    for reaction in [MessageReaction.Reaction.builtin("❤️"), .custom(123)] {
        let value = localChatReactionAttribute(value: reaction, outgoing: outgoing, peerId: 100, ownPeerId: 200)
        assert(value.reactions[0].value == reaction && value.reactions[0].count == 1)
        assert(value.reactions[0].chosenOrder == (outgoing ? nil : 0))
        assert(value.recentPeers[0].isMy == !outgoing)
        assert(value.recentPeers[0].peerId == (outgoing ? 100 : 200))
        assert(!value.canViewList && value.topPeers.isEmpty)
    }
}
'''
        self.run_swift(fixture)

    def test_local_unique_gift_ribbon_uses_serial_and_backdrop(self):
        pane = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/LocalPeerInfoPaneNode.swift").read_text(encoding="utf-8")
        fixture = r'''
enum StarGift {
    case generic, unique(UniqueGift)
    struct UniqueGift {
        enum Attribute { case backdrop(String, Int64, Int32, Int32, Int32, Int32, Int32) }
        var number: Int32; var attributes: [Attribute]
    }
}
enum GiftItemComponent {
    struct Ribbon {
        enum Color: Equatable { case blue, custom(Int32, Int32) }
        enum Font: Equatable { case monospaced }
        var text: String; var font: Font; var color: Color
    }
}
''' + swift_fragment(pane, "private func localProfileGiftRibbon(") + r'''
assert(localProfileGiftRibbon(.generic) == nil)
let plain = localProfileGiftRibbon(.unique(.init(number: 98234, attributes: [])))!
assert(plain.text == "#98234" && plain.font == .monospaced && plain.color == .blue)
let colored = localProfileGiftRibbon(.unique(.init(number: 1, attributes: [.backdrop("Backdrop", 7, 11, 22, 33, 44, 50)])))!
assert(colored.text == "#1" && colored.color == .custom(22, 11))
'''
        self.run_swift(fixture)

    def test_business_initializer_covers_custom_contents_enum(self):
        # Compile the real enum and constructor switch before the expensive build.
        # Link is unused by this switch; the fixture avoids importing TelegramCore.
        account = (ROOT / "submodules/AccountContext/Sources/ChatController.swift").read_text(encoding="utf-8")
        business = (ROOT / "submodules/TelegramUI/Components/Settings/AutomaticBusinessMessageSetupScreen/Sources/AutomaticBusinessMessageSetupChatContents.swift").read_text(encoding="utf-8")
        fixture = "public enum TelegramBusinessChatLinks { public struct Link: Equatable { public init() {} } }\n"
        fixture += swift_fragment(account, "public enum ChatQuickReplyShortcutType") + "\n"
        fixture += swift_fragment(account, "public enum ChatCustomContentsKind") + "\n"
        fixture += "func initialShortcut(kind: ChatCustomContentsKind) -> String {\nlet initialShortcut: String\n"
        fixture += swift_fragment(business, "switch kind") + "\nreturn initialShortcut\n}\n"
        fixture += r'''
assert(initialShortcut(kind: .localChat).isEmpty)
assert(initialShortcut(kind: .quickReplyMessageInput(shortcut: "hello", shortcutType: .generic)) == "hello")
assert(initialShortcut(kind: .businessLinkSetup(link: .init())).isEmpty)
assert(initialShortcut(kind: .hashTagSearch(publicPosts: true)).isEmpty)
'''
        self.run_swift(fixture)

    def test_accessory_panels_wrap_local_messages(self):
        accessory = (ROOT / "submodules/TelegramUI/Sources/ChatInterfaceStateAccessoryPanels.swift").read_text(encoding="utf-8")
        panel = (ROOT / "submodules/TelegramUI/Components/Chat/ChatInputMessageAccessoryPanel/Sources/ChatInputMessageAccessoryPanel.swift").read_text(encoding="utf-8")
        engine = (ROOT / "submodules/TelegramCore/Sources/TelegramEngine/Messages/Message.swift").read_text(encoding="utf-8")
        # Minimal unrelated state; the conversion, panel classes and both call
        # expressions below come from production sources, not copied signatures.
        fixture = r'''
public typealias MessageId = Int32
public typealias EngineMessageReplyQuote = String
public typealias EngineMessageReplyInnerSubject = String
public struct Message {
    public let id: MessageId
    public let stableVersion: UInt32
}
public final class EngineMessage {
    public typealias Id = MessageId
    private let impl: Message
    public var id: Id { impl.id }
    public var stableVersion: UInt32 { impl.stableVersion }
'''
        fixture += swift_fragment(engine, "public init(_ impl: Message)") + "\n}\n"
        fixture += "public enum ChatInputMessageAccessoryPanel { public enum Contents {\n"
        fixture += swift_fragment(panel, "public final class Reply") + "\n"
        fixture += swift_fragment(panel, "public final class Edit") + "\n}}\n"
        fixture += r'''
enum Subject { case customChatContents(contents: AnyObject); case regular }
struct ChatPresentationInterfaceState { let subject: Subject? }
final class LocalChatContents {
    let messages: [MessageId: Message]
    init(_ messages: [MessageId: Message]) { self.messages = messages }
    func message(_ id: MessageId) -> Message? { messages[id] }
}
struct EditState { let messageId: MessageId }
struct ReplyState {
    let messageId: MessageId
    let quote: EngineMessageReplyQuote?
    let innerSubject: EngineMessageReplyInnerSubject?
}
'''
        fixture += swift_fragment(accessory, "private func localAccessoryPanelMessage") + "\n"
        fixture += r'''
let message = Message(id: 7, stableVersion: 3)
let local = LocalChatContents([7: message])
let chatPresentationInterfaceState = ChatPresentationInterfaceState(subject: .customChatContents(contents: local))
let editMessage = EditState(messageId: 7)
let replyMessageSubject = ReplyState(messageId: 7, quote: "quote", innerSubject: nil)
let edit =
'''
        fixture += swift_fragment(accessory, "ChatInputMessageAccessoryPanel.Contents.Edit(", "(", ")") + "\nlet reply =\n"
        fixture += swift_fragment(accessory, "ChatInputMessageAccessoryPanel.Contents.Reply(", "(", ")") + "\n"
        fixture += r'''
assert(edit.message?.id == 7 && edit.message?.stableVersion == 3)
assert(reply.message?.id == 7 && reply.quote == "quote")
assert(localAccessoryPanelMessage(state: chatPresentationInterfaceState, id: 8) == nil)
assert(localAccessoryPanelMessage(state: ChatPresentationInterfaceState(subject: .regular), id: 7) == nil)
assert(localAccessoryPanelMessage(state: ChatPresentationInterfaceState(subject: nil), id: 7) == nil)
assert(localAccessoryPanelMessage(state: ChatPresentationInterfaceState(subject: .customChatContents(contents: NSObject())), id: 7) == nil)
'''
        self.run_swift(fixture)

    def test_local_profile_status_module_import(self):
        # Compile the real public type in its owning module, rather than putting
        # it beside the client: Swift imports are scoped to each source file.
        source = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/LocalPeerInfoProfile.swift").read_text(encoding="utf-8")
        pane = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoPaneNode/Sources/PeerInfoPaneNode.swift").read_text(encoding="utf-8")
        status = swift_fragment(pane, "public struct PeerInfoStatusData")
        call = swift_fragment(source, "PeerInfoStatusData(", "(", ")")
        # Only the unrelated key enum is a fixture. The type and constructor
        # expression come from production sources; no UIKit/Bazel is needed.
        provider = "public enum PeerInfoPaneKey: Int32 { case media }\n" + status
        imports = "\n".join(line for line in source.splitlines() if line in ("import Foundation", "import PeerInfoPaneNode"))
        client = imports + "\nstruct Chat { let online: Bool? }\nlet chat = Chat(online: true)\nlet text = \"Local Chat\"\nlet isActivity = true\nlet status = " + call + "\n"
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            module = directory / "PeerInfoPaneNode.swift"
            module.write_text(provider, encoding="utf-8")
            compiler = shutil.which("swiftc")
            self.assertIsNotNone(compiler, "Swift compiler unavailable")
            flags = ["-swift-version", "5", "-warnings-as-errors"]
            if sys.platform == "darwin":
                sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
                flags += ["-target", "arm64-apple-ios13.0", "-sdk", sdk]
            result = subprocess.run([compiler, "-emit-module", "-module-name", "PeerInfoPaneNode", *flags, str(module), "-o", str(directory / "PeerInfoPaneNode.swiftmodule")], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            main = directory / "main.swift"
            main.write_text(client, encoding="utf-8")
            command = [compiler, "-typecheck", *flags, "-I", temp, str(main)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            main.write_text(client.replace("import PeerInfoPaneNode", ""), encoding="utf-8")
            missing_import = subprocess.run(command, capture_output=True, text=True, timeout=60)
            self.assertNotEqual(missing_import.returncode, 0)
            self.assertIn("cannot find 'PeerInfoStatusData' in scope", missing_import.stderr)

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
incoming.text = "Incoming"; incoming.outgoing = false; incoming.localIndex = 1
incoming.attachment = token; incoming.date = Date(timeIntervalSince1970: 1234567890)
var outgoing = LocalDemoMessage()
outgoing.text = "Outgoing"; outgoing.read = false; outgoing.localIndex = 2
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

    def test_legacy_migration_and_stable_message_indices(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
var chat = LocalDemoChat(); chat.firstName = "Legacy"
var a = LocalDemoMessage(); a.text = "One"
var b = LocalDemoMessage(); b.text = "Two"; b.replyTo = a.id
chat.messages = [a, b]
try store.update { $0 = [chat] }
let metadata = root.appendingPathComponent("chats.json")
var json = try JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as! [String: Any]
var chats = json["chats"] as! [[String: Any]]
var messages = chats[0]["messages"] as! [[String: Any]]
for i in messages.indices { messages[i].removeValue(forKey: "localIndex") }
chats[0]["messages"] = messages; chats[0].removeValue(forKey: "createdAt")
json["chats"] = chats
try JSONSerialization.data(withJSONObject: json).write(to: metadata)
let migrated = try LocalDemoStore(directory: root)
assert(migrated.chats[0].id == chat.id)
assert(migrated.chats[0].messages.map { $0.localIndex! } == [1, 2])
assert(migrated.chats[0].messages[1].replyTo == a.id)
let peer = LocalDemoStore.peerValue(chat.id)
assert(peer >= 0 && peer <= 0x0000ffffffffffff)
try migrated.update { $0[0].displayId = "real-looking-display-only"; $0[0].messages.removeFirst(); $0[0].messages.append(LocalDemoMessage()) }
assert(LocalDemoStore.peerValue(migrated.chats[0].id) == peer)
assert(migrated.chats[0].messages.map { $0.localIndex! } == [2, 3])
let reopened = try LocalDemoStore(directory: root)
assert(reopened.chats == migrated.chats)
let uuids = (0..<1000).map { _ in UUID() }
assert(Set(uuids.map(LocalDemoStore.peerValue)).count == uuids.count)
''')

    def test_duplicate_indices_rejected_without_overwriting(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
var chat = LocalDemoChat(); chat.messages = [LocalDemoMessage(), LocalDemoMessage()]
try store.update { $0 = [chat] }
let original = store.chats
let metadata = root.appendingPathComponent("chats.json")
let bytes = try Data(contentsOf: metadata)
for invalid in [Int32(0), -1, 2] {
    do { try store.update { $0[0].messages[0].localIndex = invalid }; fatalError("accepted invalid index") } catch {}
    assert(store.chats == original)
    let unchanged = try Data(contentsOf: metadata)
    assert(unchanged == bytes)
}
do { try store.update { $0.append($0[0]) }; fatalError("accepted duplicate chat") } catch {}
do { try store.update { $0[0].messages.append($0[0].messages[0]) }; fatalError("accepted duplicate UUID") } catch {}
var json = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
var chats = json["chats"] as! [[String: Any]]
var messages = chats[0]["messages"] as! [[String: Any]]
messages[1]["localIndex"] = messages[0]["localIndex"]
chats[0]["messages"] = messages; json["chats"] = chats
let corrupt = try JSONSerialization.data(withJSONObject: json)
try corrupt.write(to: metadata)
do { _ = try LocalDemoStore(directory: root); fatalError("accepted duplicate saved index") } catch {}
let preserved = try Data(contentsOf: metadata)
assert(preserved == corrupt)
''')

    def test_pending_delivery_persistence_block_and_exactly_once(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
let future = Date().addingTimeInterval(3600)
var chat = LocalDemoChat(); chat.firstName = "Timer"
var existing = LocalDemoMessage(); existing.text = "Visible"
var pending = LocalDemoMessage(); pending.text = "Later"; pending.outgoing = false; pending.read = false; pending.scheduledAt = future; pending.date = future
chat.messages = [existing, pending]
try store.update { $0 = [chat] }
assert(store.chats[0].visibleMessages.map(\.text) == ["Visible"])
let reopened = try LocalDemoStore(directory: root)
assert(reopened.chats[0].messages[1].scheduledAt == future)
try reopened.deliverScheduledMessages(now: future.addingTimeInterval(-1))
assert(reopened.chats[0].visibleMessages.count == 1)
try reopened.deliverScheduledMessages(now: future)
let delivered = reopened.chats[0].messages[1]
assert(delivered.id == pending.id && delivered.date == future && !delivered.outgoing && !delivered.read)
assert(delivered.scheduledAt == nil && delivered.version == 1)
try reopened.deliverScheduledMessages(now: future.addingTimeInterval(100))
assert(reopened.chats[0].messages[1] == delivered)
try reopened.update { $0[0].messages.append(pending); $0[0].messages[2].id = UUID() }
try reopened.update { $0[0].setBlocked(true) }
assert(reopened.chats[0].blocked == true && reopened.chats[0].messages.count == 2)
try reopened.deliverScheduledMessages(now: future.addingTimeInterval(100))
assert(reopened.chats[0].visibleMessages.count == 2)
try reopened.update { $0.removeAll() }
try reopened.deliverScheduledMessages(now: future)
assert(reopened.chats.isEmpty)
// Catch up a persisted overdue message on reopening, without a running timer.
let stale = try LocalDemoStore(directory: root)
pending.id = UUID(); pending.scheduledAt = Date(timeIntervalSince1970: 1)
chat.messages = [pending]
try stale.update { $0 = [chat] }
let caughtUp = try LocalDemoStore(directory: root)
assert(caughtUp.chats[0].visibleMessages.count == 1)
assert(caughtUp.chats[0].messages[0].date == Date(timeIntervalSince1970: 1))
''')

    def test_main_queue_timer_delivers_without_manual_flush(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
var chat = LocalDemoChat(); chat.firstName = "Automatic"
var pending = LocalDemoMessage(); pending.text = "Automatic reply"; pending.outgoing = false; pending.read = false
let date = Date().addingTimeInterval(0.15); pending.scheduledAt = date; pending.date = date
chat.messages = [pending]
try store.update { $0 = [chat] }
var delivered = 0
let observer = NotificationCenter.default.addObserver(forName: LocalDemoStore.changed, object: store, queue: nil) { _ in
    if store.chats[0].visibleMessages.count == 1 { delivered += 1 }
}
defer { NotificationCenter.default.removeObserver(observer) }
let deadline = Date().addingTimeInterval(5)
while store.chats[0].visibleMessages.isEmpty && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
assert(store.chats[0].visibleMessages.count == 1, "Dispatch timer never delivered")
assert(store.chats[0].visibleMessages[0].date == date && delivered == 1)
RunLoop.current.run(until: Date().addingTimeInterval(0.1))
assert(delivered == 1)
// Cancel a future reply before its deadline; it must never reappear.
var cancelled = LocalDemoMessage(); cancelled.outgoing = false; cancelled.scheduledAt = Date().addingTimeInterval(0.1)
try store.update { $0[0].messages.append(cancelled) }
try store.update { $0[0].messages.removeAll { $0.scheduledAt != nil } }
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
assert(store.chats[0].messages.count == 1)
''')

    def test_public_snapshot_preserves_identity_and_gift_roundtrip(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
var chat = LocalDemoChat(); chat.messages = [LocalDemoMessage()]; chat.isContact = true; chat.blocked = true
chat.wallpaperData = Data([1]); let before = chat
var profile = LocalDemoChat(); profile.firstName = "Public"; profile.displayId = "123456789"; profile.premium = true
let gift = LocalDemoGift(title: "Gift", slug: "Gift-1", data: Data([2]))
profile.gifts = [gift]; chat.applyPublicProfile(profile)
assert(chat.id == before.id && chat.createdAt == before.createdAt && chat.messages == before.messages)
assert(chat.isContact == true && chat.blocked == true && chat.wallpaperData == before.wallpaperData)
assert(chat.displayId == "123456789" && LocalDemoStore.peerValue(chat.id) == LocalDemoStore.peerValue(before.id))
chat.addGift(LocalDemoGift(title: "Updated", slug: "Gift-1", data: Data([3])))
assert(chat.gifts!.count == 1 && chat.gifts![0].title == "Updated")
let store = try LocalDemoStore(directory: root); try store.update { $0 = [chat] }
let restored = try LocalDemoStore(directory: root)
assert(restored.chats == store.chats)
''')

    def test_public_input_validation(self):
        self.run_swift(r'''
assert(LocalProfileInput.username(" @person_1 ") == "person_1")
assert(LocalProfileInput.username("https://t.me/person") == "person")
assert(LocalProfileInput.username("t.me/person") == "person")
for value in ["", "t.me/+invite", "https://evil.example/person", "https://t.me/person?x=1", "https://user@t.me/person", "../person", "pеrson", "https://t.me/person/", String(repeating: "a", count: 33)] { assert(LocalProfileInput.username(value) == nil, value) }
assert(LocalProfileInput.giftSlug("https://t.me/nft/PlushPepe-123") == "PlushPepe-123")
for value in ["http://t.me/nft/Gift-1", "https://t.me.evil/nft/Gift-1", "https://t.me/nft/Gift-1?x=1", "https://t.me:443/nft/Gift-1", "https://t.me/nft/../", "https://t.me/nft/Gift%2D1", "https://t.me/nft/"] { assert(LocalProfileInput.giftSlug(value) == nil, value) }
''')

    def test_collectible_status_pattern_and_publications_roundtrip(self):
        source = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_CachedUserData.swift").read_text(encoding="utf-8")
        status = swift_fragment(source, "public struct PeerEmojiStatus")
        # Execute the real Codable implementations. FlatBuffers are unrelated to
        # the isolated JSON snapshot and unavailable in this Foundation fixture.
        for marker in ("public init(flatBuffersObject:", "public func encodeToFlatBuffers("):
            while marker in status:
                status = status.replace(swift_fragment(status, marker), "", 1)
        fixture = status + r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
let source = root.appendingPathComponent("source")
try Data([1, 2, 3]).write(to: source)
let token = try store.importFile(source, ext: "jpg", reserve: true)
let status = PeerEmojiStatus(content: .starGift(id: 1, fileId: 2, title: "Gift", slug: "Gift-1", patternFileId: 3, innerColor: 4, outerColor: 5, patternColor: 6, textColor: 7), expirationDate: 123456789)
var profile = LocalDemoChat()
profile.emojiStatusData = try JSONEncoder().encode(status)
profile.profileColor = 3; profile.profileBackgroundEmojiId = 333; profile.backgroundEmojiId = 444
profile.collectibleColorData = Data([8]); profile.nameColor = 2
profile.publications = [LocalDemoPublication(id: 7, thumbnail: token, timestamp: 100, videoDuration: 12.5)]
profile.publicationsFirst = true
var collection = LocalDemoGiftCollection(id: 1, title: "❤️ Hearts"); collection.iconData = Data([9])
profile.giftCollections = [collection]
var chat = LocalDemoChat(); let originalId = chat.id; chat.messages = [LocalDemoMessage()]
chat.applyPublicProfile(profile)
assert(chat.id == originalId && chat.messages.count == 1)
try store.update { $0 = [chat] }; store.releaseFiles([token])
let reopened = try LocalDemoStore(directory: root)
let result = reopened.chats[0]
assert(try JSONDecoder().decode(PeerEmojiStatus.self, from: result.emojiStatusData!) == status)
assert(result.profileBackgroundEmojiId == 333 && result.backgroundEmojiId == 444)
assert(result.collectibleColorData == Data([8]) && result.nameColor == 2)
assert(result.giftCollections![0] == collection)
assert(result.publicationsFirst == true && result.publications![0].videoDuration == 12.5)
assert(FileManager.default.fileExists(atPath: try reopened.file(token).path))
try reopened.update { $0.removeAll() }
assert(!FileManager.default.fileExists(atPath: try reopened.file(token).path))
'''
        # Swift assert's autoclosure does not accept throwing expressions.
        fixture = fixture.replace('assert(try JSONDecoder().decode(PeerEmojiStatus.self, from: result.emojiStatusData!) == status)', 'let restoredStatus = try JSONDecoder().decode(PeerEmojiStatus.self, from: result.emojiStatusData!)\nassert(restoredStatus == status)')
        fixture = fixture.replace('assert(FileManager.default.fileExists(atPath: try reopened.file(token).path))', 'let tokenPath = try reopened.file(token).path\nassert(FileManager.default.fileExists(atPath: tokenPath))').replace('assert(!FileManager.default.fileExists(atPath: try reopened.file(token).path))', 'assert(!FileManager.default.fileExists(atPath: tokenPath))')
        self.run_swift(fixture)

    def test_unread_delivery_and_independent_peer_block_timer(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
let future = Date().addingTimeInterval(3600)
var chat = LocalDemoChat(); chat.notificationsEnabled = true
var pending = LocalDemoMessage(); pending.outgoing = false; pending.read = false; pending.scheduledAt = future
chat.messages = [pending]; chat.scheduledPeerBlockAt = future
try store.update { $0 = [chat] }
assert(store.chats[0].unreadCount == 0)
try store.deliverScheduledMessages(now: future)
assert(store.chats[0].unreadCount == 1 && store.chats[0].blockedByPeer == true)
assert(store.chats[0].blocked != true && store.chats[0].scheduledPeerBlockAt == nil)
let once = store.chats; try store.deliverScheduledMessages(now: future.addingTimeInterval(1)); assert(once == store.chats)
let reopened = try LocalDemoStore(directory: root)
assert(reopened.chats[0].unreadCount == 1 && reopened.chats[0].blockedByPeer == true)
store.setActiveChat(chat.id); assert(store.chats[0].unreadCount == 0)
try store.update { values in
    var second = pending; second.id = UUID(); second.localIndex = nil
    values[0].messages.append(second)
}
try store.deliverScheduledMessages(now: future)
assert(store.chats[0].unreadCount == 0)
store.setActiveChat(nil)
try store.update { $0[0].scheduledPeerBlockAt = future.addingTimeInterval(100); $0[0].blockedByPeer = false }
try store.update { $0[0].scheduledPeerBlockAt = nil }
try store.deliverScheduledMessages(now: future.addingTimeInterval(200))
assert(store.chats[0].blockedByPeer == false)
''')

    def test_import_preserves_username_order_and_existing_consent(self):
        editor = (ROOT / "submodules/TelegramUI/Sources/LocalChatProfileController.swift").read_text(encoding="utf-8")
        change = swift_fragment(editor, "switch id { case 0:")
        self.run_swift(r'''
var original = LocalDemoChat()
original.firstName = "Example"; original.username = "rare_name"
original.usernames = [LocalDemoUsername(username: "rare_name", flags: 2), LocalDemoUsername(username: "main_name", flags: 3), LocalDemoUsername(username: "inactive_nft", flags: 0), LocalDemoUsername(username: "OtherNFT", flags: 2)]
original.mainProfileTab = 6; original.publicationsFirst = true
// A metadata import must not grant permission to an older conversation.
original.publicationCopyConsentVersion = 999
var chat = LocalDemoChat()
chat.messages = [LocalDemoMessage()]
let id = chat.id
chat.applyPublicProfile(original)
assert(chat.id == id && chat.messages.count == 1 && chat.publicationCopyConsentVersion == nil)
assert(chat.visibleUsernames == ["rare_name", "main_name", "OtherNFT"])
assert(chat.mainProfileTab == 6 && chat.publicationsFirst == true)
chat.publicationCopyConsentVersion = 1
chat.applyPublicProfile(original)
assert(chat.publicationCopyConsentVersion == 1)
let encoded = try JSONEncoder().encode(chat)
let restored = try JSONDecoder().decode(LocalDemoChat.self, from: encoded)
assert(restored.usernames == original.usernames && restored.visibleUsernames == chat.visibleUsernames)
assert(restored.mainProfileTab == 6 && restored.publicationCopyConsentVersion == 1)
// Old records remain readable without new snapshot or consent fields.
var legacyJSON = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
for key in ["usernames", "mainProfileTab", "publicationCopyConsentVersion"] { legacyJSON.removeValue(forKey: key) }
let legacy = try JSONDecoder().decode(LocalDemoChat.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
assert(legacy.visibleUsernames == ["rare_name"] && legacy.publicationCopyConsentVersion == nil)
func updateField(_ id: Int32, _ text: String, _ chat: inout LocalDemoChat) {
''' + change + r'''
}
updateField(2, "@replacement", &chat)
assert(chat.username == "replacement" && chat.usernames == nil && chat.visibleUsernames == ["replacement"])
assert(chat.publicationCopyConsentVersion == 1)
''')

    def test_profile_panes_match_native_main_tab_and_default(self):
        profile = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/LocalPeerInfoProfile.swift").read_text(encoding="utf-8")
        cached = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_CachedUserData.swift").read_text(encoding="utf-8")
        pane = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoPaneNode/Sources/PeerInfoPaneNode.swift").read_text(encoding="utf-8")
        fixture = swift_fragment(cached, "public enum TelegramProfileTab") + "\n"
        fixture += "public enum PeerInfoPaneKey: Equatable { case files, gifs, gifts, links, media, music, stories, voice, savedMessages\n"
        fixture += swift_fragment(pane, "public init(tab:") + "\n}\n"
        fixture += swift_fragment(profile, "func localProfilePanes") + "\n"
        fixture += r'''
var chat = LocalDemoChat()
chat.publications = [LocalDemoPublication(id: 1, thumbnail: "image", timestamp: 1, videoDuration: nil)]
chat.gifts = [LocalDemoGift(title: "Gift", slug: nil, data: Data())]
assert(localProfilePanes(chat) == [.stories, .gifts, .media, .savedMessages])
chat.mainProfileTab = TelegramProfileTab.gifts.rawValue
assert(localProfilePanes(chat) == [.gifts, .stories, .media, .savedMessages])
chat.mainProfileTab = TelegramProfileTab.media.rawValue
assert(localProfilePanes(chat) == [.media, .stories, .gifts, .savedMessages])
chat.publicationsFirst = false; chat.mainProfileTab = TelegramProfileTab.posts.rawValue
assert(localProfilePanes(chat).first == .stories)
let restored = try JSONDecoder().decode(LocalDemoChat.self, from: JSONEncoder().encode(chat))
assert(localProfilePanes(restored).first == .stories)
chat.mainProfileTab = TelegramProfileTab.gifts.rawValue; chat.gifts = []
assert(localProfilePanes(chat) == [.stories, .media, .savedMessages])
chat.publications = nil; chat.publicationImportReport = LocalDemoPublicationImportReport()
assert(!localProfilePanes(chat).contains(.stories))
chat.publicationImportReport = nil
assert(localProfilePanes(chat) == [.media, .savedMessages])
'''
        self.run_swift(fixture)

    def test_calendar_year_and_snow_settings_bounds(self):
        picker = (ROOT / "submodules/TelegramUI/Sources/LocalChatAssetPicker.swift").read_text(encoding="utf-8")
        settings = (ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramSnowSettings.swift").read_text(encoding="utf-8")
        self.run_swift(settings + "\n" + swift_fragment(picker, "func localChatCombinedDate") + r'''
var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
let day = calendar.date(from: DateComponents(year: 2032, month: 2, day: 29))!
let time = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 18, minute: 37))!
let date = localChatCombinedDate(day: day, time: time, minimum: nil, calendar: calendar)
let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
assert(parts.year == 2032 && parts.month == 2 && parts.day == 29 && parts.hour == 18 && parts.minute == 37)
let minimum = day.addingTimeInterval(23 * 3600)
assert(localChatCombinedDate(day: day, time: time, minimum: minimum, calendar: calendar) == minimum)
var snow = MyakoGramSnowSettings()
assert(!snow.enabled && snow.effectiveCount == 35)
assert(!snow.fullWidth && !snow.brandColor)
let legacySnow = try JSONDecoder().decode(MyakoGramSnowSettings.self, from: Data(#"{"enabled":true,"count":70}"#.utf8))
assert(legacySnow.enabled && legacySnow.effectiveCount == 70 && !legacySnow.fullWidth && !legacySnow.brandColor)
snow.count = -100; assert(snow.effectiveCount == 0)
snow.count = 100000; assert(snow.effectiveCount == 100)
snow.enabled = true; snow.count = 60; snow.fullWidth = true; snow.brandColor = true
let restoredSnow = try JSONDecoder().decode(MyakoGramSnowSettings.self, from: JSONEncoder().encode(snow))
assert(restoredSnow == snow)
''')

    def test_local_paid_confirmation_never_uses_account_context(self):
        paid = (ROOT / "submodules/TelegramUI/Sources/Chat/ChatControllerPaidMessage.swift").read_text(encoding="utf-8")
        local = swift_fragment(paid, "if let local = self.localChatContents")
        self.run_swift(r'''
struct StarsAmount { let value: Int64; let nanos: Int32 }
struct EnginePeer { init(_ peer: Int) {} }
struct EngineRenderedPeer { init(peer: EnginePeer) {} }
struct Surface { enum Root { case root }; static func window(_ root: Root) -> Surface { Surface() } }
final class Alert { let pay: () -> Void; init(_ pay: @escaping () -> Void) { self.pay = pay } }
var confirmations = 0
func chatMessagePaymentAlertController(context: Any?, presentationData: Int, updatedPresentationData: Int?, peers: [EngineRenderedPeer], count: Int32, amount: StarsAmount, totalAmount: StarsAmount?, hasCheck: Bool, navigationController: Any?, completion: @escaping (Bool) -> Void) -> Alert {
    assert(context == nil && navigationController == nil && !hasCheck && count > 0)
    assert(amount.value == 25)
    confirmations += 1
    return Alert { completion(false) }
}
final class Local {
    var chat: LocalDemoChat? = LocalDemoChat()
    var sendingOutgoing = true
    var localPeer: Int { 1 }
}
final class Controller {
    var localChatContents: Local? = Local()
    var presentationData = 0
    var alert: Alert?
    func present(_ value: Alert, in surface: Surface) { alert = value }
    func check(count: Int32 = 1, completion: @escaping (Bool) -> Void) {
''' + local + r'''
        fatalError("Local path entered the real payment flow")
    }
}
let controller = Controller()
var sends = 0
controller.check { _ in sends += 1 }
assert(sends == 1 && confirmations == 0)
controller.localChatContents!.chat!.sendPaidMessageStars = 25
controller.check { postpone in assert(!postpone); sends += 1 }
assert(confirmations == 1 && sends == 1)
controller.alert!.pay()
assert(sends == 2)
controller.localChatContents!.sendingOutgoing = false
controller.check { _ in sends += 1 }
assert(confirmations == 1 && sends == 3)
''')

    def test_publication_preview_copies_files_between_stores(self):
        editor = (ROOT / "submodules/TelegramUI/Sources/LocalChatProfileController.swift").read_text(encoding="utf-8")
        copy = swift_fragment(editor, "if var publications = chat.publications")
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root.appendingPathComponent("source"))
let preview = try LocalDemoStore(directory: root.appendingPathComponent("preview"))
let asset = root.appendingPathComponent("image")
try Data([1, 2, 3]).write(to: asset)
let token = try store.importFile(asset, ext: "jpg")
var chat = LocalDemoChat()
chat.publications = [LocalDemoPublication(id: 1, thumbnail: token, timestamp: 100, videoDuration: 12.5)]
try store.update { $0 = [chat] }
''' + copy + r'''
try preview.update { $0 = [chat] }
let copied = chat.publications![0]
assert(copied.thumbnail != token && copied.videoDuration == 12.5)
let sourceData = try Data(contentsOf: store.file(token))
let previewData = try Data(contentsOf: preview.file(copied.thumbnail))
assert(sourceData == previewData)
try preview.update { $0.removeAll() }
let sourceURL = try store.file(token)
assert(FileManager.default.fileExists(atPath: sourceURL.path))
''')

    def test_publication_failure_report_survives_without_erasing_previous_items(self):
        self.run_swift(r'''
var existing = LocalDemoChat()
existing.publications = [LocalDemoPublication(id: 1, thumbnail: "old", timestamp: 1, videoDuration: nil)]
var incoming = LocalDemoChat()
var report = LocalDemoPublicationImportReport(); report.state = .failed; report.rpcCode = 400
incoming.publicationImportReport = report
existing.applyPublicProfile(incoming)
let saved = try JSONDecoder().decode(LocalDemoChat.self, from: JSONEncoder().encode(existing))
assert(saved.publications?.count == 1 && saved.publicationImportReport?.state == .failed)
assert(saved.publicationImportReport?.rpcCode == 400)
assert(!report.summary(russian: false).contains("has no saved publications"))
report.state = .timedOut; report.received = 3; report.eligible = 3; report.imported = 1; report.failedPreviews = 2
assert(report.summary(russian: false).contains("30 seconds"))
assert(report.summary(russian: true).contains("30"))
report = LocalDemoPublicationImportReport(); report.state = .complete
assert(report.summary(russian: false).contains("has no saved publications"))
''')

    def test_saved_publications_rpc_preserves_errors_and_does_not_wait_for_albums(self):
        source = (ROOT / "submodules/TelegramCore/Sources/TelegramEngine/Messages/LocalProfilePublications.swift").read_text(encoding="utf-8")
        fixture = r'''
public enum NoError: Error {}
public struct Signal<V, E: Error> {
    let result: Result<V, E>
    static func single(_ value: V) -> Signal { Signal(result: .success(value)) }
    static func fail(_ error: E) -> Signal { Signal(result: .failure(error)) }
}
infix operator |> : AdditionPrecedence
func |> <A, B>(a: A, f: (A) -> B) -> B { f(a) }
func castError<V, E: Error>(_ type: E.Type) -> (Signal<V, NoError>) -> Signal<V, E> {
    { source in switch source.result { case let .success(value): return .single(value); case .failure: fatalError() } }
}
func mapError<V, E: Error, F: Error>(_ f: @escaping (E) -> F) -> (Signal<V, E>) -> Signal<V, F> {
    { Signal(result: $0.result.mapError(f)) }
}
func mapToSignal<A, B, E: Error>(_ f: @escaping (A) -> Signal<B, E>) -> (Signal<A, E>) -> Signal<B, E> {
    { source in switch source.result { case let .success(value): return f(value); case let .failure(error): return .fail(error) } }
}
public typealias PeerId = Int32
struct Peer { let id: Int32 }
func apiInputPeer(_ peer: Peer) -> Api.InputPeer? { peer.id }
enum Api {
    typealias InputPeer = Int32
    struct StoryItem { let id: Int32; var deleted = false }
    struct StoryData { let stories: [StoryItem]; let count: Int32; var chats: [Int] = []; var users: [Int] = [] }
    enum stories { enum Stories { case stories(StoryData) } }
    struct Request { let peer: Int32; let offsetId: Int32; let limit: Int32 }
    enum functions { enum stories {
        static func getPinnedStories(peer: Int32, offsetId: Int32, limit: Int32) -> Request { Request(peer: peer, offsetId: offsetId, limit: limit) }
    } }
}
public enum Stories {
    public struct Item { let id: Int32 }
    enum StoredItem {
        case item(Item)
        init?(apiStoryItem: Api.StoryItem, peerId: PeerId, transaction: Transaction) {
            guard !apiStoryItem.deleted else { return nil }; self = .item(Item(id: apiStoryItem.id))
        }
    }
}
final class Transaction {
    var peer: Peer? = Peer(id: 7)
    func getPeer(_ id: PeerId) -> Peer? { peer }
}
final class Postbox {
    let value = Transaction()
    func transaction<T>(_ f: (Transaction) -> T) -> Signal<T, NoError> { .single(f(value)) }
}
struct MTRpcError: Error { let errorCode: Int32 }
final class Network {
    var calls: [Api.Request] = []
    var result: Result<Api.stories.Stories, MTRpcError> = .success(.stories(Api.StoryData(stories: [], count: 0)))
    func request(_ request: Api.Request, automaticFloodWait: Bool) -> Signal<Api.stories.Stories, MTRpcError> {
        assert(!automaticFloodWait); calls.append(request); return Signal(result: result)
    }
}
public final class Account { let postbox = Postbox(); let network = Network(); let peerId: PeerId = 1 }
struct AccumulatedPeers { init(transaction: Transaction, chats: [Int], users: [Int]) {} }
func updatePeers(transaction: Transaction, accountPeerId: PeerId, peers: AccumulatedPeers) {}
'''
        fixture += "\n".join(line for line in source.splitlines() if not line.startswith("import "))
        fixture += r'''
let account = Account()
account.postbox.value.peer = nil
if case .failure(.peerUnavailable) = requestLocalProfilePublications(account: account, peerId: 7).result {} else { fatalError("Missing peer became a successful empty page") }
assert(account.network.calls.isEmpty)
account.postbox.value.peer = Peer(id: 7)
account.network.result = .failure(MTRpcError(errorCode: 400))
if case .failure(.requestFailed(400)) = requestLocalProfilePublications(account: account, peerId: 7).result {} else { fatalError("RPC error became a successful empty page") }
account.network.result = .success(.stories(Api.StoryData(stories: [Api.StoryItem(id: 1), Api.StoryItem(id: 2, deleted: true)], count: 5)))
guard case let .success(page) = requestLocalProfilePublications(account: account, peerId: 7).result else { fatalError() }
assert(page.receivedCount == 2 && page.totalCount == 5 && page.items.map(\.id) == [1])
assert(account.network.calls.count == 2)
assert(account.network.calls.allSatisfy { $0.peer == 7 && $0.offsetId == 0 && $0.limit == 60 })
'''
        self.run_swift(fixture)

    def test_profile_pane_background_does_not_cover_actions(self):
        source = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/LocalPeerInfoPaneNode.swift").read_text(encoding="utf-8")
        fixture = "#if canImport(CoreGraphics)\nimport CoreGraphics\n#endif\n"
        fixture += swift_fragment(source, "private func localPeerInfoPaneBackgroundFrame")
        fixture += r'''
// The production tab container positions a child at y = -topInset.
// Contact/block rows are above the tab origin and must stay unobscured.
let actions = CGRect(x: 0, y: -120, width: 390, height: 120)
let insets: [CGFloat] = [0, 40, 120, 240, 400]
for inset in insets {
    let frame = localPeerInfoPaneBackgroundFrame(size: CGSize(width: 390, height: 844 + inset), topInset: inset)
    let painted = frame.offsetBy(dx: 0, dy: -inset)
    let overlap = painted.intersection(actions)
    assert(overlap.isNull || overlap.isEmpty, "Pane background hides profile actions")
    assert(painted.contains(CGPoint(x: 195, y: 100)), "Gift/media background is missing")
}
let degenerate = localPeerInfoPaneBackgroundFrame(size: CGSize(width: 390, height: 80), topInset: 120)
assert(degenerate.height >= 0)
'''
        self.run_swift(fixture)

    def test_complete_local_search_state_has_no_cloud_page(self):
        source = (ROOT / "submodules/TelegramCore/Sources/TelegramEngine/Messages/SearchMessages.swift").read_text(encoding="utf-8")
        fixture = "struct Message: Equatable { let id: Int; let index: Int }\ntypealias PeerId = Int\ntypealias CombinedPeerReadState = Int\ntypealias MessageId = Int\ntypealias MessageHistoryThreadData = Int\n"
        fixture += swift_fragment(source, "private struct SearchMessagesPeerState") + "\n"
        fixture += swift_fragment(source, "public struct SearchMessagesState") + "\n"
        # Public signature requires a public Message in this isolated module.
        fixture = fixture.replace("struct Message: Equatable", "public struct Message: Equatable")
        fixture += "let state = SearchMessagesState.local(messages: [Message(id: 1, index: 1), Message(id: 2, index: 2)])\nassert(state.main.completed && state.main.totalCount == 2 && state.main.nextRate == nil && state.additional == nil)\nassert(state.main.messages.map { $0.id } == [1, 2])\n"
        self.run_swift(fixture)

    def test_profile_display_metadata_survives_reload_and_import(self):
        self.run_swift(r'''
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try LocalDemoStore(directory: root)
var chat = LocalDemoChat(); chat.firstName = "Profile"; chat.muted = true
chat.profileMusicData = Data([7]); chat.sendPaidMessageStars = 25; chat.editingHidden = true
chat.messages = [LocalDemoMessage()]; chat.messages[0].reactionFileData = Data([8]); chat.messages[0].reaction = "⭐"
chat.birthdayData = Data([1, 2]); chat.giftCollections = [LocalDemoGiftCollection(id: 7, title: "Hearts")]
var gift = LocalDemoGift(title: "Heart", slug: nil, data: Data([3])); gift.profileData = Data([4]); gift.senderData = Data([5])
chat.gifts = [gift]
try store.update { $0 = [chat] }
let restored = try LocalDemoStore(directory: root)
assert(restored.chats[0] == store.chats[0])
assert(restored.chats[0].gifts![0].senderData == Data([5]))
assert(restored.chats[0].profileMusicData == Data([7]) && restored.chats[0].sendPaidMessageStars == 25 && restored.chats[0].editingHidden == true)
assert(restored.chats[0].messages[0].reactionFileData == Data([8]))
var snapshot = LocalDemoChat(); snapshot.birthdayData = Data([9]); snapshot.giftCollections = []
let id = chat.id; chat.applyPublicProfile(snapshot)
assert(chat.id == id && chat.muted == true && chat.birthdayData == Data([9]) && chat.giftCollections!.isEmpty)
assert(chat.editingHidden == true && chat.profileMusicData == nil && chat.sendPaidMessageStars == nil)
''')

    def test_new_fields_reserved_media_and_notifications(self):
        self.run_swift(r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
let store = try LocalDemoStore.shared(directory: root)
let same = try LocalDemoStore.shared(directory: root)
assert(store === same)
let source = root.appendingPathComponent("source")
try Data([7, 8, 9]).write(to: source)
let token = try store.importFile(source, ext: "bin", reserve: true)
let tokenURL = try store.file(token)
var observed = 0
let observer = NotificationCenter.default.addObserver(forName: LocalDemoStore.changed, object: store, queue: nil) { _ in observed += 1 }
defer { NotificationCenter.default.removeObserver(observer) }
try store.update { $0 = [] }
assert(observed == 1 && fm.fileExists(atPath: tokenURL.path))
var chat = LocalDemoChat(); chat.online = true; chat.premium = true; chat.verified = true; chat.emojiStatusId = 987654321; chat.profileColor = 2
chat.lastSeen = Date(timeIntervalSince1970: 1234567890)
chat.wallpaperData = Data([4, 5])
var message = LocalDemoMessage(); message.pinned = true; message.version = 2
message.mediaData = [Data([1])]; message.inlineMediaData = [Data([2])]; message.entityData = Data([3]); message.attachments = [token]
chat.messages = [message]
try store.update { $0 = [chat] }
store.releaseFiles([token])
let reopened = try LocalDemoStore(directory: root)
assert(reopened.chats == store.chats && observed == 2)
assert(fm.fileExists(atPath: tokenURL.path))
try store.update { $0.removeAll() }
assert(observed == 3 && !fm.fileExists(atPath: tokenURL.path))
let abandoned = try store.importFile(source, ext: "bin", reserve: true)
let abandonedURL = try store.file(abandoned)
store.releaseFiles([abandoned])
assert(!fm.fileExists(atPath: abandonedURL.path))
''')


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "iPhoneOS SDK requires macOS")
class LocalDemoEditorTypes(unittest.TestCase):
    def test_complete_avatar_import_helper_with_real_signal_module(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        source = (ROOT / "submodules/TelegramUI/Sources/LocalChatAvatarImport.swift").read_text(encoding="utf-8")
        source = "\n".join(line for line in source.splitlines() if not line.startswith(("import Postbox", "import TelegramCore", "import AccountContext")))
        user = (ROOT / "submodules/TelegramCore/Sources/SyncCore/SyncCore_TelegramUser.swift").read_text(encoding="utf-8")
        photo = next(line.strip().replace("public ", "", 1) for line in user.splitlines() if line.strip().startswith("public let photo:"))
        resource = (ROOT / "submodules/Postbox/Sources/MediaResource.swift").read_text(encoding="utf-8")
        box = (ROOT / "submodules/Postbox/Sources/MediaBox.swift").read_text(encoding="utf-8")
        # Compile the actual helper and actual SwiftSignalKit, not a substitute
        # pipe operator/Signal implementation. Only account/network boundaries
        # and unrelated media coding are adapters; no network request is made.
        fixture = "import Foundation\nimport SwiftSignalKit\n" + swift_fragment(resource, "public struct MediaResourceId") + "\n" + swift_fragment(box, "public struct MediaResourceData") + r'''
typealias PeerId = Int64
struct PixelDimensions { let width: Int32; let height: Int32 }
protocol TelegramMediaResource { var id: MediaResourceId { get } }
final class TelegramMediaImageRepresentation {
    let dimensions: PixelDimensions; let resource: TelegramMediaResource
    init(dimensions: PixelDimensions, resource: TelegramMediaResource) { self.dimensions = dimensions; self.resource = resource }
}
struct TelegramUser {
    let id: PeerId
''' + photo + r'''
}
struct PeerReference { init?(_ user: TelegramUser) {} }
enum MediaResourceUserLocation { case peer(PeerId) }
enum MediaResourceUserContentType { case avatar }
enum MediaResourceReference { case avatar(peer: PeerReference, resource: TelegramMediaResource) }
enum FetchResourceSourceType { case remote }
enum FetchResourceError { case generic }
final class MediaBox {
    func resourceData(_ resource: TelegramMediaResource) -> Signal<MediaResourceData, NoError> { .never() }
}
struct Postbox { let mediaBox = MediaBox() }
struct Account { let postbox = Postbox() }
final class AccountContext { let account = Account() }
func fetchedMediaResource(mediaBox: MediaBox, userLocation: MediaResourceUserLocation, userContentType: MediaResourceUserContentType, reference: MediaResourceReference) -> Signal<FetchResourceSourceType, FetchResourceError> { .never() }
''' + source
        signals = sorted((ROOT / "submodules/SSignalKit/SwiftSignalKit/Source").glob("*.swift"))
        with tempfile.TemporaryDirectory() as temp:
            module = Path(temp) / "SwiftSignalKit.swiftmodule"
            result = subprocess.run(["xcrun", "swiftc", "-emit-module", "-module-name", "SwiftSignalKit", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, *map(str, signals), "-emit-module-path", str(module)], capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            path = Path(temp) / "AvatarImport.swift"
            path.write_text(fixture, encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, "-I", temp, str(path)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_lightweight_video_writer_iphoneos_sdk(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk,
                                 str(ROOT / "submodules/TelegramUI/Sources/LocalChatStillVideo.swift")], capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_history_import_form_iphoneos_sdk(self):
        source = (ROOT / "submodules/TelegramUI/Sources/LocalChatHistoryImport.swift").read_text(encoding="utf-8")
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "HistoryForm.swift"
            path.write_text("import UIKit\n" + swift_fragment(source, "private final class LocalHistoryImportForm"), encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, str(path)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_root_snow_hook_uses_navigation_controller_ui_api(self):
        root = (ROOT / "submodules/TelegramUI/Sources/TelegramRootController.swift").read_text(encoding="utf-8")
        navigation = (ROOT / "submodules/Display/Source/Navigation/NavigationController.swift").read_text(encoding="utf-8")
        declaration = next(line for line in navigation.splitlines() if line.startswith("open class NavigationController:"))
        base = declaration.split(":", 1)[1].split(",", 1)[0].strip()
        settings = (ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramSnowSettings.swift").read_text(encoding="utf-8")
        snow = (ROOT / "submodules/TelegramUI/Sources/MyakoGramSnowView.swift").read_text(encoding="utf-8").replace("import TelegramUIPreferences", "")
        fixture = settings + "\n" + snow + "\nclass NavigationController: " + base + " {}\n"
        fixture += "final class TelegramRootController: NavigationController {\nprivate var snowView: MyakoGramSnowView?\n"
        fixture += swift_fragment(root, "private func updateSnow()") + "\n}\n"
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "RootSnow.swift"
            path.write_text(fixture, encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, str(path)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_snow_view_iphoneos_sdk(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        settings = ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramSnowSettings.swift"
        view = ROOT / "submodules/TelegramUI/Sources/MyakoGramSnowView.swift"
        with tempfile.TemporaryDirectory() as temp:
            module = Path(temp) / "TelegramUIPreferences.swiftmodule"
            result = subprocess.run(["xcrun", "swiftc", "-emit-module", "-module-name", "TelegramUIPreferences", "-swift-version", "5", "-target", "arm64-apple-ios13.0", "-sdk", sdk, str(settings), "-emit-module-path", str(module)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, "-I", temp, str(view)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_device_notification_apis(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        source = (ROOT / "submodules/TelegramUI/Sources/LocalChatNotifications.swift").read_text(encoding="utf-8")
        source = "\n".join(line for line in source.splitlines() if not line.startswith(("import TelegramCore", "import AccountContext", "import SwiftSignalKit")))
        # Real UserNotifications/UIKit, real store and notification coordinator;
        # only unrelated account ownership and reactive module are substituted.
        fixture = r'''
import Foundation
final class Disposable { func dispose() {} }
struct Signal<T> { func start(next: @escaping (T) -> Void) -> Disposable { Disposable() } }
infix operator |> : AdditionPrecedence
func |> <T>(signal: Signal<T>, f: (Signal<T>) -> Signal<T>) -> Signal<T> { f(signal) }
func deliverOnMainQueue<T>(_ signal: Signal<T>) -> Signal<T> { signal }
extension LocalDemoStore { var updates: Signal<[LocalDemoChat]> { Signal() } }
struct RecordId { let int64: Int64 }
struct Account { let id: RecordId }
final class AccountContext { let account = Account(id: RecordId(int64: 1)) }
final class LocalChatContents {
    func update(_ change: (inout LocalDemoChat) -> Void) { var chat = LocalDemoChat(); change(&chat) }
}
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "Notifications.swift"
            path.write_text(fixture + source, encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-target", "arm64-apple-ios13.0", "-sdk", sdk,
                                     str(ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalChats.swift"), str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_iphoneos_editor_types_and_availability(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk,
                                 str(ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalChats.swift"), str(ROOT / "submodules/TelegramUI/Sources/LocalChatAssetPicker.swift"), str(ROOT / "submodules/Display/Source/MyakoGramAppBadge.swift")], capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        pane = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/LocalPeerInfoPaneNode.swift").read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "MediaButton.swift"
            source.write_text("import UIKit\n" + swift_fragment(pane, "private final class LocalProfileMediaButton"), encoding="utf-8")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk, str(source)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)



if __name__ == "__main__":
    unittest.main()
