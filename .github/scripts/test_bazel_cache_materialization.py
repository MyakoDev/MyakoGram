"""Reproduce the disk-cache -> cache-disabled boundary with harmless dummy data.

No iOS compilation, private credentials, project cache or output base is used.
The probe keeps its own temporary directory for inspection, never runs clean.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BAZEL = os.environ.get("BAZEL_EXECUTABLE")
if not BAZEL and sys.platform == "darwin" and (ROOT / "build-input/bazel").is_file():
    BAZEL = str(ROOT / "build-input/bazel")
if not BAZEL:
    BAZEL = shutil.which("bazel")


class PublicCacheWorkflowSafetyTests(unittest.TestCase):
    def test_partial_public_cache_save_is_before_private_credentials(self):
        workflow = (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8")
        warm = workflow.index("- name: Warm public Bazel cache")
        save = workflow.index("- name: Save public Bazel cache before loading secrets")
        private = workflow.index("- name: Configure MyakoGram")
        self.assertLess(warm, save)
        self.assertLess(save, private)
        block = workflow[save:private]
        self.assertIn("uses: actions/cache/save@", block)
        self.assertNotIn("secrets.", block)
        condition = re.search(r"if: \$\{\{ (.*?) \}\}", block).group(1)
        for enabled in (False, True):
            for hit in ("true", "false", ""):
                for outcome in ("success", "failure", "cancelled", "skipped", ""):
                    with self.subTest(enabled=enabled, hit=hit, outcome=outcome):
                        expression = condition.replace("always()", "True").replace("inputs.use_bazel_cache", repr(enabled)).replace("steps.public-build.outcome", repr(outcome)).replace("steps.bazel-cache.outputs.cache-hit", repr(hit)).replace("&&", " and ").replace("||", " or ")
                        self.assertEqual(eval(expression, {"__builtins__": {}}, {}), enabled and outcome in ("success", "failure") and hit != "true")
        script = (ROOT / ".github/scripts/build-ipa.sh").read_text(encoding="utf-8")
        self.assertLess(script.index("configure-build.py public"), script.index("disk_cache=\"$cache_root/actions\""))
        self.assertIn('disk_cache=""', script[script.index("  private)"):])


@unittest.skipUnless(BAZEL, "Bazel 8.4.2 executable unavailable")
class CacheMaterializationTests(unittest.TestCase):
    def test_all_preserves_intermediates_without_private_cache_writes(self):
        version = subprocess.check_output([BAZEL, "--version"], text=True, timeout=30)
        self.assertIn("8.4.2", version)
        root = Path(tempfile.mkdtemp(prefix="myakogram-cache-materialization-"))
        workspace = root / "workspace"
        workspace.mkdir()
        (workspace / "MODULE.bazel").write_text('module(name="myakogram_cache_probe")\n', encoding="utf-8")
        (workspace / "BUILD").write_text('''
genrule(name="stable", outs=["stable.txt"], cmd="echo stable > $@")
genrule(name="config", srcs=["settings.txt"], outs=["config.txt"], cmd="cat $(location settings.txt) > $@")
genrule(name="top", srcs=[":stable", ":config"], outs=["top.txt"], cmd="cat $(location :stable) $(location :config) > $@")
''', encoding="utf-8")
        settings = workspace / "settings.txt"
        public_cache = root / "public-cache"
        # Batch avoids the local Windows server/RPC firewall requirement. On
        # macOS use the same persistent-server lifecycle as the real workflow.
        batch = sys.platform == "win32"
        active = set()

        def startup(base):
            return [BAZEL] + (["--batch"] if batch else []) + [
                "--ignore_all_rc_files", "--output_user_root=" + str(root / "user-root"),
                "--output_base=" + str(root / base), "--host_jvm_args=-Xmx512m",
                "--host_jvm_args=-Djava.net.preferIPv4Stack=true",
            ]

        def snapshot():
            return {str(p.relative_to(public_cache)): hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in public_cache.rglob("*") if p.is_file()}

        def build(base, phase, mode, cached):
            events = root / (phase + ".jsonl")
            active.add(base)
            result = subprocess.run(startup(base) + [
                "build", "//:top", "--disk_cache=" + (str(public_cache) if cached else ""),
                "--remote_cache=", "--remote_download_outputs=" + mode,
                "--noshow_progress", "--color=no", "--curses=no", "--jobs=1",
                "--build_event_json_file=" + str(events),
            ], cwd=workspace, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120)
            self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-6000:])
            summary = None
            for line in events.read_text(encoding="utf-8").splitlines():
                event = json.loads(line)
                if "buildMetrics" in event:
                    summary = event["buildMetrics"]["actionSummary"]
            self.assertIsNotNone(summary)
            executed = sum(int(a.get("actionsExecuted", 0)) for a in summary.get("actionData", []) if a["mnemonic"] == "Genrule")
            cache_hits = sum(int(r["count"]) for r in summary.get("runnerCount", []) if r["name"] == "disk cache hit")
            return executed, cache_hits, (workspace / "bazel-bin/stable.txt").exists()

        def shutdown(base):
            if not batch:
                subprocess.run(startup(base) + ["shutdown"], cwd=workspace, capture_output=True, timeout=30)
            active.discard(base)

        try:
            settings.write_text("dummy-public\n", encoding="utf-8")
            build("seed", "seed", "all", True)
            shutdown("seed")
            results = {}
            for mode in ("toplevel", "all"):
                settings.write_text("dummy-public\n", encoding="utf-8")
                _, hits, materialized = build(mode, mode + "-public", mode, True)
                self.assertGreaterEqual(hits, 3)
                self.assertEqual(materialized, mode == "all")
                before = snapshot()
                self.assertTrue(before)
                settings.write_text("dummy-private-do-not-cache\n", encoding="utf-8")
                executed, hits, _ = build(mode, mode + "-private", mode, False)
                self.assertEqual(hits, 0)
                self.assertEqual(before, snapshot(), "Private pass changed the public cache")
                self.assertIn("dummy-private-do-not-cache", (workspace / "bazel-bin/top.txt").read_text())
                results[mode] = executed
                shutdown(mode)
            self.assertGreater(results["toplevel"], results["all"])
            self.assertEqual(results["all"], 2)  # only config and its consumer
            print("Cache boundary probe, executed genrules:", results)
        finally:
            for base in tuple(active):
                shutdown(base)


if __name__ == "__main__":
    unittest.main()
