"""install.sh / launcher forwarding tests against a fixture HOME."""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from tests.common import REPO, RICE_VERSION, fixture_env, install_options, write_fixture

INSTALL_SH = REPO / "install.sh"
LAUNCHER = REPO / "launcher" / "driftwm-rice"


class TestEntryScripts(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory(prefix="rice-scripts-")
        self.home = Path(self._td.name)
        write_fixture(self.home)
        self.env = fixture_env(self.home)

    def tearDown(self):
        self._td.cleanup()

    def _run(self, argv: list[str], env: dict | None = None):
        return subprocess.run(argv, cwd=str(REPO), env=env or self.env,
                              capture_output=True, text=True, timeout=120)

    def test_install_sh_check_and_cli(self):
        proc = self._run(["bash", str(INSTALL_SH), "--check"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        det = json.loads(proc.stdout)
        self.assertEqual(det["home"], str(self.home))
        self.assertTrue(det["existing"]["driftwmConfig"]["exists"])
        proc = self._run(["bash", str(INSTALL_SH), "--cli", "status"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(json.loads(proc.stdout)["installed"])
        proc = self._run(["bash", str(INSTALL_SH), "--help"])
        self.assertIn("never installs or upgrades driftwm", proc.stdout)

    def test_launcher_cli_dispatch(self):
        env = dict(self.env)
        env["DRIFTWM_RICE_APP_ROOT"] = str(REPO)
        proc = self._run(["bash", str(LAUNCHER), "help"], env=env)
        self.assertIn("driftwm-rice", proc.stdout)
        proc = self._run(["bash", str(LAUNCHER), "version"], env=env)
        self.assertEqual(proc.stdout.strip(), RICE_VERSION)
        # detect via launcher -> engine forwarding
        proc = self._run(["bash", str(LAUNCHER), "detect"], env=env)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout)["home"], str(self.home))
        # unknown command forwarded to engine -> stderr + rc 2
        proc = self._run(["bash", str(LAUNCHER), "no-such-command"], env=env)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("unknown command", proc.stderr)

    def test_launcher_uses_installed_runtime_after_install(self):
        opts_path = self.home / "opts.json"
        opts_path.write_text(json.dumps(install_options(bridge=False)), encoding="utf-8")
        proc = self._run(["bash", str(INSTALL_SH), "--cli", "install",
                          "--options-file", str(opts_path)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        env = dict(self.env)
        env.pop("DRIFTWM_RICE_APP_ROOT", None)
        launcher_installed = self.home / ".local/bin/driftwm-rice"
        self.assertTrue(launcher_installed.is_file())
        proc = self._run(["bash", str(launcher_installed), "version"], env=env)
        self.assertEqual(proc.stdout.strip(), RICE_VERSION)
        proc = self._run(["bash", str(launcher_installed), "status"], env=env)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        status = json.loads(proc.stdout)
        self.assertTrue(status["installed"])
        self.assertEqual(status["installedVersion"], RICE_VERSION)
        self.assertEqual(status["runtimePath"],
                         str(self.home / ".local/share/driftwm-rice/releases" / RICE_VERSION))


if __name__ == "__main__":
    unittest.main()
