"""Fixture-HOME end-to-end tests for detect, plan, install, performance, rollback."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from pathlib import Path

from tests.common import (
    RICE_VERSION,
    fixture_env,
    install_options,
    last_result,
    parse_ndjson,
    run_engine,
    write_fixture,
)


class TestInstallE2E(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory(prefix="rice-install-")
        self.home = Path(self._td.name)
        self.orig = write_fixture(self.home)
        self.env = fixture_env(self.home)

    def tearDown(self):
        self._td.cleanup()

    def _write_options(self, options: dict | None = None) -> Path:
        p = self.home / "options.json"
        p.write_text(json.dumps(options or install_options()), encoding="utf-8")
        return p

    def test_detect_plan_install_rollback(self):
        home = self.home
        # ---- detect -------------------------------------------------------
        proc = run_engine(self.env, ["detect"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        det = json.loads(proc.stdout)
        self.assertEqual(det["home"], str(home))
        self.assertFalse(det["installed"])
        self.assertTrue(det["existing"]["openagentisland"]["symlink"])
        self.assertTrue(det["existing"]["driftwmConfig"]["exists"])
        self.assertEqual(det["settings"]["frostedGlass"], True)
        self.assertIn("groups", det["deps"])

        # ---- plan ---------------------------------------------------------
        opts_path = self._write_options()
        proc = run_engine(self.env, ["plan", "--options-file", str(opts_path)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        plan = json.loads(proc.stdout)
        steps = [a["step"] for a in plan["actions"]]
        for step in ("openagentisland", "riceAssets", "driftwmWs", "agentBridge",
                     "driftwmConfig", "performance", "runtime", "activate"):
            self.assertIn(step, steps)
        conflict_keys = {(c["type"], c.get("key") or c.get("app_id"))
                         for c in plan["conflicts"]}
        self.assertIn(("keybinding", "mod+x"), conflict_keys)
        self.assertIn(("window_rule", "kitty"), conflict_keys)
        self.assertIn("mod+space", plan["configDiff"])
        self.assertEqual(plan["performance"]["frostedGlass"], True)

        # ---- install ------------------------------------------------------
        proc = run_engine(self.env, ["install", "--options-file", str(opts_path)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        events = parse_ndjson(proc.stdout)
        res = last_result(events)
        self.assertTrue(res.get("ok"), res)
        self.assertFalse(res.get("update"))
        for step in ("openagentisland", "riceAssets", "driftwmWs", "agentBridge",
                     "driftwmConfig", "performance", "runtime"):
            self.assertIn(step, res["steps"])
        manifest = json.loads((home / ".local/state/driftwm-rice/manifest.json").read_text())
        self.assertEqual(manifest["riceVersion"], RICE_VERSION)
        self.assertTrue(manifest["completed"])
        self.assertEqual(manifest["backupId"], res["backupId"])
        applied = manifest.get("migrationsApplied", [])
        self.assertIn("0001_baseline.py", applied)
        self.assertIn("defaults", manifest)
        self.assertIn("effects", manifest["defaults"])

        # openagentisland directory replaced (was a symlink to external checkout)
        oai = home / ".config/quickshell/openagentisland"
        self.assertTrue(oai.is_dir() and not oai.is_symlink())
        self.assertTrue((oai / "shell.qml").is_file())
        orig_link = Path(self.orig["oai_link"])
        self.assertFalse(orig_link.is_symlink())

        # illogical config merged; calendars and workspace runtime data preserved
        ill = json.loads((home / ".config/illogical-impulse/config.json").read_text())
        self.assertEqual(ill["customKey"], "keep-me")
        self.assertEqual(ill["panelFamily"], "vessel")
        self.assertEqual((home / ".config/illogical-impulse/calendars.json").read_text(),
                         self.orig["calendars"])
        self.assertEqual((home / ".config/driftwm-ws/workspaces.json").read_text(),
                         self.orig["workspaces"])
        self.assertEqual((home / ".config/driftwm-ws/pallet-commands.json").read_text(),
                         self.orig["pallet"])
        self.assertEqual((home / ".config/driftwm-ws/settings.json").read_text(),
                         self.orig["ws_settings"])
        self.assertTrue((home / ".config/driftwm-ws/generated/bg-boxes.glsl").is_file())
        self.assertTrue(os.access(home / ".local/bin/driftwm-ws", os.X_OK))

        # driftwm config: user content kept, conflicts skipped, rice defaults added
        cfg_text = (home / ".config/driftwm/config.toml").read_text()
        self.assertIn("# user comment kept across merges", cfg_text)
        self.assertIn('"mod+x" = "spawn my-custom-launcher"', cfg_text)
        self.assertIn('"mod+space" = "spawn qs -c driftwm-ws ipc call pallet openFiles"',
                      cfg_text)
        self.assertIn('"~/.local/bin/custom-daemon &"', cfg_text)
        self.assertIn('app_id = "kitty"\nblur = false', cfg_text)
        self.assertIn('app_id = "foot"\nblur = true', cfg_text)
        self.assertIn('[[outputs]]\nname = "DP-1"\nscale = 1.0', cfg_text)
        import sys
        sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "installer"))
        from core import toml_merge
        doc = toml_merge.validate_toml(cfg_text)
        self.assertEqual(doc["effects"]["blur_radius"], 4)
        self.assertEqual(doc["effects"]["blur_strength"], 0.9)
        self.assertEqual(doc["effects"]["animate_blur_fps"], 10)
        self.assertEqual(doc["background"]["type"], "shader")
        self.assertEqual(doc["background"]["animate_fps"], 30)
        self.assertEqual(doc["background"]["path"],
                         str(home / ".config/driftwm-ws/generated/bg-boxes.glsl"))
        conflict_keys = {(c["type"], c.get("key") or c.get("app_id"))
                         for c in res["conflicts"]}
        self.assertIn(("keybinding", "mod+x"), conflict_keys)
        self.assertIn(("window_rule", "kitty"), conflict_keys)

        # settings default frosted
        settings = json.loads((home / ".config/driftwm-rice/settings.json").read_text())
        self.assertEqual(settings["version"], 1)
        self.assertTrue(settings["frostedGlass"])
        self.assertEqual(settings["shaderAnimateFps"], 30)
        self.assertEqual(settings["blurFps"], 10)

        # assets + runtime + launcher
        self.assertTrue((home / ".local/share/icons/YAMIS").is_dir())
        self.assertTrue((home / ".local/share/fonts/driftwm-rice").is_dir())
        self.assertTrue((home / ".local/share/driftwm-rice/shaders/blobs.glsl").is_file())
        for script in ("qs-keep", "driftwm-colorpick"):
            self.assertTrue(os.access(home / ".local/bin" / script, os.X_OK))
        release = home / ".local/share/driftwm-rice/releases" / RICE_VERSION
        self.assertTrue((release / "installer/engine.py").is_file())
        current = home / ".local/share/driftwm-rice/current"
        self.assertTrue(current.is_symlink())
        self.assertEqual(current.resolve(), release.resolve())
        self.assertTrue((home / ".local/bin/driftwm-rice").is_file())
        self.assertTrue((home / ".config/kdeglobals").exists())

        # bridge: plugin replaced with backup kept, claude hooks merged preserving user keys
        plugin = home / ".config/opencode/plugin/oai-island.js"
        self.assertNotEqual(plugin.read_text(), self.orig["opencode_plugin"])
        claude = json.loads((home / ".claude/settings.json").read_text())
        self.assertTrue(claude.get("user"))
        self.assertTrue(claude.get("hooks"))
        self.assertTrue((home / ".local/share/driftwm-rice/bridge/oai_hook.py").is_file())

        # ---- status -------------------------------------------------------
        proc = run_engine(self.env, ["status"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        status = json.loads(proc.stdout)
        self.assertTrue(status["installed"])
        self.assertEqual(status["installedVersion"], RICE_VERSION)
        self.assertTrue(status["detect"]["installed"])

        # ---- rollback -----------------------------------------------------
        proc = run_engine(self.env, ["rollback"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rb = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(rb.get("ok"), rb)
        self.assertEqual(rb["rolledBackVersion"], RICE_VERSION)
        self.assertFalse((home / ".local/state/driftwm-rice/manifest.json").exists())
        # original openagentisland symlink restored
        self.assertTrue(orig_link.is_symlink())
        self.assertEqual(os.readlink(orig_link), str(self.orig["orig_oai"]))
        self.assertEqual((home / ".config/driftwm/config.toml").read_text(),
                         self.orig["driftwm_toml"])
        self.assertEqual(list((home / ".config/driftwm").glob("config.toml.bak-*")), [])
        self.assertEqual((home / ".config/illogical-impulse/config.json").read_text(),
                         self.orig["illogical_config"])
        self.assertEqual((home / ".config/illogical-impulse/calendars.json").read_text(),
                         self.orig["calendars"])
        self.assertEqual((home / ".config/driftwm-ws/workspaces.json").read_text(),
                         self.orig["workspaces"])
        self.assertEqual((home / ".config/opencode/plugin/oai-island.js").read_text(),
                         self.orig["opencode_plugin"])
        self.assertEqual(list((home / ".config/opencode/plugin").glob("oai-island.js.bak-*")), [])
        self.assertEqual((home / ".claude/settings.json").read_text(),
                         self.orig["claude_settings"])
        self.assertFalse((home / ".local/share/icons/YAMIS").exists())
        self.assertFalse((home / ".local/share/fonts/driftwm-rice").exists())
        self.assertFalse((home / ".local/bin/driftwm-rice").exists())
        self.assertFalse((home / ".local/bin/driftwm-ws").exists())
        self.assertFalse((home / ".config/kdeglobals").exists())
        self.assertFalse((home / ".local/share/driftwm-rice").exists())

    def test_apply_performance_custom_via_engine(self):
        settings_arg = json.dumps({"performance": {
            "preset": "custom", "frostedGlass": False, "shaderAnimateFps": 0,
            "blurRadius": 6, "blurStrength": 0.5, "blurFps": 0,
            "agentAnimations": "normal",
        }})
        # mode/preset values preserved
        proc = run_engine(self.env, ["apply-performance", "--settings", settings_arg])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        res = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(res.get("ok"), res)
        self.assertEqual(res["preset"], "custom")
        self.assertFalse(res["settings"]["frostedGlass"])
        self.assertEqual(res["settings"]["shaderAnimateFps"], 0)
        self.assertEqual(res["settings"]["blurRadius"], 6)
        self.assertEqual(res["settings"]["blurFps"], 0)
        self.assertEqual(res["settings"]["agentAnimations"], "normal")
        saved = json.loads((self.home / ".config/driftwm-rice/settings.json").read_text())
        self.assertEqual(saved["blurRadius"], 6)
        import sys
        sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "installer"))
        from core import toml_merge
        doc = toml_merge.validate_toml((self.home / ".config/driftwm/config.toml").read_text())
        self.assertEqual(doc["effects"]["blur_radius"], 6)
        self.assertEqual(doc["effects"]["blur_strength"], 0.5)
        self.assertEqual(doc["effects"]["animate_blur_fps"], 0)
        self.assertEqual(doc["background"]["animate_fps"], 0)
        # user output and binding untouched
        self.assertEqual(doc["keybindings"]["mod+x"], "spawn my-custom-launcher")
        self.assertEqual(doc["outputs"], [{"name": "DP-1", "scale": 1.0}])
        self.assertIn("# user comment kept across merges",
                      (self.home / ".config/driftwm/config.toml").read_text())

        # missing config still writes settings only
        (self.home / ".config/driftwm/config.toml").unlink()
        proc = run_engine(self.env, ["apply-performance", "--settings",
                                     json.dumps({"performance": {"preset": "frosted"}})])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        res = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(res["ok"])
        self.assertTrue(res["settings"]["frostedGlass"])
        self.assertFalse((self.home / ".config/driftwm/config.toml").exists())


if __name__ == "__main__":
    unittest.main()
