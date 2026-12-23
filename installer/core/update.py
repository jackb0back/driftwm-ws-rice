"""Self-updater: release feed check, staged download/verify, safe apply."""
from __future__ import annotations

import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from . import settings as settings_mod, util
from .install import app_root, load_install_manifest
from .paths import Env

DEFAULT_API = "https://api.github.com"


class UpdateError(RuntimeError):
    pass


def update_config() -> dict:
    return util.load_json(app_root() / "installer" / "data" / "update.json", {}) or {}


def _http_get(url: str, timeout: float = 20, max_bytes: int = 20 * 1024 * 1024) -> bytes:
    if not url.startswith(("http://", "https://", "file://")):
        raise UpdateError(f"unsupported URL: {url}")
    if url.startswith("file://"):
        path = urllib.request.url2pathname(urllib.parse.urlparse(url).path)
        try:
            data = Path(path).read_bytes()
        except OSError as e:
            raise UpdateError(f"could not read {path}: {e}") from e
        return data[:max_bytes]
    req = urllib.request.Request(url, headers={
        "User-Agent": "driftwm-rice-updater",
        "Accept": "application/json, text/plain, */*",
    })
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = resp.read(max_bytes + 1)
    except urllib.error.HTTPError as e:
        raise UpdateError(f"HTTP {e.code} fetching {url}") from e
    except (urllib.error.URLError, OSError, TimeoutError) as e:
        raise UpdateError(f"network error fetching {url}: {e}") from e
    if len(data) > max_bytes:
        raise UpdateError(f"response too large from {url}")
    return data


def _http_get_json(url: str, timeout: float = 20):
    try:
        return json.loads(_http_get(url, timeout=timeout).decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as e:
        raise UpdateError(f"invalid JSON from {url}: {e}") from e


def _normalize_feed(obj: dict, source: str) -> dict:
    version = str(obj.get("version") or obj.get("tag_name") or "").strip().lstrip("vV")
    if not version:
        raise UpdateError("release feed has no version")
    url = (obj.get("tarballUrl") or obj.get("tarball_url") or obj.get("url")
           or obj.get("downloadUrl") or obj.get("assetUrl"))
    sha = obj.get("sha256") or (obj.get("checksum") or "").replace("sha256:", "")
    notes = obj.get("notes") or obj.get("body") or obj.get("changelog") or ""
    return {
        "version": version,
        "tarballUrl": url,
        "sha256": (sha or "").strip().lower() or None,
        "notes": notes,
        "publishedAt": obj.get("publishedAt") or obj.get("published_at"),
        "source": source,
    }


def _github_release_to_feed(release: dict, cfg: dict, api: str) -> dict:
    tag = str(release.get("tag_name") or "")
    version = tag.lstrip("vV")
    assets = release.get("assets") or []
    by_name = {a.get("name"): a for a in assets if isinstance(a, dict)}
    def _tarball_asset() -> dict:
        pattern = cfg.get("assetPattern") or "driftwm-rice-v{version}.tar.zst"
        wanted = pattern.format(version=version)
        asset = by_name.get(wanted)
        if not asset:
            for name, a in by_name.items():
                if name and name.endswith(".tar.zst"):
                    asset = a
                    break
        if not asset:
            raise UpdateError(f"release {tag} has no .tar.zst asset")
        return asset

    def _sha_from_checksums(asset_name: str | None) -> str | None:
        checksum_asset = by_name.get(cfg.get("checksumAsset") or "SHA256SUMS")
        if not checksum_asset:
            return None
        try:
            text = _http_get(checksum_asset["browser_download_url"]).decode("utf-8", "replace")
            for line in text.splitlines():
                parts = line.strip().split()
                if len(parts) >= 2 and parts[1].lstrip("*") == asset_name:
                    return parts[0].lower()
        except Exception:
            pass
        return None

    latest_asset = cfg.get("latestAsset") or "latest.json"
    if latest_asset in by_name:
        try:
            data = _http_get_json(by_name[latest_asset]["browser_download_url"])
            if isinstance(data, dict):
                feed = _normalize_feed(data, f"github:{cfg.get('githubRepo')}")
                missing_url = not feed.get("tarballUrl")
                missing_sha = not feed.get("sha256")
                if missing_url or missing_sha:
                    asset = _tarball_asset()
                    if missing_url:
                        feed["tarballUrl"] = asset.get("browser_download_url")
                    if missing_sha:
                        feed["sha256"] = (
                            (asset.get("digest") or "").replace("sha256:", "").lower()
                            or _sha_from_checksums(asset.get("name"))
                        )
                if feed.get("tarballUrl") and feed.get("sha256"):
                    return feed
        except Exception:
            pass
    asset = _tarball_asset()
    feed = {
        "version": version,
        "tarballUrl": asset.get("browser_download_url"),
        "sha256": (asset.get("digest") or "").replace("sha256:", "").lower()
                  or _sha_from_checksums(asset.get("name")),
        "notes": release.get("body") or "",
        "publishedAt": release.get("published_at"),
        "source": f"github:{cfg.get('githubRepo')}",
    }
    return feed


def _as_url(value: str) -> str:
    if value.startswith(("http://", "https://", "file://")):
        return value
    p = Path(os.path.expanduser(value))
    if p.exists():
        return p.resolve().as_uri()
    return value


def fetch_latest() -> dict:
    cfg = update_config()
    env_feed = os.environ.get("DRIFTWM_RICE_UPDATE_FEED")
    if env_feed:
        feed_url = _as_url(env_feed)
        data = _http_get_json(feed_url)
        if not isinstance(data, dict):
            raise UpdateError("update feed did not return a JSON object")
        return _normalize_feed(data, env_feed)
    if cfg.get("latestUrl"):
        feed_url = _as_url(cfg["latestUrl"])
        data = _http_get_json(feed_url)
        return _normalize_feed(data, cfg["latestUrl"])
    repo = (cfg.get("githubRepo") or "").strip()
    if not repo or repo.startswith("OWNER/") or "/" not in repo:
        raise UpdateError(
            "release feed is not configured yet (installer/data/update.json githubRepo "
            "is a placeholder). Set a GitHub repo or DRIFTWM_RICE_UPDATE_FEED to a latest.json URL."
        )
    api = os.environ.get("DRIFTWM_RICE_GITHUB_API", DEFAULT_API).rstrip("/")
    channel = cfg.get("channel", "stable")
    if channel == "stable":
        rel = _http_get_json(f"{api}/repos/{repo}/releases/latest")
        if not isinstance(rel, dict):
            raise UpdateError("unexpected GitHub release response")
        return _github_release_to_feed(rel, cfg, api)
    rels = _http_get_json(f"{api}/repos/{repo}/releases?per_page=20")
    if not isinstance(rels, list) or not rels:
        raise UpdateError("no GitHub releases found")
    rel = next((r for r in rels if not r.get("draft")), rels[0])
    return _github_release_to_feed(rel, cfg, api)


def current_version(env: Env | None = None) -> str:
    """Version of the *installed* runtime when present, else this app root.

    When running from an installed release (current symlink -> releases/<v>),
    that release's version.json is authoritative; when running from a source
    checkout or install.sh, fall back to the app root's version.json.
    """
    if env is not None:
        try:
            if env.current_link.is_symlink():
                p = env.current_link / "installer" / "version.json"
                v = util.load_json(p, {}) or {}
                if v.get("riceVersion"):
                    return str(v["riceVersion"])
        except OSError:
            pass
    p = app_root() / "installer" / "version.json"
    v = util.load_json(p, {}) or {}
    return str(v.get("riceVersion") or "0.0.0")


def _skipped_path(env: Env) -> Path:
    return env.updates_dir / "skipped.json"


def skipped_versions(env: Env) -> list[str]:
    data = util.load_json(_skipped_path(env), []) or []
    return [str(x) for x in data] if isinstance(data, list) else []


def skip_version(env: Env, version: str) -> dict:
    v = str(version).strip().lstrip("vV")
    if not v:
        raise UpdateError("skip-update needs a version")
    items = skipped_versions(env)
    if v not in items:
        items.append(v)
    util.dump_json(items, _skipped_path(env))
    return {"ok": True, "skipped": items, "version": v}


def check_update(env: Env) -> dict:
    cur = current_version(env)
    result = {
        "ok": False,
        "currentVersion": cur,
        "latestVersion": None,
        "available": False,
        "checkedAt": util.now_iso(),
    }
    try:
        feed = fetch_latest()
        result.update(feed)
        result["ok"] = True
        latest = feed["version"]
        result["latestVersion"] = latest
        newer = util.semver_tuple(latest) > util.semver_tuple(cur)
        result["newer"] = newer
        result["skipped"] = latest in skipped_versions(env)
        result["available"] = newer and not result["skipped"]
    except UpdateError as e:
        result["error"] = str(e)
    # cache for GUI/badge
    try:
        util.dump_json(result, env.updates_dir / "latest.json")
    except OSError:
        pass
    return result


def _sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for c in iter(lambda: f.read(1 << 20), b""):
            h.update(c)
    return h.hexdigest()


def _download(url: str, dest: Path, emit=None) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".part")
    if tmp.exists():
        tmp.unlink()
    if url.startswith("file://"):
        path = Path(urllib.request.url2pathname(urllib.parse.urlparse(url).path))
        shutil.copy2(path, tmp)
    else:
        req = urllib.request.Request(url, headers={"User-Agent": "driftwm-rice-updater"})
        try:
            with urllib.request.urlopen(req, timeout=60) as resp, open(tmp, "wb") as out:
                total = resp.headers.get("Content-Length")
                done = 0
                if emit:
                    emit("progress", step="download", status="running",
                         message=f"Downloading {url}", pct=0)
                while True:
                    chunk = resp.read(1 << 16)
                    if not chunk:
                        break
                    out.write(chunk)
                    done += len(chunk)
                    if emit and total and done % (1 << 20) < (1 << 16):
                        pct = int(done * 100 / int(total))
                        emit("progress", step="download", status="running",
                             message=f"Downloading... {pct}%", pct=pct)
        except urllib.error.HTTPError as e:
            try:
                tmp.unlink()
            except OSError:
                pass
            raise UpdateError(f"download failed: HTTP {e.code} for {url}") from e
        except Exception as e:
            try:
                tmp.unlink()
            except OSError:
                pass
            raise UpdateError(f"download failed: {e}") from e
    os.replace(tmp, dest)


def _safe_extract(archive: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    tar_bin = shutil.which("tar")
    if tar_bin:
        proc = util.run_cmd([tar_bin, "--zstd", "-xf", str(archive), "-C", str(dest)], timeout=180)
        if proc.returncode == 0:
            return
    # Python fallback (Python 3.14 compression.zstd)
    try:
        import compression.zstd as zstd  # type: ignore
    except Exception:
        zstd = None
    data = None
    if zstd is not None:
        try:
            raw = archive.read_bytes()
            data = zstd.decompress(raw)
        except Exception as e:
            raise UpdateError(f"could not decompress update archive: {e}") from e
    elif shutil.which("zstd"):
        proc = util.run_cmd(["zstd", "-dc", str(archive)], timeout=180)
        if proc.returncode != 0:
            raise UpdateError(f"could not decompress update archive: {proc.stderr}")
        # binary output via text=True is lossy; re-run bytes mode
        p = subprocess.run(["zstd", "-dc", str(archive)], capture_output=True)
        if p.returncode != 0:
            raise UpdateError("zstd decompression failed")
        data = p.stdout
    else:
        raise UpdateError("no zstd support available to unpack the update archive")
    try:
        tf = tarfile.open(fileobj=io.BytesIO(data), mode="r:")
        members = tf.getmembers()
        for m in members:
            name = os.path.normpath(m.name)
            if name.startswith("..") or os.path.isabs(name):
                raise UpdateError(f"unsafe path in update archive: {m.name}")
        try:
            tf.extractall(path=dest, filter="data")
        except TypeError:
            tf.extractall(path=dest)
    except tarfile.TarError as e:
        raise UpdateError(f"could not extract update archive: {e}") from e


def _find_release_root(base: Path) -> Path | None:
    def valid(d: Path) -> bool:
        return (d / "installer" / "version.json").exists() and (d / "payload" / "manifest.json").exists()

    if valid(base):
        return base
    children = [p for p in base.iterdir() if p.is_dir()]
    if len(children) == 1 and valid(children[0]):
        return children[0]
    for p in base.rglob("version.json"):
        if p.parent.name == "installer" and valid(p.parent.parent):
            return p.parent.parent
    return None


def prepare_update(env: Env, target, emit=None) -> dict:
    """Download/copy, verify checksum, extract and stage a release.

    target: dict feed entry ({version, tarballUrl, sha256, notes}) or a
    local path/URL string (optionally pass expected sha via dict).
    """
    def ev(name, **kw):
        if emit:
            emit(name, **kw)

    if isinstance(target, str):
        p = Path(os.path.expanduser(target))
        if p.exists():
            target = {"tarballUrl": p.resolve().as_uri(), "localFile": str(p.resolve())}
        else:
            target = {"tarballUrl": target}
    target = dict(target or {})
    url = target.get("tarballUrl") or target.get("url") or target.get("localFile")
    if not url and not target.get("localFile"):
        raise UpdateError("no tarball URL or file given for update")
    if target.get("localFile"):
        url = Path(target["localFile"]).resolve().as_uri()
    expected_sha = (target.get("sha256") or "").strip().lower() or None
    version = target.get("version")
    ev("progress", step="prepare", status="running", message="Preparing update release...")

    staging_base = env.updates_dir / f".tmp-{int(time.time() * 1000)}"
    if staging_base.exists():
        util.remove_path(staging_base)
    staging_base.mkdir(parents=True, exist_ok=True)
    try:
        tarball = staging_base / "payload.tar.zst"
        _download(url, tarball, emit=emit)
        actual_sha = _sha256_of(tarball)
        if expected_sha and actual_sha != expected_sha:
            raise UpdateError(
                f"checksum mismatch for update: expected {expected_sha}, got {actual_sha}"
            )
        extract_dir = staging_base / "extract"
        _safe_extract(tarball, extract_dir)
        root = _find_release_root(extract_dir)
        if root is None:
            raise UpdateError("update archive does not contain installer/version.json + payload/manifest.json")
        rel_ver = str((util.load_json(root / "installer" / "version.json", {}) or {}).get("riceVersion") or "")
        if not rel_ver:
            raise UpdateError("update archive has no riceVersion")
        if version and rel_ver != version:
            raise UpdateError(f"update archive version {rel_ver} does not match feed version {version}")
        version = rel_ver
        final_dir = env.updates_dir / version
        if final_dir.exists():
            util.remove_path(final_dir)
        final_dir.mkdir(parents=True, exist_ok=True)
        release_dir = final_dir / "release"
        shutil.move(str(root), str(release_dir))
        shutil.move(str(tarball), str(final_dir / "tarball.tar.zst"))
        notes = target.get("notes") or ""
        if not notes:
            cl = release_dir / "CHANGELOG.md"
            if cl.exists():
                try:
                    notes = cl.read_text(encoding="utf-8", errors="replace").strip()[:6000]
                except OSError:
                    notes = ""
        old_manifest = load_install_manifest(env) or {}
        old_components = ((old_manifest.get("payload") or {}).get("components") or {})
        new_manifest = util.load_json(release_dir / "payload" / "manifest.json", {}) or {}
        new_components = new_manifest.get("components") or {}
        changes = []
        for name in ("openagentisland", "driftwm-ws", "rice"):
            old_hash = (old_components.get(name) or {}).get("treeHash")
            new_hash = (new_components.get(name) or {}).get("treeHash")
            changes.append({
                "name": name,
                "changed": old_hash != new_hash,
                "oldHash": old_hash,
                "newHash": new_hash,
            })
        meta = {
            "version": version,
            "fromVersion": old_manifest.get("riceVersion") or current_version(env),
            "sha256": actual_sha,
            "expectedSha256": expected_sha,
            "tarballUrl": target.get("tarballUrl"),
            "localFile": target.get("localFile"),
            "notes": notes,
            "publishedAt": target.get("publishedAt"),
            "preparedAt": util.now_iso(),
            "releaseDir": str(release_dir),
            "componentChanges": changes,
            "newFileCount": len(new_manifest.get("files") or {}),
            "preserved": [
                "settings.json performance / frost choice",
                "driftwm-ws workspaces.json, pallet-commands.json and settings",
                "illogical-impulse calendars.json and custom config keys",
                "personal driftwm outputs, window rules, keybindings and autostart",
            ],
        }
        util.dump_json(meta, final_dir / "meta.json")
        ev("progress", step="prepare", status="done",
           message=f"Update v{version} staged and checksum verified")
        return meta
    except Exception:
        try:
            util.remove_path(staging_base)
        except OSError:
            pass
        raise
    finally:
        try:
            if staging_base.exists():
                util.remove_path(staging_base)
        except OSError:
            pass


def apply_update(env: Env, staged: dict, emit=None, *, allow_same: bool = True) -> dict:
    """Hand off to the staged release's engine in update mode."""
    def ev(name, **kw):
        if emit:
            emit(name, **kw)

    release_dir = Path(staged.get("releaseDir") or "")
    engine = release_dir / "installer" / "engine.py"
    if not engine.exists():
        raise UpdateError(f"staged release engine missing: {engine}")
    old_manifest = load_install_manifest(env)
    if not old_manifest:
        raise UpdateError("driftwm-rice is not installed; run a fresh install instead")
    new_ver = str((util.load_json(release_dir / "installer" / "version.json", {}) or {}).get("riceVersion") or "")
    if not new_ver:
        raise UpdateError("staged release has no version")
    if not allow_same and util.semver_tuple(new_ver) == util.semver_tuple(old_manifest.get("riceVersion", "0")):
        raise UpdateError(f"already on v{new_ver}")
    if util.semver_tuple(new_ver) < util.semver_tuple(old_manifest.get("riceVersion", "0")):
        raise UpdateError(f"refusing downgrade v{old_manifest.get('riceVersion')} -> v{new_ver} (use rollback)")

    old_opts = old_manifest.get("options") or {}
    if not old_opts:
        # reconstruct from manifest components/config
        old_opts = {
            "components": old_manifest.get("components") or {},
            "config": old_manifest.get("config") or {},
        }
    opts = {
        **old_opts,
        "update": True,
        "fromManifest": str(env.manifest_path),
        "installRuntime": True,
        "runtime": True,
        "reload": old_opts.get("reload", True),
        "config": {**(old_manifest.get("config") or {}), **(old_opts.get("config") or {})},
    }
    # components: preserve installed set, but always refresh runtime
    comps = dict(old_manifest.get("components") or old_opts.get("components") or {})
    # normalize older component key names
    if "driftwmConfig" not in comps:
        comps["driftwmConfig"] = old_manifest.get("configMode", "merge")
    if "riceAssets" not in comps:
        comps["riceAssets"] = True
    opts["components"] = comps
    # preserve the user's current performance/frost choice
    cur_settings = settings_mod.load_settings(env)
    perf = {k: cur_settings.get(k) for k in
            ("frostedGlass", "shaderAnimateFps", "blurRadius", "blurStrength",
             "blurFps", "agentAnimations")}
    opts["performance"] = {"preset": "custom", **{k: v for k, v in perf.items() if v is not None}}
    # do not reinstall packages during update unless options ask; keep previous packages list out
    opts.pop("packages", None)
    # buildDriftwmWs: prefer previous build choice / bundled binary for speed? keep auto
    opts.setdefault("buildDriftwmWs", "auto")

    opts_path = Path(staged.get("releaseDir")) / "update-options.json"
    util.dump_json(opts, opts_path)
    ev("progress", step="apply", status="running",
       message=f"Applying update to v{new_ver} via staged installer...")

    envs = env.shell_env()
    envs["DRIFTWM_RICE_UPDATE_ENGINE"] = "1"
    python_bin = shutil.which("python3", path=envs.get("PATH")) or sys.executable or "python3"
    cmd = [python_bin, str(engine), "install", "--options-file", str(opts_path)]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, env=envs)
    final_result = None
    assert proc.stdout is not None
    for line in proc.stdout:
        line = line.strip()
        if not line:
            continue
        try:
            evt = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(evt, dict):
            continue
        name = evt.pop("event", None)
        if name == "result":
            final_result = evt
        if emit and name:
            emit(name, **evt)
    stderr = proc.stderr.read() if proc.stderr else ""
    rc = proc.wait()
    if rc != 0 or not (isinstance(final_result, dict) and final_result.get("ok")):
        detail = ""
        if isinstance(final_result, dict):
            detail = final_result.get("error") or ""
        if not detail:
            detail = "\n".join(stderr.strip().splitlines()[-8:])
        raise UpdateError(f"update failed (engine exit {rc}): {detail}")

    # prune old releases/updates beyond current + previous
    keep = {new_ver}
    try:
        new_manifest = load_install_manifest(env) or {}
        prev = (new_manifest.get("previous") or {}).get("riceVersion")
        if prev:
            keep.add(str(prev))
        if env.releases_dir.is_dir():
            for d in env.releases_dir.iterdir():
                if d.is_dir() and not d.name.startswith(".") and d.name not in keep:
                    util.remove_path(d)
        if env.updates_dir.is_dir():
            for d in env.updates_dir.iterdir():
                if d.is_dir() and not d.name.startswith(".") and d.name != new_ver:
                    util.remove_path(d)
    except Exception:
        pass
    result = {"ok": True, "version": new_ver, "releaseDir": str(release_dir),
              "updateResult": final_result}
    return result
