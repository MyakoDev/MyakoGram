"""Run the actual Foundation-only formatter without compiling the iOS app.

Requires a Swift toolchain. Telegram model declarations below are minimal test
fixtures; the formatter and settings implementation are loaded from the source.
"""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


SWIFT = shutil.which("swift")
ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(SWIFT, "Swift toolchain unavailable; iOS code was not compiled")
class TextFormattingTests(unittest.TestCase):
    def test_utf16_manual_entities_links_combinations_and_repeat_application(self):
        source = (ROOT / "submodules/TelegramUIPreferences/Sources/MyakoGramTextFormattingSettings.swift").read_text(encoding="utf-8").replace("import TelegramCore\n", "")
        fixture = r'''
import Foundation
public enum MessageTextEntityType: Equatable {
    case Italic, Bold, Underline, Strikethrough, Code, Unknown, Url
    case Pre(language: String?), FormattedDate(date: Int), Custom(type: Int)
    case TextUrl(url: String)
}
public struct MessageTextEntity: Equatable {
    public var range: Range<Int>
    public var type: MessageTextEntityType
    public init(range: Range<Int>, type: MessageTextEntityType) { self.range = range; self.type = type }
}
'''
        assertions = r'''
func check(_ value: Bool, _ label: String) {
    if !value { fatalError(label) }
}
let text = "Привет 👋 link"
let bold = MyakoGramTextFormattingSettings(enabled: true, styles: [.bold])
let result = myakoGramFormattedEntities(text: text, entities: [], settings: bold)
check(result == [MessageTextEntity(range: 0..<14, type: .Bold)], "UTF-16 Cyrillic and emoji")
let emoji = "👩‍💻 🇷🇺"
check(myakoGramFormattedEntities(text: emoji, entities: [], settings: bold)[0].range == 0..<(emoji as NSString).length, "joined emoji")
let manual = [MessageTextEntity(range: 5..<9, type: .TextUrl(url: "https://example.com")), MessageTextEntity(range: 10..<14, type: .Code)]
let formatted = myakoGramFormattedEntities(text: "bold link tail", entities: manual, settings: bold)
check(manual.allSatisfy { formatted.contains($0) }, "manual entities preserved")
check(!formatted.contains { $0.type == .Bold && $0.range.overlaps(10..<14) }, "code remains unmodified")
check(myakoGramFormattedEntities(text: "bold link tail", entities: formatted, settings: bold) == formatted, "idempotence for scheduled messages")
let mono = MyakoGramTextFormattingSettings(enabled: true, styles: [.monospace, .bold])
let link = MessageTextEntity(range: 5..<9, type: .Url)
let withCode = myakoGramFormattedEntities(text: "bold link tail", entities: [], settings: mono, protectedEntities: [link])
check(withCode.allSatisfy { $0.type == .Code && !$0.range.overlaps(5..<9) }, "monospace excludes links and incompatible styles")
let combination = MyakoGramTextFormattingSettings(enabled: true, styles: [.bold, .italic, .underline, .strikethrough])
check(myakoGramFormattedEntities(text: "Hello", entities: [], settings: combination).count == 4, "compatible combination")
check(myakoGramFormattedEntities(text: "bold link tail", entities: manual, settings: .defaultSettings) == manual, "disabled by default")
check(myakoGramFormattedEntities(text: " \n", entities: [], settings: bold).isEmpty, "whitespace")
check(myakoGramFormattedEntities(text: "Hi \n", entities: [], settings: bold)[0].range == 0..<2, "trim trailing whitespace")
check(myakoGramFormattedEntities(text: "", entities: [], settings: bold).isEmpty, "empty message")
let encoded = try JSONEncoder().encode(combination)
check(try JSONDecoder().decode(MyakoGramTextFormattingSettings.self, from: encoded) == combination, "settings round trip")
print("Formatting checks passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "formatting-tests.swift"
            path.write_text(fixture + "\n" + source + "\n" + assertions, encoding="utf-8")
            result = subprocess.run([SWIFT, str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
