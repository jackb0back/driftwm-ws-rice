#!/usr/bin/env bash
# release.sh — build a self-contained driftwm-rice release archive.
#
#   scripts/release.sh [--out DIR] [--version V] [--base-url URL]
#                      [--notes FILE] [--skip-payload]
#
# Output (default dist/):
#   driftwm-rice-v<version>.tar.zst   install.sh + launcher/ + installer/ + payload/
#   SHA256SUMS                        <sha256>  driftwm-rice-v<version>.tar.zst
#   latest.json                       release feed entry (version, tarballUrl,
#                                     sha256, notes, publishedAt)
#
# The archive unpacks to a single top-level directory containing the installer
# layout expected by install.sh and the updater. --version only overrides the
# staged copy's installer/version.json (and payload manifest riceVersion) for
# release tests; the working tree is not modified. --skip-payload reuses the
# existing payload/ directory instead of running package-payload.sh.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out_dir="$repo/dist"
version=""
base_url="${DRIFTWM_RICE_RELEASE_BASE_URL:-}"
notes_file=""
skip_payload=0

say() { printf '%s\n' "$*"; }
die() { printf 'release.sh: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --out) out_dir="${2:?--out needs a directory}"; shift 2 ;;
        --version) version="${2:?--version needs a value}"; shift 2 ;;
        --base-url) base_url="${2:?--base-url needs a URL}"; shift 2 ;;
        --notes) notes_file="${2:?--notes needs a file}"; shift 2 ;;
        --skip-payload) skip_payload=1; shift ;;
        -h|--help)
            sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
done

command -v python3 >/dev/null || die "python3 required"
command -v tar >/dev/null || die "tar required"
command -v zstd >/dev/null || die "zstd required"
[ -f "$repo/installer/engine.py" ] || die "run from the driftwm-rice repo (missing installer/engine.py)"
[ -d "$repo/payload/rice" ] || die "missing payload/ (run scripts/package-payload.sh first)"

if [ "$skip_payload" = "0" ]; then
    "$repo/scripts/package-payload.sh"
fi

if [ -z "$version" ]; then
    version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["riceVersion"])' "$repo/installer/version.json")"
fi
version="${version#v}"

mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"
name="driftwm-rice-v${version}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/driftwm-rice-release.XXXXXX")"
cleanup() { rm -rf "$stage"; }
trap cleanup EXIT

root="$stage/$name"
mkdir -p "$root"
cp -a "$repo/install.sh" "$repo/launcher" "$repo/installer" "$repo/payload" "$root/"
rm -rf "$root/installer/__pycache__" "$root/installer/core/__pycache__"
find "$root" -name '*.pyc' -delete
for f in README.md CHANGELOG.md; do
    [ -f "$repo/$f" ] && cp -a "$repo/$f" "$root/$f"
done
chmod +x "$root/install.sh" "$root/launcher/driftwm-rice" 2>/dev/null || true

python3 - "$root" "$version" <<'PY'
import json, pathlib, sys, time
root = pathlib.Path(sys.argv[1])
version = sys.argv[2]
vp = root / "installer" / "version.json"
v = json.loads(vp.read_text(encoding="utf-8"))
if version:
    v["riceVersion"] = version
vp.write_text(json.dumps(v, indent=2) + "\n", encoding="utf-8")
mp = root / "payload" / "manifest.json"
if mp.exists():
    m = json.loads(mp.read_text(encoding="utf-8"))
    if version and m.get("riceVersion") != version:
        m["riceVersion"] = version
        mp.write_text(json.dumps(m, indent=2) + "\n", encoding="utf-8")
PY

tarball="$out_dir/${name}.tar.zst"
rm -f "$tarball"
( cd "$stage" && tar --zstd -cf "$tarball" "$name" )
sha="$(sha256sum "$tarball" | awk '{print $1}')"
( cd "$out_dir" && printf '%s  %s\n' "$sha" "${name}.tar.zst" > SHA256SUMS )

if [ -n "$notes_file" ]; then
    notes="$(cat "$notes_file")"
else
    notes="$(python3 - "$repo/CHANGELOG.md" "$version" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1]); ver = sys.argv[2]
if not p.exists():
    sys.exit(0)
text = p.read_text(encoding="utf-8", errors="replace")
lines = text.splitlines()
out = []
capturing = False
for line in lines:
    m = re.match(r"^##\s+(.*)$", line)
    if m:
        heading = m.group(1)
        if re.search(r"(?<![\d.])v?" + re.escape(ver) + r"(?![\d.])", heading):
            capturing = True
            continue
        elif capturing:
            break
    elif capturing:
        out.append(line)
if capturing and out:
    print("\n".join(out).strip())
else:
    print(text.strip()[:6000])
PY
)"
fi

url=""
if [ -n "$base_url" ]; then
    url="${base_url%/}/${name}.tar.zst"
fi

python3 - "$out_dir/latest.json" "$version" "$url" "$sha" "$notes" <<'PY'
import json, pathlib, sys, time
out, version, url, sha, notes = sys.argv[1:6]
obj = {
    "version": version,
    "tarballUrl": url,
    "sha256": sha,
    "notes": notes,
    "publishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
}
pathlib.Path(out).write_text(json.dumps(obj, indent=2) + "\n", encoding="utf-8")
PY

say "release: $tarball"
say "sha256:  $sha"
say "feed:    $out_dir/latest.json"
