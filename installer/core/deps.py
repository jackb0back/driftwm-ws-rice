"""Dependency manifest checking and package installation helpers."""
from __future__ import annotations

import json
import shutil
from pathlib import Path

from . import util


class DepsError(RuntimeError):
    pass


def load_manifest(installer_root: Path) -> dict:
    path = installer_root / "data" / "deps.json"
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def _check_item(item: dict) -> bool:
    if "commands" in item:
        for cmd in item["commands"]:
            if not shutil.which(cmd):
                return False
    if "shell" in item:
        proc = util.run_cmd(["bash", "-c", item["shell"]], timeout=10)
        if proc.returncode != 0:
            return False
    if "packages" in item and "commands" not in item and "shell" not in item:
        for pkg in item["packages"]:
            if not _pacman_has(pkg):
                return False
    return True


def _pacman_has(pkg: str) -> bool:
    if not shutil.which("pacman"):
        return False
    proc = util.run_cmd(["pacman", "-Q", pkg], timeout=10)
    return proc.returncode == 0


def check_all(installer_root: Path) -> dict:
    manifest = load_manifest(installer_root)
    groups = []
    missing_required_packages: list[str] = []
    missing_optional_packages: list[str] = []
    for group in manifest.get("groups", []):
        g = {"id": group["id"], "label": group.get("label", group["id"]), "items": []}
        for item in group.get("items", []):
            ok = _check_item(item)
            entry = {
                "id": item["id"],
                "label": item.get("label", item["id"]),
                "installed": ok,
                "required": bool(item.get("required", False)),
                "installable": bool(item.get("install", True) and item.get("packages")),
                "packages": item.get("packages", []),
                "note": item.get("note", ""),
            }
            g["items"].append(entry)
            if not ok and item.get("install", True) and item.get("packages"):
                target = missing_required_packages if item.get("required") else missing_optional_packages
                for pkg in item["packages"]:
                    if pkg not in target:
                        target.append(pkg)
        groups.append(g)
    return {
        "groups": groups,
        "missingRequiredPackages": missing_required_packages,
        "missingOptionalPackages": missing_optional_packages,
        "allRequiredInstalled": not missing_required_packages,
    }


def missing_required(installer_root: Path) -> list[str]:
    return check_all(installer_root)["missingRequiredPackages"]


def build_pacman_argv(packages: list[str], interactive: bool = False) -> list[str]:
    args = ["pacman", "-S", "--needed"]
    if not interactive:
        args.append("--noconfirm")
    args.extend(packages)
    if shutil.which("pkexec"):
        return ["pkexec"] + args
    # terminal fallback
    quoted = " ".join(f"'{p}'" for p in packages)
    cmd = f"sudo pacman -S --needed {quoted}"
    for term in ("kitty", "foot", "alacritty", "konsole", "xterm"):
        if shutil.which(term):
            if term == "kitty":
                return [term, "--hold", "bash", "-c", cmd]
            if term == "foot":
                return [term, "bash", "-c", cmd]
            return [term, "-e", "bash", "-c", cmd]
    return ["pkexec"] + args


def install_packages(packages: list[str], emit=None, timeout: float | None = 1800) -> dict:
    """Install packages through pkexec (polkit) or a terminal fallback."""
    packages = [p for p in packages if p]
    if not packages:
        return {"installed": [], "skipped": True}
    if shutil.which("pacman") is None:
        raise DepsError("pacman not found — this installer targets Arch-family systems")
    argv = build_pacman_argv(packages)
    if emit:
        emit("log", level="info", message=f"Installing packages: {' '.join(packages)}")
    try:
        proc = util.run_cmd(argv, timeout=timeout)
    except FileNotFoundError as e:
        raise DepsError(
            "could not launch package installer (no pkexec/terminal): "
            f"run `sudo pacman -S --needed {' '.join(packages)}` manually ({e})"
        ) from e
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        raise DepsError(
            "package installation failed"
            + (f" (polkit cancelled or no network?)\n{detail}" if detail else "")
            + f"\nRun manually: sudo pacman -S --needed {' '.join(packages)}"
        )
    return {"installed": packages}
