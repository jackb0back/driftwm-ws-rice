"""Shared helpers for the driftwm-rice core engine."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

SCHEMA_VERSION = 1


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def emit(event: str, **fields) -> None:
    """Emit one NDJSON event on stdout (the QML GUI consumes this stream)."""
    payload = {"event": event}
    payload.update(fields)
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def log(message: str, level: str = "info", **extra) -> None:
    print(f"[driftwm-rice] {message}", file=sys.stderr)
    emit("log", level=level, message=message, **extra)


def progress(step: str, message: str, pct: int | None = None, status: str = "running", **extra) -> None:
    fields = {"step": step, "message": message, "status": status}
    if pct is not None:
        fields["pct"] = pct
    fields.update(extra)
    emit("progress", **fields)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_tree(path: Path) -> str:
    """Deterministic hash of a directory tree (relative paths + contents)."""
    h = hashlib.sha256()
    if not path.exists() and not path.is_symlink():
        return ""
    if path.is_symlink():
        h.update(b"L" + os.readlink(path).encode())
        return h.hexdigest()
    if path.is_file():
        return sha256_file(path)
    for root, dirs, files in os.walk(path, followlinks=False):
        dirs.sort()
        files.sort()
        relroot = os.path.relpath(root, path)
        for d in dirs:
            dp = Path(root) / d
            if dp.is_symlink():
                h.update(f"L {os.path.join(relroot, d)} {os.readlink(dp)}\n".encode())
        for name in files:
            fp = Path(root) / name
            rel = os.path.normpath(os.path.join(relroot, name))
            if fp.is_symlink():
                h.update(f"L {rel} {os.readlink(fp)}\n".encode())
            else:
                h.update(f"F {rel} {sha256_file(fp)}\n".encode())
    return h.hexdigest()


def atomic_write(path: Path, data: str | bytes, mode: int | None = None) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=str(path.parent), prefix=f".{path.name}.", delete=False
        ) as f:
            tmp = Path(f.name)
            if isinstance(data, str):
                data = data.encode("utf-8")
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if mode is not None:
            os.chmod(tmp, mode)
        elif path.exists():
            try:
                os.chmod(tmp, path.stat().st_mode & 0o7777)
            except OSError:
                pass
        os.replace(tmp, path)
    finally:
        if tmp and tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass


def copy_file(src: Path, dst: Path, mode: int | None = None) -> None:
    dst = Path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)
    if mode is not None:
        os.chmod(dst, mode)


def copy_tree(src: Path, dst: Path, *, dirs_exist_ok: bool = False) -> None:
    src = Path(src)
    dst = Path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, dst, symlinks=True, dirs_exist_ok=dirs_exist_ok)


def remove_path(path: Path) -> None:
    path = Path(path)
    if path.is_symlink() or path.is_file():
        try:
            path.unlink()
        except FileNotFoundError:
            pass
    elif path.is_dir():
        shutil.rmtree(path)


def semver_tuple(v: str) -> tuple:
    """Parse a lenient semantic version ('0.1.0', 'v1.2', '1.2.3-rc1')."""
    core = str(v).strip().lstrip("vV")
    pre = ""
    for sep in ("-", "+"):
        if sep in core:
            core, rest = core.split(sep, 1)
            if sep == "-":
                pre = rest
            break
    nums = []
    for part in core.split("."):
        try:
            nums.append(int(part))
        except ValueError:
            nums.append(0)
    while len(nums) < 3:
        nums.append(0)
    # a release (no pre-release) sorts after its pre-releases
    return (nums[0], nums[1], nums[2], 0 if pre else 1, pre)


def run_cmd(
    argv: list[str],
    *,
    env: dict | None = None,
    cwd: Path | None = None,
    timeout: float | None = None,
    check: bool = False,
    input_text: str | None = None,
) -> subprocess.CompletedProcess:
    proc = subprocess.run(
        argv,
        env=env,
        cwd=str(cwd) if cwd else None,
        timeout=timeout,
        input=input_text,
        capture_output=True,
        text=True,
    )
    if check and proc.returncode != 0:
        raise RuntimeError(
            f"{' '.join(argv)} failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
        )
    return proc


def which(cmd: str, env: dict | None = None) -> str | None:
    if env is None:
        return shutil.which(cmd)
    path = env.get("PATH", os.environ.get("PATH", ""))
    return shutil.which(cmd, path=path)


def load_json(path: Path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return default


def dump_json(obj, path: Path, *, mode: int | None = None) -> None:
    atomic_write(path, json.dumps(obj, indent=2, ensure_ascii=False) + "\n", mode=mode)
