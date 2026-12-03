"""Exercise the production recognizer with simultaneous mixed-language calls."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "Apple NaturalLanguage/Swift unavailable")
class LanguageRecognitionTests(unittest.TestCase):
    def test_concurrent_recognition_keeps_independent_models(self):
        source = (ROOT / "submodules/TranslateUI/Sources/TranslationLanguageRecognition.swift").read_text(encoding="utf-8")
        checks = r'''
import Dispatch
let examples = [
    ("en", "The weather is beautiful today and we are going to walk through the city together."),
    ("ru", "Сегодня прекрасная погода и мы собираемся вместе прогуляться по улицам нашего города."),
    ("es", "Hoy hace muy buen tiempo y vamos a caminar juntos por las calles de nuestra ciudad.")
]
DispatchQueue.concurrentPerform(iterations: 96) { index in
    autoreleasepool {
        let sample = examples[index % examples.count]
        let result = translationLanguageHypotheses(sample.1, maximumCount: 4)
        assert(result.keys.contains(NLLanguage(rawValue: sample.0)))
    }
}
print("Concurrent mixed-language recognition passed")
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "language-checks.swift"
            path.write_text(source + checks, encoding="utf-8")
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
