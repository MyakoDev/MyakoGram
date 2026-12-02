import gzip
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


def load_script(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


resources = load_script("build-resources")
report = load_script("report-build")


class BuildMetricsTests(unittest.TestCase):
    def test_concurrency_respects_cpu_and_memory(self):
        self.assertEqual(resources.choose_resources(4, 14 * 1024 ** 3), (2, 2))
        self.assertEqual(resources.choose_resources(3, 7 * 1024 ** 3), (1, 2))
        self.assertEqual(resources.choose_resources(1, 2 * 1024 ** 3), (1, 1))
        for cpus in range(1, 17):
            for gib in (2, 4, 7, 14, 32):
                jobs, swift_jobs = resources.choose_resources(cpus, gib * 1024 ** 3)
                self.assertLessEqual(jobs * swift_jobs, cpus)

    def test_report_distinguishes_cache_hits_and_executed_actions(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "elapsed-seconds.txt").write_text("120")
            events = [
                {"structuredCommandLine": {"secret": "test-secret-not-for-report"}},
                {"buildMetrics": {"actionSummary": {"actionsExecuted": "15", "runnerCount": [
                    {"name": "disk cache hit", "count": 10}, {"name": "worker", "count": 5}
                ]}}},
            ]
            (root / "events.jsonl").write_text("\n".join(map(json.dumps, events)))
            trace = {"traceEvents": [
                {"cat": "action processing", "name": "Compiling Swift module //Module:Module", "dur": 5000000},
                {"cat": "action processing", "name": "test-secret-not-for-report", "dur": 9000000},
            ]}
            with gzip.open(root / "profile.json.gz", "wt") as output:
                json.dump(trace, output)
            result = report.summarize(root)
            self.assertEqual(result["elapsed_seconds"], 120)
            self.assertEqual(result["runners"], {"disk cache hit": 10, "worker": 5})
            self.assertEqual(result["actions_processed_including_cache_hits"], 15)
            self.assertEqual(result["slow_swift_actions"], [{"action": "Compiling Swift module //Module:Module", "seconds": 5.0}])
            self.assertNotIn("test-secret-not-for-report", json.dumps(result))

    def test_incomplete_profiles_do_not_hide_build_result(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "profile.json.gz").write_bytes(b"{incomplete")
            result = report.summarize(root)
            self.assertTrue(result["profile_incomplete"])
            self.assertIsNone(result["elapsed_seconds"])


if __name__ == "__main__":
    unittest.main()
