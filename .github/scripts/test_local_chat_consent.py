"""Exercise the production consent dialog callbacks and guarded creation factory."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from test_local_demo_chats import ROOT, swift_fragment


@unittest.skipUnless(shutil.which("swift"), "Swift toolchain unavailable")
class LocalChatConsentTests(unittest.TestCase):
    def test_cancel_accept_reuse_and_owner_lifetime(self):
        consent = (ROOT / "submodules/TelegramUI/Sources/LocalChatCreationConsent.swift").read_text(encoding="utf-8")
        editor = (ROOT / "submodules/TelegramUI/Sources/LocalChatProfileController.swift").read_text(encoding="utf-8")
        model = (ROOT / "submodules/TelegramCore/Sources/Settings/MyakoGramLocalChats.swift").read_text(encoding="utf-8")
        # Substitute only unrelated UI/storage context. The dialog callbacks,
        # approval state and guarded factory below come from production sources.
        fixture = model + r'''
struct Strings { var baseLanguageCode = "ru"; let Common_Cancel = "Cancel"; let Common_OK = "OK" }
struct DataView { var strings = Strings() }
final class DataHolder { var value = DataView(); func with<T>(_ f: (DataView) -> T) -> T { f(value) } }
final class Shared { let currentPresentationData = DataHolder() }
final class AccountContext { let sharedContext = Shared() }
enum ActionKind { case genericAction, defaultAction }
struct TextAlertAction { let type: ActionKind; let title: String; let action: () -> Void }
enum Surface { case window(Root); enum Root { case root } }
class ViewController { var alert: Alert?; func present(_ alert: Alert, in surface: Surface) { self.alert = alert } }
final class Alert: ViewController { let text: String; let actions: [TextAlertAction]; init(text: String, actions: [TextAlertAction]) { self.text = text; self.actions = actions } }
func textAlertController(context: AccountContext, title: String?, text: String, actions: [TextAlertAction]) -> Alert { Alert(text: text, actions: actions) }
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
var storeOpened = 0
var editorOpened = 0
func localChatStore(_ context: AccountContext) throws -> LocalDemoStore { storeOpened += 1; return try LocalDemoStore(directory: root) }
func localProfileEditor(context: AccountContext, store: LocalDemoStore, chat: LocalDemoChat, create: Bool, completed: @escaping (LocalDemoStore, UUID) -> Void) -> ViewController { assert(create); editorOpened += 1; return ViewController() }
'''
        fixture += swift_fragment(consent, "final class LocalChatCreationConsent") + "\n"
        fixture += swift_fragment(consent, "func requestLocalChatCreationConsent") + "\n"
        fixture += swift_fragment(editor, "func localChatCreateController") + "\n"
        fixture += r'''
let context = AccountContext()
let owner = ViewController()
var approvals = 0
var issued: LocalChatCreationConsent?
func request(_ controller: ViewController) {
    requestLocalChatCreationConsent(context: context, from: controller, approved: { consent in
        approvals += 1; issued = consent
        let _ = localChatCreateController(context: context, consent: consent, completed: { _, _ in })
    })
}
request(owner)
assert(owner.alert!.text.contains("вымышленную") && owner.alert!.text.contains("мошенничества"))
assert(approvals == 0 && editorOpened == 0 && storeOpened == 0)
owner.alert!.actions[0].action()
owner.alert!.actions[1].action()
assert(approvals == 0 && editorOpened == 0 && storeOpened == 0)
let _ = localChatCreateController(context: context, consent: LocalChatCreationConsent(), completed: { _, _ in })
assert(storeOpened == 0 && editorOpened == 0)
request(owner)
let approvedDialog = owner.alert!
approvedDialog.actions[1].action(); approvedDialog.actions[1].action()
assert(approvals == 1 && editorOpened == 1 && storeOpened == 1)
let _ = localChatCreateController(context: context, consent: issued!, completed: { _, _ in })
assert(editorOpened == 1 && storeOpened == 1)
var abandonedOwner: ViewController? = ViewController()
request(abandonedOwner!)
let abandonedDialog = abandonedOwner!.alert!
abandonedOwner = nil
abandonedDialog.actions[1].action()
assert(approvals == 1)
context.sharedContext.currentPresentationData.value.strings.baseLanguageCode = "en"
request(owner)
assert(owner.alert!.text.contains("fictional") && owner.alert!.text.contains("fraud"))
owner.alert!.actions[0].action()
assert(editorOpened == 1)
'''
        save = swift_fragment(editor, "try store.update { chats in")
        fixture += "\nlet store = try LocalDemoStore(directory: root)\nvar chat = LocalDemoChat()\nchat.firstName = \"Profile\"\nvar create = false\nvar saved = false\n" + save + "\nassert(!saved && store.chats.isEmpty)\ncreate = true\n" + save + "\nassert(saved && store.chats.count == 1)\ntry store.update { $0.removeAll() }\ncreate = false; saved = false\n" + save + "\nassert(!saved && store.chats.isEmpty)\n"
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "main.swift"
            path.write_text(fixture, encoding="utf-8")
            result = subprocess.run([shutil.which("swift"), str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


class LocalChatConsentWiringTests(unittest.TestCase):
    def test_creation_entry_is_still_behind_the_dialog(self):
        compose = (ROOT / "submodules/TelegramUI/Sources/ComposeController.swift").read_text(encoding="utf-8")
        start = compose.index("self.contactsNode.openCreateLocalChat =")
        end = compose.index("self.contactsNode.openCreateNewChannel =", start)
        entry = compose[start:end]
        self.assertIn("requestLocalChatCreationConsent(context:", entry)
        self.assertIn("approved: { [weak self] consent in", entry)
        self.assertIn("consent: consent, completed:", entry)
        sources = list((ROOT / "submodules/TelegramUI/Sources").rglob("*.swift"))
        self.assertEqual(sum(p.read_text(encoding="utf-8").count("localChatCreateController(context:") for p in sources), 2)


if __name__ == "__main__":
    unittest.main()
