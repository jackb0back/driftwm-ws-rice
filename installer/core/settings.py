"""Performance / frost settings engine for driftwm-rice."""
from __future__ import annotations

import copy
from pathlib import Path

from . import toml_merge, util
from .paths import Env

SCHEMA_VERSION = 1

DEFAULT_SETTINGS = {
    "version": SCHEMA_VERSION,
    "frostedGlass": True,
    "shaderAnimateFps": 30,
    "blurRadius": 4,
    "blurStrength": 0.9,
    "blurFps": 10,
    "agentAnimations": "calm",
    "todoPath": "",
}

PRESETS = {
    "frosted": {
        "frostedGlass": True,
        "shaderAnimateFps": 30,
        "blurRadius": 4,
        "blurStrength": 0.9,
        "blurFps": 10,
        "agentAnimations": "calm",
    },
    "solid": {
        "frostedGlass": False,
        "shaderAnimateFps": 5,
        "blurRadius": 4,
        "blurStrength": 0.9,
        "blurFps": 2,
        "agentAnimations": "calm",
    },
}

NOTE = (
    "On integrated/weak GPUs, frosted glass over an animated shader cost ~40-60% "
    "idle GPU on the dev laptop; on a discrete GPU it should be fine. If it feels "
    "heavy, switch to Solid/Fast or freeze the shader animation (fps 0)."
)


class SettingsError(RuntimeError):
    pass


def clamp_int(v, lo, hi, default):
    try:
        n = int(round(float(v)))
    except (TypeError, ValueError):
        n = default
    return max(lo, min(hi, n))


def normalize_performance(raw: dict | None, preset: str | None = None) -> dict:
    """Return the performance subset of settings, clamped/defaulted."""
    raw = raw or {}
    base = copy.deepcopy(PRESETS.get(preset or "solid", PRESETS["solid"]))
    if preset == "frosted":
        base = copy.deepcopy(PRESETS["frosted"])
    merged = dict(base)
    merged.update({k: v for k, v in raw.items() if v is not None})
    out = {
        "frostedGlass": bool(merged.get("frostedGlass", False)),
        "shaderAnimateFps": clamp_int(merged.get("shaderAnimateFps", 30), 0, 60, 30),
        "blurRadius": clamp_int(merged.get("blurRadius", 4), 0, 16, 4),
        "blurStrength": max(0.0, min(1.0, float(merged.get("blurStrength", 0.9)))),
        "blurFps": clamp_int(merged.get("blurFps", 10), 0, 60, 10),
        "agentAnimations": "normal" if merged.get("agentAnimations") == "normal" else "calm",
    }
    return out


def detect_preset(settings: dict) -> str:
    perf = normalize_performance(settings)
    for name, p in PRESETS.items():
        if all(perf[k] == p[k] for k in p):
            return name
    return "custom"


def load_settings(env: Env) -> dict:
    raw = util.load_json(env.settings_path, None)
    if not isinstance(raw, dict):
        raw = {}
    out = copy.deepcopy(DEFAULT_SETTINGS)
    out.update(raw)
    out["version"] = SCHEMA_VERSION
    return out


def settings_from_options(options: dict, env: Env) -> dict:
    """Merge existing settings with a submitted performance block.

    Existing unrelated keys (todoPath, future user preferences) are preserved.
    """
    existing = load_settings(env) if env.settings_path.exists() else copy.deepcopy(DEFAULT_SETTINGS)
    perf_in = options.get("performance")
    if isinstance(perf_in, str):
        perf_in = {"preset": perf_in}
    if isinstance(perf_in, dict):
        preset = perf_in.get("preset")
        if preset in PRESETS:
            merged_perf = normalize_performance(perf_in, preset)
        else:
            merged_perf = normalize_performance({**existing, **perf_in})
        existing.update(merged_perf)
    existing["version"] = SCHEMA_VERSION
    return existing


def save_settings(env: Env, settings: dict) -> None:
    util.dump_json(settings, env.settings_path)


def apply_performance(
    env: Env,
    options: dict,
    *,
    reload: bool = True,
    emit=None,
    backup=None,
) -> dict:
    """Write settings.json + driftwm [effects]/[background] and reload live.

    Returns a result dict with settings, driftwm patched/validated/reloaded.
    """
    settings = settings_from_options(options, env)
    perf = {k: settings[k] for k in ("frostedGlass", "shaderAnimateFps", "blurRadius",
                                     "blurStrength", "blurFps", "agentAnimations")}
    warnings: list[str] = []

    # driftwm config is edited in place (with backup) only when it exists.
    config_path = env.driftwm_config
    config_result = {"path": str(config_path), "changed": False, "validated": None,
                     "reloaded": False}
    old_config_text = None
    if config_path.exists() and not config_path.is_symlink():
        old_config_text = config_path.read_text(encoding="utf-8")
    elif config_path.is_symlink():
        old_config_text = config_path.read_text(encoding="utf-8")

    if old_config_text is not None:
        try:
            new_text = toml_merge.apply_performance_fields(
                old_config_text, perf, str(env.home), apply_background=True
            )
            toml_merge.validate_toml(new_text)
        except Exception as e:
            raise SettingsError(f"could not update driftwm config: {e}") from e
        if new_text != old_config_text:
            if backup is not None:
                backup.backup_path(config_path)
            util.atomic_write(config_path, new_text)
            config_result["changed"] = True
            # validate with driftwm --check-config when available
            driftwm = util.which("driftwm", env.shell_env())
            if driftwm:
                from .install import driftwm_validation_env
                proc = util.run_cmd([driftwm, "--check-config"], env=driftwm_validation_env(env), timeout=20)
                if proc.returncode != 0:
                    util.atomic_write(config_path, old_config_text)
                    raise SettingsError(
                        "driftwm --check-config rejected the edited config; restored original:\n"
                        + (proc.stderr or proc.stdout or "").strip()
                    )
                config_result["validated"] = True
            if reload:
                config_result["reloaded"] = reload_driftwm(env, emit)
    if backup is not None:
        backup.backup_path(env.settings_path)
    save_settings(env, settings)

    if config_result["changed"] and not config_result["reloaded"]:
        warnings.append("driftwm config updated; reload with `driftwm msg action reload-config` if it did not refresh live")
    if emit:
        emit("log", level="info",
             message=f"performance settings applied ({detect_preset(settings)}): "
                     f"frost={'on' if settings['frostedGlass'] else 'off'}, "
                     f"shader={settings['shaderAnimateFps']}fps, blur={settings['blurFps']}fps")
    return {
        "settings": settings,
        "preset": detect_preset(settings),
        "driftwm": config_result,
        "warnings": warnings,
        "note": NOTE,
    }


def reload_driftwm(env: Env, emit=None) -> bool:
    """Ask driftwm to reload its config over IPC; tolerate absent sessions."""
    envs = env.shell_env()
    driftwm = util.which("driftwm", envs)
    if not driftwm:
        return False
    try:
        proc = util.run_cmd([driftwm, "msg", "action", "reload-config"], env=envs, timeout=10)
    except Exception:
        return False
    ok = proc.returncode == 0
    if emit:
        emit("log", level="info" if ok else "warning",
             message="driftwm config reload requested" if ok else
                     "driftwm reload not available (no live session?)")
    return ok
