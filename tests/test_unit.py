"""Unit tests for engine building blocks (stdlib unittest only)."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "installer"))

from core import backup as backup_mod  # noqa: E402
from core import settings as settings_mod  # noqa: E402
from core import toml_merge  # noqa: E402
from core.paths import Env  # noqa: E402


class TempHome(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory(prefix="rice-unit-")
        self.home = Path(self._td.name)
        self.env = Env(
            home=self.home,
            config_home=self.home / ".config",
            state_home=self.home / ".local" / "state",
            data_home=self.home / ".local" / "share",
            runtime_dir=self.home / "run",
        )

    def tearDown(self):
        self._td.cleanup()


class TestTomlMerge(unittest.TestCase):
    def test_validate_and_set_table_value_preserves_comments(self):
        src = '# top comment\nmod_key = "super"\n\n[effects]\nblur_radius = 3 # keep me\n'
        out = toml_merge.set_table_value(src, "effects", "blur_radius", "4")
        self.assertIn("# top comment", out)
        self.assertIn("blur_radius = 4", out)
        # adding a missing key appends inside the existing table
        out2 = toml_merge.set_table_value(out, "effects", "blur_strength", "0.9")
        doc = toml_merge.validate_toml(out2)
        self.assertEqual(doc["effects"]["blur_radius"], 4)
        self.assertEqual(doc["effects"]["blur_strength"], 0.9)
        # creating a missing table
        out3 = toml_merge.set_table_value('mod_key = "super"\n', "keybindings", "mod+z", '"spawn foo"')
        doc3 = toml_merge.validate_toml(out3)
        self.assertEqual(doc3["keybindings"]["mod+z"], "spawn foo")

    def test_validate_rejects_malformed_toml(self):
        with self.assertRaises(toml_merge.ConfigError):
            toml_merge.validate_toml('mod_key = "super"\n[broken\n')

    def test_merge_config_conflicts_and_preservation(self):
        existing = '''# user comment kept
mod_key = "super"
autostart = [
    "~/.local/bin/custom-daemon &",
    "~/.local/bin/qs-keep openagentisland &",
]

[effects]
blur_radius = 3 # user radius
blur_strength = 0.8
animate_blur_fps = 15

[background]
type = "image"
path = "~/.local/share/wall.png"

[keybindings]
"mod+x" = "spawn my-custom-launcher"
"mod+q" = "spawn my-own-q"

[[window_rules]]
app_id = "kitty"
blur = false

[[outputs]]
name = "DP-1"
scale = 1.0
'''
        fragment = (REPO / "payload" / "rice" / "config.merge.toml").read_text(encoding="utf-8")
        perf = {"blurRadius": 4, "blurStrength": 0.9, "blurFps": 10,
                "shaderAnimateFps": 30, "frostedGlass": True}
        merged = toml_merge.merge_config(
            existing, fragment, home="/home/fixture", perf=perf,
        )
        doc = toml_merge.validate_toml(merged.text)
        # user comment and personal data retained
        self.assertIn("# user comment kept", merged.text)
        self.assertEqual(doc["outputs"], [{"name": "DP-1", "scale": 1.0}])
        self.assertEqual(doc["keybindings"]["mod+x"], "spawn my-custom-launcher")
        self.assertEqual(doc["keybindings"]["mod+q"], "spawn my-own-q")
        # conflicting bindings reported and skipped
        conflicts = {(c["type"], c.get("key") or c.get("app_id")) for c in merged.conflicts}
        self.assertIn(("keybinding", "mod+x"), conflicts)
        self.assertIn(("keybinding", "mod+q"), conflicts)
        self.assertIn(("window_rule", "kitty"), conflicts)
        # non-conflicting shipped bindings/rules added
        self.assertIn("mod+space", doc["keybindings"])
        self.assertEqual(doc["keybindings"]["mod+space"],
                         "spawn qs -c driftwm-ws ipc call pallet openFiles")
        apps = [r["app_id"] for r in doc["window_rules"]]
        self.assertIn("foot", apps)
        self.assertIn("zen", apps)
        # kitty blur=false left alone
        kitty = [r for r in doc["window_rules"] if r["app_id"] == "kitty"]
        self.assertEqual(kitty[0]["blur"], False)
        # autostart deduped and custom entry preserved
        self.assertEqual(doc["autostart"].count("~/.local/bin/custom-daemon &"), 1)
        self.assertEqual(sum("qs-keep openagentisland" in x for x in doc["autostart"]), 1)
        self.assertEqual(sum("qs-keep driftwm-ws" in x for x in doc["autostart"]), 1)
        # first-install merge applies performance/background
        self.assertEqual(doc["effects"], {"blur_radius": 4, "blur_strength": 0.9,
                                          "animate_blur_fps": 10})
        self.assertEqual(doc["background"], {
            "type": "shader",
            "path": "/home/fixture/.config/driftwm-ws/generated/bg-boxes.glsl",
            "animate_fps": 30,
        })
        # overwrite request updates a conflicting key
        merged2 = toml_merge.merge_config(
            existing, fragment, home="/home/fixture", perf=perf,
            overwrite_conflicts=["mod+x"],
        )
        doc2 = toml_merge.validate_toml(merged2.text)
        self.assertEqual(doc2["keybindings"]["mod+x"],
                         "spawn qs -c driftwm-ws ipc call pallet open")
        keys2 = [c["key"] for c in merged2.conflicts if c["type"] == "keybinding"]
        self.assertNotIn("mod+x", keys2)
        self.assertIn("mod+q", keys2)

    def test_merge_config_three_way_advances_old_shipped_and_keeps_user_custom(self):
        old_path = "/home/fixture/.config/driftwm-ws/generated/bg-boxes.glsl"
        existing = f'''[effects]
blur_radius = 4
blur_strength = 0.9
animate_blur_fps = 15

[background]
type = "shader"
path = "{old_path}"
animate_fps = 30

[keybindings]
"mod+x" = "spawn old-shipped"
"mod+s" = "spawn user-custom-s"
'''
        fragment = '''[keybindings]
"mod+x" = "spawn new-shipped"
"mod+s" = "spawn new-shipped-s"
"mod+space" = "spawn new-binding"
'''
        perf = {"blurRadius": 5, "blurStrength": 0.8, "blurFps": 12,
                "shaderAnimateFps": 40}
        merged = toml_merge.merge_config(
            existing, fragment, home="/home/newhome", perf=perf,
            previous_shipped_keys={"mod+x": "spawn old-shipped", "mod+s": "spawn old-s"},
            previous_shipped_effects={"blur_radius": 4, "blur_strength": 0.9,
                                      "animate_blur_fps": 10},
            previous_shipped_background={"type": "shader", "path": old_path,
                                         "animate_fps": 30},
        )
        doc = toml_merge.validate_toml(merged.text)
        # old shipped value advanced, user-modified field kept
        self.assertEqual(doc["keybindings"]["mod+x"], "spawn new-shipped")
        self.assertEqual(doc["keybindings"]["mod+s"], "spawn user-custom-s")
        self.assertEqual(doc["keybindings"]["mod+space"], "spawn new-binding")
        self.assertEqual(doc["effects"]["blur_radius"], 5)
        self.assertEqual(doc["effects"]["blur_strength"], 0.8)
        # user changed blur fps from old shipped 10 -> 15; preserved on update
        self.assertEqual(doc["effects"]["animate_blur_fps"], 15)
        # old shipped background advanced to new home/settings
        self.assertEqual(doc["background"]["path"],
                         "/home/newhome/.config/driftwm-ws/generated/bg-boxes.glsl")
        self.assertEqual(doc["background"]["animate_fps"], 40)
        self.assertTrue(any("kept user value" in n for n in merged.notes))
        self.assertTrue(any("mod+s" == c.get("key") for c in merged.conflicts))

    def test_replace_config_renders_template(self):
        tpl = (REPO / "payload" / "rice" / "config.toml.in").read_text(encoding="utf-8")
        text = toml_merge.replace_config(tpl, "/home/fixture",
                                         {"blurRadius": 4, "blurStrength": 0.9,
                                          "blurFps": 10, "shaderAnimateFps": 30})
        doc = toml_merge.validate_toml(text)
        self.assertNotIn("{{HOME}}", text)
        self.assertEqual(doc["background"]["path"],
                         "/home/fixture/.config/driftwm-ws/generated/bg-boxes.glsl")
        self.assertEqual(doc["background"]["animate_fps"], 30)


class TestSettings(TempHome):
    def test_presets_and_clamping(self):
        frosted = settings_mod.normalize_performance({}, "frosted")
        self.assertEqual(frosted, settings_mod.PRESETS["frosted"])
        solid = settings_mod.normalize_performance({}, "solid")
        self.assertEqual(solid, settings_mod.PRESETS["solid"])
        self.assertFalse(solid["frostedGlass"])
        self.assertEqual(settings_mod.detect_preset(frosted), "frosted")
        self.assertEqual(settings_mod.detect_preset(solid), "solid")
        weird = settings_mod.normalize_performance({
            "frostedGlass": 0, "shaderAnimateFps": 999, "blurRadius": -5,
            "blurStrength": 2.0, "blurFps": -2, "agentAnimations": "hyper",
        })
        self.assertEqual(weird["shaderAnimateFps"], 60)
        self.assertEqual(weird["blurRadius"], 0)
        self.assertEqual(weird["blurFps"], 0)
        self.assertEqual(weird["blurStrength"], 1.0)
        self.assertEqual(weird["agentAnimations"], "calm")
        self.assertEqual(settings_mod.detect_preset(weird), "custom")

    def test_load_and_settings_from_options_preserve_unrelated_keys(self):
        self.env.installer_cfg_dir.mkdir(parents=True)
        self.env.settings_path.write_text(json.dumps({
            "version": 1, "frostedGlass": True, "todoPath": "~/my-todo.json",
            "customKey": "keep-me",
        }), encoding="utf-8")
        loaded = settings_mod.load_settings(self.env)
        self.assertEqual(loaded["todoPath"], "~/my-todo.json")
        self.assertEqual(loaded["customKey"], "keep-me")
        out = settings_mod.settings_from_options(
            {"performance": {"preset": "solid"}}, self.env)
        self.assertFalse(out["frostedGlass"])
        self.assertEqual(out["shaderAnimateFps"], 5)
        self.assertEqual(out["blurFps"], 2)
        self.assertEqual(out["todoPath"], "~/my-todo.json")
        self.assertEqual(out["customKey"], "keep-me")
        self.assertEqual(out["version"], settings_mod.SCHEMA_VERSION)
        # custom preset clamps values via normalize_performance
        custom = settings_mod.settings_from_options(
            {"performance": {"preset": "custom", "frostedGlass": False,
                             "shaderAnimateFps": 120, "blurRadius": 2}}, self.env)
        self.assertEqual(custom["shaderAnimateFps"], 60)
        self.assertEqual(custom["blurRadius"], 2)
        self.assertEqual(custom["todoPath"], "~/my-todo.json")

    def test_apply_performance_updates_settings_and_driftwm_config(self):
        self.env.driftwm_config.parent.mkdir(parents=True)
        original = '''# keep comment
mod_key = "super"

[effects]
blur_radius = 3
blur_strength = 0.8
animate_blur_fps = 15

[background]
type = "image"
path = "~/.local/share/wall.png"
'''
        self.env.driftwm_config.write_text(original, encoding="utf-8")
        with mock.patch.object(settings_mod.util, "which", return_value=None):
            result = settings_mod.apply_performance(
                self.env,
                {"performance": {"preset": "solid"}},
                reload=True,
            )
        self.assertEqual(result["preset"], "solid")
        self.assertFalse(result["settings"]["frostedGlass"])
        self.assertTrue(result["driftwm"]["changed"])
        self.assertFalse(result["driftwm"]["validated"])
        self.assertTrue(result["warnings"])
        saved = json.loads(self.env.settings_path.read_text(encoding="utf-8"))
        self.assertEqual(saved["blurFps"], 2)
        text = self.env.driftwm_config.read_text(encoding="utf-8")
        self.assertIn("# keep comment", text)
        doc = toml_merge.validate_toml(text)
        self.assertEqual(doc["effects"]["blur_radius"], 4)
        self.assertEqual(doc["effects"]["animate_blur_fps"], 2)
        self.assertEqual(doc["background"]["type"], "shader")
        self.assertEqual(doc["background"]["path"],
                         str(self.home / ".config/driftwm-ws/generated/bg-boxes.glsl"))
        self.assertEqual(doc["background"]["animate_fps"], 5)

    def test_apply_performance_rejects_invalid_existing_toml(self):
        self.env.driftwm_config.parent.mkdir(parents=True)
        self.env.driftwm_config.write_text("[broken\n", encoding="utf-8")
        with mock.patch.object(settings_mod.util, "which", return_value=None):
            with self.assertRaises(settings_mod.SettingsError):
                settings_mod.apply_performance(
                    self.env, {"performance": {"preset": "frosted"}}, reload=False)
        self.assertEqual(self.env.driftwm_config.read_text(encoding="utf-8"), "[broken\n")


class TestBackup(TempHome):
    def test_backup_and_restore_file_dir_symlink_and_absent(self):
        cfg = self.home / ".config" / "app"
        cfg.mkdir(parents=True)
        target = self.home / "original-target"
        target.mkdir()
        (target / "keep.txt").write_text("original", encoding="utf-8")
        link = cfg / "link"
        os.symlink(str(target), link)
        f = cfg / "settings.json"
        f.write_text("old", encoding="utf-8")
        os.chmod(f, 0o640)
        created_file = self.home / ".local" / "state" / "new" / "created.txt"
        created_dir = created_file.parent

        b = backup_mod.Backup(self.env, backup_id="test-backup")
        b.backup_path(cfg)
        # first record wins
        b.backup_path(cfg)
        b.record_absent(created_file)
        b.backup_path(f)  # already captured inside cfg -> no duplicate

        # mutate everything
        (target / "keep.txt").write_text("changed", encoding="utf-8")
        link.unlink()
        os.symlink("/nowhere", link)
        f.write_text("new", encoding="utf-8")
        os.chmod(f, 0o600)
        created_file.parent.mkdir(parents=True)
        created_file.write_text("created", encoding="utf-8")

        loaded = backup_mod.load_backup(self.env, "test-backup")
        self.assertIsNotNone(loaded)
        assert loaded is not None
        # sort restore order: created_file was recorded after cfg so restored first
        msgs = loaded.restore()
        self.assertTrue(any("FAILED" not in m for m in msgs))
        # external symlink target is not itself part of the backed-up tree
        self.assertEqual((target / "keep.txt").read_text(encoding="utf-8"), "changed")
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), str(target))
        self.assertEqual(f.read_text(encoding="utf-8"), "old")
        self.assertEqual(f.stat().st_mode & 0o777, 0o640)
        self.assertFalse(created_file.exists())
        self.assertFalse(created_dir.exists())

    def test_prune_backups_keeps_manifest_referenced(self):
        for idx, stamp in enumerate(("b1", "b2", "b3", "b4", "b5", "b6"), start=1):
            b = backup_mod.Backup(self.env, backup_id=stamp)
            b.record_absent(self.home / f"absent-{stamp}")
            os.utime(b.dir, (1000 + idx, 1000 + idx))
        self.env.manifest_path.parent.mkdir(parents=True, exist_ok=True)
        self.env.manifest_path.write_text(json.dumps({
            "backupId": "b1",
            "previous": {"backupId": "b2"},
        }), encoding="utf-8")
        removed = backup_mod.prune_backups(self.env, keep=2)
        remaining = sorted(p.name for p in self.env.backups_dir.iterdir() if p.is_dir())
        # newest two kept by count; older b1/b2 kept because manifest references them
        self.assertEqual(remaining, ["b1", "b2", "b5", "b6"])
        self.assertEqual(set(removed), {"b3", "b4"})


if __name__ == "__main__":
    unittest.main()
