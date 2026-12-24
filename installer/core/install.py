"""Core install / detect / plan / rollback engine (Python stdlib only)."""
from __future__ import annotations

import copy
import difflib
import json
import os
import pwd
import shutil
import signal
import subprocess
import time
from pathlib import Path

from . import deps, migrations, settings as settings_mod, toml_merge, util
from .backup import Backup, load_backup, prune_backups
from .paths import Env


class InstallError(RuntimeError):
    pass


class ActivationError(InstallError):
    pass


def app_root() -> Path:
    return Path(__file__).resolve().parent.parent.parent


def installer_dir() -> Path:
    return Path(__file__).resolve().parent.parent


def payload_dir() -> Path:
    return app_root() / "payload"


def load_version() -> dict:
    return util.load_json(app_root() / "installer" / "version.json", {}) or {}


def load_payload_manifest(payload: Path | None = None) -> dict:
    p = (payload or payload_dir()) / "manifest.json"
    m = util.load_json(p, None)
    if not isinstance(m, dict):
        raise InstallError(f"payload manifest missing or invalid: {p}")
    return m


def load_install_manifest(env: Env) -> dict | None:
    m = util.load_json(env.manifest_path, None)
    if isinstance(m, dict):
        return m
    return None


# ---- options -----------------------------------------------------------------


DEFAULT_CONFIG_OPTIONS = {
    "applyPerformance": True,
    "applyBackground": True,
    "keybindings": True,
    "autostart": True,
    "blurWindowRules": True,
    "overwriteConflicts": [],
}


def normalize_options(raw: dict | None) -> dict:
    raw = copy.deepcopy(raw or {})
    comp = raw.get("components") if isinstance(raw.get("components"), dict) else {}
    comp = dict(comp)

    def pick(name, default, aliases=()):
        for key in (name, *aliases):
            if key in comp:
                return comp[key]
            if key in raw:
                return raw[key]
        return default

    cfg = dict(DEFAULT_CONFIG_OPTIONS)
    if isinstance(raw.get("config"), dict):
        cfg.update(raw["config"])
    if isinstance(comp.get("driftwmConfigOptions"), dict):
        cfg.update(comp["driftwmConfigOptions"])
    # aliases flat options
    for key in list(DEFAULT_CONFIG_OPTIONS):
        if key in raw and key not in ("overwriteConflicts",):
            cfg[key] = raw[key]
    mode = pick("driftwmConfig", "merge", ("configMode",))
    if mode is True:
        mode = "merge"
    if mode in (None, False, "", "off"):
        mode = "skip"
    if mode not in ("merge", "replace", "skip"):
        mode = "merge"
    if not isinstance(cfg.get("overwriteConflicts"), (list, bool)):
        cfg["overwriteConflicts"] = []

    rice_assets = bool(pick("riceAssets", True))
    components = {
        "openagentisland": bool(pick("openagentisland", True)),
        "driftwmWs": bool(pick("driftwmWs", True, ("driftwm_ws",))),
        "riceAssets": rice_assets,
        "icons": bool(comp.get("icons", raw.get("icons", rice_assets))),
        "fonts": bool(comp.get("fonts", raw.get("fonts", rice_assets))),
        "scripts": bool(pick("scripts", True)),
        "driftwmConfig": mode,
        "agentBridge": pick("agentBridge", True, ("bridge",)),
        "sideButtons": bool(pick("sideButtons", False, ("buttons",))),
        "performance": bool(pick("performance", True)),
        "runtime": bool(pick("runtime", True, ("installRuntime",))),
    }
    perf_raw = raw.get("performance")
    if isinstance(perf_raw, bool):
        # `performance` was the component flag, not settings; use defaults
        perf_raw = None
    elif isinstance(perf_raw, str):
        perf_raw = {"preset": perf_raw}
    if not isinstance(perf_raw, dict):
        perf_raw = {"preset": "frosted"}
    if "preset" not in perf_raw:
        perf_raw = {**perf_raw, "preset": "custom"}
    opts = {
        "components": components,
        "config": cfg,
        "performance": perf_raw,
        "reload": bool(raw.get("reload", True)),
        "buildDriftwmWs": raw.get("buildDriftwmWs", "binary"),
        "packages": raw.get("packages", []),
        "update": bool(raw.get("update", False)),
        "fromManifest": raw.get("fromManifest"),
    }
    # components.performance may still be under comp; normalize above
    if "performance" in comp and isinstance(raw.get("performance"), dict):
        opts["components"]["performance"] = bool(comp["performance"])
    return opts


def effective_perf(env: Env, options: dict, existing_settings: dict | None = None) -> dict:
    """Performance values that will be applied for this run."""
    perf_raw = options.get("performance") or {}
    settings = None
    if options.get("update") and existing_settings:
        # updates preserve the user's current performance/frost choice
        settings = dict(existing_settings)
    if not options["components"].get("performance", True):
        settings = existing_settings or settings_mod.load_settings(env)
    elif settings is None:
        settings = settings_mod.settings_from_options({"performance": perf_raw}, env)
    return {
        "frostedGlass": bool(settings.get("frostedGlass", True)),
        "shaderAnimateFps": int(settings.get("shaderAnimateFps", 30)),
        "blurRadius": settings.get("blurRadius", 4),
        "blurStrength": settings.get("blurStrength", 0.9),
        "blurFps": int(settings.get("blurFps", 10)),
        "agentAnimations": settings.get("agentAnimations", "calm"),
    }


# ---- detect ------------------------------------------------------------------


def _cmd_out(argv, env=None, timeout=5) -> tuple[int, str, str]:
    try:
        proc = util.run_cmd(argv, env=env, timeout=timeout)
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except Exception as e:
        return 127, "", str(e)


def detect_config_conflicts(env: Env, options: dict) -> list[dict]:
    """Dry-run the merge to surface keybinding/window-rule conflicts for the plan."""
    if options["components"]["driftwmConfig"] != "merge":
        return []
    config = env.driftwm_config
    if not config.exists():
        return []
    try:
        existing = config.read_text(encoding="utf-8")
        fragment = (payload_dir() / "rice" / "config.merge.toml").read_text(encoding="utf-8")
    except OSError:
        return []
    cfg = options["config"]
    perf = effective_perf(env, options)
    try:
        result = toml_merge.merge_config(
            existing, fragment, home=str(env.home), perf=perf,
            apply_performance=bool(cfg.get("applyPerformance", True)),
            apply_background=bool(cfg.get("applyBackground", True)),
            keybindings=bool(cfg.get("keybindings", True)),
            autostart=bool(cfg.get("autostart", True)),
            blur_window_rules=bool(cfg.get("blurWindowRules", True)),
            overwrite_conflicts=cfg.get("overwriteConflicts", []),
        )
    except Exception:
        return []
    return result.conflicts


def preview_config_diff(env: Env, options: dict, max_lines: int = 140) -> str:
    """Unified diff preview of what the driftwm config step would change."""
    mode = options["components"]["driftwmConfig"]
    if mode == "skip":
        return ""
    cfg_path = env.driftwm_config
    p = payload_dir() / "rice"
    cfg = options["config"]
    perf = effective_perf(env, options)
    existing = cfg_path.read_text(encoding="utf-8") if cfg_path.exists() else ""
    try:
        if mode == "replace" or not cfg_path.exists() or not existing.strip():
            new_text = toml_merge.replace_config(
                (p / "config.toml.in").read_text(encoding="utf-8"), str(env.home), perf)
        else:
            new_text = toml_merge.merge_config(
                existing, (p / "config.merge.toml").read_text(encoding="utf-8"),
                home=str(env.home), perf=perf,
                apply_performance=bool(cfg.get("applyPerformance", True)),
                apply_background=bool(cfg.get("applyBackground", True)),
                keybindings=bool(cfg.get("keybindings", True)),
                autostart=bool(cfg.get("autostart", True)),
                blur_window_rules=bool(cfg.get("blurWindowRules", True)),
                overwrite_conflicts=cfg.get("overwriteConflicts", []),
            ).text
    except Exception as e:
        return f"# diff unavailable: {e}"
    lines = list(difflib.unified_diff(
        existing.splitlines(), new_text.splitlines(),
        fromfile=str(cfg_path), tofile=f"{cfg_path} (after install)", lineterm=""))
    if len(lines) > max_lines:
        lines = lines[:max_lines] + [f"... ({len(lines) - max_lines} more lines)"]
    return "\n".join(lines)


def detect(env: Env) -> dict:
    root = app_root()
    envs = env.shell_env()
    version = load_version()
    arch_release = Path("/etc/arch-release").exists()
    pacman = util.which("pacman")
    driftwm_bin = util.which("driftwm", envs)
    qs_bin = util.which("qs", envs)
    qs_version = ""
    if qs_bin:
        rc, out, err = _cmd_out([qs_bin, "--version"], env=envs)
        qs_version = (out or err).strip().splitlines()[0] if (out or err).strip() else ""

    socket = os.environ.get("DRIFTWM_SOCKET")
    if not socket:
        runtime = os.environ.get("XDG_RUNTIME_DIR") or str(env.runtime_dir)
        wl = os.environ.get("WAYLAND_DISPLAY") or "wayland-0"
        socket = f"{runtime}/driftwm/ipc-{wl}.sock"

    def path_info(p: Path):
        return {
            "path": str(p),
            "exists": p.exists() or p.is_symlink(),
            "symlink": p.is_symlink(),
            "target": os.readlink(p) if p.is_symlink() else None,
            "isDir": p.is_dir() if not p.is_symlink() else Path(os.path.realpath(p)).is_dir(),
        }

    cfg_path = env.driftwm_config
    cfg_valid = None
    if driftwm_bin and cfg_path.exists():
        rc, out, err = _cmd_out([driftwm_bin, "--check-config"], env=envs, timeout=10)
        cfg_valid = rc == 0
    existing_manifest = load_install_manifest(env)

    dep_report = deps.check_all(installer_dir())
    # recent logs count (best effort)
    log_dir = Path(os.environ.get("XDG_RUNTIME_DIR") or str(env.runtime_dir)) / "quickshell" / "by-id"
    log_errors = 0
    if log_dir.is_dir():
        for log in list(log_dir.glob("*/log.qslog"))[:8]:
            try:
                txt = log.read_text(encoding="utf-8", errors="replace")
                log_errors += sum(1 for ln in txt.splitlines()[-120:]
                                  if "ERROR" in ln or "TypeError:" in ln or "ReferenceError:" in ln)
            except OSError:
                pass

    return {
        "home": str(env.home),
        "appRoot": str(root),
        "isRoot": os.geteuid() == 0,
        "archFamily": arch_release or bool(pacman),
        "pacman": bool(pacman),
        "wayland": bool(os.environ.get("WAYLAND_DISPLAY") or os.environ.get("WAYLAND_SOCKET")),
        "driftwm": {
            "found": bool(driftwm_bin),
            "path": driftwm_bin,
            "socket": socket,
            "socketExists": Path(socket).exists() if socket else False,
            "configPath": str(cfg_path),
            "configExists": cfg_path.exists(),
            "configValid": cfg_valid,
        },
        "quickshell": {"found": bool(qs_bin), "path": qs_bin, "version": qs_version},
        "installerVersion": version.get("riceVersion"),
        "payloadVersion": load_payload_manifest().get("riceVersion"),
        "existing": {
            "openagentisland": path_info(env.oai_config_dir),
            "driftwmWsConfig": path_info(env.ws_config_dir),
            "driftwmWsBinary": path_info(env.bin_dir / "driftwm-ws"),
            "driftwmConfig": path_info(cfg_path),
            "driftwmWsRuntime": path_info(env.driftwm_runtime_config),
            "illogicalConfig": path_info(env.illogical_config),
            "illogicalCalendars": path_info(env.illogical_calendars),
            "settings": path_info(env.settings_path),
            "riceRuntime": path_info(env.runtime_root),
            "launcher": path_info(env.launcher_path),
            "claudeSettings": path_info(env.claude_settings),
            "opencodePlugin": path_info(env.opencode_plugin),
            "hermesConfig": path_info(env.hermes_config),
            "yamisIcons": path_info(env.icons_dir),
            "fonts": path_info(env.fonts_dir),
        },
        "tools": {
            "claude": bool(util.which("claude", envs)) or env.claude_settings.exists(),
            "opencode": bool(util.which("opencode", envs)) or env.opencode_plugin.parent.exists(),
            "hermes": bool(util.which("hermes", envs)) or env.hermes_config.exists(),
            "cargo": bool(util.which("cargo", envs)),
            "pkexec": bool(util.which("pkexec", envs)),
        },
        "deps": dep_report,
        "installed": bool(existing_manifest),
        "install": {
            "riceVersion": existing_manifest.get("riceVersion") if existing_manifest else None,
            "installedAt": existing_manifest.get("installedAt") if existing_manifest else None,
            "updatedAt": existing_manifest.get("updatedAt") if existing_manifest else None,
            "components": existing_manifest.get("components") if existing_manifest else None,
            "config": existing_manifest.get("config") if existing_manifest else None,
            "options": existing_manifest.get("options") if existing_manifest else None,
            "performance": existing_manifest.get("performance") if existing_manifest else None,
            "runtimePath": existing_manifest.get("runtimePath") if existing_manifest else None,
        },
        "space": {
            "freeBytes": shutil.disk_usage(str(env.home)).free if env.home.exists() else None,
            "backupDir": str(env.backups_dir),
        },
        "settings": settings_mod.load_settings(env),
        "configMode": ((existing_manifest or {}).get("config") or {}).get("driftwmConfig") if existing_manifest else None,
        "logErrors": log_errors,
        "updateConfig": util.load_json(root / "installer" / "data" / "update.json", {}),
    }


# ---- helpers -----------------------------------------------------------------


def _atomic_copy_tree(src: Path, dst: Path) -> None:
    tmp = dst.parent / f".{dst.name}.tmp-{os.getpid()}"
    if tmp.exists() or tmp.is_symlink():
        util.remove_path(tmp)
    tmp.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, tmp, symlinks=True)
    if dst.is_symlink() or dst.exists():
        util.remove_path(dst)
    os.replace(tmp, dst)


def _deep_copy_json(obj):
    return json.loads(json.dumps(obj))


def merge_json_defaults(existing: dict, defaults: dict, old_defaults: dict | None = None) -> tuple[dict, list[str]]:
    """3-way-ish merge for illogical-impulse config.

    - absent key -> take default
    - present key equal to the previous shipped default -> advance to new default
    - nested dict -> recurse
    - otherwise keep the user's value
    """
    notes: list[str] = []
    out = copy.deepcopy(existing) if isinstance(existing, dict) else {}
    for key, new_val in defaults.items():
        if key not in out:
            out[key] = copy.deepcopy(new_val)
        elif isinstance(new_val, dict) and isinstance(out.get(key), dict):
            old_val = old_defaults.get(key) if isinstance(old_defaults, dict) else None
            merged, n = merge_json_defaults(out[key], new_val, old_val if isinstance(old_val, dict) else None)
            out[key] = merged
            notes.extend(n)
        else:
            if isinstance(old_defaults, dict) and key in old_defaults and out.get(key) == old_defaults[key] and out.get(key) != new_val:
                out[key] = copy.deepcopy(new_val)
                notes.append(f"{key}: shipped default updated")
            # else keep existing user value
    return out, notes


def _add_autostart_entry(text: str, entry: str) -> str:
    doc = toml_merge.validate_toml(text)
    cur = doc.get("autostart", [])
    if not isinstance(cur, list):
        cur = []
        have = set()
    else:
        have = {toml_merge._normalize_autostart(x) for x in cur}
    if toml_merge._normalize_autostart(entry) in have:
        return text
    new = list(cur) + [entry]
    return toml_merge.set_table_value(text, None, "autostart", toml_merge.format_array_multiline(new))


def _patch_kdeglobals_icons(text: str, theme: str = "YAMIS") -> str:
    lines = text.splitlines() if text else []
    out = []
    i = 0
    found = False
    section = None
    while i < len(lines):
        line = lines[i]
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            if section == "Icons" and not found:
                out.append(f"Theme={theme}")
                found = True
            section = stripped[1:-1].strip()
            out.append(line)
        elif section == "Icons" and stripped.startswith("Theme="):
            if not found:
                out.append(f"Theme={theme}")
                found = True
        else:
            out.append(line)
        i += 1
    if not found:
        if "Icons" in [ln.strip()[1:-1].strip() for ln in out if ln.strip().startswith("[") and ln.strip().endswith("]")]:
            # section exists but had no Theme= line; append after its header
            res = []
            inserted = False
            in_icons = False
            for ln in out:
                res.append(ln)
                s = ln.strip()
                if s.startswith("[") and s.endswith("]"):
                    if in_icons and not inserted:
                        res.insert(len(res) - 1, f"Theme={theme}")
                        inserted = True
                    in_icons = s[1:-1].strip() == "Icons"
            if in_icons and not inserted:
                res.append(f"Theme={theme}")
            out = res
        else:
            if out and out[-1].strip() != "":
                out.append("")
            out.append("[Icons]")
            out.append(f"Theme={theme}")
    res = "\n".join(out)
    return res + ("\n" if res and not res.endswith("\n") else "")


def collect_shipped_defaults(env: Env, perf: dict | None) -> dict:
    p = payload_dir()
    ill = util.load_json(p / "rice" / "illogical-impulse.json", {}) or {}
    frag_text = (p / "rice" / "config.merge.toml").read_text(encoding="utf-8")
    frag = toml_merge.validate_toml(frag_text)
    effects = toml_merge._perf_effects(perf or settings_mod.PRESETS["frosted"])
    background = {
        "type": "shader",
        "path": f"{env.home}/.config/driftwm-ws/generated/bg-boxes.glsl",
        "animate_fps": int((perf or {}).get("shaderAnimateFps", 30)),
    }
    return {
        "illogical": _deep_copy_json(ill),
        "keybindings": _deep_copy_json(frag.get("keybindings", {})),
        "autostart": list(frag.get("autostart", [])),
        "window_rules": _deep_copy_json(frag.get("window_rules", [])),
        "effects": effects,
        "background": background,
        "perf": _deep_copy_json(perf) if perf else None,
    }


def driftwm_validation_env(env: Env) -> dict:
    """Env for running the driftwm binary against this Env's config.

    The driftwm executable may be a wrapper needing the *real* HOME for its
    binary, while config resolution honors XDG_CONFIG_HOME (the fixture env).
    """
    e = env.shell_env()
    real_home = os.environ.get("DRIFTWM_RICE_REAL_HOME")
    if not real_home:
        try:
            real_home = pwd.getpwuid(os.getuid()).pw_dir
        except Exception:
            real_home = os.environ.get("HOME")
    if real_home:
        e["HOME"] = real_home
    e["XDG_CONFIG_HOME"] = str(env.config_home)
    return e


def _validate_driftwm_config(env: Env, emit=None) -> tuple[bool, str]:
    driftwm = util.which("driftwm", env.shell_env())
    if not driftwm:
        return True, "driftwm binary not found; skipped --check-config"
    venv = driftwm_validation_env(env)
    if not Path(env.driftwm_config).exists():
        return True, "no driftwm config to validate"
    rc, out, err = _cmd_out([driftwm, "--check-config"], env=venv, timeout=20)
    if rc != 0:
        # retry once in case a transient socket/config read error occurred
        time.sleep(0.2)
        rc, out, err = _cmd_out([driftwm, "--check-config"], env=venv, timeout=20)
    if rc != 0:
        return False, (err or out or f"exit {rc}").strip()
    return True, "driftwm --check-config OK"


# ---- quickshell activation ---------------------------------------------------


def parse_qs_instances(text: str) -> list[dict]:
    out = []
    cur = None
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("Instance "):
            if cur:
                out.append(cur)
            cur = {"id": s.split()[1].rstrip(":"), "pid": None, "config": None}
        elif cur is not None and s.startswith("Process ID:"):
            try:
                cur["pid"] = int(s.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif cur is not None and s.startswith("Config path:"):
            cur["config"] = s.split(":", 1)[1].strip()
    if cur:
        out.append(cur)
    return out


def list_qs_instances(env: Env) -> list[dict]:
    qs_bin = util.which("qs", env.shell_env())
    if not qs_bin:
        return []
    try:
        proc = util.run_cmd([qs_bin, "list", "--all"], env=env.shell_env(), timeout=10)
    except Exception:
        return []
    return parse_qs_instances(proc.stdout)


def _instances_for(instances: list[dict], config: str) -> list[dict]:
    needle = f"/quickshell/{config}/shell.qml"
    return [i for i in instances if i.get("config") and i["config"].endswith(needle)]


def _kill_pid(pid: int) -> None:
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.time() + 2.0
    while time.time() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.05)
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def _qs_keep_running(env: Env, config: str) -> bool:
    pgrep = util.which("pgrep")
    if not pgrep:
        return False
    try:
        proc = util.run_cmd([pgrep, "-f", f"qs-keep {config}"], env=env.shell_env(), timeout=5)
        return proc.returncode == 0
    except Exception:
        return False


def _spawn_qs_keep(env: Env, config: str) -> None:
    keep = env.bin_dir / "qs-keep"
    if not keep.exists():
        return
    try:
        subprocess.Popen(
            [str(keep), config],
            env=env.shell_env(),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def _spawn_qs(env: Env, config: str) -> None:
    qs_bin = util.which("qs", env.shell_env())
    if not qs_bin:
        return
    try:
        subprocess.Popen(
            [qs_bin, "-c", config, "-d"],
            env=env.shell_env(),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def _has_wayland_session() -> bool:
    """True when this process can talk to a Wayland compositor.

    Spawning `qs` from an SSH/TTY run fails without WAYLAND_DISPLAY even
    though the user's graphical session (and its qs-keep watchers) is alive.
    """
    return bool(os.environ.get("WAYLAND_DISPLAY") or os.environ.get("WAYLAND_SOCKET"))


def activation_disabled(env: Env, options: dict) -> bool:
    if os.environ.get("DRIFTWM_RICE_NO_RELOAD"):
        return True
    if options.get("reload") is False:
        return True
    return False


def activate_config(env: Env, config: str, emit=None) -> dict:
    """Restart one Quickshell config cleanly and verify it is running."""
    envs = env.shell_env()
    qs_bin = util.which("qs", envs)
    if not qs_bin:
        return {"config": config, "status": "skipped", "detail": "qs not found"}
    shell_qml = env.config_home / "quickshell" / config / "shell.qml"
    if not shell_qml.exists():
        return {"config": config, "status": "skipped", "detail": f"{shell_qml} missing"}

    old = _instances_for(list_qs_instances(env), config)
    for inst in old:
        if inst.get("pid"):
            _kill_pid(inst["pid"])
    # small settle to let the compositor drop old surfaces
    time.sleep(0.15)
    keep_running = _qs_keep_running(env, config)
    if keep_running and not _has_wayland_session():
        # Headless run (SSH/TTY): we cannot spawn Wayland clients ourselves,
        # but the session's qs-keep watcher relaunches the killed instance
        # with the session environment within one 10s poll. Wait for it
        # instead of failing activation — which would roll back a good
        # install just because the updater ran over SSH.
        deadline = time.time() + 14.0
        alive = []
        while time.time() < deadline:
            alive = _instances_for(list_qs_instances(env), config)
            if alive:
                break
            time.sleep(0.25)
        if not alive:
            return {"config": config, "status": "error",
                    "detail": f"{config} not relaunched by qs-keep; check qs logs"}
        # verify it stays alive briefly (parse errors usually exit fast)
        time.sleep(0.7)
        still = _instances_for(list_qs_instances(env), config)
        if not still:
            return {"config": config, "status": "error",
                    "detail": f"{config} started then exited; check qs logs"}
        return {"config": config, "status": "ok", "pid": still[0].get("pid"),
                "detail": "restarted by qs-keep (headless run)"}
    if not keep_running:
        if not _has_wayland_session():
            return {"config": config, "status": "skipped",
                    "detail": "no Wayland session in this environment; shells not restarted"}
        _spawn_qs_keep(env, config)
        deadline = time.time() + 1.5
        spawned = False
        while time.time() < deadline:
            if _instances_for(list_qs_instances(env), config):
                spawned = True
                break
            time.sleep(0.15)
        if not spawned:
            _spawn_qs(env, config)
    else:
        _spawn_qs(env, config)

    deadline = time.time() + 6.0
    alive = []
    while time.time() < deadline:
        alive = _instances_for(list_qs_instances(env), config)
        if alive:
            break
        time.sleep(0.2)
    if not alive:
        return {"config": config, "status": "error",
                "detail": f"{config} did not start; check qs logs"}
    # verify it stays alive briefly (parse errors usually exit fast)
    time.sleep(0.7)
    still = _instances_for(list_qs_instances(env), config)
    if not still:
        return {"config": config, "status": "error",
                "detail": f"{config} started then exited; check qs logs"}
    return {"config": config, "status": "ok",
            "pid": still[0].get("pid"), "detail": "running"}


def activate(env: Env, options: dict, emit=None) -> list[dict]:
    """Restart both Quickshell configs + reload driftwm; raise on shell failure."""
    if activation_disabled(env, options):
        if emit:
            emit("progress", step="activate", status="skipped",
                 message="activation skipped (no live reload requested)")
        return [{"config": "openagentisland", "status": "skipped"},
                {"config": "driftwm-ws", "status": "skipped"}]
    results = []
    # driftwm-ws surfaces first (cheap), then the big shell
    for config in ("driftwm-ws", "openagentisland"):
        if emit:
            emit("progress", step="activate", status="running",
                 message=f"restarting {config}...")
        res = activate_config(env, config, emit)
        results.append(res)
        if emit:
            emit("log", level="info" if res["status"] == "ok" else "warning",
                 message=f"{config}: {res['status']} ({res.get('detail', '')})")
        if res["status"] == "error":
            # verify via qs list and logs; fail hard so install can roll back
            raise ActivationError(f"{config} failed to start after install: {res.get('detail')}")
    settings_mod.reload_driftwm(env, emit)
    return results


# ---- install steps -----------------------------------------------------------


def _load_bridge_choice(options: dict, env: Env) -> dict:
    b = options["components"].get("agentBridge", False)
    if isinstance(b, bool):
        return {
            "enable": b,
            "claude": b and env.claude_settings.parent.exists(),
            "opencode": b and env.opencode_plugin.parent.exists(),
            "hermes": b and env.hermes_config.parent.exists(),
        }
    if isinstance(b, dict):
        enable = bool(b.get("enable", True))
        return {
            "enable": enable,
            "claude": enable and bool(b.get("claude", True)),
            "opencode": enable and bool(b.get("opencode", True)),
            "hermes": enable and bool(b.get("hermes", True)),
            "forceClaude": bool(b.get("forceClaude", False)),
        }
    return {"enable": False, "claude": False, "opencode": False, "hermes": False}


def step_install_openagentisland(env: Env, backup: Backup, options: dict, emit=None) -> dict:
    p = payload_dir() / "openagentisland"
    cfg_dir = env.oai_config_dir
    backup.backup_path(cfg_dir)
    _atomic_copy_tree(p / "quickshell", cfg_dir)

    # merge rice defaults into illogical-impulse config (preserve user keys)
    cfg_path = env.illogical_config
    shipped = util.load_json(payload_dir() / "rice" / "illogical-impulse.json", {}) or {}
    old_defaults = None
    old_manifest = options.get("_oldManifest")
    if isinstance(old_manifest, dict) and isinstance(old_manifest.get("defaults"), dict):
        old_defaults = old_manifest["defaults"].get("illogical")
    if cfg_path.exists():
        existing_raw = cfg_path.read_text(encoding="utf-8")
        notes: list[str] = []
        try:
            existing = json.loads(existing_raw)
            if not isinstance(existing, dict):
                raise ValueError("not an object")
        except Exception as e:
            if emit:
                emit("log", level="warning",
                     message=f"existing illogical config was not valid JSON ({e}); backing up and recreating")
            backup.backup_path(cfg_path)
            merged = _deep_copy_json(shipped)
            util.dump_json(merged, cfg_path)
            existing_json_created = True
            notes = ["recreated invalid illogical config from rice defaults"]
        else:
            merged, notes = merge_json_defaults(existing, shipped, old_defaults)
            if merged != existing:
                backup.backup_path(cfg_path)
                util.dump_json(merged, cfg_path)
            else:
                notes = []
            existing_json_created = False
        if emit:
            emit("log", level="info", message=f"illogical-impulse config merged ({len(notes)} changes)")
    else:
        backup.backup_path(cfg_path)
        util.dump_json(_deep_copy_json(shipped), cfg_path)
        notes = ["created illogical-impulse config from rice defaults"]
        existing_json_created = True

    # user calendars are sacred; create an empty template only when absent
    cal_path = env.illogical_calendars
    if not cal_path.exists():
        backup.backup_path(cal_path)
        util.copy_file(payload_dir() / "rice" / "calendars.template.json", cal_path)
        cal_created = True
    else:
        cal_created = False
    return {"dir": str(cfg_dir), "illogicalMerged": True,
            "calendarsCreated": cal_created,
            "configCreated": existing_json_created, "notes": notes}


def step_install_assets(env: Env, backup: Backup, options: dict, emit=None) -> dict:
    comp = options["components"]
    p = payload_dir() / "rice"
    done = {}
    if comp.get("fonts", True):
        backup.backup_path(env.fonts_dir)
        _atomic_copy_tree(p / "fonts", env.fonts_dir)
        done["fonts"] = str(env.fonts_dir)
        fc = util.which("fc-cache", env.shell_env())
        if fc:
            try:
                util.run_cmd([fc, "-f"], env=env.shell_env(), timeout=60)
            except Exception:
                pass
    if comp.get("icons", True):
        backup.backup_path(env.icons_dir)
        _atomic_copy_tree(p / "icons" / "YAMIS", env.icons_dir)
        done["icons"] = str(env.icons_dir)
        kg = env.kdeglobals
        backup.backup_path(kg)
        old = kg.read_text(encoding="utf-8") if kg.exists() else ""
        new = _patch_kdeglobals_icons(old, "YAMIS")
        if new != old:
            util.atomic_write(kg, new)
        done["kdeglobals"] = str(kg)
    # helper scripts always installed with the core rice
    if comp.get("scripts", True):
        scripts = {}
        for name in ("qs-keep", "driftwm-colorpick"):
            src = p / "scripts" / name
            dst = env.bin_dir / name
            if src.exists():
                backup.backup_path(dst)
                util.copy_file(src, dst, mode=0o755)
                scripts[name] = str(dst)
        done["scripts"] = scripts
        # base shader lives in the rice runtime data dir
        backup.backup_path(env.shader_base)
        util.copy_file(p / "shaders" / "blobs.glsl", env.shader_base)
        done["shader"] = str(env.shader_base)
    return done


def _cargo_version_ok(env: Env) -> bool:
    cargo = util.which("cargo", env.shell_env())
    if not cargo:
        return False
    rc, out, err = _cmd_out(["rustc", "-V"], env=env.shell_env())
    if rc != 0:
        return False
    ver = out.replace("rustc ", "").strip()
    try:
        main = ver.split()[0].split("-")[0]
        major, minor = main.split(".")[:2]
        return (int(major), int(minor)) >= (1, 85)
    except Exception:
        return False


def _build_driftwm_ws(env: Env, emit=None) -> Path:
    """Build driftwm-ws from payload source in a temp dir; returns binary path."""
    src_payload = payload_dir() / "driftwm-ws"
    build_root = env.state_dir / "build" / "driftwm-ws"
    if build_root.exists():
        util.remove_path(build_root)
    build_root.mkdir(parents=True, exist_ok=True)
    for item in ("Cargo.toml", "Cargo.lock"):
        if (src_payload / item).exists():
            shutil.copy2(src_payload / item, build_root / item)
    for d in ("src", "driftwm-ws-pallet"):
        shutil.copytree(src_payload / d, build_root / d,
                        ignore=shutil.ignore_patterns("target", ".git"))
    if emit:
        emit("log", level="info", message="building driftwm-ws from source (cargo build --release)...")
    proc = util.run_cmd(["cargo", "build", "--release"], cwd=build_root,
                        env=env.shell_env(), timeout=900)
    if proc.returncode != 0:
        raise InstallError("cargo build failed:\n" + (proc.stderr or proc.stdout or "")[-2000:])
    binp = build_root / "target" / "release" / "driftwm-ws"
    if not binp.exists():
        raise InstallError("cargo build finished without producing target/release/driftwm-ws")
    return binp


def step_install_driftwm_ws(env: Env, backup: Backup, options: dict, emit=None) -> dict:
    p = payload_dir() / "driftwm-ws"
    comp = options["components"]
    warnings = []

    prebuilt = p / "driftwm-ws"
    build_choice = options.get("buildDriftwmWs", "auto")
    binary: Path | None = None
    mode = "binary"
    if build_choice == "binary":
        if prebuilt.exists():
            binary = prebuilt
        else:
            build_choice = "auto"
    if binary is None:
        # auto/source: prefer source build when a capable toolchain exists
        if _cargo_version_ok(env) and build_choice in ("auto", "source"):
            try:
                binary = _build_driftwm_ws(env, emit)
                mode = "source"
            except Exception as e:
                if emit:
                    emit("log", level="warning", message=f"source build failed ({e}); falling back to bundled binary")
                warnings.append(f"source build failed, used bundled binary: {e}")
                binary = prebuilt if prebuilt.exists() else None
                mode = "binary"
        else:
            if build_choice == "source" and emit:
                emit("log", level="warning", message="cargo >= 1.85 not found; using bundled prebuilt binary")
                warnings.append("cargo not found; used bundled prebuilt binary")
            binary = prebuilt if prebuilt.exists() else None
            mode = "binary"
    if binary is None or not binary.exists():
        raise InstallError("no driftwm-ws binary available (no cargo toolchain and no bundled binary)")

    env.bin_dir.mkdir(parents=True, exist_ok=True)
    targets = [
        ("driftwm-ws", binary, 0o755),
        ("driftwm-ws-menu", p / "scripts" / "driftwm-ws-menu", 0o755),
    ]
    if comp.get("sideButtons"):
        targets.append(("driftwm-ws-buttons", p / "scripts" / "driftwm-ws-buttons", 0o755))
    installed = {}
    for name, src, m in targets:
        if not src.exists():
            warnings.append(f"missing {name} in payload; skipped")
            continue
        dst = env.bin_dir / name
        backup.backup_path(dst)
        util.copy_file(src, dst, mode=m)
        installed[name] = str(dst)

    # Quickshell surfaces: replaced wholesale
    backup.backup_path(env.ws_config_dir)
    _atomic_copy_tree(p / "quickshell", env.ws_config_dir)

    # User runtime data under ~/.config/driftwm-ws is preserved (dir backed up
    # as a whole for rollback, but existing files are never overwritten).
    rt = env.driftwm_runtime_config
    backup.backup_path(rt)
    rt.mkdir(parents=True, exist_ok=True)
    created = {}
    ws_json = rt / "workspaces.json"
    if not ws_json.exists():
        util.dump_json({"version": 2, "workspaces": []}, ws_json)
        created["workspaces"] = str(ws_json)
    pallet = rt / "pallet-commands.json"
    if not pallet.exists():
        util.dump_json([], pallet)
        created["pallet"] = str(pallet)
    ws_settings = rt / "settings.json"
    settings_existed = ws_settings.exists()
    settings_raw = ws_settings.read_bytes() if settings_existed else None
    if not settings_existed:
        util.dump_json({"shader_path": str(env.shader_base)}, ws_settings)
        created["settings"] = str(ws_settings)

    # Generate the workspace-overlay shader from the bundled base shader.
    ws_bin = env.bin_dir / "driftwm-ws"
    generated_ok = False
    if ws_bin.exists() and env.shader_base.exists():
        try:
            proc = util.run_cmd([str(ws_bin), "boxes", "sync", str(env.shader_base)],
                                env=env.shell_env(), timeout=30)
            generated_ok = proc.returncode == 0
            if not generated_ok and emit:
                emit("log", level="warning",
                     message="driftwm-ws boxes sync failed: " + (proc.stderr or proc.stdout or "").strip()[:300])
            elif proc.returncode == 0 and emit:
                emit("log", level="info", message=(proc.stdout or "boxes sync ok").strip().splitlines()[-1])
        except Exception as e:
            if emit:
                emit("log", level="warning", message=f"driftwm-ws boxes sync error: {e}")
        # Preserve pre-existing runtime settings byte-for-byte (boxes sync
        # updates shader_path; user data must not be overwritten).
        if settings_existed and settings_raw is not None:
            try:
                current = ws_settings.read_bytes() if ws_settings.exists() else b""
                if current != settings_raw:
                    ws_settings.write_bytes(settings_raw)
            except OSError:
                pass
    elif not ws_bin.exists():
        warnings.append("driftwm-ws binary not installed; overlay shader not generated")
    return {
        "mode": mode,
        "binaries": installed,
        "quickshell": str(env.ws_config_dir),
        "runtimeDir": str(rt),
        "createdData": created,
        "generatedShader": str(env.driftwm_runtime_config / "generated" / "bg-boxes.glsl"),
        "generated": generated_ok,
        "warnings": warnings,
    }


def step_install_driftwm_config(env: Env, backup: Backup, options: dict, perf: dict, emit=None) -> dict:
    comp = options["components"]
    mode = comp["driftwmConfig"]
    cfg_path = env.driftwm_config
    res = {"mode": mode, "path": str(cfg_path), "changed": False,
           "conflicts": [], "notes": [], "validated": None, "warning": None}
    if mode == "skip":
        res["notes"] = ["driftwm config skipped (left untouched)"]
        return res
    cfg = options["config"]
    p = payload_dir() / "rice"
    existing = cfg_path.read_text(encoding="utf-8") if cfg_path.exists() else None
    old_manifest = options.get("_oldManifest")
    # Replace is an install-time choice. Re-rendering the template over the
    # config on every update would silently wipe everything the user added
    # since (outputs, rules, binds, comments) — on update the user's config
    # is authoritative and rice-owned keys advance via the 3-way merge.
    if options.get("update") and mode == "replace":
        mode = "merge"
        res["notes"].append("replace was recorded at install time; update merged rice-owned keys instead of re-rendering the template")
    prev_keys = prev_effects = prev_background = None
    if isinstance(old_manifest, dict):
        prev_defaults = old_manifest.get("defaults") or {}
        if options.get("update"):
            prev_keys = prev_defaults.get("keybindings")
            prev_effects = prev_defaults.get("effects")
            prev_background = prev_defaults.get("background")
    if mode == "replace" or existing is None or not existing.strip():
        template = (p / "config.toml.in").read_text(encoding="utf-8")
        new_text = toml_merge.replace_config(template, str(env.home), perf)
        notes = ["full shipped rice config rendered"]
        conflicts = []
        if options["components"].get("sideButtons"):
            new_text = _add_autostart_entry(new_text, "~/.local/bin/driftwm-ws-buttons &")
    else:
        fragment = (p / "config.merge.toml").read_text(encoding="utf-8")
        try:
            merged = toml_merge.merge_config(
                existing, fragment, home=str(env.home), perf=perf,
                apply_performance=bool(cfg.get("applyPerformance", True)),
                apply_background=bool(cfg.get("applyBackground", True)),
                keybindings=bool(cfg.get("keybindings", True)),
                autostart=bool(cfg.get("autostart", True)),
                blur_window_rules=bool(cfg.get("blurWindowRules", True)),
                overwrite_conflicts=cfg.get("overwriteConflicts", []),
                previous_shipped_keys=prev_keys,
                previous_shipped_effects=prev_effects,
                previous_shipped_background=prev_background,
            )
        except toml_merge.ConfigError as e:
            raise InstallError(f"existing driftwm config is not valid TOML ({e}); choose Replace or fix it first")
        new_text = merged.text
        notes = merged.notes
        conflicts = merged.conflicts
        if options["components"].get("sideButtons"):
            new_text = _add_autostart_entry(new_text, "~/.local/bin/driftwm-ws-buttons &")
    res["conflicts"] = conflicts
    res["notes"] = notes
    if existing == new_text:
        res["validated"] = True
        return res
    backup.backup_path(cfg_path)
    if existing is not None:
        # convenience timestamped copy next to config for the user
        stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
        conv = cfg_path.with_name(f"config.toml.bak-{stamp}")
        try:
            if not conv.exists():
                backup.record_absent(conv)
            util.copy_file(cfg_path, conv)
        except OSError:
            pass
    util.atomic_write(cfg_path, new_text)
    ok, detail = _validate_driftwm_config(env, emit)
    if not ok:
        # restore original config automatically
        if existing is None:
            try:
                cfg_path.unlink()
            except OSError:
                pass
        else:
            util.atomic_write(cfg_path, existing)
        raise InstallError(f"driftwm --check-config rejected the merged config; original restored:\n{detail}")
    res["changed"] = True
    res["validated"] = True
    if emit:
        for c in conflicts:
            emit("log", level="warning", message=(
                f"keybinding conflict skipped: {c['key']} = {c['existing']!r} (rice ships {c['shipped']!r})"
                if c["type"] == "keybinding" else
                f"window rule conflict skipped: app_id={c['app_id']}"))
    return res


def step_install_bridge(env: Env, backup: Backup, options: dict, emit=None) -> dict:
    choice = _load_bridge_choice(options, env)
    if not choice.get("enable"):
        return {"enabled": False, "runtime": None, "warnings": []}
    p = payload_dir() / "openagentisland" / "bridge"
    backup.backup_path(env.bridge_dir)
    _atomic_copy_tree(p, env.bridge_dir)
    result = {"enabled": True, "runtime": str(env.bridge_dir), "claude": None,
              "opencode": None, "hermes": None, "warnings": []}
    py = util.which("python3", env.shell_env()) or "python3"
    envs = env.shell_env()

    def _new_files(parent: Path, suffix_marker: str, before: set[str]) -> list[Path]:
        if not parent.is_dir():
            return []
        out = []
        for p in parent.iterdir():
            if p.name not in before and suffix_marker in p.name:
                out.append(p)
        return out

    if choice.get("claude"):
        backup.backup_path(env.claude_settings)
        claude_before = {x.name for x in env.claude_settings.parent.iterdir()} if env.claude_settings.parent.is_dir() else set()
        proc = util.run_cmd([py, str(env.bridge_dir / "install-hooks.py"), "enable"],
                            env=envs, timeout=30)
        for extra in _new_files(env.claude_settings.parent, "settings.json.bak-", claude_before):
            backup.record_absent(extra)
        if proc.returncode != 0:
            result["warnings"].append("Claude hook install failed: " + (proc.stderr or proc.stdout).strip())
            result["claude"] = {"ok": False, "output": (proc.stderr or proc.stdout).strip()}
        else:
            result["claude"] = {"ok": True, "output": proc.stdout.strip()}

    if choice.get("opencode"):
        backup.backup_path(env.opencode_plugin)
        oc_before = {x.name for x in env.opencode_plugin.parent.iterdir()} if env.opencode_plugin.parent.is_dir() else set()
        proc = util.run_cmd([py, str(env.bridge_dir / "install-opencode-plugin.py"), "install"],
                            env=envs, timeout=30)
        for extra in _new_files(env.opencode_plugin.parent, "oai-island.js.bak-", oc_before):
            backup.record_absent(extra)
        if proc.returncode != 0:
            result["warnings"].append("OpenCode plugin install failed: " + (proc.stderr or proc.stdout).strip())
            result["opencode"] = {"ok": False, "output": (proc.stderr or proc.stdout).strip()}
        else:
            result["opencode"] = {"ok": True, "output": proc.stdout.strip()}

    if choice.get("hermes") and env.hermes_config.exists():
        text = env.hermes_config.read_text(encoding="utf-8", errors="replace")
        if "oai_hook.py" in text:
            result["hermes"] = {"ok": True, "detail": "Hermes hooks already reference oai_hook.py; left untouched"}
        else:
            snippet = env.installer_cfg_dir / "hermes-hooks.yaml"
            backup.backup_path(snippet)
            hook = f"python3 {env.bridge_dir / 'oai_hook.py'} status"
            perm = f"python3 {env.bridge_dir / 'oai_hook.py'} permission"
            snippet_text = (
                "# driftwm-rice: add these entries under `hooks:` in ~/.hermes/config.yaml\n"
                "# (existing Hermes config was left untouched).\n"
                "hooks:\n"
                "  on_session_start:\n"
                f"    - command: {hook}\n      timeout: 10\n"
                "  pre_llm_call:\n"
                f"    - command: {hook}\n      timeout: 10\n"
                "  post_tool_call:\n"
                f"    - command: {hook}\n      timeout: 10\n"
                "  on_session_end:\n"
                f"    - command: {hook}\n      timeout: 10\n"
                "  on_session_finalize:\n"
                f"    - command: {hook}\n      timeout: 10\n"
                "  pre_tool_call:\n"
                "    - matcher: terminal|write_file|patch\n"
                f"      command: {perm}\n      timeout: 120\n"
            )
            util.atomic_write(snippet, snippet_text)
            result["hermes"] = {
                "ok": True, "snippet": str(snippet),
                "detail": "Hermes config detected without oai_hook.py entries; merge the generated snippet",
            }
            result["warnings"].append(
                f"Hermes config found: merge {snippet} into ~/.hermes/config.yaml (left untouched)")
    elif choice.get("hermes"):
        result["hermes"] = {"ok": True, "detail": "Hermes runtime installed (no ~/.hermes/config.yaml found)"}
    return result


def _copy_release_tree(src: Path, dst: Path) -> None:
    """Copy the shippable release content from app_root into a runtime release."""
    def ignore(directory, names):
        return [n for n in names if n in ("__pycache__",) or n.endswith(".pyc")]

    dst.mkdir(parents=True, exist_ok=True)
    for name in ("installer", "payload", "launcher"):
        s = src / name
        if s.exists():
            shutil.copytree(s, dst / name, symlinks=True, ignore=ignore, dirs_exist_ok=True)
    for name in ("install.sh", "README.md", "CHANGELOG.md"):
        s = src / name
        if s.exists():
            shutil.copy2(s, dst / name)
    for rel, mode in (("install.sh", 0o755), ("launcher/driftwm-rice", 0o755)):
        p = dst / rel
        if p.exists():
            try:
                os.chmod(p, mode)
            except OSError:
                pass


def step_install_runtime(env: Env, backup: Backup, options: dict, emit=None) -> dict:
    version = load_version().get("riceVersion", "0.0.0")
    root = app_root()
    rel_dir = env.releases_dir / version
    current = env.current_link
    env.releases_dir.mkdir(parents=True, exist_ok=True)
    same = False
    try:
        same = rel_dir.exists() and root.resolve() == rel_dir.resolve()
    except OSError:
        same = False
    if not same:
        staging = env.releases_dir / f".staging-{version}-{os.getpid()}"
        if staging.exists():
            util.remove_path(staging)
        _copy_release_tree(root, staging)
        backup.backup_path(rel_dir)
        if rel_dir.exists() or rel_dir.is_symlink():
            util.remove_path(rel_dir)
        os.replace(staging, rel_dir)
    backup.backup_path(current)
    tmp_link = env.releases_dir / f".current-{os.getpid()}"
    if tmp_link.exists() or tmp_link.is_symlink():
        tmp_link.unlink()
    os.symlink(str(rel_dir), tmp_link)
    os.replace(tmp_link, current)
    launcher_src = root / "launcher" / "driftwm-rice"
    if launcher_src.exists():
        backup.backup_path(env.launcher_path)
        util.copy_file(launcher_src, env.launcher_path, mode=0o755)
    return {"release": str(rel_dir), "current": str(current), "version": version,
            "launcher": str(env.launcher_path), "skippedCopy": same}


# ---- plan --------------------------------------------------------------------


def plan(env: Env, options: dict) -> dict:
    options = normalize_options(options)
    comp = options["components"]
    cfg = options["config"]
    perf = effective_perf(env, options)
    actions = []
    warnings = []
    conflicts = detect_config_conflicts(env, options)
    backups = []
    files = []

    def add(step, title, items, status="planned"):
        actions.append({"step": step, "title": title, "status": status,
                        "items": items})

    preflight = []
    if os.geteuid() == 0:
        preflight.append("Running as root is refused; run as your normal user")
    if not Path("/etc/arch-release").exists() and not util.which("pacman"):
        preflight.append("Not an Arch-family system (pacman not found); package installation unavailable")
    if not util.which("driftwm", env.shell_env()):
        preflight.append("driftwm not found in PATH (existing driftwm install required)")
    if not util.which("qs", env.shell_env()):
        preflight.append("quickshell not installed (install.sh boots it; dependencies page can install)")
    add("preflight", "Preflight checks",
        preflight or ["Target Arch-family + driftwm; not root", "quickshell available"],
        "warning" if preflight else "ok")

    if options.get("packages"):
        add("packages", "Install packages",
            [f"pkexec pacman -S --needed {' '.join(options['packages'])}"])
    if comp["openagentisland"]:
        items = [f"Replace {env.oai_config_dir} (real directory; existing backed up)",
                 f"Merge rice defaults into {env.illogical_config} (user keys preserved)",
                 f"Keep {env.illogical_calendars} untouched; create empty template only if absent"]
        add("openagentisland", "OpenAgentIsland shell", items)
        files += [str(env.oai_config_dir), str(env.illogical_config)]
        backups.append(str(env.oai_config_dir))
    if comp["riceAssets"] or comp["icons"] or comp["fonts"] or comp["scripts"]:
        items = []
        if comp.get("fonts", True):
            items.append(f"Install bundled fonts -> {env.fonts_dir}")
        if comp.get("icons", True):
            items.append(f"Install YAMIS icon theme -> {env.icons_dir}")
            items.append(f"Set [Icons] Theme=YAMIS in {env.kdeglobals}")
        if comp.get("scripts", True):
            items.append(f"Install qs-keep, driftwm-colorpick -> {env.bin_dir}")
            items.append(f"Install base shader -> {env.shader_base}")
        add("riceAssets", "Rice assets (icons, fonts, helper scripts)", items)
    if comp["driftwmWs"]:
        mode = options.get("buildDriftwmWs", "auto")
        items = [
            f"Install driftwm-ws binary + menu ({'source build' if mode in ('auto', 'source') else 'bundled binary'}) -> {env.bin_dir}",
            f"Replace {env.ws_config_dir} Quickshell surfaces (existing backed up)",
            f"Preserve runtime data in {env.driftwm_runtime_config} (workspaces, pallet commands, settings)",
            "Generate workspace overlay shader from bundled blobs.glsl",
        ]
        if comp.get("sideButtons"):
            items.append("Install optional mouse side-button bridge (needs input group + /dev/uinput)")
        add("driftwmWs", "driftwm-ws plugin", items)
        files.append(str(env.ws_config_dir))
    if comp["agentBridge"] and _load_bridge_choice(options, env).get("enable"):
        b = _load_bridge_choice(options, env)
        items = [f"Install bridge runtime -> {env.bridge_dir}"]
        if b.get("claude"):
            items.append(f"Enable Claude Code hooks in {env.claude_settings} (backed up, reversible)")
        if b.get("opencode"):
            items.append(f"Install OpenCode plugin -> {env.opencode_plugin} (backed up)")
        if b.get("hermes"):
            items.append(f"Hermes hook runtime ({env.hermes_config if env.hermes_config.exists() else 'no config found'}; existing config never clobbered)")
        add("agentBridge", "Agent bridge hooks", items)
    mode = comp["driftwmConfig"]
    if mode == "merge":
        items = ["Back up config.toml, merge rice-owned keys only (comments preserved)"]
        if cfg.get("applyPerformance", True):
            items.append(f"Set [effects] blur_radius={perf['blurRadius']}, blur_strength={perf['blurStrength']}, animate_blur_fps={perf['blurFps']}")
        if cfg.get("applyBackground", True):
            items.append(f"Set [background] shader -> {env.driftwm_runtime_config}/generated/bg-boxes.glsl, animate_fps={perf['shaderAnimateFps']}")
        if cfg.get("keybindings", True):
            items.append("Add rice + generic desktop keybindings (existing differing binds left untouched)")
        if cfg.get("autostart", True):
            items.append("Add qs-keep autostart entries (deduped)")
        if cfg.get("blurWindowRules", True):
            items.append("Add blur window rules for foot, kitty, zen")
        if conflicts:
            items.append(f"{len(conflicts)} conflict(s) will be reported and skipped")
        add("driftwmConfig", "driftwm config (merge)", items)
        files.append(str(env.driftwm_config))
    elif mode == "replace":
        add("driftwmConfig", "driftwm config (replace with shipped rice config)",
            ["Back up config.toml", "Write generic rice config (no personal outputs/rules)",
             "Validate with driftwm --check-config; auto-restore on failure"])
        files.append(str(env.driftwm_config))
        warnings.append("Replace discards personal outputs, keybindings and window rules (backup kept)")
    else:
        add("driftwmConfig", "driftwm config", ["Skip — leave driftwm config untouched"], "skipped")
    if comp["performance"]:
        add("performance", "Performance / frost settings",
            [f"Write {env.settings_path}: frost={'on' if perf['frostedGlass'] else 'off'}, "
             f"shader={perf['shaderAnimateFps']}fps, blur={perf['blurFps']}fps, "
             f"agents={perf['agentAnimations']}",
             "Update driftwm [effects]/[background] + validate + reload"])
    if comp["runtime"]:
        ver = load_version().get("riceVersion", "?")
        add("runtime", "Installer runtime + launcher",
            [f"Install release -> {env.releases_dir / ver}",
             f"Point {env.current_link} -> releases/{ver}",
             f"Install launcher -> {env.launcher_path}"])
    if not activation_disabled(env, options):
        add("activate", "Restart Quickshell shells + reload driftwm",
            ["Restart driftwm-ws and openagentisland via qs + qs-keep",
             "Reload driftwm config over IPC", "Rollback automatically if a shell fails to start"])
    else:
        add("activate", "Restart shells", ["Skipped (no reload requested)"], "skipped")

    return {
        "options": options,
        "performance": perf,
        "actions": actions,
        "conflicts": conflicts,
        "configDiff": preview_config_diff(env, options),
        "warnings": warnings,
        "backupDir": str(env.backups_dir),
        "files": sorted(set(files)),
        "deps": deps.check_all(installer_dir()),
        "note": settings_mod.NOTE,
    }


# ---- install -----------------------------------------------------------------


def _verify_after_install(env: Env, options: dict, result: dict) -> list[str]:
    warnings = []
    comp = options["components"]
    if comp.get("openagentisland") and not (env.oai_config_dir / "shell.qml").exists():
        warnings.append("openagentisland shell.qml missing after install")
    if comp.get("driftwmWs"):
        if not (env.bin_dir / "driftwm-ws").exists():
            warnings.append("driftwm-ws binary missing after install")
        if not (env.ws_config_dir / "shell.qml").exists():
            warnings.append("driftwm-ws quickshell config missing after install")
    if comp["driftwmConfig"] != "skip":
        ok, detail = _validate_driftwm_config(env)
        if not ok:
            warnings.append(f"driftwm --check-config: {detail}")
    return warnings


def install(env: Env, raw_options: dict, *, update_mode: bool = False, emit=None) -> dict:
    def ev(name, **kw):
        if emit:
            emit(name, **kw)

    options = normalize_options(raw_options)
    if update_mode:
        options["update"] = True
    if os.geteuid() == 0:
        raise InstallError("refusing to run as root; run the installer as your normal user")
    old_manifest = None
    if options.get("fromManifest"):
        old_manifest = util.load_json(Path(options["fromManifest"]), None)
        if not isinstance(old_manifest, dict):
            raise InstallError(f"previous manifest not readable: {options['fromManifest']}")
    elif options.get("update"):
        old_manifest = load_install_manifest(env)
    if isinstance(old_manifest, dict):
        options["_oldManifest"] = old_manifest

    comp = options["components"]
    perf = effective_perf(env, options, existing_settings=settings_mod.load_settings(env) if options.get("update") else None)
    if comp.get("performance", True) and options.get("performance") is not None:
        # compute final settings from options (preserving existing keys)
        final_settings = (
            settings_mod.settings_from_options({"performance": options["performance"]}, env)
            if not options.get("update") else settings_mod.load_settings(env)
        )
    else:
        final_settings = settings_mod.load_settings(env)

    ev("progress", step="start", status="running", pct=0,
       message="Preparing install" if not update_mode else "Preparing update")
    backup = Backup(env)
    result = {
        "ok": False,
        "update": bool(options.get("update")),
        "backupId": backup.id,
        "backupDir": str(backup.dir),
        "steps": {},
        "warnings": [],
        "conflicts": [],
        "performance": perf,
        "settings": final_settings,
        "activated": [],
    }
    log_path = env.state_dir / "install.log"
    log_handle = None
    try:
        env.state_dir.mkdir(parents=True, exist_ok=True)
        log_handle = open(log_path, "a", encoding="utf-8")
        log_handle.write(f"\n=== driftwm-rice install {util.now_iso()} backup={backup.id} ===\n")
        log_handle.flush()
    except OSError:
        log_handle = None

    def finish_log(line: str):
        if log_handle:
            try:
                log_handle.write(line + "\n")
                log_handle.flush()
            except OSError:
                pass

    try:
        # backup previous manifest so rollback can restore it
        if env.manifest_path.exists():
            backup.backup_path(env.manifest_path)
        if old_manifest is not None:
            try:
                util.dump_json(old_manifest, backup.dir / "previous-manifest.json")
            except OSError:
                pass

        # ordered, idempotent migrations (each run once, recorded in state)
        try:
            result["migrations"] = migrations.run_migrations(
                env, backup=backup, emit=ev)
        except Exception as e:
            raise InstallError(f"migration failed: {e}") from e

        # install packages if requested (GUI / CLI --packages)
        pkgs = options.get("packages") or []
        if pkgs:
            ev("progress", step="packages", status="running", message=f"Installing packages: {' '.join(pkgs)}")
            deps.install_packages(pkgs, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["packages"] = {"installed": pkgs}
        ev("progress", step="packages", status="done", message="Package step complete")

        # 1. openagentisland
        if comp["openagentisland"]:
            ev("progress", step="openagentisland", status="running",
               message="Installing OpenAgentIsland shell (backing up existing)...")
            r = step_install_openagentisland(env, backup, options, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["openagentisland"] = r
            finish_log(f"openagentisland: {r}")
            ev("progress", step="openagentisland", status="done",
               message="OpenAgentIsland installed")
        else:
            ev("progress", step="openagentisland", status="skipped", message="Skipped (not selected)")

        # 2. assets / scripts
        if comp["riceAssets"] or comp["icons"] or comp["fonts"] or comp["scripts"]:
            ev("progress", step="riceAssets", status="running",
               message="Installing rice assets (fonts, icons, scripts)...")
            r = step_install_assets(env, backup, options, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["riceAssets"] = r
            finish_log(f"riceAssets: {r}")
            ev("progress", step="riceAssets", status="done", message="Rice assets installed")
        else:
            ev("progress", step="riceAssets", status="skipped", message="Skipped (not selected)")

        # 3. driftwm-ws
        if comp["driftwmWs"]:
            ev("progress", step="driftwmWs", status="running",
               message="Installing driftwm-ws plugin and Quickshell surfaces...")
            r = step_install_driftwm_ws(env, backup, options, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["driftwmWs"] = r
            result["warnings"].extend(r.get("warnings", []))
            finish_log(f"driftwmWs: {r}")
            ev("progress", step="driftwmWs", status="done",
               message=f"driftwm-ws installed ({r['mode']})")
        else:
            ev("progress", step="driftwmWs", status="skipped", message="Skipped (not selected)")

        # 4. agent bridge
        if comp["agentBridge"] and _load_bridge_choice(options, env).get("enable"):
            ev("progress", step="agentBridge", status="running",
               message="Installing agent bridge hooks...")
            r = step_install_bridge(env, backup, options, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["agentBridge"] = r
            result["warnings"].extend(r.get("warnings", []))
            finish_log(f"agentBridge: {r}")
            ev("progress", step="agentBridge", status="done" if r.get("enabled") else "skipped",
               message="Agent bridge processed")
        else:
            ev("progress", step="agentBridge", status="skipped", message="Skipped (not selected)")

        # 5. driftwm config
        ev("progress", step="driftwmConfig", status="running",
           message=f"Driftwm config: {comp['driftwmConfig']}")
        r = step_install_driftwm_config(env, backup, options, perf, emit=lambda n, **kw: ev(n, **kw))
        result["steps"]["driftwmConfig"] = r
        result["conflicts"] = r.get("conflicts", [])
        if r.get("warning"):
            result["warnings"].append(r["warning"])
        finish_log(f"driftwmConfig: mode={r['mode']} changed={r['changed']} conflicts={len(r['conflicts'])}")
        ev("progress", step="driftwmConfig", status="done" if comp["driftwmConfig"] != "skip" else "skipped",
           message=("driftwm config updated" if r.get("changed") else
                    ("driftwm config skipped" if comp["driftwmConfig"] == "skip" else "driftwm config already up to date")))

        # 6. performance settings (settings.json only; driftwm effects/background
        # were already merged in step 5 respecting the config mode/sub-options)
        if comp.get("performance", True):
            ev("progress", step="performance", status="running",
               message="Applying performance / frost settings...")
            if options.get("update") and env.settings_path.exists():
                # preserve the user's current settings.json verbatim
                r = {"settings": final_settings,
                     "preset": settings_mod.detect_preset(final_settings),
                     "driftwm": {"path": str(env.driftwm_config), "changed": False},
                     "warnings": [], "preserved": True}
            else:
                backup.backup_path(env.settings_path)
                settings_mod.save_settings(env, final_settings)
                r = {"settings": final_settings,
                     "preset": settings_mod.detect_preset(final_settings),
                     "driftwm": {"path": str(env.driftwm_config), "changed": False},
                     "warnings": [], "preserved": bool(options.get("update"))}
                if emit:
                    emit("log", level="info",
                         message=f"performance settings written ({r['preset']}): "
                                 f"frost={'on' if final_settings.get('frostedGlass') else 'off'}, "
                                 f"shader={final_settings.get('shaderAnimateFps')}fps, "
                                 f"blur={final_settings.get('blurFps')}fps")
            result["steps"]["performance"] = r
            result["settings"] = r.get("settings", final_settings)
            result["warnings"].extend(r.get("warnings", []))
            ev("progress", step="performance", status="done",
               message=f"Performance applied: {'frosted' if result['settings'].get('frostedGlass') else 'solid'} preset")
        else:
            # settings file still written if missing? only when selected
            ev("progress", step="performance", status="skipped", message="Skipped (not selected)")

        # 7. runtime + launcher
        if comp["runtime"]:
            ev("progress", step="runtime", status="running",
               message="Installing installer runtime + launcher...")
            r = step_install_runtime(env, backup, options, emit=lambda n, **kw: ev(n, **kw))
            result["steps"]["runtime"] = r
            finish_log(f"runtime: {r}")
            ev("progress", step="runtime", status="done",
               message=f"Runtime installed: {r['release']}")
        else:
            ev("progress", step="runtime", status="skipped", message="Skipped (not selected)")

        # 8. write manifest BEFORE activation? activation fallback must
        # restore backup including old manifest; write after activation
        # would miss manifest in backup if not needed. Activation can fail and
        # rollback restores all backups; write manifest before activation so
        # status is available; backup already captured old manifest.
        pm = load_payload_manifest()
        version = load_version()
        defaults = collect_shipped_defaults(env, perf)
        previous_info = None
        release_dir = result["steps"].get("runtime", {}).get("release")
        if old_manifest is not None:
            old_copy = copy.deepcopy(old_manifest)
            old_copy.pop("previous", None)  # avoid unbounded nesting
            old_copy["previous"] = None
            previous_info = {
                "riceVersion": old_manifest.get("riceVersion"),
                "installedAt": old_manifest.get("installedAt"),
                "backupId": old_manifest.get("backupId"),
                "runtimePath": old_manifest.get("runtimePath"),
                "manifest": old_copy,
            }
        manifest = {
            "schema": 1,
            "riceVersion": version.get("riceVersion"),
            "installedAt": (old_manifest or {}).get("installedAt") or util.now_iso(),
            "updatedAt": util.now_iso(),
            "backupId": backup.id,
            "backupDir": str(backup.dir),
            "completed": False,
            "payload": {
                "riceVersion": pm.get("riceVersion"),
                "sources": pm.get("sources"),
                "components": pm.get("components"),
                "defaultsSha": pm.get("defaultsSha"),
                "manifestHash": util.sha256_file(payload_dir() / "manifest.json"),
            },
            "components": comp,
            "config": options["config"],
            "options": {k: v for k, v in options.items()
                        if not k.startswith("_")
                        and k not in ("update", "fromManifest", "packages")},
            "performance": {
                **perf,
                "preset": settings_mod.detect_preset(result["settings"]),
            },
            "defaults": defaults,
            "runtimePath": release_dir,
            "migrationsApplied": migrations.applied(env) or result.get("migrations", []),
            "previous": previous_info,
            "steps": result["steps"],
        }
        if env.manifest_path.exists():
            util.dump_json(manifest, env.manifest_path)
        else:
            backup.backup_path(env.manifest_path)  # records absent
            util.dump_json(manifest, env.manifest_path)

        # 9. activation + verify (auto-rollback on failure)
        if not activation_disabled(env, options):
            ev("progress", step="activate", status="running", message="Restarting shells and reloading driftwm...")
            try:
                acts = activate(env, options, emit=lambda n, **kw: ev(n, **kw))
                result["activated"] = acts
                for a in acts:
                    if a.get("status") == "error":
                        raise ActivationError(a.get("detail", "shell failed"))
            except Exception as e:
                finish_log(f"activation failed: {e}")
                ev("log", level="error", message=f"activation failed: {e}; rolling back")
                backup.restore()
                emit_event = ev
                emit_event("progress", step="rollback", status="running",
                           message="Activation failed — backup restored automatically")
                # restart old shells again after restoring files
                try:
                    activate(env, {**options, "reload": True}, emit=None)
                except Exception:
                    pass
                emit_event("progress", step="rollback", status="done",
                           message="Rollback complete; previous state restored")
                wrapped = InstallError(f"activation failed and was rolled back: {e}")
                wrapped._driftwm_rolled_back = True  # type: ignore[attr-defined]
                raise wrapped
            ev("progress", step="activate", status="done", message="Shells restarted cleanly")
        else:
            ev("progress", step="activate", status="skipped", message="Activation skipped (no live reload)")

        verify_warnings = _verify_after_install(env, options, result)
        result["warnings"].extend(verify_warnings)
        result["warnings"] = list(dict.fromkeys(result["warnings"]))
        result["ok"] = True
        result["manifest"] = manifest
        result["riceVersion"] = manifest["riceVersion"]
        manifest["completed"] = True
        util.dump_json(manifest, env.manifest_path)
        try:
            prune_backups(env)
        except Exception:
            pass
        ev("progress", step="verify", status="done", message="Post-install checks complete")
        finish_log(f"install ok version={manifest['riceVersion']} warnings={result['warnings']}")
        ev("result", **result)
        return result
    except Exception as e:
        # if we have not restored yet, roll back everything
        if not isinstance(e, ActivationError) or True:
            # ensure rollback only once (activation failure already restored)
            if not getattr(e, "_driftwm_rolled_back", False):
                finish_log(f"install failed: {e}")
                try:
                    backup.restore()
                    msg = "backup restored automatically"
                except Exception as re:
                    msg = f"rollback restore error: {re}"
                ev("log", level="error", message=f"{e} — {msg}")
        ev("result", ok=False, error=str(e), backupId=backup.id,
           backupDir=str(backup.dir), steps=result["steps"],
           warnings=result["warnings"], conflicts=result["conflicts"])
        raise
    finally:
        if log_handle:
            try:
                log_handle.close()
            except OSError:
                pass


# ---- apply-performance command ------------------------------------------------


def cmd_apply_performance(env: Env, options: dict, emit) -> dict:
    options = options or {}
    reload_live = bool(options.get("reload", True)) and not activation_disabled(env, options)
    backup = Backup(env)
    if env.manifest_path.exists():
        # don't touch manifest; just use backup dir for config restore metadata
        pass
    try:
        r = settings_mod.apply_performance(
            env, {"performance": options.get("performance", options.get("settings", {}))},
            reload=reload_live, emit=emit, backup=backup)
        # if a live shell restart is needed for blur region changes? RiceSettings
        # watches settings.json directly; no restart required.
        emit("result", ok=True, **r)
        return r
    except Exception as e:
        backup.restore()
        emit("result", ok=False, error=str(e))
        raise


# ---- rollback / uninstall ------------------------------------------------------


def rollback(env: Env, *, backup_id: str | None = None, reload: bool = True, emit=None) -> dict:
    def ev(name, **kw):
        if emit:
            emit(name, **kw)

    manifest = load_install_manifest(env)
    if backup_id is None:
        if not manifest:
            raise InstallError("nothing to roll back (no install manifest)")
        backup_id = manifest.get("backupId")
        version = manifest.get("riceVersion")
        prev = manifest.get("previous") or {}
        if not backup_id:
            raise InstallError("install manifest has no backupId")
    else:
        version = None
        prev = {}
    backup = load_backup(env, backup_id)
    if backup is None:
        raise InstallError(f"backup {backup_id} not found")
    ev("progress", step="rollback", status="running", message=f"Restoring backup {backup_id}...")
    msgs = backup.restore()
    ev("log", level="info", message=f"rollback restored {len(msgs)} path(s)")
    # after restore, the previous manifest (if any) is back; ensure current
    # symlink points where the restored manifest expects if not backed up
    restored_manifest = load_install_manifest(env)
    if restored_manifest:
        rp = restored_manifest.get("runtimePath")
        if rp and Path(rp).exists():
            rel = Path(rp)
            tmp = env.releases_dir / f".current-rb-{os.getpid()}"
            env.releases_dir.mkdir(parents=True, exist_ok=True)
            if tmp.exists() or tmp.is_symlink():
                tmp.unlink()
            os.symlink(str(rel), tmp)
            os.replace(tmp, env.current_link)
            ev("progress", step="activate", status="running", message="Restarting shells on restored version...")
            if reload and not os.environ.get("DRIFTWM_RICE_NO_RELOAD"):
                try:
                    activate(env, {"reload": True}, emit=emit)
                except Exception as e:
                    ev("log", level="warning", message=f"shell restart after rollback failed: {e}")
    ev("progress", step="rollback", status="done", message="Rollback complete")
    res = {
        "ok": True,
        "backupId": backup_id,
        "restoredMessages": msgs,
        "restoredManifest": restored_manifest,
        "rolledBackVersion": version,
        "previousVersion": (prev or {}).get("riceVersion"),
    }
    emit and emit("result", **res)
    return res


def initial_manifest(manifest: dict | None) -> dict:
    cur = manifest or {}
    seen = set()
    while isinstance(cur.get("previous"), dict):
        pm = cur["previous"].get("manifest")
        if not isinstance(pm, dict) or id(pm) in seen:
            break
        seen.add(id(pm))
        cur = pm
    return cur


def uninstall(env: Env, *, purge_state: bool = False, emit=None) -> dict:
    def ev(name, **kw):
        if emit:
            emit(name, **kw)

    manifest = load_install_manifest(env)
    if not manifest:
        raise InstallError("driftwm-rice is not installed (no manifest)")
    # Uninstall restores the state from before the *first* install.
    backup_id = initial_manifest(manifest).get("backupId") or manifest.get("backupId")
    ev("progress", step="uninstall", status="running", message="Restoring pre-install state...")
    msgs = []
    if backup_id:
        backup = load_backup(env, backup_id)
        if backup:
            msgs = backup.restore()
    # remove runtime dirs left over if not restored as absent
    for p in (env.current_link,):
        if p.is_symlink():
            try:
                p.unlink()
            except OSError:
                pass
    if env.runtime_root.exists():
        util.remove_path(env.runtime_root)
    if env.launcher_path.exists():
        try:
            env.launcher_path.unlink()
        except OSError:
            pass
    try:
        env.manifest_path.unlink()
    except OSError:
        pass
    if purge_state and env.state_dir.exists():
        util.remove_path(env.state_dir)
    res = {"ok": True, "restoredMessages": msgs, "backupId": backup_id}
    ev("progress", step="uninstall", status="done", message="Uninstall complete")
    emit and emit("result", **res)
    return res
