"""Validate the actual Bazel URL plist template against generated public config."""

import ast
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class AppUrlSchemeTests(unittest.TestCase):
    def test_configured_app_scheme_is_registered_in_bazel_app_plist(self):
        with tempfile.TemporaryDirectory() as workdir:
            subprocess.run([sys.executable, str(ROOT / ".github/scripts/configure-build.py"), "public"], cwd=workdir, check=True, capture_output=True)
            source = (Path(workdir) / "build-input/configuration-repository/variables.bzl").read_text(encoding="utf-8")
            values = {node.targets[0].id: ast.literal_eval(node.value) for node in ast.parse(source).body}
        tree = ast.parse((ROOT / "Telegram/BUILD").read_text(encoding="utf-8"))
        calls = [node.value for node in tree.body if isinstance(node, ast.Expr) and isinstance(node.value, ast.Call) and isinstance(node.value.func, ast.Name)]
        fragment = next(call for call in calls if call.func.id == "plist_fragment" and any(kw.arg == "name" and ast.literal_eval(kw.value) == "UrlTypesInfoPlist" for kw in call.keywords))
        template = next(kw.value for kw in fragment.keywords if kw.arg == "template")
        xml = ast.literal_eval(template.func.value).format(**{kw.arg: values[kw.value.id] for kw in template.keywords})
        plist = plistlib.loads(("<plist version='1.0'><dict>" + xml + "</dict></plist>").encode())
        schemes = {scheme for item in plist["CFBundleURLTypes"] for scheme in item["CFBundleURLSchemes"]}
        self.assertIn(values["telegram_app_specific_url_scheme"], schemes)
        self.assertTrue({"tg", "telegram", "tonsite"}.issubset(schemes))
        config_load = next(call for call in calls if call.func.id == "load" and ast.literal_eval(call.args[0]) == "@build_configuration//:variables.bzl")
        self.assertIn("telegram_app_specific_url_scheme", [ast.literal_eval(arg) for arg in config_load.args[1:]])
        app = next(call for call in calls if call.func.id == "ios_application" and any(kw.arg == "name" and ast.literal_eval(kw.value) == "Telegram" for kw in call.keywords))
        self.assertIn(":UrlTypesInfoPlist", ast.literal_eval(next(kw.value for kw in app.keywords if kw.arg == "infoplists")))


if __name__ == "__main__":
    unittest.main()
