"""Offline regressions: no real Bot API calls or iOS/Bazel builds."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
import urllib.error
import zipfile

SPEC = importlib.util.spec_from_file_location("notify", Path(__file__).with_name("telegram-build-notify.py"))
notify = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(notify)


class NotificationsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = {"GITHUB_REPOSITORY": "MyakoDev/MyakoGram", "GITHUB_RUN_ID": "123", "GITHUB_RUN_NUMBER": "27",
                    "GITHUB_RUN_ATTEMPT": "2", "GITHUB_JOB": "build", "RUNNER_TEMP": self.temp.name,
                    "TELEGRAM_BOT_TOKEN": "do-not-print-token", "TELEGRAM_CHAT_ID": "99", "GITHUB_TOKEN": "do-not-print-github"}
        self.context = notify.new_context(self.env)
        self.context.update(started=1000, clock_exact=True, version="12.6.2")

    def seed(self):
        notify.atomic_json(self.root / "context.json", self.context)
        notify.atomic_json(self.root / "public-state.json", {"context": self.context, "message_id": 44})

    def test_real_counters_dynamic_total_and_no_invented_percent(self):
        phase = notify.Phase()
        phase.text("Loading: no action counter yet")
        self.assertIsNone(phase.total)
        phase.text("\x1b[32m[1,234 / 5,678] Compiling\x1b[0m")
        self.assertEqual((phase.done, phase.total), (1234, 5678))
        phase.text("[1,250 / 8,000] More actions discovered")
        self.assertEqual((phase.done, phase.total), (1250, 8000))
        phase.text("[1 / 5] stale output")
        self.assertEqual(phase.done, 1250)
        phase.text("source code: [9000 / 10000]")
        self.assertEqual(phase.done, 1250)
        phase.event({"finished": {"exitCode": {"name": "SUCCESS"}}})
        self.assertEqual(phase.status, "success")
        self.assertEqual(phase.done, 1250)  # Success never fabricates a final count.
        text = notify.render(self.context, {"phases": {"public": phase.snapshot()}}, now=1060)["text"]
        self.assertIn("15.6%", text)
        self.assertIn("1250 / 8000", text)
        self.assertIn("процент неизвестен", text)  # Private phase hasn't started.
        self.assertNotIn("100.0%", text)

    def test_partial_logs_bep_and_private_pass_are_separate(self):
        base = self.root / "myakogram-build-metrics"
        for name in notify.PHASES:
            (base / name).mkdir(parents=True)
        metrics = notify.Metrics(base)
        log = base / "public/progress.log"
        log.write_text("[8 / 1", encoding="utf-8")
        self.assertIsNone(metrics.update()["public"]["done"])
        with log.open("a", encoding="utf-8") as target:
            target.write("0] Compile\r")
        self.assertEqual(metrics.update()["public"]["done"], 8)
        (base / "private/events.jsonl").write_text(json.dumps({"progress": {"stderr": "[1 / 4] Linking\n"}}) + "\n", encoding="utf-8")
        result = metrics.update()
        self.assertEqual((result["public"]["done"], result["private"]["done"]), (8, 1))
        with (base / "private/events.jsonl").open("a", encoding="utf-8") as target:
            target.write('{"finished":{"exitCode":{"code":1}}}\n')
        self.assertEqual(metrics.update()["private"]["status"], "failure")

    def test_raw_errors_commands_and_credentials_never_reach_message(self):
        phase = notify.Phase()
        secret = "secret-api-hash-and-token"
        phase.event({"structuredCommandLine": {"secret": secret}})
        phase.text("error: cannot convert value " + secret)
        snapshot = {"result": "failure", "phases": {"private": phase.snapshot()}, "stage": "Сборка IPA"}
        text = notify.render(self.context, snapshot, now=1060)["text"]
        self.assertIn("Несовместимость типов", text)
        self.assertNotIn(secret, json.dumps(snapshot) + text)
        other = notify.Phase(); other.text("Assertion failed: Trail corrupted; " + secret)
        self.assertEqual(other.error, "swift_crash")

    def test_success_cancel_failure_buttons_version_and_test_marker(self):
        for result in ("success", "failure", "cancelled"):
            payload = notify.render(self.context, {"result": result, "ended": 1120, "artifact_id": 456}, now=1150)
            buttons = payload["reply_markup"]["inline_keyboard"]
            self.assertTrue(any(b[0]["text"] == "Посмотреть логи" for b in buttons))
            self.assertEqual(any(b[0]["text"] == "Скачать IPA" for b in buttons), result == "success")
            self.assertFalse(any("callback_data" in b[0] for b in buttons))
            self.assertIn("12.6.2", payload["text"])
            self.assertIn("02 мин 00 с", payload["text"])
        self.context["test"] = True
        payload = notify.render(self.context, {"result": "success", "artifact_id": 456}, now=1120)
        self.assertIn("ТЕСТ", payload["text"])
        self.assertNotIn("Скачать IPA", json.dumps(payload, ensure_ascii=False))

    def test_commands_require_both_private_chat_and_owner_and_current_run(self):
        message = {"date": 1001, "text": "/status", "chat": {"id": 99, "type": "private"}, "from": {"id": 99}}
        self.assertEqual(notify.owner_request({"message": message}, "99", self.context, 44), ("status", None))
        for change in ({"from": {"id": 88}}, {"chat": {"id": 88, "type": "private"}},
                       {"chat": {"id": 99, "type": "group"}}, {"date": 10}, {"text": "/status extra"}):
            self.assertIsNone(notify.owner_request({"message": {**message, **change}}, "99", self.context, 44))
        callback = {"id": "query", "from": {"id": 99}, "data": "myako:123:2",
                    "message": {"message_id": 44, "chat": {"id": 99, "type": "private"}}}
        self.assertEqual(notify.owner_request({"callback_query": callback}, "99", self.context, 44), ("status", "query"))
        for change in ({"from": {"id": 88}}, {"data": "myako:123:1"}, {"message": {"message_id": 45}}):
            self.assertIsNone(notify.owner_request({"callback_query": {**callback, **change}}, "99", self.context, 44))
        self.assertIsNone(notify.owner_request({"message": message}, "-99", self.context, 44))

    def test_poller_acknowledges_only_owner_and_existing_webhook_is_preserved(self):
        refresh, stop = threading.Event(), threading.Event()
        calls = []
        class Bot:
            chat = "99"
            def call(self, method, payload, **kwargs):
                calls.append(method)
                if method == "getWebhookInfo": return {"url": ""}
                if method == "getUpdates":
                    return [{"update_id": 1, "message": {"date": 1001, "text": "/status", "chat": {"id": 99, "type": "private"}, "from": {"id": 88}}},
                            {"update_id": 2, "callback_query": {"id": "q", "data": "myako:123:2", "from": {"id": 99},
                                                               "message": {"message_id": 44, "chat": {"id": 99, "type": "private"}}}}]
                stop.set(); return True
        class GH:
            def get(self, route): return {"workflow_runs": [{"id": 123, "name": "Build MyakoGram"}]}
        notify.poll_owner(Bot(), GH(), self.context, 44, refresh, stop, self.root)
        self.assertTrue(refresh.is_set())
        self.assertEqual(calls.count("answerCallbackQuery"), 1)
        with patch.object(Bot, "call", return_value={"url": "https://existing-webhook.example"}) as call:
            notify.poll_owner(Bot(), GH(), self.context, 44, threading.Event(), threading.Event(), self.root)
            self.assertEqual(call.call_args[0][0], "getWebhookInfo")
            self.assertEqual(call.call_count, 1)

    def test_edits_one_message_and_finished_state_cannot_regress(self):
        self.seed()
        calls = []
        class Bot:
            chat = "99"
            def call(self, method, payload): calls.append((method, payload)); return True
        self.assertTrue(notify.publish(self.root, Bot(), self.context, {"result": "running"}, "automatic"))
        notify.atomic_json(self.root / "finish.json", {"result": "cancelled", "ended": 1100})
        self.assertTrue(notify.publish(self.root, Bot(), self.context, {"result": "running"}, "automatic"))
        self.assertEqual([method for method, _ in calls], ["editMessageText", "editMessageText"])
        self.assertEqual([payload["message_id"] for _, payload in calls], [44, 44])
        self.assertIn("отменена", calls[-1][1]["text"])
        self.assertEqual(notify.read_json(self.root / "receipt.json")["delivery"]["automatic"], 2)

    def test_api_errors_are_nonfatal_and_do_not_print_secret_urls(self):
        class BrokenOpener:
            def open(self, *args, **kwargs): raise urllib.error.URLError("https://api.telegram.org/botdo-not-print-token/")
        with patch.dict(os.environ, self.env), patch.object(notify.urllib.request, "build_opener", return_value=BrokenOpener()):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                self.assertEqual(notify.main(["start", "--state-dir", str(self.root)]), 0)
            self.assertNotIn(self.env["TELEGRAM_BOT_TOKEN"], output.getvalue())
            self.assertNotIn("https://", output.getvalue())
            self.assertIn("не останавливается", output.getvalue())

    def test_start_passes_no_credentials_in_command_or_artifact(self):
        output = self.root / "output"
        env = {**self.env, "GITHUB_OUTPUT": str(output)}
        with patch.dict(os.environ, env), patch.object(notify.GitHub, "get", return_value={}), \
             patch.object(notify.Telegram, "call", return_value={"message_id": 44}), patch.object(notify.subprocess, "Popen") as launch:
            notify.start(self.root)
            published = (self.root / "public-state.json").read_text(encoding="utf-8")
            for key in ("TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID", "GITHUB_TOKEN"):
                self.assertNotIn(key, published)
                if key != "TELEGRAM_CHAT_ID": self.assertNotIn(env[key], published + repr(launch.call_args))
            self.assertIn("enabled=true", output.read_text())

    def test_failed_stage_beats_finalization_step_and_ipa_version_is_actual(self):
        jobs = [{"name": "build", "steps": [{"name": "Warm public Bazel cache", "conclusion": "failure"},
                                             {"name": "Finish Telegram notification", "status": "in_progress"}]}]
        self.assertEqual(notify.job_stage(jobs, self.context), notify.PHASES["public"])
        ipa = self.root / "app.ipa"
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("Payload/Telegram.app/Info.plist", notify.plistlib.dumps({"CFBundleShortVersionString": "12.6.2", "CFBundleVersion": "1"}))
        self.assertEqual(notify.ipa_version(ipa), "12.6.2 (1)")

    def test_rate_limit_and_unchanged_response_do_not_break_editing(self):
        self.seed()
        class Bot:
            chat = "99"
            def call(self, *args): raise notify.ApiError(400, unchanged=True)
        self.assertTrue(notify.publish(self.root, Bot(), self.context, {"result": "success"}))
        with patch.dict(os.environ, self.env), patch.object(notify, "json_request", side_effect=notify.ApiError(429, 40)):
            bot = notify.Telegram()
            with self.assertRaises(notify.ApiError): bot.call("editMessageText", {})
            self.assertGreater(bot.backoff, notify.time.monotonic() + 30)

    def test_completed_workflow_fallback_edits_initial_message_after_runner_loss(self):
        event = {"workflow_run": {"event": "workflow_dispatch", "name": "Build MyakoGram", "head_repository": {"full_name": self.env["GITHUB_REPOSITORY"]},
                                  "id": 123, "run_attempt": 2, "run_number": 27, "conclusion": "cancelled", "run_started_at": "2026-12-08T10:00:00Z"}}
        event_path = self.root / "event.json"; event_path.write_text(json.dumps(event))
        saved = {"context": self.context, "message_id": 44}
        jobs = {"jobs": [{"name": "build", "completed_at": "2026-12-08T10:02:00Z", "steps": [{"name": "Build IPA", "conclusion": "cancelled"}]}]}
        artifacts = {"artifacts": [{"id": 1, "name": "Telegram-state-2", "expired": False}]}
        calls = []
        def gh_get(instance, route): return jobs if "/jobs?" in route else artifacts
        def bot_call(instance, method, payload, **kwargs): calls.append((method, payload)); return True
        with patch.dict(os.environ, {**self.env, "GITHUB_EVENT_PATH": str(event_path)}), \
             patch.object(notify.GitHub, "get", gh_get), patch.object(notify.GitHub, "artifact", return_value=saved), \
             patch.object(notify.Telegram, "call", bot_call):
            notify.finalize(self.root)
        self.assertEqual([x[0] for x in calls], ["editMessageText"])
        self.assertEqual(calls[0][1]["message_id"], 44)
        self.assertIn("отменена", calls[0][1]["text"])
        self.assertIn("02 мин 00 с", calls[0][1]["text"])
        for secret in (self.env["TELEGRAM_BOT_TOKEN"], self.env["GITHUB_TOKEN"]):
            self.assertNotIn(secret, (self.root / "receipt.json").read_text(encoding="utf-8"))

    def test_test_scenario_cannot_mask_actual_workflow_cancellation(self):
        self.context["test"] = True; self.seed()
        with patch.dict(os.environ, self.env), patch.object(notify.GitHub, "get", return_value={"jobs": []}), \
             patch.object(notify.Telegram, "call", return_value=True):
            notify.finish(self.root, "cancelled", "success")
        self.assertEqual(notify.read_json(self.root / "receipt.json")["snapshot"]["result"], "cancelled")


if __name__ == "__main__":
    unittest.main()
