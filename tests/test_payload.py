"""Payload integrity and sanitization gate tests."""
from __future__ import annotations

import hashlib
import json
import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PAYLOAD = REPO / "payload"


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_hash(root: Path) -> tuple[str, int]:
    h = hashlib.sha256()
    files = sorted(p for p in root.rglob("*") if p.is_file() and not p.is_symlink())
    for p in files:
        h.update(f"{p.relative_to(root)}\0{sha256(p)}\n".encode())
    return h.hexdigest(), len(files)


class TestPayload(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = json.loads((PAYLOAD / "manifest.json").read_text(encoding="utf-8"))
        cls.version = json.loads((REPO / "installer" / "version.json").read_text(encoding="utf-8"))

    def test_manifest_matches_release_and_payload_files(self):
        m = self.manifest
        self.assertEqual(m["schema"], 1)
        self.assertEqual(m["riceVersion"], self.version["riceVersion"])
        self.assertEqual(set(m["components"]), {"openagentisland", "driftwm-ws", "rice"})
        self.assertEqual(len(m["files"]), len([p for p in PAYLOAD.rglob("*")
                                               if p.is_file() and not p.is_symlink()
                                               and p.name != "manifest.json"
                                               and "icons/YAMIS/" not in p.as_posix()]))
        for rel, digest in m["files"].items():
            p = PAYLOAD / rel
            self.assertTrue(p.is_file(), f"manifest file missing: {rel}")
            self.assertEqual(sha256(p), digest, f"hash mismatch: {rel}")
        for comp in ("openagentisland", "driftwm-ws", "rice"):
            th, count = tree_hash(PAYLOAD / comp)
            self.assertEqual(m["components"][comp]["treeHash"], th, comp)
            self.assertEqual(m["components"][comp]["files"], count, comp)
        # defaults recorded for 3-way merge
        for rel in (m.get("defaultsSha") or {}):
            self.assertIn(rel, m["files"])
        self.assertIn("rice/settings.default.json", m["defaultsSha"])
        self.assertIn("rice/config.merge.toml", m["defaultsSha"])

    def test_no_private_personal_data_in_payload(self):
        bad = [
            re.compile(rb"/home/jackboback"),
            re.compile(rb"jackboback"),
            re.compile(rb"calendar\.google\.com"),
            re.compile(rb"private-[0-9a-f]{8,}"),
            re.compile(rb"General Vault"),
            re.compile(rb"/home/x/proj"),
        ]
        allow = {PAYLOAD / "openagentisland/bridge/test_safety.py",
                 PAYLOAD / "openagentisland/bridge/test_hermes.py"}
        hits = []
        for p in PAYLOAD.rglob("*"):
            if not p.is_file() or p.is_symlink():
                continue
            rel = p.relative_to(PAYLOAD).as_posix()
            if "icons/YAMIS/" in rel or p.suffix.lower() in (".ttf", ".otf", ".png", ".jpg"):
                continue
            data = p.read_bytes()
            for rx in bad:
                if rx.search(data):
                    if rx.pattern == rb"/home/x/proj" and p in allow:
                        continue
                    hits.append(f"{rel}: {rx.pattern.decode()}")
        self.assertEqual(hits, [])

    def test_no_bridge_backups_or_screenshots(self):
        for p in PAYLOAD.rglob("*"):
            rel = p.relative_to(PAYLOAD).as_posix()
            self.assertNotIn(".bak-", rel)
            self.assertNotIn("/backups/", rel)
            self.assertNotIn("__pycache__", rel)
            if p.is_file() and not p.is_symlink():
                if "/bridge/" in rel:
                    self.assertNotIn(p.suffix.lower(), (".png", ".jpg", ".jpeg"))

    def test_shipped_configs_are_generic(self):
        merge = (PAYLOAD / "rice" / "config.merge.toml").read_text(encoding="utf-8")
        replace = (PAYLOAD / "rice" / "config.toml.in").read_text(encoding="utf-8")
        for name, text in (("merge", merge), ("replace", replace)):
            self.assertNotIn("[[outputs]]", text, name)
            self.assertNotIn("/home/", text, name)
            self.assertIn("{{HOME}}", text, name)
            self.assertNotIn("DP-1", text, name)
            self.assertNotIn("XR-2", text, name)
        # generic binds only; no personal custom command
        self.assertNotIn("my-custom-launcher", merge)
        self.assertNotIn("my-custom-launcher", replace)
        # packaged executable bits
        for rel in ("rice/scripts/qs-keep", "rice/scripts/driftwm-colorpick",
                    "driftwm-ws/driftwm-ws"):
            self.assertTrue((PAYLOAD / rel).stat().st_mode & 0o111, rel)


if __name__ == "__main__":
    unittest.main()
