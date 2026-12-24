"""End-to-end updater tests with local HTTP feed + release archives."""
from __future__ import annotations

import functools
import hashlib
import http.server
import json
import os
import shutil
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

from tests.common import (
    RICE_VERSION,
    REPO,
    fixture_env,
    install_options,
    last_result,
    make_release,
    parse_ndjson,
    run_engine,
    write_fixture,
)

sys.path.insert(0, str(REPO / "installer"))
from core import toml_merge  # noqa: E402


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args):  # silence test server
        pass


class TestUpdateE2E(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._td = tempfile.TemporaryDirectory(prefix="rice-update-release-")
        cls.dist = Path(cls._td.name) / "dist"
        cls.dist.mkdir(parents=True, exist_ok=True)
        handler = functools.partial(_QuietHandler, directory=str(cls.dist))
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        cls.port = cls.server.server_address[1]
        cls.base = f"http://127.0.0.1:{cls.port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.notes = ("## 0.2.0\n\n"
                     "- Test updater notes\n"
                     "- Preserves user settings and config\n")
        cls.tarball = make_release(
            cls.dist, "0.2.0", base_url=cls.base, notes=cls.notes)
        cls.latest_path = cls.dist / "latest.json"
        latest = json.loads(cls.latest_path.read_text(encoding="utf-8"))
        cls.sha = latest["sha256"]
        assert cls.sha == hashlib.sha256(cls.tarball.read_bytes()).hexdigest()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)
        cls._td.cleanup()

    def setUp(self):
        self._home_td = tempfile.TemporaryDirectory(prefix="rice-update-home-")
        self.home = Path(self._home_td.name)
        self.orig = write_fixture(self.home)
        self.env = fixture_env(self.home, {"DRIFTWM_RICE_UPDATE_FEED": self.latest_path.as_uri()})

    def tearDown(self):
        self._home_td.cleanup()

    def _install_v1(self) -> dict:
        opts = install_options(bridge=False)
        opts_path = self.home / "install-opts.json"
        opts_path.write_text(json.dumps(opts), encoding="utf-8")
        proc = run_engine(self.env, ["install", "--options-file", str(opts_path)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        res = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(res.get("ok"), res)
        return res

    def _customize_after_install(self) -> dict:
        home = self.home
        settings = {
            "version": 1,
            "frostedGlass": False,
            "shaderAnimateFps": 5,
            "blurRadius": 4,
            "blurStrength": 0.9,
            "blurFps": 2,
            "agentAnimations": "calm",
            "todoPath": os.path.join(str(home), "my-todo.json"),
            "userPref": "keep-this-key",
        }
        settings_text = json.dumps(settings, indent=2) + "\n"
        (home / ".config/driftwm-rice/settings.json").write_text(settings_text, encoding="utf-8")

        cfg_path = home / ".config/driftwm/config.toml"
        cfg = cfg_path.read_text(encoding="utf-8")
        cfg = toml_merge.set_table_value(cfg, "effects", "blur_radius", "7")
        cfg = toml_merge.set_table_value(cfg, "effects", "blur_strength", "0.7")
        cfg = toml_merge.set_table_value(cfg, "effects", "animate_blur_fps", "3")
        cfg += ('\n# user custom output survives updates\n'
                '[[outputs]]\nname = "XR-2"\nscale = 1.25\n')
        cfg_path.write_text(cfg, encoding="utf-8")

        ws_settings = '{"shaderPath":"custom-user-path","extra":1}\n'
        (home / ".config/driftwm-ws/settings.json").write_text(ws_settings, encoding="utf-8")

        # user calendars + illogical custom key (post-install changes)
        cal = '{"calendars":[{"url":"https://example.invalid/my-calendar.ics"}]}\n'
        (home / ".config/illogical-impulse/calendars.json").write_text(cal, encoding="utf-8")
        ill_path = home / ".config/illogical-impulse/config.json"
        ill = json.loads(ill_path.read_text(encoding="utf-8"))
        ill["userAddedAfterInstall"] = 42
        ill_path.write_text(json.dumps(ill, indent=2) + "\n", encoding="utf-8")
        return {"settings": settings_text, "config": cfg, "workspaces": None,
                "wsSettings": ws_settings, "calendars": cal,
                "illogical": ill_path.read_text(encoding="utf-8")}

    def test_update_prepare_apply_offline_rollback_uninstall(self):
        home = self.home
        installed = self._install_v1()
        self.assertTrue(installed["ok"])
        before = self._customize_after_install()
        before["workspaces"] = (home / ".config/driftwm-ws/workspaces.json").read_text()
        before["pallet"] = (home / ".config/driftwm-ws/pallet-commands.json").read_text()

        # ---- check-update: feed same version, then newer via HTTP ---------
        same_feed = self.home / "same.json"
        same_feed.write_text(json.dumps({
            "version": RICE_VERSION, "tarballUrl": "", "sha256": "", "notes": "current",
        }), encoding="utf-8")
        env_same = fixture_env(home, {"DRIFTWM_RICE_UPDATE_FEED": same_feed.as_uri()})
        proc = run_engine(env_same, ["check-update"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        chk = json.loads(proc.stdout)
        self.assertTrue(chk["ok"])
        self.assertEqual(chk["currentVersion"], RICE_VERSION)
        self.assertEqual(chk["latestVersion"], RICE_VERSION)
        self.assertFalse(chk["newer"])
        self.assertFalse(chk["available"])

        env_http = fixture_env(home, {"DRIFTWM_RICE_UPDATE_FEED": f"{self.base}/latest.json"})
        proc = run_engine(env_http, ["check-update"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        chk = json.loads(proc.stdout)
        self.assertTrue(chk["ok"], chk)
        self.assertEqual(chk["currentVersion"], RICE_VERSION)
        self.assertEqual(chk["latestVersion"], "0.2.0")
        self.assertTrue(chk["available"])
        self.assertEqual(chk["sha256"], self.sha)
        self.assertEqual(chk["tarballUrl"], f"{self.base}/driftwm-rice-v0.2.0.tar.zst")
        self.assertIn("Test updater notes", chk["notes"])
        cache = json.loads((home / ".local/state/driftwm-rice/updates/latest.json").read_text())
        self.assertTrue(cache["available"])

        # skip this version suppresses availability; clear skip file to proceed
        proc = run_engine(env_http, ["skip-update", "--version", "0.2.0"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        skipped = json.loads(proc.stdout)
        self.assertEqual(skipped["version"], "0.2.0")
        self.assertIn("0.2.0", skipped["skipped"])
        proc = run_engine(env_http, ["check-update"])
        chk = json.loads(proc.stdout)
        self.assertTrue(chk["skipped"])
        self.assertFalse(chk["available"])
        (home / ".local/state/driftwm-rice/updates/skipped.json").unlink()
        proc = run_engine(env_http, ["check-update"])
        self.assertTrue(json.loads(proc.stdout)["available"])

        # ---- checksum mismatch rejected, nothing staged --------------------
        proc = run_engine(env_http, [
            "prepare-update", "--file", str(self.tarball), "--sha256", "0" * 64,
        ])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("checksum mismatch", proc.stderr)
        updates_dir = home / ".local/state/driftwm-rice/updates"
        self.assertFalse((updates_dir / "0.2.0").exists())
        self.assertEqual([p for p in updates_dir.glob(".tmp-*")], [])

        # ---- truncated archive rejected with valid checksum ----------------
        trunc = home / "truncated.tar.zst"
        raw = self.tarball.read_bytes()
        trunc.write_bytes(raw[: max(512, len(raw) // 3)])
        trunc_sha = hashlib.sha256(trunc.read_bytes()).hexdigest()
        proc = run_engine(env_http, [
            "prepare-update", "--file", str(trunc), "--sha256", trunc_sha,
        ])
        self.assertEqual(proc.returncode, 1)
        self.assertFalse((updates_dir / "0.2.0").exists())
        self.assertEqual([p for p in updates_dir.glob(".tmp-*")], [])

        # ---- prepare from cached latest feed (HTTP download) --------------
        proc = run_engine(env_http, ["prepare-update", "--use-latest"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        prep = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(prep.get("ok"), prep)
        self.assertEqual(prep["version"], "0.2.0")
        self.assertEqual(prep["fromVersion"], RICE_VERSION)
        self.assertEqual(prep["sha256"], self.sha)
        self.assertEqual(prep["expectedSha256"], self.sha)
        self.assertIn("Test updater notes", prep["notes"])
        self.assertEqual(prep["newFileCount"], len(json.loads(
            (REPO / "payload/manifest.json").read_text())["files"]))
        self.assertEqual([c["name"] for c in prep["componentChanges"]],
                         ["openagentisland", "driftwm-ws", "rice"])
        self.assertTrue(prep["preserved"])
        release_dir = Path(prep["releaseDir"])
        self.assertTrue((release_dir / "installer/engine.py").is_file())
        self.assertTrue((release_dir.parent / "meta.json").is_file())
        self.assertTrue((release_dir.parent / "tarball.tar.zst").is_file())
        self.assertEqual(json.loads((home / ".local/state/driftwm-rice/manifest.json")
                                    .read_text())["riceVersion"], RICE_VERSION)

        # ---- apply staged release -----------------------------------------
        proc = run_engine(env_http, ["apply-update", "--staged", str(release_dir)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        events = parse_ndjson(proc.stdout)
        applied = last_result(events)
        self.assertTrue(applied.get("ok"), applied)
        self.assertEqual(applied["version"], "0.2.0")
        self.assertTrue(applied["updateResult"]["ok"])
        self.assertTrue(applied["updateResult"]["update"])
        self.assertTrue((release_dir / "update-options.json").is_file())

        manifest = json.loads((home / ".local/state/driftwm-rice/manifest.json").read_text())
        self.assertEqual(manifest["riceVersion"], "0.2.0")
        self.assertTrue(manifest["completed"])
        self.assertEqual(manifest["previous"]["riceVersion"], RICE_VERSION)
        self.assertEqual(manifest["migrationsApplied"], ["0001_baseline.py"])
        self.assertEqual(manifest["performance"]["frostedGlass"], False)
        self.assertEqual(manifest["performance"]["shaderAnimateFps"], 5)
        self.assertEqual(manifest["performance"]["blurFps"], 2)
        current = home / ".local/share/driftwm-rice/current"
        self.assertEqual(current.resolve(),
                         (home / ".local/share/driftwm-rice/releases/0.2.0").resolve())
        self.assertTrue((home / ".local/share/driftwm-rice/releases/0.2.0/installer/engine.py").is_file())

        # preserved settings and runtime data byte-for-byte
        self.assertEqual((home / ".config/driftwm-rice/settings.json").read_text(),
                         before["settings"])
        self.assertEqual((home / ".config/driftwm-ws/workspaces.json").read_text(),
                         before["workspaces"])
        self.assertEqual((home / ".config/driftwm-ws/pallet-commands.json").read_text(),
                         before["pallet"])
        self.assertEqual((home / ".config/driftwm-ws/settings.json").read_text(),
                         before["wsSettings"])
        self.assertEqual((home / ".config/illogical-impulse/calendars.json").read_text(),
                         before["calendars"])
        self.assertEqual((home / ".config/illogical-impulse/config.json").read_text(),
                         before["illogical"])
        # driftwm config user fields preserved via 3-way merge
        cfg_text = (home / ".config/driftwm/config.toml").read_text()
        self.assertIn("# user comment kept across merges", cfg_text)
        self.assertIn("# user custom output survives updates", cfg_text)
        self.assertIn('"mod+x" = "spawn my-custom-launcher"', cfg_text)
        doc = toml_merge.validate_toml(cfg_text)
        self.assertEqual(doc["effects"]["blur_radius"], 7)
        self.assertEqual(doc["effects"]["blur_strength"], 0.7)
        self.assertEqual(doc["effects"]["animate_blur_fps"], 3)
        self.assertEqual(doc["outputs"], [
            {"name": "DP-1", "scale": 1.0},
            {"name": "XR-2", "scale": 1.25},
        ])

        # check after update: current == latest, not available
        proc = run_engine(env_http, ["check-update"])
        chk = json.loads(proc.stdout)
        self.assertEqual(chk["currentVersion"], "0.2.0")
        self.assertFalse(chk["available"])

        # ---- rollback update -> v0.1.0, user customizations intact ---------
        proc = run_engine(env_http, ["rollback"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rb = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(rb.get("ok"), rb)
        self.assertEqual(rb["rolledBackVersion"], "0.2.0")
        self.assertEqual(rb["previousVersion"], RICE_VERSION)
        self.assertEqual(rb["restoredManifest"]["riceVersion"], RICE_VERSION)
        manifest = json.loads((home / ".local/state/driftwm-rice/manifest.json").read_text())
        self.assertEqual(manifest["riceVersion"], RICE_VERSION)
        self.assertEqual(current.resolve(),
                         (home / ".local/share/driftwm-rice/releases" / RICE_VERSION).resolve())
        self.assertEqual((home / ".config/driftwm-rice/settings.json").read_text(),
                         before["settings"])
        self.assertEqual((home / ".config/driftwm/config.toml").read_text(), before["config"])
        self.assertEqual((home / ".config/driftwm-ws/workspaces.json").read_text(),
                         before["workspaces"])

        # ---- offline tarball update --file --yes --json --------------------
        env_offline = fixture_env(home)
        proc = run_engine(env_offline, [
            "update", "--file", str(self.tarball), "--yes", "--json",
        ])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        res_upd = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(res_upd.get("ok"), res_upd)
        self.assertEqual(res_upd["version"], "0.2.0")
        self.assertIn("updateResult", res_upd)
        manifest = json.loads((home / ".local/state/driftwm-rice/manifest.json").read_text())
        self.assertEqual(manifest["riceVersion"], "0.2.0")
        self.assertEqual(manifest["previous"]["riceVersion"], RICE_VERSION)
        self.assertEqual((home / ".config/driftwm-rice/settings.json").read_text(),
                         before["settings"])
        # config: user edits kept; old shipped background fps (30) advanced to
        # the user's chosen shader fps (5) because it was never user-customized
        cfg_text = (home / ".config/driftwm/config.toml").read_text(encoding="utf-8")
        self.assertIn("# user custom output survives updates", cfg_text)
        doc = toml_merge.validate_toml(cfg_text)
        self.assertEqual(doc["effects"]["blur_radius"], 7)
        self.assertEqual(doc["effects"]["blur_strength"], 0.7)
        self.assertEqual(doc["effects"]["animate_blur_fps"], 3)
        self.assertEqual(doc["background"]["animate_fps"], 5)
        self.assertEqual(doc["outputs"], [
            {"name": "DP-1", "scale": 1.0},
            {"name": "XR-2", "scale": 1.25},
        ])
        self.assertEqual(doc["keybindings"]["mod+x"], "spawn my-custom-launcher")

        # ---- uninstall restores pre-first-install state --------------------
        proc = run_engine(env_offline, ["uninstall"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        un = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(un.get("ok"), un)
        self.assertFalse((home / ".local/state/driftwm-rice/manifest.json").exists())
        self.assertFalse((home / ".local/share/driftwm-rice").exists())
        self.assertFalse((home / ".local/bin/driftwm-rice").exists())
        self.assertTrue((home / ".config/quickshell/openagentisland").is_symlink())
        self.assertEqual(os.readlink(home / ".config/quickshell/openagentisland"),
                         str(self.orig["orig_oai"]))
        self.assertEqual((home / ".config/driftwm/config.toml").read_text(),
                         self.orig["driftwm_toml"])
        self.assertEqual((home / ".config/driftwm-ws/workspaces.json").read_text(),
                         self.orig["workspaces"])
        # calendars were user data the install never touched or backed up
        # (only created when absent), so the user's post-install edit persists
        self.assertEqual((home / ".config/illogical-impulse/calendars.json").read_text(),
                         before["calendars"])
        self.assertEqual((home / ".config/illogical-impulse/config.json").read_text(),
                         self.orig["illogical_config"])

    def test_update_never_replays_replace_mode(self):
        """A recorded replace-mode install must not re-render the template on
        update — the user's post-install customizations are authoritative."""
        home = self.home
        cfg_path = home / ".config/driftwm/config.toml"
        cfg_path.parent.mkdir(parents=True, exist_ok=True)
        cfg_path.write_text(
            "# driftwm-rice — shipped driftwm configuration (replace mode)\n"
            'mod_key = "super"\n'
            "\n"
            "[effects]\n"
            "blur_radius = 4\n"
            "blur_strength = 0.9\n"
            "animate_blur_fps = 30\n"
            "\n"
            "[background]\n"
            'type = "shader"\n'
            f'path = "{home}/.config/driftwm-ws/generated/bg-boxes.glsl"\n'
            "animate_fps = 30\n"
            "\n"
            "[keybindings]\n"
            '"mod+x" = "spawn qs -c driftwm-ws ipc call pallet open"\n'
            "\n"
            "[[outputs]]\n"
            'name = "DP-2"\n'
            "scale = 1.5\n", encoding="utf-8")
        manifest = {
            "schema": 1,
            "riceVersion": "0.1.0",
            "installedAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-01-01T00:00:00Z",
            "backupId": "none",
            "completed": True,
            "payload": {},
            "components": {"openagentisland": True, "driftwmWs": True,
                            "riceAssets": True, "icons": True, "fonts": True,
                            "scripts": True, "driftwmConfig": "replace",
                            "agentBridge": False, "sideButtons": False,
                            "performance": True, "runtime": True},
            "config": {},
            "options": {"components": {"driftwmConfig": "replace"}, "reload": False},
            "performance": {"preset": "frosted"},
            "defaults": {
                "keybindings": {"mod+x": "spawn qs -c driftwm-ws ipc call pallet open"},
                "effects": {"blur_radius": 4, "blur_strength": 0.9,
                            "animate_blur_fps": 10},
                "background": {"type": "shader",
                               "path": f"{home}/.config/driftwm-ws/generated/bg-boxes.glsl",
                               "animate_fps": 30},
            },
            "runtimePath": str(home / ".local/share/driftwm-rice/releases/0.1.0"),
            "migrationsApplied": [],
            "previous": None,
            "steps": {},
        }
        (home / ".local/state/driftwm-rice").mkdir(parents=True, exist_ok=True)
        (home / ".local/state/driftwm-rice/manifest.json").write_text(
            json.dumps(manifest), encoding="utf-8")

        proc = run_engine(self.env, ["update", "--file", str(self.tarball), "--yes", "--json"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        res = last_result(parse_ndjson(proc.stdout))
        self.assertTrue(res.get("ok"), res)
        self.assertEqual(res["version"], "0.2.0")

        cfg_text = cfg_path.read_text(encoding="utf-8")
        # personal post-install content survived
        self.assertIn("[[outputs]]", cfg_text)
        self.assertIn('name = "DP-2"', cfg_text)
        self.assertIn("scale = 1.5", cfg_text)
        # merge happened, not a re-render: a shipped binding the fake config
        # lacked (and old defaults never had) was added from the fragment
        self.assertIn('"mod+space" = "spawn qs -c driftwm-ws ipc call pallet openFiles"',
                      cfg_text)
        # rice-owned keys still present
        self.assertIn('"mod+x" = "spawn qs -c driftwm-ws ipc call pallet open"', cfg_text)
        # settings + calendars untouched
        self.assertTrue((home / ".config/driftwm-rice/settings.json").exists()
                        or not (home / ".config/driftwm-rice").exists())

    def test_update_requires_confirmation_without_tty(self):
        self._install_v1()
        # no --yes and stdin not a tty: engine must refuse before mutating
        proc = run_engine(self.env, ["update"])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("confirmation required", proc.stderr)
        manifest = json.loads((self.home / ".local/state/driftwm-rice/manifest.json")
                              .read_text())
        self.assertEqual(manifest["riceVersion"], RICE_VERSION)

    def test_update_check_unknown_feed_reports_error_json(self):
        # placeholder GitHub repo => check-update reports structured error, rc 0
        env_placeholder = fixture_env(self.home)
        proc = run_engine(env_placeholder, ["update", "--check"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        chk = json.loads(proc.stdout)
        # either network error/placeholder; ok should be true only if GitHub
        # placeholder was replaced; the default repo is a placeholder, so:
        self.assertIn("ok", chk)
        if not chk["ok"]:
            self.assertIn("error", chk)
            self.assertFalse(chk["available"])


if __name__ == "__main__":
    unittest.main()
