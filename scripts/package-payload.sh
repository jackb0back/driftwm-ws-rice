#!/usr/bin/env bash
# package-payload.sh — snapshot clean, sanitized payload trees and write
# payload/manifest.json. Run from the driftwm-rice repo root (or anywhere).
#
#   scripts/package-payload.sh [--from-local]
#
# By default copies the committed HEAD trees of ~/openagentisland and
# ~/driftwm-ws (plus the prebuilt driftwm-ws release binary if present).
# Env overrides: OPENAGENTISLAND_SRC, DRIFTWM_WS_SRC.

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
oa_src="${OPENAGENTISLAND_SRC:-$HOME/openagentisland}"
ws_src="${DRIFTWM_WS_SRC:-$HOME/driftwm-ws}"
payload="$repo/payload"

say() { printf '%s\n' "$*"; }
die() { printf 'package-payload.sh: %s\n' "$*" >&2; exit 1; }

command -v python3 >/dev/null || die "python3 required"
command -v rsync >/dev/null || die "rsync required"
[ -d "$oa_src/quickshell" ] || die "openagentisland source not found at $oa_src"
[ -d "$ws_src/src" ] || die "driftwm-ws source not found at $ws_src"

mkdir -p "$payload/openagentisland" "$payload/driftwm-ws" "$payload/rice"

# --- openagentisland: quickshell + bridge (no git, caches, backups) --------
rm -rf "$payload/openagentisland/quickshell" "$payload/openagentisland/bridge"
rsync -a \
  --exclude '.git' --exclude '__pycache__' --exclude '*.pyc' \
  --exclude 'backups' --exclude '*.png' --exclude '*.jpg' \
  "$oa_src/quickshell/" "$payload/openagentisland/quickshell/"
rsync -a \
  --exclude '.git' --exclude '__pycache__' --exclude '*.pyc' \
  --exclude 'backups' --exclude 'test_hermes_live.py' --exclude '*.png' \
  "$oa_src/bridge/" "$payload/openagentisland/bridge/"

# --- driftwm-ws: source + quickshell surfaces + scripts + binary fallback --
rm -rf "$payload/driftwm-ws/src" "$payload/driftwm-ws/driftwm-ws-pallet" \
  "$payload/driftwm-ws/quickshell" "$payload/driftwm-ws/scripts"
rsync -a --exclude 'target' --exclude '.git' "$ws_src/src/" "$payload/driftwm-ws/src/"
rsync -a --exclude 'target' --exclude '.git' \
  "$ws_src/driftwm-ws-pallet/" "$payload/driftwm-ws/driftwm-ws-pallet/"
rsync -a --exclude '.git' "$ws_src/quickshell/" "$payload/driftwm-ws/quickshell/"
rsync -a "$ws_src/scripts/" "$payload/driftwm-ws/scripts/"
for f in Cargo.toml Cargo.lock install.sh README.md; do
  [ -f "$ws_src/$f" ] && cp -a "$ws_src/$f" "$payload/driftwm-ws/$f"
done
rm -rf "$payload/driftwm-ws/dev" "$payload/driftwm-ws/dist" "$payload/driftwm-ws/docs" "$payload/driftwm-ws/.github"
rm -f "$payload/driftwm-ws/Rice.md"
bin="$ws_src/target/release/driftwm-ws"
if [ -x "$bin" ]; then
  install -m 0755 "$bin" "$payload/driftwm-ws/driftwm-ws"
  say "bundled prebuilt binary: $(du -h "$payload/driftwm-ws/driftwm-ws" | cut -f1)"
else
  say "warning: no prebuilt driftwm-ws binary at $bin — source build only"
fi

# --- sanitize gate ----------------------------------------------------------
# Personal data that must never ship in the payload.
python3 - "$payload" <<'PY'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1])
bad = [
    re.compile(rb'/home/jackboback'),
    re.compile(rb'jackboback'),
    re.compile(rb'calendar\.google\.com'),
    re.compile(rb'private-[0-9a-f]{8,}'),
    re.compile(rb'General Vault'),
    re.compile(rb'/home/x/proj'),  # only allowed in test fixture? actually allow test_safety
]
# Allow the documented test fixture path inside bridge tests.
allow_paths = {root / 'openagentisland/bridge/test_safety.py',
               root / 'openagentisland/bridge/test_hermes.py'}
hits = []
for p in root.rglob('*'):
    if not p.is_file() or p.is_symlink():
        continue
    if p.parts[-3:-1] == ('icons', 'YAMIS') or p.suffix in ('.ttf', '.otf', '.png', '.jpg'):
        continue
    try:
        data = p.read_bytes()
    except OSError:
        continue
    for rx in bad:
        if rx.search(data):
            if rx.pattern == rb'/home/x/proj' and p in allow_paths:
                continue
            hits.append(f"{p.relative_to(root)}: {rx.pattern.decode()}")
if hits:
    print("package-payload.sh: sanitize gate FAILED:", file=sys.stderr)
    for h in hits[:40]:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
print("sanitize gate: clean")
PY

# --- manifest ---------------------------------------------------------------
python3 - "$repo" "$oa_src" "$ws_src" <<'PY'
import hashlib, json, subprocess, sys, time, pathlib
repo, oa_src, ws_src = map(pathlib.Path, sys.argv[1:4])
payload = repo / "payload"

def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for c in iter(lambda: f.read(1 << 20), b""):
            h.update(c)
    return h.hexdigest()

def tree_hash(d):
    h = hashlib.sha256()
    files = sorted(p for p in d.rglob('*') if p.is_file() and not p.is_symlink())
    for p in files:
        h.update(f"{p.relative_to(d)}\0{sha(p)}\n".encode())
    return h.hexdigest(), len(files)

def git(cwd, *args):
    try:
        return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return ""

ver = json.loads((repo / "installer/version.json").read_text())
manifest = {
    "schema": 1,
    "riceVersion": ver["riceVersion"],
    "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "sources": {
        "openagentisland": {"commit": git(oa_src, "rev-parse", "HEAD"),
                            "subject": git(oa_src, "log", "-1", "--pretty=%s")},
        "driftwm-ws": {"commit": git(ws_src, "rev-parse", "HEAD"),
                       "subject": git(ws_src, "log", "-1", "--pretty=%s")},
    },
    "components": {},
    "files": {},
}
for comp, d in [
    ("openagentisland", payload / "openagentisland"),
    ("driftwm-ws", payload / "driftwm-ws"),
    ("rice", payload / "rice"),
]:
    th, count = tree_hash(d)
    manifest["components"][comp] = {"treeHash": th, "files": count}
    if comp == "rice" and (d / "icons").exists():
        for sub in sorted((d / "icons").iterdir()):
            sh, sc = tree_hash(sub)
            manifest["components"][comp].setdefault("trees", {})[f"icons/{sub.name}"] = {
                "treeHash": sh, "files": sc}
    for p in sorted(d.rglob('*')):
        if not p.is_file() or p.is_symlink():
            continue
        rel = p.relative_to(payload).as_posix()
        # icon theme files tracked by tree hash only to keep manifest small
        if "icons/YAMIS/" in rel:
            continue
        manifest["files"][rel] = sha(p)
# key files (configs/defaults) kept for 3-way merge; never user state
for rel in ["rice/settings.default.json", "rice/config.merge.toml",
            "rice/config.toml.in", "rice/illogical-impulse.json",
            "rice/calendars.template.json"]:
    p = payload / rel
    if p.exists():
        manifest.setdefault("defaults", {})[rel] = {"sha256": sha(p)}
manifest["defaultsSha"] = {k: v["sha256"] for k, v in manifest.get("defaults", {}).items()}
out = payload / "manifest.json"
out.write_text(json.dumps(manifest, indent=2) + "\n")
print(f"manifest: {out} ({len(manifest['files'])} files, components: " +
      ", ".join(f"{k}={v['files']} files" for k, v in manifest["components"].items()) + ")")
PY
say "payload ready under $payload ($(du -sh "$payload" | cut -f1))"
