"""Best-effort Telegram status sidecar. Credentials stay in process environment.

Only numeric Bazel counters and fixed error categories leave the runner. Raw
logs, BEP events, command lines and environment values are never sent/uploaded.
"""
import argparse
import contextlib
import datetime as dt
import io
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
import zipfile

try:
    import fcntl
except ImportError:  # Offline Windows tests; production runners are macOS/Linux.
    fcntl = None

WORKFLOWS = {"Build MyakoGram", "Test Telegram build notifications"}
PHASES = {"public": "Публичный кэш Bazel", "private": "Сборка IPA — приватный этап"}
STEPS = {
    "Checkout source": "Получение исходников", "Select Xcode": "Выбор Xcode",
    "Install Bazel": "Установка Bazel", "Validate API credentials": "Проверка конфигурации",
    "Check message formatting": "Предварительные проверки", "Prepare public cache key": "Подготовка кэша",
    "Restore public Bazel cache": "Восстановление кэша", "Choose build concurrency": "Подготовка ресурсов",
    "Prepare unsigned build": "Подготовка unsigned-сборки", "Warm public Bazel cache": PHASES["public"],
    "Save public Bazel cache before loading secrets": "Сохранение публичного кэша",
    "Configure MyakoGram": "Подготовка конфигурации IPA", "Build IPA": PHASES["private"],
    "Prepare IPA": "Подготовка IPA", "Upload MyakoGram IPA": "Публикация IPA",
    "Report build statistics": "Подготовка статистики", "Upload build statistics": "Публикация статистики",
    "Simulate build progress": "Тестовая имитация Bazel", "Finish Telegram notification": "Завершение уведомления",
}
ERRORS = {
    "swift_switch": "В Swift не обработаны все варианты switch.",
    "swift_type": "Несовместимость типов или сигнатур Swift.",
    "swift_symbol": "Swift не нашёл необходимый символ или модуль.",
    "swift_crash": "Аварийное завершение компилятора Swift.",
    "disk": "На runner недостаточно места.", "network": "Ошибка загрузки зависимости или сети.",
    "bazel": "Bazel завершился с ошибкой. Подробности — в логах.",
    "workflow": "Ошибка этапа GitHub Actions. Подробности — в логах.",
    "test": "Симулированная ошибка — реальная компиляция не запускалась.",
}
ERROR_PATTERNS = [
    ("swift_crash", r"Trail corrupted|Stack dump:|swift-frontend.*(?:crash|signal)"),
    ("swift_switch", r"error: switch must be exhaustive"),
    ("swift_type", r"error: (?:cannot convert|cannot infer|extra argument|missing argument|incorrect argument)"),
    ("swift_symbol", r"error: (?:cannot find|no such module|use of unresolved)"),
    ("disk", r"No space left on device"),
    ("network", r"(?:Error downloading|Failed to download|UnknownHostException)"),
]
COUNTER = re.compile(r"^\s*\[\s*(\d[\d, ]*)\s*/\s*(\d[\d, ]*)\s*\]", re.MULTILINE)
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
_thread_lock = threading.Lock()


class ApiError(Exception):
    def __init__(self, code=0, retry_after=0, unchanged=False):
        super().__init__("API недоступен")  # Never include URL, token or response.
        self.code, self.retry_after, self.unchanged = code, retry_after, unchanged


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def json_request(url, payload=None, headers=None, timeout=8):
    data = None if payload is None else json.dumps(payload).encode()
    request = urllib.request.Request(url, data=data, headers=headers or {})
    if data is not None:
        request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.build_opener(NoRedirect()).open(request, timeout=timeout) as response:
            return json.loads(response.read(4 * 1024 * 1024))
    except urllib.error.HTTPError as error:
        try:
            body = json.loads(error.read(65536))
        except Exception:
            body = {}
        raise ApiError(error.code, int(body.get("parameters", {}).get("retry_after", 0)),
                       "message is not modified" in body.get("description", "")) from None
    except Exception:
        raise ApiError() from None


class Telegram:
    def __init__(self):
        self.token = os.environ.get("TELEGRAM_BOT_TOKEN", "")
        self.chat = os.environ.get("TELEGRAM_CHAT_ID", "")
        self.backoff = 0.0

    @property
    def enabled(self):
        return bool(self.token and re.fullmatch(r"-?\d+", self.chat))

    def call(self, method, payload, timeout=8):
        if time.monotonic() < self.backoff:
            raise ApiError(429)
        try:
            result = json_request("https://api.telegram.org/bot" + self.token + "/" + method, payload, timeout=timeout)
            if not result.get("ok"):
                raise ApiError(int(result.get("error_code", 0)))
            return result.get("result")
        except ApiError as error:
            if error.retry_after:
                self.backoff = time.monotonic() + error.retry_after
            raise


class GitHub:
    def __init__(self, repo):
        self.repo = repo
        self.headers = {"Authorization": "Bearer " + os.environ.get("GITHUB_TOKEN", ""),
                        "Accept": "application/vnd.github+json", "User-Agent": "MyakoGram-build-status"}

    def get(self, route):
        return json_request("https://api.github.com/repos/" + self.repo + route, headers=self.headers, timeout=5)

    def artifact(self, artifact_id):
        url = "https://api.github.com/repos/" + self.repo + "/actions/artifacts/" + str(int(artifact_id)) + "/zip"
        try:
            try:
                response = urllib.request.build_opener(NoRedirect()).open(
                    urllib.request.Request(url, headers=self.headers), timeout=8)
            except urllib.error.HTTPError as error:
                if error.code != 302:
                    raise ApiError(error.code) from None
                location = error.headers.get("Location", "")
                if not location.startswith("https://"):
                    raise ApiError()
                # Signed storage URL gets NO GitHub Authorization header.
                response = urllib.request.urlopen(location, timeout=10)
            with response:
                data = response.read(2 * 1024 * 1024 + 1)
            if len(data) > 2 * 1024 * 1024:
                raise ApiError()
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                for name in ("receipt.json", "public-state.json"):
                    if name in archive.namelist() and archive.getinfo(name).file_size <= 65536:
                        return json.loads(archive.read(name))  # No archive extraction/code execution.
        except Exception:
            raise ApiError() from None
        return {}


def read_json(path, default=None):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {} if default is None else default


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + "." + uuid.uuid4().hex)
    with temporary.open("w", encoding="utf-8") as output:
        os.chmod(temporary, 0o600)
        json.dump(value, output, ensure_ascii=False)
    os.replace(temporary, path)


@contextlib.contextmanager
def message_lock(root):
    with _thread_lock, (root / "message.lock").open("a") as lock:
        if fcntl:
            deadline = time.monotonic() + 15
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError()
                    time.sleep(0.1)
        try:
            yield
        finally:
            if fcntl:
                fcntl.flock(lock, fcntl.LOCK_UN)


def timestamp(value):
    try:
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError, AttributeError):
        return None


def version(value):
    return value if isinstance(value, str) and re.fullmatch(r"[0-9][0-9A-Za-z.() -]{0,60}", value) else "не определена"


def duration(seconds):
    seconds = max(0, int(seconds))
    return f"{seconds // 3600} ч {(seconds % 3600) // 60:02} мин {seconds % 60:02} с"


def new_context(env, test=False):
    repo = env["GITHUB_REPOSITORY"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError()
    run_id, attempt = int(env["GITHUB_RUN_ID"]), int(env.get("GITHUB_RUN_ATTEMPT", "1"))
    return {"schema": 1, "repo": repo, "run_id": run_id, "attempt": attempt,
            "number": int(env["GITHUB_RUN_NUMBER"]), "url": f"https://github.com/{repo}/actions/runs/{run_id}",
            "started": time.time(), "clock_exact": False, "test": test,
            "version": version(read_json("versions.json").get("app")), "use_cache": env.get("USE_BAZEL_CACHE", "true") == "true",
            "job": env.get("GITHUB_JOB", "build")}


class Phase:
    def __init__(self):
        self.done = self.total = None
        self.status, self.error = "waiting", None

    def text(self, text):
        text = ANSI.sub("", text)
        for done, total in COUNTER.findall(text):
            done, total = int(re.sub(r"[, ]", "", done)), int(re.sub(r"[, ]", "", total))
            if 0 <= done <= total <= 10 ** 9 and total > 0 and (self.done is None or done >= self.done):
                self.done, self.total = done, total
                if self.status == "waiting":
                    self.status = "running"
        if self.error is None or self.error == "bazel":
            for category, pattern in ERROR_PATTERNS:
                if re.search(pattern, text, re.I):
                    self.error = category
                    break

    def event(self, event):
        if "started" in event and self.status == "waiting":
            self.status = "running"
        for text in event.get("progress", {}).values():
            if isinstance(text, str):
                self.text(text)
        finished = event.get("finished", {})
        if "exitCode" in finished:
            self.status = "success" if int(finished["exitCode"].get("code", 0)) == 0 else "failure"
            if self.status == "failure" and not self.error:
                self.error = "bazel"

    def snapshot(self):
        return {"done": self.done, "total": self.total, "status": self.status, "error": self.error}


class Tail:
    def __init__(self, path, json_lines=False):
        self.path, self.offset, self.buffer, self.json_lines = Path(path), 0, b"", json_lines

    def lines(self):
        try:
            if self.path.stat().st_size < self.offset:
                self.offset, self.buffer = 0, b""
            with self.path.open("rb") as source:
                source.seek(self.offset)
                data = source.read(512 * 1024)
                self.offset = source.tell()
        except OSError:
            return []
        self.buffer = (self.buffer + data)[-2 * 1024 * 1024:]
        parts = re.split(b"\n" if self.json_lines else b"[\r\n]", self.buffer)
        self.buffer = parts.pop()
        return [part.decode("utf-8", "replace") for part in parts]


class Metrics:
    def __init__(self, root):
        self.phases = {name: Phase() for name in PHASES}
        self.tails = {name: (Tail(root / name / "progress.log"), Tail(root / name / "events.jsonl", True)) for name in PHASES}

    def update(self):
        for name, (log, events) in self.tails.items():
            for line in log.lines():
                self.phases[name].text(line)
            for line in events.lines():
                try:
                    self.phases[name].event(json.loads(line))
                except (ValueError, TypeError, AttributeError):
                    pass
        return {name: phase.snapshot() for name, phase in self.phases.items()}

    def pending(self):
        return any(t.path.is_file() and t.path.stat().st_size > t.offset for tails in self.tails.values() for t in tails)


def job_stage(jobs, context):
    job = next((job for job in jobs if job.get("name") == context["job"]), jobs[0] if jobs else {})
    steps = job.get("steps", [])
    failed = next((s for s in steps if s.get("conclusion") in ("failure", "timed_out", "cancelled")), None)
    active = next((s for s in steps if s.get("status") == "in_progress"), None)
    return STEPS.get((failed or active or {}).get("name"), "Служебный этап GitHub Actions")


def safe_phases(phases):
    result = {}
    for name in PHASES:
        source = phases.get(name, {})
        done, total = source.get("done"), source.get("total")
        valid = isinstance(done, int) and isinstance(total, int) and 0 <= done <= total <= 10 ** 9 and total > 0
        result[name] = {"done": done if valid else None, "total": total if valid else None,
                        "status": source.get("status") if source.get("status") in ("waiting", "running", "success", "failure") else "waiting",
                        "error": source.get("error") if source.get("error") in ERRORS else None}
    return result


def render(context, snapshot, now=None):
    now = time.time() if now is None else now
    result = snapshot.get("result", "running")
    labels = {"running": "🛠 Сборка выполняется", "success": "✅ Сборка завершена успешно",
              "failure": "❌ Сборка завершилась ошибкой", "cancelled": "⏹ Сборка отменена"}
    lines = [f"MyakoGram · сборка №{context['number']}"]
    if context["test"]:
        lines += ["⚠️ ТЕСТ: имитация прогресса. Приложение не компилируется."]
    lines += [labels.get(result, labels["failure"]), "Этап: " + snapshot.get("stage", "Подготовка"),
              ("Длительность: " if context.get("clock_exact") else "С момента уведомления: ") + duration(snapshot.get("ended", now) - context["started"]),
              "Версия: " + version(context.get("version"))]
    for name, phase in safe_phases(snapshot.get("phases", {})).items():
        lines += ["", PHASES[name]]
        if name == "public" and not context.get("use_cache", True):
            lines += ["Пропущен — публичный кэш выключен."]
            continue
        if phase["total"]:
            percent = 100 * phase["done"] / phase["total"]
            blocks = min(10, int(percent // 10))
            lines += ["█" * blocks + "░" * (10 - blocks) + f" {percent:.1f}%",
                      f"Операции: {phase['done']} / {phase['total']} (включая кэш)"]
        else:
            lines += ["Счётчики Bazel ещё не получены — процент неизвестен."]
        if phase["status"] in ("success", "failure"):
            lines += ["Этап завершён." if phase["status"] == "success" else "На этом этапе возникла ошибка."]
    if result == "failure":
        category = snapshot.get("error")
        if category not in ERRORS:
            category = next((p["error"] for p in safe_phases(snapshot.get("phases", {})).values() if p["error"]), "workflow")
        lines += ["", "Причина: " + ERRORS[category]]
    if result == "running":
        lines += ["", "Осталось: достоверная оценка отсутствует — операции имеют разную длительность.",
                  "Автообновление: каждые 30 с.", snapshot.get("manual_note", "Кнопка и /status работают только во время активной сборки.")]
    elif context["test"]:
        lines += ["", "ТЕСТ завершён. IPA в этом workflow не создаётся."]
    updated = dt.datetime.fromtimestamp(now, dt.timezone(dt.timedelta(hours=3)))
    lines += ["", "Обновлено: " + updated.strftime("%d.%m.%Y %H:%M:%S МСК")]
    buttons = []
    if result == "running":
        buttons.append([{"text": "Проверить прогресс", "callback_data": f"myako:{context['run_id']}:{context['attempt']}"}])
    if result == "success" and not context["test"] and snapshot.get("artifact_id"):
        buttons.append([{"text": "Скачать IPA", "url": context["url"] + "/artifacts/" + str(int(snapshot["artifact_id"]))}])
    buttons.append([{"text": "Посмотреть логи", "url": context["url"]}])
    return {"text": "\n".join(lines), "reply_markup": {"inline_keyboard": buttons}, "link_preview_options": {"is_disabled": True}}


def owner_request(update, chat, context, message_id):
    # A group chat ID cannot identify its owner: commands fail closed there.
    if not str(chat).isdigit() or int(chat) <= 0:
        return None
    message = update.get("message", {})
    if (str(message.get("chat", {}).get("id")) == chat and message.get("chat", {}).get("type") == "private"
            and str(message.get("from", {}).get("id")) == chat and message.get("date", 0) >= context["started"] - 1
            and re.fullmatch(r"/status(?:@[A-Za-z0-9_]+)?\s*", message.get("text", ""))):
        return "status", None
    callback = update.get("callback_query", {})
    message = callback.get("message", {})
    if (str(callback.get("from", {}).get("id")) == chat and str(message.get("chat", {}).get("id")) == chat
            and message.get("chat", {}).get("type") == "private" and message.get("message_id") == message_id
            and callback.get("data") == f"myako:{context['run_id']}:{context['attempt']}"):
        return "status", callback.get("id")
    return None


def publish(root, telegram, context, snapshot, reason="final"):
    with message_lock(root):
        finish = read_json(root / "finish.json")
        if finish:
            snapshot.update(finish)
        public = read_json(root / "public-state.json")
        message_id = public.get("message_id")
        if not message_id:
            return False
        payload = render(context, snapshot)
        try:
            telegram.call("editMessageText", {**payload, "chat_id": telegram.chat, "message_id": message_id})
            delivered = True
        except ApiError as error:
            delivered = error.unchanged
        delivery = read_json(root / "delivery.json")
        if delivered:
            delivery[reason] = delivery.get(reason, 0) + 1
            atomic_json(root / "delivery.json", delivery)
        atomic_json(root / "snapshot.json", snapshot)
        if snapshot.get("result") != "running":
            atomic_json(root / "receipt.json", {"context": context, "message_id": message_id, "snapshot": snapshot, "delivered": delivered, "delivery": delivery})
        return delivered


def poll_owner(telegram, github, context, message_id, refresh, stop, root):
    if not telegram.chat.isdigit() or int(telegram.chat) <= 0:
        atomic_json(root / "commands.json", {"note": "Команды доступны только владельцу личного чата; автообновление включено."})
        return
    offset, next_leader_check, leader = 0, 0, False
    try:
        if telegram.call("getWebhookInfo", {}).get("url"):
            atomic_json(root / "commands.json", {"note": "Polling недоступен: у бота включён webhook. Автообновление включено."})
            return  # Do not delete/replace an existing webhook.
        while not stop.is_set():
            if time.monotonic() >= next_leader_check:
                try:
                    runs = github.get("/actions/runs?status=in_progress&per_page=100").get("workflow_runs", [])
                except ApiError:
                    leader = False
                    next_leader_check = time.monotonic() + 30
                    stop.wait(3)
                    continue
                active = [r["id"] for r in runs if r.get("name") in WORKFLOWS]
                leader = bool(active and max(active) == context["run_id"])
                next_leader_check = time.monotonic() + 30
                atomic_json(root / "commands.json", {"note": "Кнопка и /status: только владелец, только во время текущей сборки." if leader else "Команды обслуживает самая новая активная сборка; автообновление включено."})
            if not leader:
                stop.wait(3)
                continue
            try:
                updates = telegram.call("getUpdates", {"offset": offset, "timeout": 10,
                                                        "allowed_updates": ["message", "callback_query"]}, timeout=14)
                for update in updates:
                    offset = max(offset, update["update_id"] + 1)
                    request = owner_request(update, telegram.chat, context, message_id)
                    if request:
                        refresh.set()
                        if request[1]:
                            telegram.call("answerCallbackQuery", {"callback_query_id": request[1], "text": "Обновляю сообщение о сборке."})
            except ApiError as error:
                if error.code == 409:
                    atomic_json(root / "commands.json", {"note": "Polling занят другим процессом; автообновление включено."})
                    return  # Another poller owns this bot; automatic edits continue.
                stop.wait(max(3, min(60, error.retry_after)))
    except Exception:
        return  # Optional commands must never affect automatic updates.


def start(root, test=False):
    root.mkdir(parents=True, exist_ok=True)
    os.chmod(root, 0o700)
    context = new_context(os.environ, test)
    telegram, github = Telegram(), GitHub(context["repo"])
    if not telegram.enabled:
        print("::warning::Telegram Secrets отсутствуют или CHAT_ID не является числом; уведомления пропущены.")
        return
    try:
        started = timestamp(github.get(f"/actions/runs/{context['run_id']}").get("run_started_at"))
        if started:
            context.update(started=started, clock_exact=True)
    except ApiError:
        pass
    atomic_json(root / "context.json", context)
    # No automatic sendMessage retries: a lost response must not cause message spam.
    result = telegram.call("sendMessage", {**render(context, {"result": "running", "stage": "Подготовка"}),
                                            "chat_id": telegram.chat, "disable_notification": False})
    atomic_json(root / "public-state.json", {"context": context, "message_id": int(result["message_id"])})
    print("Telegram: начальное сообщение отправлено.")
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as target:
            target.write("enabled=true\n")
    subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "watch", "--state-dir", str(root)],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def watch(root):
    context = read_json(root / "context.json")
    telegram, github = Telegram(), GitHub(context["repo"])
    metrics = Metrics(Path(os.environ["RUNNER_TEMP"]) / "myakogram-build-metrics")
    stop, refresh = threading.Event(), threading.Event()
    message_id = read_json(root / "public-state.json")["message_id"]
    threading.Thread(target=poll_owner, args=(telegram, github, context, message_id, refresh, stop, root), daemon=True).start()
    next_auto, last_manual, stage = time.monotonic(), 0, "Подготовка"
    try:
        while not (root / "finish.json").exists():
            phases = metrics.update()
            now = time.monotonic()
            automatic = now >= next_auto
            if automatic or (refresh.is_set() and now - last_manual >= 5):
                if automatic:
                    try:
                        jobs = github.get(f"/actions/runs/{context['run_id']}/attempts/{context['attempt']}/jobs?per_page=100").get("jobs", [])
                        stage = job_stage(jobs, context)
                    except ApiError:
                        pass
                    next_auto = now + 30
                else:
                    last_manual = now
                refresh.clear()
                note = read_json(root / "commands.json").get("note", "Кнопка и /status работают только во время активной сборки.")
                publish(root, telegram, context, {"result": "running", "stage": stage, "phases": phases, "manual_note": note}, "automatic" if automatic else "manual")
            stop.wait(1)
    finally:
        stop.set()


def ipa_version(path):
    try:
        with zipfile.ZipFile(path) as archive:
            name = next(n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info.plist", n))
            info = plistlib.loads(archive.read(name))
        return version(str(info["CFBundleShortVersionString"]) + " (" + str(info["CFBundleVersion"]) + ")")
    except Exception:
        return None


def finish(root, result, test_outcome=None):
    context = read_json(root / "context.json")
    if not context:
        return
    if test_outcome and context["test"] and result == "success":
        result = test_outcome
    result = result if result in ("success", "failure", "cancelled") else "failure"
    final = {"result": result, "ended": time.time()}
    if context["test"] and result == "failure":
        final["error"] = "test"
    atomic_json(root / "finish.json", final)  # Prevent any later running-state edit.
    snapshot = read_json(root / "snapshot.json")
    # Drain final counters/events, including very short private passes.
    metrics = Metrics(Path(os.environ["RUNNER_TEMP"]) / "myakogram-build-metrics")
    phases = metrics.update()
    for _ in range(512):
        if not metrics.pending(): break
        phases = metrics.update()
    snapshot["phases"] = phases
    github = GitHub(context["repo"])
    try:
        jobs = github.get(f"/actions/runs/{context['run_id']}/attempts/{context['attempt']}/jobs?per_page=100").get("jobs", [])
        snapshot["stage"] = job_stage(jobs, context)
    except ApiError:
        pass
    actual_version = ipa_version("artifacts/MyakoGram.ipa")
    if actual_version and not context["test"]:
        context["version"] = actual_version
    artifact_id = os.environ.get("IPA_ARTIFACT_ID", "")
    if artifact_id.isdigit() and result == "success" and not context["test"]:
        snapshot["artifact_id"] = int(artifact_id)
    snapshot.update(final)
    if result == "success": snapshot["stage"] = "Завершено"
    delivered = publish(root, Telegram(), context, snapshot)
    print("Telegram: итоговое сообщение обновлено." if delivered else "::warning::Telegram не подтвердил итоговое обновление; сборка не останавливается.")


def finalize(root):
    event = read_json(os.environ["GITHUB_EVENT_PATH"])
    run = event["workflow_run"]
    repo = os.environ["GITHUB_REPOSITORY"]
    if run.get("event") != "workflow_dispatch" or run.get("name") not in WORKFLOWS or run.get("head_repository", {}).get("full_name") != repo:
        return
    github = GitHub(repo)
    run_id, attempt = int(run["id"]), int(run.get("run_attempt", 1))
    jobs = github.get(f"/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100").get("jobs", [])
    artifacts = github.get(f"/actions/runs/{run_id}/artifacts?per_page=100").get("artifacts", [])
    saved = {}
    for name in (f"Telegram-receipt-{attempt}", f"Telegram-state-{attempt}"):
        candidate = next((a for a in artifacts if a["name"] == name and not a.get("expired")), None)
        if candidate:
            try:
                data = github.artifact(candidate["id"])
                ctx = data.get("context", {})
                if ctx.get("run_id") == run_id and ctx.get("attempt") == attempt and ctx.get("repo") == repo:
                    saved = data
                    break
            except ApiError:
                pass
    test = run["name"] == "Test Telegram build notifications"
    context = {"schema": 1, "repo": repo, "run_id": run_id, "attempt": attempt, "number": int(run["run_number"]),
               "url": f"https://github.com/{repo}/actions/runs/{run_id}", "test": test, "job": "notification-test" if test else "build",
               "started": timestamp(run.get("run_started_at")) or time.time(), "clock_exact": bool(timestamp(run.get("run_started_at"))),
               "version": version(saved.get("context", {}).get("version")), "use_cache": saved.get("context", {}).get("use_cache", True)}
    snapshot = saved.get("snapshot", {})
    snapshot["phases"] = safe_phases(snapshot.get("phases", {}))
    result = run.get("conclusion")
    if test and result == "success" and snapshot.get("result") in ("success", "failure", "cancelled"):
        result = snapshot["result"]  # Explicit simulation, not an actual failed build.
    snapshot["result"] = result if result in ("success", "cancelled") else "failure"
    snapshot["stage"] = job_stage(jobs, context)
    if snapshot["result"] == "success": snapshot["stage"] = "Завершено"
    snapshot["ended"] = max((timestamp(j.get("completed_at")) or 0 for j in jobs), default=0) or time.time()
    artifact = next((a for a in artifacts if a["name"] == "MyakoGram" and not a.get("expired")), None)
    snapshot.pop("artifact_id", None)
    if artifact and not test and result == "success":
        snapshot["artifact_id"] = int(artifact["id"])
    root.mkdir(parents=True, exist_ok=True)
    atomic_json(root / "context.json", context)
    message_id = saved.get("message_id")
    telegram = Telegram()
    if not telegram.enabled:
        return
    if isinstance(message_id, int) and 0 < message_id < 2 ** 63:
        atomic_json(root / "public-state.json", {"context": context, "message_id": message_id})
        atomic_json(root / "finish.json", {"result": snapshot["result"], "ended": snapshot["ended"]})
        delivered = publish(root, telegram, context, snapshot)
    else:
        # E.g. cancellation before checkout/start, so no existing message is known.
        telegram.call("sendMessage", {**render(context, snapshot), "chat_id": telegram.chat})
        delivered = True
    print("Telegram: завершение workflow подтверждено." if delivered else "::warning::Telegram не подтвердил завершение workflow.")


def simulate(root, outcome, seconds):
    if not read_json(root / "context.json").get("test"):
        raise ValueError("Simulation is only allowed in the explicit test workflow")
    metrics = Path(os.environ["RUNNER_TEMP"]) / "myakogram-build-metrics"
    for phase, samples in (("public", [0, 25, 55, 100]), ("private", [0, 1, 4])):
        path = metrics / phase
        path.mkdir(parents=True, exist_ok=True)
        total = samples[-1]
        with (path / "progress.log").open("w", encoding="utf-8") as log:
            for done in samples:
                log.write(f"[{done} / {total}] ТЕСТ: симулированные операции\n"); log.flush()
                time.sleep(seconds / 7)
        code = 1 if outcome == "failure" and phase == "private" else 0
        (path / "events.jsonl").write_text(json.dumps({"finished": {"exitCode": {"code": code}}}) + "\n")


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("start", "watch", "finish", "finalize", "simulate"))
    default_dir = str(Path(os.environ.get("RUNNER_TEMP", ".")) / ("myakogram-telegram-" + os.environ.get("GITHUB_RUN_ID", "local") + "-" + os.environ.get("GITHUB_RUN_ATTEMPT", "1")))
    parser.add_argument("--state-dir", default=os.environ.get("MYAKOGRAM_NOTIFY_DIR", default_dir))
    parser.add_argument("--test", action="store_true")
    parser.add_argument("--result", default="success")
    parser.add_argument("--test-outcome", choices=("success", "failure", "cancelled"))
    parser.add_argument("--seconds", type=int, default=70)
    args = parser.parse_args(argv)
    try:
        root = Path(args.state_dir)
        if args.command == "start": start(root, args.test)
        elif args.command == "watch": watch(root)
        elif args.command == "finish": finish(root, args.result, args.test_outcome)
        elif args.command == "finalize": finalize(root)
        elif args.command == "simulate": simulate(root, args.test_outcome or "success", max(7, min(180, args.seconds)))
    except Exception:
        # Intentionally do not print exception/traceback: API URLs contain tokens.
        print("::warning::Уведомление Telegram недоступно; компиляция не останавливается.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
