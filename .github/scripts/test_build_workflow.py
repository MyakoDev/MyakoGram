"""Offline CI safety checks. Requires PyYAML; never invokes the real Bazel."""

import ast
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[2]
CONFIGURE = ROOT / ".github/scripts/configure-build.py"
BASH = shutil.which("bash")
if not BASH and os.name == "nt":
    candidate = Path(os.environ.get("ProgramFiles", "C:/Program Files")) / "Git/bin/bash.exe"
    if candidate.is_file():
        BASH = str(candidate)


class ConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(os.environ, API_ID="12345", API_HASH="a" * 32)

    def configure(self, mode):
        return subprocess.run(
            [sys.executable, str(CONFIGURE), mode], cwd=self.root, env=self.env,
            capture_output=True, text=True, check=False,
        )

    def values(self):
        source = (self.root / "build-input/configuration-repository/variables.bzl").read_text()
        return {
            node.targets[0].id: ast.literal_eval(node.value)
            for node in ast.parse(source).body
        }

    def test_public_configuration_ignores_secret_environment(self):
        result = self.configure("public")
        self.assertEqual(result.returncode, 0, result.stderr)
        values = self.values()
        self.assertEqual(values["telegram_api_id"], "1")
        self.assertEqual(values["telegram_api_hash"], "0" * 32)
        self.assertNotIn(self.env["API_HASH"], result.stdout + result.stderr)

    def test_private_configuration_changes_only_credentials(self):
        self.assertEqual(self.configure("public").returncode, 0)
        public = self.values()
        result = self.configure("private")
        self.assertEqual(result.returncode, 0, result.stderr)
        private = self.values()
        self.assertEqual(private["telegram_api_id"], self.env["API_ID"])
        self.assertEqual(private["telegram_api_hash"], self.env["API_HASH"])
        for key in ("telegram_api_id", "telegram_api_hash"):
            del public[key]
            del private[key]
        self.assertEqual(public, private)
        self.assertEqual(private["telegram_bundle_id"], "com.myakogram.ios")
        self.assertFalse(private["telegram_use_xcode_managed_codesigning"])
        self.assertNotIn(self.env["API_HASH"], result.stdout + result.stderr)

    def test_validation_does_not_write_configuration(self):
        result = self.configure("validate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / "build-input").exists())
        self.assertNotIn(self.env["API_HASH"], result.stdout + result.stderr)

    def test_invalid_credentials_fail_without_writes_or_secret_logging(self):
        for api_id, api_hash in (("", "a" * 32), ("0", "a" * 32),
                                 ("12345", "invalid-test-secret"), ("12345", "0" * 32)):
            with self.subTest(api_id=api_id):
                self.env.update(API_ID=api_id, API_HASH=api_hash)
                result = self.configure("private")
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(api_hash, result.stdout + result.stderr)
                self.assertFalse((self.root / "build-input").exists())

    @unittest.skipUnless(BASH, "Bash is required for the mocked build")
    def test_build_cache_boundary_with_mock_bazel(self):
        scripts = self.root / ".github/scripts"
        scripts.mkdir(parents=True)
        for name in ("configure-build.py", "build-ipa.sh"):
            shutil.copyfile(ROOT / ".github/scripts" / name, scripts / name)
        build_input = self.root / "build-input"
        build_input.mkdir()
        mock = build_input / "bazel"
        mock.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$@" > "$TEST_ARGUMENTS"\n', newline="\n")
        mock.chmod(0o755)
        # Git Bash installations may not provide the python3 alias.
        python_wrapper = self.root / "python3"
        python_wrapper.write_text('#!/usr/bin/env bash\nexec "$TEST_PYTHON" "$@"\n', newline="\n")
        python_wrapper.chmod(0o755)
        arguments = self.root / "arguments.txt"
        self.env.update(
            RUNNER_TEMP=self.root.as_posix(), TEST_ARGUMENTS=arguments.as_posix(),
            TEST_PYTHON=Path(sys.executable).as_posix(),
            PATH=str(self.root) + os.pathsep + os.environ.get("PATH", ""),
        )
        self.assertEqual(self.configure("private").returncode, 0)
        invocations = {}
        for mode in ("public", "private"):
            if mode == "private":
                self.assertEqual(self.configure("private").returncode, 0)
            result = subprocess.run(
                [BASH, ".github/scripts/build-ipa.sh", mode], cwd=self.root,
                env=self.env, capture_output=True, text=True, check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            invocations[mode] = arguments.read_text().splitlines()
            expected_hash = "0" * 32 if mode == "public" else self.env["API_HASH"]
            self.assertEqual(self.values()["telegram_api_hash"], expected_hash)
            self.assertNotIn(self.env["API_HASH"], result.stdout + result.stderr)
        self.assertIn("--disk_cache=", invocations["private"])
        public_cache = next(arg for arg in invocations["public"] if arg.startswith("--disk_cache="))
        self.assertTrue(public_cache.endswith("/myakogram-public-bazel-cache/actions"))
        common = lambda args: [arg for arg in args if not arg.startswith(("--disk_cache=", "--profile=", "--build_event_json_file="))]
        self.assertEqual(common(invocations["public"]), common(invocations["private"]))
        self.assertIn("--remote_cache=", invocations["private"])
        for mode in ("public", "private"):
            self.assertIn("--remote_download_outputs=all", invocations[mode])
        mock.write_text('#!/usr/bin/env bash\nprintf "[3 / 5] test progress\\n"\nexit 23\n', newline="\n")
        result = subprocess.run([BASH, ".github/scripts/build-ipa.sh", "private"], cwd=self.root,
                                env=self.env, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 23)  # tee must not hide a Bazel failure.
        self.assertIn("[3 / 5]", (self.root / "myakogram-build-metrics/private/progress.log").read_text())


class WorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # BaseLoader preserves GitHub's YAML 1.2 `on` key instead of treating it as true.
        cls.workflow = yaml.load(
            (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8"),
            Loader=yaml.BaseLoader,
        )
        cls.steps = cls.workflow["jobs"]["build"]["steps"]

    def test_manual_trigger_and_ipa_delivery_are_preserved(self):
        self.assertEqual(set(self.workflow["on"]), {"workflow_dispatch"})
        toggle = self.workflow["on"]["workflow_dispatch"]["inputs"]["use_bazel_cache"]
        self.assertEqual(toggle["type"], "boolean")
        self.assertEqual(toggle["default"], "true")
        image = self.workflow["on"]["workflow_dispatch"]["inputs"]["runner_image"]
        self.assertEqual(image["type"], "choice")
        self.assertEqual(image["default"], "macos-15-intel")
        self.assertEqual(image["options"], ["macos-15-intel", "macos-26-intel"])
        mapping = "${{ inputs.runner_image == 'macos-26-intel' && 'macos-26-intel' || 'macos-15-intel' }}"
        self.assertEqual(self.workflow["jobs"]["build"]["runs-on"], mapping)
        preflight = yaml.load((ROOT / ".github/workflows/local-chat-preflight.yml").read_text(encoding="utf-8"), Loader=yaml.BaseLoader)
        self.assertEqual(set(preflight["on"]), {"workflow_dispatch"})
        self.assertEqual(preflight["on"]["workflow_dispatch"]["inputs"]["runner_image"], {**image, "description": "Intel macOS image for the short Swift check"})
        self.assertEqual(preflight["jobs"]["preflight"]["runs-on"], mapping)
        for job in (self.workflow["jobs"]["build"], preflight["jobs"]["preflight"]):
            select = next(s["run"] for s in job["steps"] if s["name"] == "Select Xcode")
            self.assertIn('test "$(uname -m)" = "x86_64"', select)
            self.assertIn("/Applications/Xcode_26.2.app/Contents/Developer", select)
        upload = next(s for s in self.steps if s.get("name") == "Upload MyakoGram IPA")
        self.assertEqual(upload["with"]["path"], "artifacts/MyakoGram.ipa")
        self.assertEqual(upload["with"]["retention-days"], "7")

    def test_cache_is_saved_before_private_configuration_without_post_job_save(self):
        config_index = next(i for i, s in enumerate(self.steps)
                            if s.get("run") == "python3 .github/scripts/configure-build.py private")
        warm_index = next(i for i, s in enumerate(self.steps)
                          if "build-ipa.sh public" in s.get("run", ""))
        caches = [(i, s) for i, s in enumerate(self.steps)
                  if s.get("uses", "").startswith("actions/cache")]
        self.assertEqual(len(caches), 2)
        for index, step in caches:
            self.assertLess(index, config_index)
            self.assertIn(step["uses"], ("actions/cache/restore@v5", "actions/cache/save@v5"))
            self.assertEqual(step["with"]["path"], "${{ runner.temp }}/myakogram-public-bazel-cache")
            self.assertIn("inputs.use_bazel_cache", step["if"])
            if "/save@" in step["uses"]:
                self.assertGreater(index, warm_index)
        build_index = next(i for i, s in enumerate(self.steps)
                           if s.get("run") == "bash .github/scripts/build-ipa.sh private")
        self.assertGreater(build_index, config_index)
        self.assertNotIn("if", self.steps[config_index])
        self.assertNotIn("if", self.steps[build_index])

    def test_notification_secrets_and_raw_metrics_are_isolated(self):
        self.assertNotIn("TELEGRAM_BOT_TOKEN", self.workflow["jobs"]["build"].get("env", {}))
        for step in self.steps:
            if "TELEGRAM_BOT_TOKEN" in step.get("env", {}):
                self.assertIn(step["name"], ("Start Telegram notification", "Finish Telegram notification"))
                self.assertEqual(step["continue-on-error"], "true")
        finish = next(s for s in self.steps if s["name"] == "Finish Telegram notification")
        self.assertIn("always()", finish["if"])
        stats = next(s for s in self.steps if s["name"] == "Upload build statistics")
        self.assertNotIn("progress.log", stats["with"]["path"])
        self.assertNotIn("events.jsonl", stats["with"]["path"])
        test = yaml.load((ROOT / ".github/workflows/telegram-notifications-test.yml").read_text(encoding="utf-8"), Loader=yaml.BaseLoader)
        self.assertEqual(set(test["on"]), {"workflow_dispatch"})
        self.assertNotIn("build-ipa.sh", json_text := str(test))
        self.assertNotIn("bazel build", json_text)
        finalizer = yaml.load((ROOT / ".github/workflows/telegram-notifications-finalize.yml").read_text(encoding="utf-8"), Loader=yaml.BaseLoader)
        self.assertEqual(set(finalizer["on"]), {"workflow_run"})
        self.assertEqual(finalizer["jobs"]["notify"]["steps"][0]["with"]["ref"], "master")

    @unittest.skipUnless(BASH, "Bash is required for syntax checks")
    def test_workflow_shell_syntax(self):
        for step in self.steps:
            if "run" in step:
                with self.subTest(step=step["name"]):
                    script = re.sub(r"\$\{\{.*?\}\}", "test-context", step["run"])
                    result = subprocess.run([BASH, "-n"], input=script, text=True,
                                            capture_output=True, check=False)
                    self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
