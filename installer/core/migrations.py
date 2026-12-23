"""Ordered, idempotent migration runner for driftwm-rice.

Migrations are plain Python files in installer/migrations/NNNN_*.py exporting
`apply(env, backup, emit)` (optional `SCHEMA` int). Applied migration ids are
recorded under the state dir so each runs once; every path a migration touches
should call backup.backup_path() first so rollback restores it.
"""
from __future__ import annotations

import importlib.util
from pathlib import Path

from . import util
from .paths import Env


def migrations_dir() -> Path:
    return Path(__file__).resolve().parent.parent / "migrations"


def _applied_path(env: Env) -> Path:
    return env.state_dir / "migrations.json"


def applied(env: Env) -> list[str]:
    data = util.load_json(_applied_path(env), []) or []
    return [str(x) for x in data] if isinstance(data, list) else []


def run_migrations(env: Env, backup=None, emit=None) -> list[dict]:
    d = migrations_dir()
    if not d.is_dir():
        return []
    done = set(applied(env))
    results = []
    for path in sorted(p for p in d.glob("*.py") if not p.name.startswith("_")):
        if path.name in done:
            continue
        spec = importlib.util.spec_from_file_location(f"driftwm_rice_migration_{path.stem}", path)
        if spec is None or spec.loader is None:
            continue
        mod = importlib.util.module_from_spec(spec)
        try:
            spec.loader.exec_module(mod)
        except Exception as e:
            raise RuntimeError(f"migration {path.name} failed to load: {e}") from e
        fn = getattr(mod, "apply", None)
        if callable(fn):
            try:
                fn(env, backup, emit)
            except Exception as e:
                raise RuntimeError(f"migration {path.name} failed: {e}") from e
        done.add(path.name)
        results.append({"id": path.name, "appliedAt": util.now_iso()})
        try:
            env.state_dir.mkdir(parents=True, exist_ok=True)
            util.dump_json(sorted(done), _applied_path(env))
        except OSError:
            pass
        if emit:
            emit("log", level="info", message=f"migration applied: {path.name}")
    return results
