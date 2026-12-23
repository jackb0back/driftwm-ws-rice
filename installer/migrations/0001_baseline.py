"""Baseline migration (v0.1.0): ensure the rice settings file exists.

This is intentionally a no-op when settings are absent (the install's
performance step writes defaults later); it exists to prove the ordered
migration path and is safe to run on every existing install.
"""
from __future__ import annotations

SCHEMA = 1


def apply(env, backup=None, emit=None):
    # Nothing destructive: future migrations live alongside this file and are
    # recorded in ~/.local/state/driftwm-rice/migrations.json.
    return None
