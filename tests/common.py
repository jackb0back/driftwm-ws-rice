"""Shared helpers for driftwm-rice tests (Python stdlib only)."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
ENGINE = REPO / "installer" / "engine.py"
RICE_VERSION = json.loads((REPO / "installer" / "version.json").read_text(encoding="utf-8"))["riceVersion"]
if Path("/usr/bin/python3").exists():
    PYTHON = "/usr/bin/python3"
else:
    PYTHON = shutil.which("python3") or sys.executable


def fixture_env(home: Path, extra: dict | None = None) -> dict:
    env = dict(os.environ)
    for k in ("DRIFTWM_RICE_HOME", "DRIFTWM_RICE_CONFIG_HOME",
              "DRIFTWM_RICE_STATE_HOME", "DRIFTWM_RICE_DATA_HOME",
              "DRIFTWM_RICE_UPDATE_FEED", "DRIFTWM_RICE_FORCE_WIZARD"):
        env.pop(k, None)
    # Deterministic stub so the test never invokes a host driftwm wrapper or
    # system binary (which may probe live sessions / be broken in containers).
    shim = Path(home) / ".rice-test-bin"
    shim.mkdir(parents=True, exist_ok=True)
    driftwm = shim / "driftwm"
    driftwm.write_text(
        "#!/bin/sh\n"
        "case \"$1\" in\n"
        "  --check-config) exit 0 ;;\n"
        "  *) exit 0 ;;\n"
        "esac\n", encoding="utf-8")
    driftwm.chmod(0o755)
    env.update({
        "HOME": str(home),
        "XDG_CONFIG_HOME": str(home / ".config"),
        "XDG_DATA_HOME": str(home / ".local" / "share"),
        "XDG_STATE_HOME": str(home / ".local" / "state"),
        "DRIFTWM_RICE_NO_RELOAD": "1",
        "DRIFTWM_RICE_NO_UPDATE_CHECK": "1",
        # Isolate from user-local driftwm/qs/opencode binaries.
        "PATH": f"{shim}:/usr/local/bin:/usr/bin:/bin",
    })
    if extra:
        env.update({k: str(v) for k, v in extra.items()})
    return env


def run_engine(env: dict, args: list[str], *, timeout: int = 240, input_text: str | None = None):
    return subprocess.run(
        [PYTHON, str(ENGINE), *args],
        cwd=str(REPO), env=env, input=input_text,
        capture_output=True, text=True, timeout=timeout,
    )


def parse_ndjson(text: str) -> list[dict]:
    out = []
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        out.append(json.loads(line))
    return out


def last_result(events: list[dict]) -> dict:
    results = [e for e in events if e.get("event") == "result"]
    return results[-1] if results else {}


def write_fixture(home: Path, *, with_tools: bool = True) -> dict:
    """Create a realistic pre-existing driftwm/rice install in a fixture HOME."""
    home = Path(home)
    cfg = home / ".config"
    for d in (
        cfg / "driftwm", cfg / "quickshell", cfg / "illogical-impulse",
        cfg / "driftwm-ws", cfg / "opencode" / "plugin",
        home / ".local" / "bin", home / ".claude",
    ):
        d.mkdir(parents=True, exist_ok=True)

    # original openagentisland is a symlink to an external checkout
    orig_oai = home / "orig-openagentisland"
    orig_oai.mkdir(parents=True, exist_ok=True)
    (orig_oai / "shell.qml").write_text("// original openagentisland\n", encoding="utf-8")
    oai_link = cfg / "quickshell" / "openagentisland"
    if oai_link.exists() or oai_link.is_symlink():
        if oai_link.is_symlink():
            oai_link.unlink()
        else:
            shutil.rmtree(oai_link)
    os.symlink(str(orig_oai), oai_link)

    driftwm_toml = """# user comment kept across merges
mod_key = "super"
autostart = [
    "~/.local/bin/custom-daemon &",
]

[effects]
blur_radius = 3
blur_strength = 0.8
animate_blur_fps = 15

[background]
type = "image"
path = "~/.local/share/wall.png"

[keybindings]
"mod+x" = "spawn my-custom-launcher"
"mod+q" = "close-window"

[[window_rules]]
app_id = "kitty"
blur = false

[[outputs]]
name = "DP-1"
scale = 1.0
"""
    (cfg / "driftwm" / "config.toml").write_text(driftwm_toml, encoding="utf-8")

    ill = '{"panelFamily":"vessel","user":1,"customKey":"keep-me"}\n'
    (cfg / "illogical-impulse" / "config.json").write_text(ill, encoding="utf-8")
    cal = '{"calendars":[{"url":"https://example.invalid/private.ics"}]}\n'
    (cfg / "illogical-impulse" / "calendars.json").write_text(cal, encoding="utf-8")

    ws = '{"workspaces":[{"name":"Mine"}]}\n'
    pallet = '{"commands":["mine"]}\n'
    ws_settings = '{"shaderPath":"original"}\n'
    (cfg / "driftwm-ws" / "workspaces.json").write_text(ws, encoding="utf-8")
    (cfg / "driftwm-ws" / "pallet-commands.json").write_text(pallet, encoding="utf-8")
    (cfg / "driftwm-ws" / "settings.json").write_text(ws_settings, encoding="utf-8")

    opencode_plugin = "// existing opencode plugin\n"
    (cfg / "opencode" / "plugin" / "oai-island.js").write_text(opencode_plugin, encoding="utf-8")
    claude_settings = '{"hooks": {"Stop": []}, "user": true}\n'
    (home / ".claude" / "settings.json").write_text(claude_settings, encoding="utf-8")

    return {
        "orig_oai": str(orig_oai),
        "oai_link": str(oai_link),
        "driftwm_toml": driftwm_toml,
        "illogical_config": ill,
        "calendars": cal,
        "workspaces": ws,
        "pallet": pallet,
        "ws_settings": ws_settings,
        "opencode_plugin": opencode_plugin,
        "claude_settings": claude_settings,
    }


def install_options(*, bridge: bool = True) -> dict:
    return {
        "components": {
            "openagentisland": True,
            "driftwmWs": True,
            "riceAssets": True,
            "icons": True,
            "fonts": True,
            "scripts": True,
            "driftwmConfig": "merge",
            "agentBridge": {
                "enable": bridge,
                "claude": bridge,
                "opencode": bridge,
                "hermes": bridge,
            },
            "sideButtons": False,
            "performance": True,
            "runtime": True,
        },
        "config": {
            "applyPerformance": True,
            "applyBackground": True,
            "keybindings": True,
            "autostart": True,
            "blurWindowRules": True,
            "overwriteConflicts": [],
        },
        "performance": {"preset": "frosted"},
        "buildDriftwmWs": "binary",
        "reload": False,
    }


def make_release(out_dir: Path, version: str, *, base_url: str = "", notes: str = "") -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    args = ["scripts/release.sh", "--skip-payload", "--version", version,
            "--out", str(out_dir)]
    if base_url:
        args += ["--base-url", base_url]
    notes_path = None
    if notes:
        notes_path = out_dir / f"notes-{version}.txt"
        notes_path.write_text(notes, encoding="utf-8")
        args += ["--notes", str(notes_path)]
    proc = subprocess.run(args, cwd=str(REPO), capture_output=True, text=True, timeout=120,
                          env={**os.environ, "PATH": "/usr/local/bin:/usr/bin:/bin"})
    if proc.returncode != 0:
        raise RuntimeError(f"release.sh failed: {proc.stderr}\n{proc.stdout}")
    return out_dir / f"driftwm-rice-v{version}.tar.zst"
