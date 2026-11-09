"""Tests for guard-control.py: modern and legacy login service control.

The guard is registered through the app binary (SMAppService). Older installs
with a ~/Library/LaunchAgents plist remain supported as a fallback and are
migrated automatically. "Start at login" means the service is registered,
not merely that a plist file exists.
"""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parent.parent
MODULE_PATH = REPO / "guard-control.py"
LABEL = "com.github.siri-attention-guard"
REPO_BINARY = REPO / "Siri Attention Guard.app" / "Contents" / "MacOS" / "SiriAttentionGuard"


def load_guard_control():
    spec = importlib.util.spec_from_file_location("guard_control", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


gc = load_guard_control()


class TestConstants(unittest.TestCase):
    def test_label_constant(self):
        self.assertEqual(gc.LABEL, LABEL)


class TestPaths(unittest.TestCase):
    def test_log_path_is_stable_and_writable_regardless_of_app_location(self):
        self.assertEqual(
            gc.log_path(),
            Path.home() / "Library" / "Logs" / "siri-attention-guard.log",
        )

    def test_log_path_parent_exists_or_can_be_created(self):
        gc.log_path().parent.mkdir(parents=True, exist_ok=True)
        self.assertTrue(gc.log_path().parent.is_dir())

    def test_lock_file_path_format(self):
        uid = os.getuid()
        self.assertEqual(gc.lock_path().name, f"attention-siri-guard-{uid}.lock")

    def test_agent_path_is_in_launch_agents_directory(self):
        self.assertEqual(
            gc.agent_path(),
            Path.home() / "Library" / "LaunchAgents" / f"{LABEL}.plist",
        )


class TestModernServiceStatus(unittest.TestCase):
    """The modern SMAppService status comes from the binary itself."""

    def test_agent_status_parses_prefixed_output(self):
        result = mock.Mock(returncode=0, stdout="agent=enabled\n")
        with mock.patch.object(gc, "run_binary", return_value=result):
            self.assertEqual(gc.agent_status(Path("/bin/true")), "enabled")

    def test_agent_status_is_none_when_mode_is_unsupported(self):
        result = mock.Mock(returncode=1, stdout="")
        with mock.patch.object(gc, "run_binary", return_value=result):
            self.assertIsNone(gc.agent_status(Path("/bin/true")))

    def test_menu_bar_status_parses_prefixed_output(self):
        result = mock.Mock(returncode=0, stdout="login-item=requires approval\n")
        with mock.patch.object(gc, "run_binary", return_value=result):
            self.assertEqual(gc.menu_bar_status(Path("/bin/true")), "requires approval")

    def test_run_binary_returns_none_when_binary_is_missing(self):
        with mock.patch.object(gc.subprocess, "run", side_effect=OSError):
            self.assertIsNone(gc.run_binary(Path("/nonexistent/binary"), "--agent-status"))


class TestLegacyServiceStatus(unittest.TestCase):
    """The legacy fallback still requires a loaded LaunchAgent."""

    def test_legacy_loaded_true_when_plist_exists_and_launchctl_print_succeeds(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake_agent = Path(tmp) / f"{LABEL}.plist"
            fake_agent.touch()
            fake = mock.Mock(return_value=mock.Mock(returncode=0))
            with mock.patch.object(gc, "agent_path", return_value=fake_agent), \
                 mock.patch.object(gc.subprocess, "run", fake):
                self.assertTrue(gc.legacy_loaded())
            self.assertEqual(
                fake.call_args[0][0][:3],
                ["launchctl", "print", f"gui/{os.getuid()}/{LABEL}"],
            )

    def test_legacy_loaded_false_when_launchctl_print_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake_agent = Path(tmp) / f"{LABEL}.plist"
            fake_agent.touch()
            fake = mock.Mock(return_value=mock.Mock(returncode=1))
            with mock.patch.object(gc, "agent_path", return_value=fake_agent), \
                 mock.patch.object(gc.subprocess, "run", fake):
                self.assertFalse(gc.legacy_loaded())

    def test_legacy_loaded_false_without_plist(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake_agent = Path(tmp) / f"{LABEL}.plist"
            with mock.patch.object(gc, "agent_path", return_value=fake_agent), \
                 mock.patch.object(gc.subprocess, "run") as fake:
                self.assertFalse(gc.legacy_loaded())
            fake.assert_not_called()

    def test_login_status_prefers_modern_agent_status(self):
        with mock.patch.object(gc, "agent_status", return_value="enabled"), \
             mock.patch.object(gc, "legacy_loaded", return_value=False):
            self.assertEqual(gc.login_status(Path("/bin/true")), "enabled")

    def test_login_status_falls_back_to_legacy(self):
        with mock.patch.object(gc, "agent_status", return_value=None), \
             mock.patch.object(gc, "legacy_loaded", return_value=True):
            self.assertEqual(gc.login_status(Path("/bin/true")), "enabled")


class TestStatus(unittest.TestCase):
    def test_status_lines_reflect_actual_running_state(self):
        self.assertEqual(
            gc.status_lines(pid=123, login="enabled"),
            ["Guard: running (PID 123)", "Start at login: enabled"],
        )
        self.assertEqual(
            gc.status_lines(pid=None, login="not registered"),
            ["Guard: stopped", "Start at login: not registered"],
        )

    def test_do_status_reports_registration_not_file_existence(self):
        # The plist file may exist while the service was never registered;
        # status must follow the service state.
        with tempfile.TemporaryDirectory() as tmp:
            fake_agent = Path(tmp) / f"{LABEL}.plist"
            fake_agent.touch()
            with mock.patch.object(gc, "agent_path", return_value=fake_agent), \
                 mock.patch.object(gc, "login_status", return_value="not registered"), \
                 mock.patch.object(gc, "running_pid", return_value=None), \
                 mock.patch.object(gc.subprocess, "call", return_value=0) as call:
                buffer = io.StringIO()
                with contextlib.redirect_stdout(buffer):
                    rc = gc.do_status(Path("/bin/true"))
        self.assertEqual(rc, 0)
        self.assertIn("Start at login: not registered", buffer.getvalue())
        call.assert_called_once_with([str(Path("/bin/true")), "--status"])


class TestAgentPlist(unittest.TestCase):
    def test_agent_plist_is_none_when_binary_fails(self):
        fake = mock.Mock(return_value=mock.Mock(returncode=1, stdout=""))
        with mock.patch.object(gc, "run_binary", fake):
            self.assertIsNone(gc.agent_plist(Path("/nonexistent/binary")))

    @unittest.skipUnless(REPO_BINARY.exists(), "built guard binary not present")
    def test_legacy_agent_plist_matches_single_source_of_truth(self):
        raw = gc.agent_plist(REPO_BINARY)
        self.assertIsNotNone(raw)
        plist = plistlib.loads(raw)
        self.assertEqual(plist["Label"], LABEL)
        self.assertEqual(plist["ProgramArguments"], [str(REPO_BINARY), "--run", "--quiet"])
        # The guard writes its own log, so no per-user path is baked in.
        self.assertNotIn("StandardOutPath", plist)
        self.assertNotIn("StandardErrorPath", plist)
        self.assertTrue(plist["RunAtLoad"])
        self.assertTrue(plist["KeepAlive"])
        self.assertEqual(plist["ThrottleInterval"], 10)
        self.assertEqual(plist["ProcessType"], "Interactive")

    @unittest.skipUnless(REPO_BINARY.exists(), "built guard binary not present")
    def test_bundle_agent_plist_uses_bundle_program(self):
        result = gc.run_binary(REPO_BINARY, "--print-bundle-agent-plist")
        self.assertIsNotNone(result)
        self.assertEqual(result.returncode, 0, result.stderr)
        plist = plistlib.loads(result.stdout.encode())
        self.assertEqual(plist["Label"], LABEL)
        self.assertEqual(plist["BundleProgram"], "Contents/MacOS/SiriAttentionGuard")
        self.assertNotIn("ProgramArguments", plist)
        self.assertEqual(plist["EnvironmentVariables"], {"SIRI_GUARD_AGENT": "1"})
        self.assertNotIn("StandardOutPath", plist)
        self.assertNotIn("StandardErrorPath", plist)
        self.assertTrue(plist["RunAtLoad"])
        self.assertTrue(plist["KeepAlive"])


class TestModernServiceControl(unittest.TestCase):
    def test_start_registers_the_modern_agent(self):
        statuses = iter(["not registered", "enabled"])
        with mock.patch.object(gc, "agent_status", side_effect=lambda _: next(statuses)), \
             mock.patch.object(gc, "running_pid", return_value=None), \
             mock.patch.object(gc, "remove_legacy_agent") as remove, \
             mock.patch.object(gc, "run_binary",
                               return_value=mock.Mock(returncode=0, stdout="", stderr="")) as run, \
             mock.patch.object(gc, "wait_for_guard", return_value=4242), \
             mock.patch.object(gc, "recent_log", return_value=""):
            rc = gc.do_start(Path("/bin/true"))
        self.assertEqual(rc, 0)
        remove.assert_called_once_with()
        run.assert_called_once_with(Path("/bin/true"), "--agent-register")

    def test_start_reports_registration_failure(self):
        with mock.patch.object(gc, "agent_status", return_value="not registered"), \
             mock.patch.object(gc, "running_pid", return_value=None), \
             mock.patch.object(gc, "remove_legacy_agent"), \
             mock.patch.object(gc, "run_binary",
                               return_value=mock.Mock(returncode=1, stdout="", stderr="boom")):
            with contextlib.redirect_stderr(io.StringIO()) as err:
                rc = gc.do_start(Path("/bin/true"))
        self.assertEqual(rc, 1)
        self.assertIn("boom", err.getvalue())

    def test_stop_unregisters_the_modern_agent(self):
        with mock.patch.object(gc, "agent_status", return_value="enabled"), \
             mock.patch.object(gc, "run_binary",
                               return_value=mock.Mock(returncode=0, stdout="", stderr="")) as run, \
             mock.patch.object(gc, "remove_legacy_agent") as remove, \
             mock.patch.object(gc, "stop_process", return_value=True):
            rc = gc.do_stop(Path("/bin/true"))
        self.assertEqual(rc, 0)
        run.assert_called_once_with(Path("/bin/true"), "--agent-unregister")
        remove.assert_called_once_with()

    def test_stop_falls_back_to_legacy_launchctl(self):
        with mock.patch.object(gc, "agent_status", return_value=None), \
             mock.patch.object(gc, "legacy_loaded", return_value=True), \
             mock.patch.object(gc, "agent_path") as agent_path, \
             mock.patch.object(gc, "stop_process", return_value=True), \
             mock.patch.object(gc.subprocess, "run",
                               return_value=mock.Mock(returncode=0, stdout="", stderr="")) as run:
            rc = gc.do_stop(Path("/bin/true"))
        self.assertEqual(rc, 0)
        self.assertEqual(run.call_args[0][0][:2], ["launchctl", "bootout"])
        agent_path.return_value.unlink.assert_called_once_with(missing_ok=True)


class TestActionValidation(unittest.TestCase):
    def test_valid_actions(self):
        """Only start, stop, status are valid actions."""
        for action in ["start", "stop", "status"]:
            with mock.patch.object(gc.sys, "argv", ["guard-control.py", action, "/bin/true"]), \
                 mock.patch.object(gc, f"do_{action}", return_value=0) as handler:
                rc = gc.main()
            self.assertEqual(rc, 0)
            handler.assert_called_once_with(Path("/bin/true").resolve())

    def test_invalid_action_exits_64(self):
        with mock.patch.object(gc.sys, "argv", ["guard-control.py", "build", "/bin/true"]):
            self.assertEqual(gc.main(), 64)

    def test_missing_binary_exits_64(self):
        self.assertEqual(gc.main(), 64)


if __name__ == "__main__":
    unittest.main()
