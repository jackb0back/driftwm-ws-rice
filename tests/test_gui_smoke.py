"""GUI smoke tests: load installer/shell.qml under Quickshell headlessly.

Skipped automatically when `qs` (Quickshell) is unavailable or when no
Quickshell-compatible QPA platform can run (no Wayland/X11 session).
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from tests.common import (
    REPO,
    fixture_env,
    install_options,
    last_result,
    parse_ndjson,
    run_engine,
    write_fixture,
)

QS = shutil.which("qs")
GUI_TIMEOUT = float(os.environ.get("DRIFTWM_RICE_GUI_TEST_TIMEOUT", "25"))


@unittest.skipIf(QS is None, "qs (Quickshell) not available")
class TestGuiSmoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.can_render = _probe_qs_render(cls)

    def setUp(self):
        self._td = tempfile.TemporaryDirectory(prefix="rice-gui-")
        self.home = Path(self._td.name)
        write_fixture(self.home)
        self.env = fixture_env(self.home)

    def tearDown(self):
        self._td.cleanup()

    def _launch_gui(self, settle: float = 8.0) -> tuple[int, str]:
        """Run the GUI for `settle` seconds, then stop it and return (rc, output).

        A loaded GUI runs forever; rc is only meaningful for immediate QML
        load failures (qs exits non-zero on its own within a second or two).
        """
        env = dict(self.env)
        env["DRIFTWM_RICE_APP_ROOT"] = str(REPO)
        env["DRIFTWM_RICE_FORCE_WIZARD"] = "1"
        env["QS_NO_RELOAD_POPUP"] = "1"
        # QT_QPA_PLATFORM=offscreen can hang for Wayland layershell shells;
        # running against the live session is the supported smoke path.
        env.pop("QT_QPA_PLATFORM", None)
        cmd = [QS, "-p", str(REPO / "installer" / "shell.qml")]
        proc = subprocess.Popen(cmd, cwd=str(REPO), env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True)
        import threading
        out_lines: list[str] = []
        reader = threading.Thread(
            target=lambda: out_lines.extend(proc.stdout.readlines()), daemon=True)
        reader.start()
        exited_early: int | None = None
        try:
            exited_early = proc.wait(timeout=settle)
        except subprocess.TimeoutExpired:
            pass
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)
        reader.join(timeout=3)
        try:
            proc.stdout.close()
        except OSError:
            pass
        return (exited_early if exited_early is not None else 0,
                "".join(out_lines))

    def test_gui_loads_fresh_wizard(self):
        if not self.can_render:
            self.skipTest("qs cannot open a QPA surface in this environment")
        rc, output = self._launch_gui()
        self.assertEqual(rc, 0, f"qs exited early with {rc}:\n{output[-4000:]}")
        self.assertNotIn("TypeError: Cannot read", output)
        self.assertNotIn("ReferenceError:", output)
        self.assertNotIn("SyntaxError:", output)
        self.assertNotIn("shell.qml: ", output)  # QML load error prefix
        for page in ("WelcomePage", "ComponentsPage", "PerformancePage", "ReviewPage"):
            self.assertNotIn(f"{page}.qml:", output)

    def test_gui_loads_dashboard_after_install(self):
        if not self.can_render:
            self.skipTest("qs cannot open a QPA surface in this environment")
        opts_path = self.home / "opts.json"
        opts_path.write_text(json.dumps(install_options(bridge=False)), encoding="utf-8")
        proc = run_engine(self.env, ["install", "--options-file", str(opts_path)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(last_result(parse_ndjson(proc.stdout)).get("ok"))
        rc, output = self._launch_gui()
        self.assertEqual(rc, 0, f"qs exited early with {rc}:\n{output[-4000:]}")
        self.assertNotIn("ReferenceError:", output)
        self.assertNotIn("TypeError:", output)
        for page in ("WelcomePage", "WhatsNewPage", "UpdateApplyPage", "UpdateDonePage"):
            self.assertNotIn(f"{page}.qml:", output)


def _probe_qs_render(testcase) -> bool:
    """True when qs can create a window in the current environment."""
    have_display = bool(os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY"))
    return have_display


if __name__ == "__main__":
    unittest.main()
