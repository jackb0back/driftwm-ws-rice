"""Path resolution for the installer engine.

Everything is derived from HOME / XDG env vars at call time so tests can point
the engine at a fixture home with DRIFTWM_RICE_HOME (the GUI launcher uses the
same override for E2E tests).
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Env:
    home: Path
    config_home: Path
    state_home: Path
    data_home: Path
    runtime_dir: Path

    @classmethod
    def from_environ(cls) -> "Env":
        override = os.environ.get("DRIFTWM_RICE_HOME")
        if override:
            home = Path(os.path.expanduser(override))
            config_home = Path(os.environ.get("DRIFTWM_RICE_CONFIG_HOME") or (home / ".config"))
            state_home = Path(os.environ.get("DRIFTWM_RICE_STATE_HOME") or (home / ".local/state"))
            data_home = Path(os.environ.get("DRIFTWM_RICE_DATA_HOME") or (home / ".local/share"))
        else:
            home = Path(os.environ.get("HOME") or str(Path.home()))
            config_home = Path(os.environ.get("XDG_CONFIG_HOME") or (home / ".config"))
            state_home = Path(os.environ.get("XDG_STATE_HOME") or (home / ".local/state"))
            data_home = Path(os.environ.get("XDG_DATA_HOME") or (home / ".local/share"))
        runtime_dir = Path(
            os.environ.get("XDG_RUNTIME_DIR") or os.environ.get("DRIFTWM_RICE_RUNTIME_DIR") or "/tmp"
        )
        return cls(home, config_home, state_home, data_home, runtime_dir)

    def shell_env(self, extra: dict | None = None) -> dict:
        """Environment for subprocesses that must target this Env's HOME."""
        env = dict(os.environ)
        env["HOME"] = str(self.home)
        env["XDG_CONFIG_HOME"] = str(self.config_home)
        env["XDG_STATE_HOME"] = str(self.state_home)
        env["XDG_DATA_HOME"] = str(self.data_home)
        if extra:
            env.update(extra)
        return env

    def expand(self, value: str) -> str:
        return value.replace("{{HOME}}", str(self.home)).replace("${HOME}", str(self.home))

    # ---- product paths ---------------------------------------------------
    @property
    def installer_cfg_dir(self) -> Path:
        return self.config_home / "driftwm-rice"

    @property
    def settings_path(self) -> Path:
        return self.installer_cfg_dir / "settings.json"

    @property
    def driftwm_config(self) -> Path:
        return self.config_home / "driftwm" / "config.toml"

    @property
    def driftwm_runtime_config(self) -> Path:
        return self.config_home / "driftwm-ws"

    @property
    def driftwm_ws_store(self) -> Path:
        return self.state_home / "driftwm-ws"

    @property
    def oai_config_dir(self) -> Path:
        return self.config_home / "quickshell" / "openagentisland"

    @property
    def ws_config_dir(self) -> Path:
        return self.config_home / "quickshell" / "driftwm-ws"

    @property
    def illogical_dir(self) -> Path:
        return self.config_home / "illogical-impulse"

    @property
    def illogical_config(self) -> Path:
        return self.illogical_dir / "config.json"

    @property
    def illogical_calendars(self) -> Path:
        return self.illogical_dir / "calendars.json"

    @property
    def bin_dir(self) -> Path:
        return self.home / ".local" / "bin"

    @property
    def kdeglobals(self) -> Path:
        return self.config_home / "kdeglobals"

    @property
    def icons_dir(self) -> Path:
        return self.data_home / "icons" / "YAMIS"

    @property
    def fonts_dir(self) -> Path:
        return self.data_home / "fonts" / "driftwm-rice"

    @property
    def rice_data_dir(self) -> Path:
        return self.data_home / "driftwm-rice"

    @property
    def runtime_root(self) -> Path:
        return self.data_home / "driftwm-rice"

    @property
    def releases_dir(self) -> Path:
        return self.runtime_root / "releases"

    @property
    def current_link(self) -> Path:
        return self.runtime_root / "current"

    @property
    def bridge_dir(self) -> Path:
        return self.runtime_root / "bridge"

    @property
    def shader_base(self) -> Path:
        return self.runtime_root / "shaders" / "blobs.glsl"

    @property
    def state_dir(self) -> Path:
        return self.state_home / "driftwm-rice"

    @property
    def manifest_path(self) -> Path:
        return self.state_dir / "manifest.json"

    @property
    def backups_dir(self) -> Path:
        return self.state_dir / "backups"

    @property
    def updates_dir(self) -> Path:
        return self.state_dir / "updates"

    @property
    def launcher_path(self) -> Path:
        return self.bin_dir / "driftwm-rice"

    @property
    def claude_settings(self) -> Path:
        return self.home / ".claude" / "settings.json"

    @property
    def opencode_plugin(self) -> Path:
        return self.config_home / "opencode" / "plugin" / "oai-island.js"

    @property
    def hermes_config(self) -> Path:
        return self.home / ".hermes" / "config.yaml"

    @property
    def hermes_allowlist(self) -> Path:
        return self.home / ".hermes" / "shell-hooks-allowlist.json"
