"""Publish selected Bazel metrics, not raw events, commands or environment values."""

import gzip
import json
import os
from pathlib import Path


def summarize(root):
    root = Path(root)
    result = {"elapsed_seconds": None, "runners": {}, "actions_processed_including_cache_hits": None, "slow_swift_actions": []}
    elapsed = root / "elapsed-seconds.txt"
    if elapsed.is_file():
        result["elapsed_seconds"] = int(elapsed.read_text().strip())
    events = root / "events.jsonl"
    if events.is_file():
        with events.open(encoding="utf-8") as source:
            for line in source:
                try:
                    event = json.loads(line)
                except json.JSONDecodeError:
                    continue
                summary = event.get("buildMetrics", {}).get("actionSummary")
                if summary:
                    result["actions_processed_including_cache_hits"] = int(summary.get("actionsExecuted", 0))
                    result["runners"] = {entry["name"]: int(entry.get("count", 0)) for entry in summary.get("runnerCount", [])}
    profile = root / "profile.json.gz"
    if profile.is_file():
        try:
            with profile.open("rb") as header:
                opener = gzip.open if header.read(2) == b"\x1f\x8b" else open
            with opener(profile, "rt", encoding="utf-8") as source:
                trace = json.load(source)
            for event in trace.get("traceEvents", []):
                name = event.get("name", "")
                if event.get("cat") == "action processing" and name.startswith("Compiling Swift module") and "dur" in event:
                    result["slow_swift_actions"].append({"action": name[:200], "seconds": round(event["dur"] / 1000000, 3)})
            result["slow_swift_actions"] = sorted(result["slow_swift_actions"], key=lambda item: item["seconds"], reverse=True)[:10]
        except (OSError, EOFError, json.JSONDecodeError):
            result["profile_incomplete"] = True
    return result


def main():
    root = Path(os.environ["RUNNER_TEMP"]) / "myakogram-build-metrics"
    root.mkdir(parents=True, exist_ok=True)
    result = {"phases": {phase: summarize(root / phase) for phase in ("public", "private") if (root / phase).is_dir()}}
    result["cache_restore_exact_hit"] = os.environ.get("CACHE_EXACT_HIT", "")
    result["cache_restored_key"] = os.environ.get("CACHE_RESTORED_KEY", "")
    lines = ["## MyakoGram: build statistics", "",
             f"GitHub cache restored: {result['cache_restored_key'] or 'none'}.",
             f"Exact key match: {result['cache_restore_exact_hit'] or 'false'}."]
    for phase, metrics in result["phases"].items():
        lines.extend(["", f"### {phase}", "", f"Bazel elapsed time: {metrics['elapsed_seconds']} seconds.",
                      f"Actions processed (includes cache hits): {metrics['actions_processed_including_cache_hits']}.",
                      "", "Bazel action runners (cache restores are not compilations):", ""])
        lines.extend(f"- {name}: {count}" for name, count in sorted(metrics["runners"].items()))
        lines.extend(["", "Longest Swift actions (wall time includes waiting and cache access):", ""])
        lines.extend(f"- {item['seconds']:.1f}s: {item['action']}" for item in metrics["slow_swift_actions"])
    lines.extend(["", "No speedup estimate is made until a subsequent build restores this cache.", ""])
    report = "\n".join(lines)
    (root / "build-statistics.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    (root / "build-statistics.md").write_text(report, encoding="utf-8")
    print(report)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(report)


if __name__ == "__main__":
    main()
