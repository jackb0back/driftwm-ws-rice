"""Timestamped backups with an exact restore path for rollback."""
from __future__ import annotations

import os
import stat
import time
from pathlib import Path

from . import util
from .paths import Env


def _kind(path: Path) -> str:
    if path.is_symlink():
        return "symlink"
    if path.is_dir():
        return "dir"
    if path.exists():
        return "file"
    return "absent"


class Backup:
    """Records the pre-mutation state of every path touched by a run.

    First record wins: calling backup(path) twice leaves the original state
    intact so rollback always returns to before the run started.
    """

    def __init__(self, env: Env, backup_id: str | None = None):
        self.env = env
        if not backup_id:
            stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
            backup_id = stamp
            base = env.backups_dir
            n = 1
            while (base / backup_id).exists():
                n += 1
                backup_id = f"{stamp}-{n}"
        self.id = backup_id
        self.dir = env.backups_dir / backup_id
        self.files_dir = self.dir / "files"
        self.files_dir.mkdir(parents=True, exist_ok=True)
        self.meta_path = self.dir / "meta.json"
        self.entries: list[dict] = []
        self._seen: dict[str, dict] = {}
        self._counter = 0
        self._flush()

    def _flush(self):
        util.dump_json(
            {
                "id": self.id,
                "createdAt": util.now_iso(),
                "entries": self.entries,
            },
            self.meta_path,
        )

    def backup_path(self, path: Path) -> dict | None:
        path = Path(os.path.abspath(str(path)))
        key = str(path)
        if key in self._seen:
            return self._seen[key]
        kind = _kind(path)
        entry = {
            "path": key,
            "kind": kind,
            "existed": kind != "absent",
            "stored": None,
            "target": None,
            "mode": None,
        }
        if kind == "symlink":
            entry["target"] = os.readlink(path)
        elif kind == "file":
            self._counter += 1
            dst = self.files_dir / f"{self._counter:06d}"
            dst.parent.mkdir(parents=True, exist_ok=True)
            util.copy_file(path, dst)
            entry["stored"] = dst.relative_to(self.dir).as_posix()
            try:
                entry["mode"] = stat.S_IMODE(path.stat().st_mode)
            except OSError:
                pass
        elif kind == "dir":
            self._counter += 1
            dst = self.files_dir / f"{self._counter:06d}"
            util.copy_tree(path, dst)
            entry["stored"] = dst.relative_to(self.dir).as_posix()
        self.entries.append(entry)
        self._seen[key] = entry
        self._flush()
        return entry

    # alias
    backup = backup_path

    def record_absent(self, path: Path) -> None:
        """Record that rollback must delete `path` (created during this run)."""
        path = Path(os.path.abspath(str(path)))
        key = str(path)
        if key in self._seen:
            return
        entry = {"path": key, "kind": "absent", "existed": False,
                 "stored": None, "target": None, "mode": None}
        self.entries.append(entry)
        self._seen[key] = entry
        self._flush()

    def _prune_parents(self, path: Path) -> None:
        env_home = self.env.home.resolve()
        cur = path.parent
        try:
            cur.relative_to(env_home)
        except ValueError:
            return
        while cur != env_home:
            try:
                cur.rmdir()
            except OSError:
                break
            cur = cur.parent

    def restore(self) -> list[str]:
        """Restore all recorded paths in reverse order. Returns messages."""
        msgs = []
        for entry in reversed(self.entries):
            path = Path(entry["path"])
            kind = entry["kind"]
            try:
                parent = path.parent
                if kind == "absent":
                    if path.is_symlink() or path.exists():
                        util.remove_path(path)
                        msgs.append(f"removed {path}")
                        self._prune_parents(path)
                    continue
                if path.is_symlink() or path.exists():
                    util.remove_path(path)
                path.parent.mkdir(parents=True, exist_ok=True)
                if kind == "symlink":
                    os.symlink(entry["target"], path)
                    msgs.append(f"restored symlink {path} -> {entry['target']}")
                elif kind == "file":
                    util.copy_file(self.dir / entry["stored"], path)
                    if entry.get("mode") is not None:
                        try:
                            os.chmod(path, entry["mode"])
                        except OSError:
                            pass
                    msgs.append(f"restored {path}")
                elif kind == "dir":
                    util.copy_tree(self.dir / entry["stored"], path)
                    msgs.append(f"restored directory {path}")
            except Exception as e:  # keep going; report partial failure
                msgs.append(f"FAILED restoring {path}: {e}")
        return msgs


def load_backup(env: Env, backup_id: str) -> Backup | None:
    d = env.backups_dir / backup_id
    meta = util.load_json(d / "meta.json", None)
    if not isinstance(meta, dict):
        return None
    b = Backup.__new__(Backup)
    b.env = env
    b.id = backup_id
    b.dir = d
    b.files_dir = d / "files"
    b.meta_path = d / "meta.json"
    b.entries = meta.get("entries", [])
    b._seen = {e["path"]: e for e in b.entries}
    b._counter = 0
    return b


def prune_backups(env: Env, keep: int = 8) -> list[str]:
    """Keep the most recent `keep` backups; never prune referenced by manifest."""
    if not env.backups_dir.exists():
        return []
    manifest = util.load_json(env.manifest_path, {}) or {}
    keep_ids = set()
    for key in ("backupId",):
        if manifest.get(key):
            keep_ids.add(manifest[key])
    if isinstance(manifest.get("previous"), dict):
        for key in ("backupId",):
            if manifest["previous"].get(key):
                keep_ids.add(manifest["previous"][key])
    dirs = sorted((p for p in env.backups_dir.iterdir() if p.is_dir()),
                  key=lambda p: p.stat().st_mtime, reverse=True)
    removed = []
    for idx, d in enumerate(dirs):
        if idx < keep or d.name in keep_ids:
            continue
        util.remove_path(d)
        removed.append(d.name)
    return removed
