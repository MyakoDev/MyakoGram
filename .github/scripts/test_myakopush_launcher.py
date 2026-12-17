"""Launcher regression tests. No real service or Telegram connection is started."""
from contextlib import contextmanager, redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import threading
import unittest
from unittest.mock import Mock, patch


SOURCE = Path(__file__).resolve().parents[2] / "build-system/myakopush_launcher.py"
SPEC = importlib.util.spec_from_file_location("myakopush_launcher", SOURCE)
launcher = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(launcher)


@contextmanager
def acquired(_):
    yield True


@contextmanager
def busy(_):
    yield False


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.temporary = TemporaryDirectory(prefix="myakopush-launch-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        for name in (".venv/Scripts/python.exe", "gateway/run.py", ".dev.vars"):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        self.output = io.StringIO()
        self.enterContext(redirect_stdout(self.output))
        self.enterContext(patch.object(launcher, "startup_lock", acquired))
        self.health = self.enterContext(patch.object(launcher, "health", return_value="offline"))
        self.pids = self.enterContext(patch.object(launcher, "gateway_pids", return_value=[]))
        self.spawn = self.enterContext(patch.object(launcher, "spawn"))
        self.child = Mock()
        self.child.poll.return_value = None
        self.spawn.return_value = (self.child, self.root / "out.log", self.root / "error.log")

    def test_running_server_is_not_duplicated(self):
        self.health.return_value = "gateway"
        self.assertEqual(launcher.run(self.root), 2)
        self.assertIn("сервер MyakoPush уже включён", self.output.getvalue())
        self.spawn.assert_not_called()
        self.pids.assert_not_called()

    def test_concurrent_click_does_not_start_second_service(self):
        with patch.object(launcher, "startup_lock", busy):
            self.assertEqual(launcher.run(self.root), 2)
        self.health.assert_not_called()
        self.spawn.assert_not_called()

    def test_existing_process_without_ready_port_is_not_duplicated(self):
        self.pids.return_value = [123]
        self.assertEqual(launcher.run(self.root), 2)
        self.spawn.assert_not_called()

    def test_unrelated_listener_is_not_replaced(self):
        self.health.return_value = "occupied"
        self.assertEqual(launcher.run(self.root), 3)
        self.spawn.assert_not_called()

    def test_missing_configuration_does_not_spawn(self):
        (self.root / ".dev.vars").unlink()
        self.assertEqual(launcher.run(self.root), 1)
        self.spawn.assert_not_called()

    def test_success_requires_live_health_response(self):
        self.health.side_effect = ["offline", "gateway"]
        self.assertEqual(launcher.run(self.root), 0)
        self.assertIn("запущен в фоне", self.output.getvalue())
        self.spawn.assert_called_once_with(self.root.resolve())

    def test_child_failure_is_reported(self):
        self.child.poll.return_value = 1
        self.assertEqual(launcher.run(self.root), 1)
        self.assertIn("завершился при запуске", self.output.getvalue())

    def test_timeout_does_not_claim_ready_or_kill_child(self):
        self.assertEqual(launcher.run(self.root, wait_seconds=0), 4)
        self.assertIn("готовность пока не подтверждена", self.output.getvalue())
        self.child.kill.assert_not_called()
        self.child.terminate.assert_not_called()

    def test_process_inspection_failure_is_safe(self):
        self.pids.side_effect = OSError("private command must not be printed")
        with patch.object(launcher.sys, "platform", "win32"):
            self.assertEqual(launcher.main(["--root", str(self.root)]), 1)
        self.assertNotIn("private command", self.output.getvalue())
        self.spawn.assert_not_called()


@unittest.skipUnless(os.name == "nt", "Windows mutex")
class WindowsLockTests(unittest.TestCase):
    def test_lock_blocks_other_thread_and_is_released(self):
        with TemporaryDirectory(prefix="myakopush-mutex-test-") as temporary:
            root = Path(temporary).resolve()
            observations = []

            def contender():
                with launcher.startup_lock(root) as owned:
                    observations.append(owned)

            with launcher.startup_lock(root) as owned:
                self.assertTrue(owned)
                thread = threading.Thread(target=contender)
                thread.start()
                thread.join(timeout=5)
                self.assertFalse(thread.is_alive())
                self.assertEqual(observations, [False])
            with launcher.startup_lock(root) as owned:
                self.assertTrue(owned)


if __name__ == "__main__":
    unittest.main()
