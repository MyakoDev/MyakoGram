"""Appearance contracts and early UIKit type checks; no real user data/network."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
DISPLAY = ROOT / "submodules/Display/Source"


def settings_fixture():
    source = (DISPLAY / "MyakoGramAppearance.swift").read_text(encoding="utf-8")
    source = source[:source.index("public enum MyakoGramAppearanceImportError")]
    return "\n".join(line for line in source.splitlines() if not line.startswith("import ") or line == "import Foundation")


def controller_fixture():
    source = (ROOT / "submodules/SettingsUI/Sources/MyakoGramCustomizationController.swift").read_text(encoding="utf-8")
    source = "\n".join(line for line in source.splitlines() if line not in {"import Display", "import AsyncDisplayKit", "import SwiftSignalKit", "import TelegramPresentationData", "import AccountContext"})
    # Only unrelated project wrappers are adapted. UIKit/PhotosUI/CoreText/font
    # factories and the entire production controller are checked by Apple SDK.
    stubs = r'''
import UIKit
protocol Disposable { func dispose() }
final class MockDisposable: Disposable { func dispose() {} }
final class MockSignal<Value> {
    func start(next: @escaping (Value) -> Void) -> Disposable { return MockDisposable() }
}
infix operator |> : AdditionPrecedence
func |> <T>(left: MockSignal<T>, right: (MockSignal<T>) -> MockSignal<T>) -> MockSignal<T> { return right(left) }
func deliverOnMainQueue<T>(_ value: MockSignal<T>) -> MockSignal<T> { return value }
final class AtomicValue { func with<T>(_ f: (PresentationData) -> T) -> T { return f(PresentationData()) } }
final class SharedContext { let currentPresentationData = AtomicValue(); let presentationData = MockSignal<PresentationData>(); let accountManager = AccountManager() }
final class AccountContext { let sharedContext = SharedContext() }
struct LanguageComponent { var languageCode = "ru" }
final class PresentationStrings { var primaryComponent = LanguageComponent(); var baseLanguageCode = "ru" }
final class ThemeList {
    var backgroundColor = UIColor.black
    var blocksBackgroundColor = UIColor.black
    var itemBlocksBackgroundColor = UIColor.darkGray
    var itemBlocksSeparatorColor = UIColor.gray
    var itemAccentColor = UIColor.purple
    var itemPrimaryTextColor = UIColor.white
    var itemSecondaryTextColor = UIColor.gray
}
final class PresentationTheme { let list = ThemeList(); let chatList = ThemeList(); var overallDarkAppearance = true }
final class PresentationData { let theme = PresentationTheme(); let strings = PresentationStrings() }
enum NavigationStyle { case glass }
final class NavigationBarPresentationData { init(presentationTheme: PresentationTheme, presentationStrings: PresentationStrings, style: NavigationStyle) {} }
final class NavigationBar { func updatePresentationData(_ value: NavigationBarPresentationData, transition: ContainedViewLayoutTransition) {} }
enum ContainedViewLayoutTransition { case immediate }
struct ContainerViewLayout { var size = CGSize(width: 390, height: 844); var safeInsets = UIEdgeInsets.zero; var intrinsicInsets = UIEdgeInsets.zero }
@MainActor final class ASDisplayNode { let view = UIView(); var backgroundColor: UIColor? }
class ViewController: UIViewController {
    var displayNode = ASDisplayNode()
    var navigationBar: NavigationBar?
    var _hasGlassStyle = false
    init(navigationBarPresentationData: NavigationBarPresentationData) { super.init(nibName: nil, bundle: nil) }
    required init(coder: NSCoder) { fatalError() }
    func loadDisplayNode() {}
    func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {}
    func navigationLayout(layout: ContainerViewLayout) -> (navigationFrame: CGRect, unused: Bool) { return (.zero, false) }
}
final class NavigationController: UINavigationController { func pushViewController(_ value: ViewController) { super.pushViewController(value, animated: true) } }
// Account/media/signal wrappers for the complete device-local wallpaper adapter.
enum NoError {}
final class ActionDisposable: Disposable { init(action: @escaping () -> Void) {}; func dispose() {} }
final class Subscriber<Value, Failure> { func putNext(_ value: Value) {}; func putCompletion() {} }
final class Signal<Value, Failure> {
    init(_ generator: @escaping (Subscriber<Value, Failure>) -> Disposable) {}
    static func single(_ value: Value) -> Signal<Value, Failure> { return Signal { _ in MockDisposable() } }
}
final class AccountManager { let mediaBox = MediaBox() }
final class MediaBox {
    func completedResourcePath(_ resource: LocalFileMediaResource) -> String? { return nil }
    func storeResourceData(_ id: Int64, data: Data, synchronous: Bool = false) {}
}
struct LocalFileMediaResource { let id: Int64; init(fileId: Int64, size: Int64? = nil, isSecretRelated: Bool = false) { id = fileId } }
struct PixelDimensions { let width: Int32; let height: Int32 }
struct WallpaperSettings {}
struct TelegramMediaImageRepresentation {
    init(dimensions: PixelDimensions, resource: LocalFileMediaResource, progressiveSizes: [Int32], immediateThumbnailData: Data?, hasVideo: Bool = false, isPersonal: Bool = false) {}
}
enum TelegramWallpaper { case image([TelegramMediaImageRepresentation], WallpaperSettings) }
'''
    adapter = (ROOT / "submodules/TelegramUI/Sources/MyakoGramSharedChatWallpaper.swift").read_text(encoding="utf-8")
    adapter = "\n".join(line for line in adapter.splitlines() if not line.startswith("import "))
    return stubs + source + "\n" + adapter


class AssetTests(unittest.TestCase):
    def test_font_resource_license_and_native_wiring(self):
        resource = ROOT / "submodules/TelegramUI/Resources/Fonts"
        font = (resource / "Monocraft.ttf").read_bytes()
        self.assertEqual(font[:4], b"\x00\x01\x00\x00")
        self.assertEqual(len(font), 210192)
        self.assertEqual(hashlib.sha256(font).hexdigest(), "262e31822e0a75be567b02320bfa092143d871e8a273e529d1c5ab0c04cd215f")
        license_text = (resource / "Monocraft-OFL.txt").read_text(encoding="utf-8")
        self.assertIn("SIL OPEN FONT LICENSE", license_text)
        self.assertIn("Idrees", license_text)
        for path in ("Telegram/BUILD", "Telegram/Telegram-iOS/Info.plist", "Telegram/Telegram-iOS/InfoBazel.plist"):
            self.assertIn("Monocraft.ttf", (ROOT / path).read_text(encoding="utf-8"))
        categories = (ROOT / "submodules/SettingsUI/Sources/WhiteGramSettingsController.swift").read_text(encoding="utf-8")
        self.assertIn("case customization", categories)
        self.assertNotIn("case snow\n", categories)
        self.assertIn("myakoGramSnowSettingsController(context: context)", categories)
        self.assertIn('"MyakoGramSnowSettings.v1"', (ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramSnowSettings.swift").read_text(encoding="utf-8"))
        self.assertIn("MyakoGramAppearance", (ROOT / "submodules/TelegramPresentationData/Sources/ChatPresentationData.swift").read_text(encoding="utf-8"))
        print("Bundled Monocraft SHA-256:", hashlib.sha256(font).hexdigest())


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "Apple SDK/Swift unavailable")
class NativeTests(unittest.TestCase):
    def test_saved_settings_validation_and_roundtrip(self):
        checks = r'''
var value = MyakoGramAppearanceSettings()
assert(value.interfaceFont == "system" && value.messageFont == "system" && value.backgroundFile == nil)
assert(value.backgroundBlur == 0.45 && !value.useBackgroundInChats)
let id = UUID().uuidString
value.fonts = [MyakoGramImportedFont(id: id, fileName: id + ".ttf", name: "Pixel", postScriptName: "SyntheticPixel")]
value.interfaceFont = id; value.messageFont = "monocraft"; value.backgroundFile = id + ".jpg"
value.backgroundBlur = 0.8; value.useBackgroundInChats = true
let saved = try JSONEncoder().encode(value)
let restored = try JSONDecoder().decode(MyakoGramAppearanceSettings.self, from: saved)
assert(restored == value)
// Version 1 predates blur/shared-photo keys: preserve the photo and font choices.
var legacy = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
legacy.removeValue(forKey: "backgroundBlur"); legacy.removeValue(forKey: "useBackgroundInChats")
let legacyData = try JSONSerialization.data(withJSONObject: legacy)
let migrated = try JSONDecoder().decode(MyakoGramAppearanceSettings.self, from: legacyData).normalized
assert(migrated.backgroundFile == value.backgroundFile && migrated.fonts == value.fonts)
assert(migrated.interfaceFont == id && migrated.messageFont == "monocraft" && migrated.backgroundOpacity == value.backgroundOpacity)
assert(migrated.backgroundBlur == 0.45 && !migrated.useBackgroundInChats)
var invalid = value
invalid.backgroundFile = "../" + id + ".jpg"; invalid.interfaceFont = "../../outside.ttf"
invalid.backgroundOpacity = .infinity; invalid.backgroundDimming = -12
invalid.backgroundBlur = .nan
let clean = invalid.normalized
assert(clean.backgroundFile == nil && clean.interfaceFont == "system" && clean.messageFont == "monocraft")
assert(!clean.useBackgroundInChats)
assert(clean.backgroundOpacity == 1 && clean.backgroundDimming == 0)
assert(clean.backgroundBlur == 0.45)
invalid.backgroundBlur = -1; assert(invalid.normalized.backgroundBlur == 0)
invalid.backgroundBlur = 12; assert(invalid.normalized.backgroundBlur == 1)
invalid.fonts.append(value.fonts[0])
assert(invalid.normalized.fonts == value.fonts, "A duplicate must preserve one valid font")
invalid.fonts[0] = MyakoGramImportedFont(id: id, fileName: "../outside.ttf", name: "Bad", postScriptName: "Bad")
assert(invalid.normalized.fonts == value.fonts, "An invalid entry must not shadow a later valid entry")
invalid.fonts.removeLast()
assert(invalid.normalized.fonts.isEmpty, "An invalid font path must be rejected")
var many = MyakoGramAppearanceSettings()
for _ in 0..<12 { let id = UUID().uuidString; many.fonts.append(MyakoGramImportedFont(id: id, fileName: id + ".otf", name: "Font", postScriptName: id)) }
assert(many.normalized.fonts.count == 8)
print("Appearance persistence, bounded imports and path validation passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "settings.swift"
            path.write_text(settings_fixture() + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_complete_font_provider_background_and_controller_with_iphone_sdk(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "controller.swift"
            path.write_text(controller_fixture(), encoding="utf-8")
            sources = [DISPLAY / name for name in ("Font.swift", "MyakoGramAppearance.swift", "MyakoGramChatListBackgroundView.swift")]
            command = ["xcrun", "swiftc", "-typecheck", "-swift-version", "5", "-warnings-as-errors", "-target", "arm64-apple-ios13.0", "-sdk", sdk] + [str(p) for p in sources] + [str(path)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
