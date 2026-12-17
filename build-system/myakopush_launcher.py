"""One-click Windows launcher; never reads Telegram credentials or starts a duplicate."""
import argparse
from contextlib import contextmanager
import ctypes
from ctypes import wintypes
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request


@contextmanager
def startup_lock(root):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateMutexW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.LPCWSTR]
    kernel.CreateMutexW.restype = wintypes.HANDLE
    kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    kernel.WaitForSingleObject.restype = wintypes.DWORD
    kernel.ReleaseMutex.argtypes = [wintypes.HANDLE]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    digest = hashlib.sha256(str(root).casefold().encode("utf-8")).hexdigest()[:16]
    handle = kernel.CreateMutexW(None, False, "Local\\MyakoPushStartup-" + digest)
    if not handle:
        raise OSError("Mutex unavailable")
    owned = False
    try:
        result = kernel.WaitForSingleObject(handle, 0)
        if result not in (0, 0x80, 0x102):
            raise OSError("Mutex wait failed")
        owned = result in (0, 0x80)
        yield owned
    finally:
        if owned:
            kernel.ReleaseMutex(handle)
        kernel.CloseHandle(handle)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def health():
    try:
        with socket.create_connection(("127.0.0.1", 8790), timeout=0.5):
            pass
    except OSError:
        return "offline"
    # No system proxy, credentials, subscription or test notification is used.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    request = urllib.request.Request("http://127.0.0.1:8790/rpc", data=b"{}", headers={"Content-Type": "application/json"})
    try:
        with opener.open(request, timeout=1) as response:
            response.read(2048)
    except urllib.error.HTTPError as error:
        with error:
            if error.code == 401:
                try:
                    if json.loads(error.read(2048)) == {"error": "UNAUTHORIZED"}:
                        return "gateway"
                except (ValueError, OSError):
                    pass
    except OSError:
        pass
    return "occupied"


def gateway_pids(root):
    powershell = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    script = r"""$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$root = $env:MYAKOPUSH_LAUNCH_ROOT.TrimEnd('\') + '\'
$ids = @(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" | Where-Object {
    $_.CommandLine -and $_.CommandLine -match '(?:^|\s)-m\s+"?gateway\.run"?(?:\s|$)' -and
    $_.CommandLine.Replace('/','\').IndexOf($root, [StringComparison]::OrdinalIgnoreCase) -ge 0
} | ForEach-Object { [int]$_.ProcessId })
ConvertTo-Json -Compress -InputObject $ids
"""
    result = subprocess.run([str(powershell), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, text=True, encoding="utf-8", timeout=10, creationflags=subprocess.CREATE_NO_WINDOW, env={**os.environ, "MYAKOPUSH_LAUNCH_ROOT": str(root)})
    if result.returncode:
        raise OSError("Process inspection unavailable")
    value = json.loads(result.stdout.strip() or "[]")
    if not isinstance(value, list) or not all(type(pid) is int and pid > 0 for pid in value):
        raise ValueError("Invalid process inspection result")
    return value


def spawn(root):
    folder = root / ".local/gateway"
    folder.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    output = folder / ("service-" + stamp + ".log")
    error = folder / ("service-" + stamp + "-error.log")
    with output.open("ab") as stdout, error.open("ab") as stderr:
        process = subprocess.Popen([str(root / ".venv/Scripts/python.exe"), "-m", "gateway.run"], cwd=root, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr, close_fds=True, creationflags=subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP)
    return process, output, error


def run(root, wait_seconds=20):
    root = root.resolve()
    with startup_lock(root) as owned:
        if not owned:
            print("Ошибка: MyakoPush уже включён или запускается. Вторая копия не запущена.")
            return 2
        state = health()
        if state == "gateway":
            print("Ошибка: сервер MyakoPush уже включён. Вторая копия не запущена.")
            return 2
        if gateway_pids(root):
            print("Ошибка: процесс MyakoPush уже запущен, но пока не подтвердил готовность. Вторая копия не запущена.")
            return 2
        if state == "occupied":
            print("Ошибка: порт сервера занят другой программой. MyakoPush не запущен.")
            return 3
        if not all((root / name).is_file() for name in (".venv/Scripts/python.exe", "gateway/run.py", ".dev.vars")):
            print("Ошибка: не найдены файлы или настройки MyakoPush. Проверьте папку сервера.")
            return 1
        process, output, error = spawn(root)
        print("Запускаем MyakoPush…")
        print("Журнал:", output)
        print("Журнал ошибок:", error)
        deadline = time.monotonic() + wait_seconds
        while time.monotonic() < deadline:
            if process.poll() is not None:
                print("Ошибка: процесс MyakoPush завершился при запуске. Подробности в журнале.")
                return 1
            if health() == "gateway":
                print("Сервер MyakoPush запущен в фоне. Это окно можно закрыть.")
                return 0
            time.sleep(0.25)
        print("Процесс MyakoPush запущен, но готовность пока не подтверждена. Проверьте журнал; вторую копию запускать не нужно.")
        return 4


def main(argv=None):
    parser = argparse.ArgumentParser(description="Запуск локального сервера MyakoPush")
    parser.add_argument("--root", required=True, type=Path)
    args = parser.parse_args(argv)
    if sys.platform != "win32":
        print("Этот файл запуска предназначен для Windows.")
        return 1
    try:
        return run(args.root)
    except (OSError, ValueError, subprocess.SubprocessError):
        # Never echo an exception that could contain a process command or secret.
        print("Ошибка запуска MyakoPush. Не удалось проверить процесс или открыть файлы. Проверьте журнал и состояние сервера перед повторной попыткой.")
        return 1


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    raise SystemExit(main())
