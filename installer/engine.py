#!/usr/bin/env python3
"""driftwm-rice engine entry point.

Usage:
  engine.py detect
  engine.py plan --options <json|file>
  engine.py install [--options <json|file>] [--options-file <file>]
                    [--update] [--from-manifest <path>] [--no-reload]
  engine.py apply-performance [--settings <json|file>] [--no-reload]
  engine.py check-update
  engine.py prepare-update (--use-latest | --file <tarball> | --url <url>) [--version V]
                           [--sha256 HASH]
  engine.py apply-update --staged <releaseDir>
  engine.py update [--check] [--yes] [--file <tarball> | --url <url>] [--sha256 HASH]
  engine.py skip-update --version V
  engine.py install-packages (--packages "a b" | --required)
  engine.py status
  engine.py rollback [--backup-id ID] [--no-reload]
  engine.py uninstall [--purge-state]
  engine.py deps-check

Install/update/performance/rollback/uninstall emit line-delimited JSON events on
stdout; detect/plan/check-update/status/deps-check print one JSON object. Errors
go to stderr with exit code 1.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from core import deps, install as install_mod, settings as settings_mod, update as update_mod, util  # noqa: E402
from core.paths import Env  # noqa: E402


def _emit(name, **fields):
    util.emit(name, **fields)


def _read_options(arg: str | None) -> dict:
    if arg is None or arg == "":
        return {}
    if arg == "-":
        return json.loads(sys.stdin.read())
    p = Path(os.path.expanduser(arg))
    if p.exists() and p.is_file():
        return json.loads(p.read_text(encoding="utf-8"))
    return json.loads(arg)


BOOL_FLAGS = {"yes", "check", "purge-state", "help", "json", "use-latest",
              "required", "allow-same"}


def _parse(argv: list[str]):
    """Hand-rolled flag parser: returns (positionals, flags dict)."""
    pos = []
    flags: dict = {}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-h", "--help"):
            flags["help"] = True
        elif a.startswith("--"):
            name = a[2:]
            if "=" in name:
                name, val = name.split("=", 1)
                flags[name] = val
            elif name.startswith("no-"):
                flags[name[3:]] = False
            elif name in BOOL_FLAGS:
                flags[name] = True
            else:
                if i + 1 < len(argv) and not argv[i + 1].startswith("--"):
                    flags[name] = argv[i + 1]
                    i += 1
                else:
                    flags[name] = True
        else:
            pos.append(a)
        i += 1
    return pos, flags


def _print_json(obj):
    sys.stdout.write(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def _fail(msg: str) -> int:
    sys.stderr.write(f"driftwm-rice: {msg}\n")
    try:
        util.emit("result", ok=False, error=msg)
    except Exception:
        pass
    return 1


def _split_packages(raw) -> list[str]:
    if isinstance(raw, list):
        return [str(x) for x in raw if str(x).strip()]
    return [p for p in str(raw or "").replace(",", " ").split() if p]


def cmd_detect(env: Env, flags) -> int:
    _print_json(install_mod.detect(env))
    return 0


def cmd_plan(env: Env, flags) -> int:
    options = _read_options(flags.get("options"))
    _print_json(install_mod.plan(env, options))
    return 0


def cmd_install(env: Env, flags) -> int:
    raw = flags.get("options-file") or flags.get("options")
    options = _read_options(raw)
    if flags.get("update"):
        options["update"] = True
    if flags.get("from-manifest"):
        options["fromManifest"] = str(Path(os.path.expanduser(str(flags["from-manifest"]))))
        options["update"] = True
    if flags.get("reload") is False:
        options["reload"] = False
    if flags.get("build"):
        options["buildDriftwmWs"] = str(flags["build"])
    if flags.get("packages"):
        options["packages"] = _split_packages(flags["packages"])
    try:
        install_mod.install(env, options, update_mode=bool(options.get("update")), emit=_emit)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_apply_performance(env: Env, flags) -> int:
    raw = flags.get("settings") or flags.get("options")
    options = _read_options(raw) if raw else {}
    if flags.get("reload") is False:
        options["reload"] = False
    try:
        install_mod.cmd_apply_performance(env, options, _emit)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_check_update(env: Env, flags) -> int:
    _print_json(update_mod.check_update(env))
    return 0


def cmd_skip_update(env: Env, flags) -> int:
    try:
        res = update_mod.skip_version(env, str(flags.get("version") or ""))
        _print_json(res)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_prepare_update(env: Env, flags) -> int:
    try:
        if flags.get("use-latest"):
            cached = util.load_json(env.updates_dir / "latest.json", None)
            if not isinstance(cached, dict) or not cached.get("ok"):
                cached = update_mod.check_update(env)
            if not cached.get("ok"):
                return _fail(cached.get("error") or "update check failed")
            if not cached.get("tarballUrl"):
                return _fail("update feed entry has no tarball URL")
            if not cached.get("available") and not flags.get("force"):
                return _fail(f"no newer version available (current v{cached.get('currentVersion')})")
            target = dict(cached)
        elif flags.get("file"):
            f = Path(os.path.expanduser(str(flags["file"])))
            target = {"localFile": str(f), "version": flags.get("version"),
                      "sha256": flags.get("sha256")}
        elif flags.get("url"):
            target = {"tarballUrl": flags["url"], "version": flags.get("version"),
                      "sha256": flags.get("sha256")}
        else:
            return _fail("prepare-update needs --use-latest, --file <tarball> or --url <url>")
        if flags.get("sha256"):
            target["sha256"] = flags["sha256"]
        meta = update_mod.prepare_update(env, target, emit=_emit)
        _emit("result", ok=True, **meta)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_apply_update(env: Env, flags) -> int:
    try:
        staged_dir = flags.get("staged")
        if not staged_dir:
            return _fail("apply-update needs --staged <releaseDir>")
        if flags.get("reload") is False:
            os.environ["DRIFTWM_RICE_NO_RELOAD"] = "1"
        release_dir = Path(os.path.expanduser(str(staged_dir)))
        meta = util.load_json(release_dir.parent / "meta.json", {}) or {}
        meta["releaseDir"] = str(release_dir)
        res = update_mod.apply_update(
            env, meta, emit=_emit,
            allow_same=True if flags.get("allow-same") is None else bool(flags.get("allow-same")),
        )
        _emit("result", **res)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_update(env: Env, flags) -> int:
    if flags.get("check"):
        _print_json(update_mod.check_update(env))
        return 0
    try:
        target = None
        if flags.get("file"):
            f = Path(os.path.expanduser(str(flags["file"])))
            if not f.exists():
                return _fail(f"update file not found: {f}")
            target = {"localFile": str(f), "sha256": flags.get("sha256")}
            if flags.get("version"):
                target["version"] = flags["version"]
        elif flags.get("url"):
            target = {"tarballUrl": flags["url"], "sha256": flags.get("sha256"),
                      "version": flags.get("version")}
        else:
            chk = update_mod.check_update(env)
            if not chk.get("ok"):
                return _fail(chk.get("error") or "update check failed")
            if not chk.get("available"):
                if chk.get("skipped"):
                    msg = f"update v{chk.get('latestVersion')} is skipped"
                else:
                    msg = f"already up to date (v{chk.get('currentVersion')})"
                if flags.get("json"):
                    _print_json({"ok": True, "available": False,
                                 "currentVersion": chk.get("currentVersion"),
                                 "message": msg})
                else:
                    print(msg)
                return 0
            target = chk
        if not flags.get("yes"):
            ver_hint = target.get("version") or "the selected archive"
            if not sys.stdin.isatty():
                return _fail("confirmation required: pass --yes to apply the update")
            ans = input(f"Apply driftwm-rice update {ver_hint}? [y/N] ").strip().lower()
            if ans not in ("y", "yes"):
                print("update cancelled")
                return 0
        if flags.get("reload") is False:
            os.environ["DRIFTWM_RICE_NO_RELOAD"] = "1"
        meta = update_mod.prepare_update(env, target, emit=_emit if flags.get("json") else None)
        res = update_mod.apply_update(env, meta, emit=_emit if flags.get("json") else None)
        if flags.get("json"):
            _emit("result", **res)
        else:
            print(f"updated driftwm-rice to v{res.get('version')}")
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_install_packages(env: Env, flags) -> int:
    try:
        pkgs = _split_packages(flags.get("packages") or "")
        if flags.get("required"):
            pkgs = deps.missing_required(install_mod.installer_dir())
        if not pkgs:
            _emit("result", ok=True, installed=[], skipped=True, message="no missing packages")
            return 0
        res = deps.install_packages(pkgs, emit=_emit)
        _emit("result", ok=True, **res)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_status(env: Env, flags) -> int:
    manifest = install_mod.load_install_manifest(env)
    info = install_mod.detect(env)
    out = {
        "installed": bool(manifest),
        "currentVersion": update_mod.current_version(env),
        "installedVersion": (manifest or {}).get("riceVersion"),
        "runtimePath": (manifest or {}).get("runtimePath"),
        "components": (manifest or {}).get("components"),
        "performance": (manifest or {}).get("performance"),
        "previousVersion": ((manifest or {}).get("previous") or {}).get("riceVersion"),
        "settings": settings_mod.load_settings(env),
        "latest": util.load_json(env.updates_dir / "latest.json", None),
        "detect": {
            "isRoot": info["isRoot"],
            "archFamily": info["archFamily"],
            "driftwm": info["driftwm"],
            "quickshell": info["quickshell"],
            "installed": info["installed"],
            "deps": info["deps"],
            "existing": info["existing"],
            "tools": info["tools"],
        },
    }
    _print_json(out)
    return 0


def cmd_rollback(env: Env, flags) -> int:
    try:
        reload = bool(flags.get("reload", True))
        res = install_mod.rollback(env, backup_id=flags.get("backup-id"), reload=reload, emit=_emit)
        return 0 if res.get("ok") else 1
    except Exception as e:
        return _fail(str(e))


def cmd_uninstall(env: Env, flags) -> int:
    try:
        install_mod.uninstall(env, purge_state=bool(flags.get("purge-state", False)), emit=_emit)
        return 0
    except Exception as e:
        return _fail(str(e))


def cmd_deps_check(env: Env, flags) -> int:
    _print_json(deps.check_all(install_mod.installer_dir()))
    return 0


COMMANDS = {
    "detect": cmd_detect,
    "plan": cmd_plan,
    "install": cmd_install,
    "apply-performance": cmd_apply_performance,
    "check-update": cmd_check_update,
    "prepare-update": cmd_prepare_update,
    "apply-update": cmd_apply_update,
    "update": cmd_update,
    "skip-update": cmd_skip_update,
    "install-packages": cmd_install_packages,
    "status": cmd_status,
    "rollback": cmd_rollback,
    "uninstall": cmd_uninstall,
    "deps-check": cmd_deps_check,
}


HELP = __doc__


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] in ("-h", "--help"):
        print(HELP)
        return 0
    cmd = argv[0]
    if cmd not in COMMANDS:
        sys.stderr.write(f"driftwm-rice: unknown command '{cmd}'\n{HELP}")
        return 2
    pos, flags = _parse(argv[1:])
    if flags.get("help"):
        print(HELP)
        return 0
    env = Env.from_environ()
    return COMMANDS[cmd](env, flags)


if __name__ == "__main__":
    sys.exit(main())
