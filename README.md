# driftwm-rice

A portable, reversible installer + updater for the **driftwm rice**: the
OpenAgentIsland Quickshell shell, the driftwm-ws plugin and surfaces, the
driftwm config import (merge / replace / skip), bundled assets (YAMIS icons,
fonts, helper scripts, background shader), a single frost / performance
settings file, optional agent/mouse bridges, and a persistent self-updater.

Targets existing Arch-family (EndeavourOS / CachyOS / Arch) + driftwm
installs. It **never installs or upgrades driftwm itself**.

## Quick start

```sh
git clone https://github.com/jackb0back/driftwm-ws-rice.git
cd driftwm-ws-rice
./install.sh          # opens the GUI wizard (bootstraps quickshell if needed)
```

Or grab a release tarball directly:

```sh
curl -LO https://github.com/jackb0back/driftwm-ws-rice/releases/latest/download/driftwm-rice-v0.1.0.tar.zst
tar --zstd -xf driftwm-rice-v0.1.0.tar.zst && cd driftwm-rice-v0.1.0
./install.sh
```

## Layout

```
driftwm-rice/
├── install.sh                  bootstrap: ensures quickshell, opens GUI or forwards CLI
├── launcher/driftwm-rice       installed launcher (GUI or CLI via current runtime)
├── installer/
│   ├── version.json            rice release version (semver) + minimum versions
│   ├── engine.py               Python 3 stdlib CLI (NDJSON events)
│   ├── core/                   detect/plan/install, toml merge, settings, backup, updater, migrations
│   ├── pages/ components/ theme/  Quickshell/QML GUI (independent of personal shell)
│   ├── data/deps.json          dependency manifest
│   ├── data/update.json        default update feed config (GitHub Releases)
│   └── migrations/             ordered, idempotent, once-only migrations
├── payload/
│   ├── manifest.json           file/component hashes + shipped defaults
│   ├── openagentisland/        cleaned Quickshell config + bridge runtime
│   ├── driftwm-ws/             source snapshot + prebuilt binary fallback + Quickshell surfaces
│   └── rice/                   config templates, shader, scripts, YAMIS icons, fonts
├── scripts/
│   ├── package-payload.sh      snapshot + sanitize + manifest
│   └── release.sh              build dist/driftwm-rice-v<ver>.tar.zst + SHA256SUMS + latest.json
└── tests/                      engine, packaging/sanitize, and updater end-to-end tests
```

## Install (GUI)

```sh
./install.sh
```

`install.sh` checks for `qs` (Quickshell) and, if missing on an Arch-family
system, bootstraps it with `pacman` (via `pkexec` or `sudo`), then launches the
standalone Quickshell GUI (`DRIFFWM_RICE_APP_ROOT` + `qs -p installer/shell.qml`).

Fresh installs walk through:

1. **Welcome** — preflight checks, existing installs, disk space, dependency
   status with **Install missing**.
2. **Components** — OpenAgentIsland shell, driftwm-ws plugin (+ binary mode),
   rice assets (YAMIS icons, fonts, scripts, shader), driftwm config
   **Merge / Replace / Skip** with sub-options and diff preview, optional agent
   bridge hooks (Claude Code, OpenCode, Hermes-compatible), optional
   side-button bridge (unchecked: needs `input` group + `/dev/uinput`).
3. **Performance** — **Frosted** (default), **Solid / Fast**, or Custom;
   frosted glass toggle, shader fps, blur radius/strength/fps, agent
   animations, and **Apply & preview**.
4. **Review** — engine dry-run plan, keybinding/window-rule conflicts, config
   diff preview, warnings, backup location.
5. **Install** — streamed step progress + live log; errors offer Retry,
   Rollback, or Back (failed installs restore the backup automatically).
6. **Finish** — summary, applied settings, backup path, rollback button.

Nothing changes on disk until **Install**. Closing before that is safe.

## Installed mode / updates

Once a manifest exists (`~/.local/state/driftwm-rice/manifest.json`), the
launcher opens in installed mode:

- dashboard with installed version, components, system checks, performance
  settings, **Check now**, **Update now**, **Skip this version**, and
  **Update from file…** (offline `.tar.zst`),
- update flow: **What's new** (changelog, component/file diff, preserved
  settings summary) → **Apply** (download/verify backup/staged handoff to the
  new release engine) → **Done** (rollback available),
- **Rollback last install**, **Customize / reinstall**.

Updates preserve `~/.config/driftwm-rice/settings.json` (frost/performance),
driftwm-ws runtime data (`workspaces.json`, `pallet-commands.json`,
`settings.json`), illogical-impulse `calendars.json` and unrelated keys, and
user customizations in `driftwm/config.toml` via 3-way merge against the
previous shipped defaults. Auto update check on launch is on (non-blocking);
disable with `DRIFTWM_RICE_NO_UPDATE_CHECK=1`. The default feed is the
[GitHub Releases](https://github.com/jackb0back/driftwm-ws-rice/releases) of
this repo (`installer/data/update.json`). Override for tests/self-hosting
with `DRIFTWM_RICE_UPDATE_FEED=<url or file://...>`.

```sh
driftwm-rice                    # GUI (dashboard if installed)
driftwm-rice update --check     # JSON update check
driftwm-rice update --yes       # apply latest from feed
driftwm-rice update --file driftwm-rice-v0.2.0.tar.zst --yes
driftwm-rice update --check --json
driftwm-rice status             # installed state + detect summary
driftwm-rice rollback [--backup-id ID] [--no-reload]
driftwm-rice uninstall [--purge-state]
```

`install.sh` also forwards CLI commands:

```sh
./install.sh --check                          # preflight JSON (engine detect)
./install.sh --cli detect
./install.sh --cli plan --options '<json>'
./install.sh --cli install --options-file opts.json [--no-reload]
./install.sh --update <tarball> [--yes]       # CLI update
```

The installer installs its own runtime so updates do not require re-downloading:
- `~/.local/share/driftwm-rice/releases/<version>/`
- `~/.local/share/driftwm-rice/current` symlink
- `~/.local/bin/driftwm-rice` launcher
- state/manifests/logs: `~/.local/state/driftwm-rice/`
- backups: `~/.local/state/driftwm-rice/backups/<timestamp>/`

## Performance / frost settings

Single source of truth: `~/.config/driftwm-rice/settings.json` (schema v1):

```json
{
  "version": 1,
  "frostedGlass": true,
  "shaderAnimateFps": 30,
  "blurRadius": 4,
  "blurStrength": 0.9,
  "blurFps": 10,
  "agentAnimations": "calm",
  "todoPath": ""
}
```

| Preset | Frost | Shader fps | Blur | Agent animations |
|---|---|---|---|---|
| **Frosted** (default) | on | 30 | radius 4, strength 0.9, 10 fps | calm |
| **Solid / Fast** | off | 5 | radius 4, strength 0.9, 2 fps | calm |
| Custom | toggle | 0–60 (0 = frozen) | radius 1–8, strength 0–1, 0–30 fps | calm / normal |

Both Quickshell configs read the file live via `RiceSettings.qml`. The engine
also writes driftwm `[effects]` and `[background]` fields and reloads driftwm
over IPC (`driftwm msg action reload-config`).

```sh
driftwm-rice apply-performance --settings '{"performance":{"preset":"solid"}}'
```

`DRIFTWM_RICE_NO_RELOAD=1` disables shell restarts and driftwm reload (also
available as `--no-reload` / `"reload": false` in options) for tests/headless
runs.

## Google Calendar (calendar widget)

The notch's calendar tab starts empty until you connect a calendar — the tab
itself shows these instructions while nothing is configured.

1. Open [calendar.google.com](https://calendar.google.com) → gear icon →
   **Settings** → under *Settings for my calendars* pick the calendar.
2. Scroll to **Integrate calendar** and copy the **Secret address in iCal
   format** (`https://calendar.google.com/calendar/ical/…/basic.ics`). This
   URL grants read access to the whole calendar — treat it like a password.
3. List it in `~/.config/illogical-impulse/calendars.json`:

   ```json
   {
     "calendars": [
       { "name": "Personal", "url": "https://calendar.google.com/calendar/ical/…/basic.ics", "color": "" },
       { "name": "Work",     "url": "https://calendar.google.com/calendar/ical/…/basic.ics", "color": "#039BE5" }
     ]
   }
   ```

`name` labels its events; an empty `color` gives each event a stable colour
from the Google event palette (hash of its UID), or set one hex colour for
the whole calendar. The parser handles recurring events (`RRULE` with
INTERVAL/COUNT/UNTIL/BYDAY), `EXDATE`, `RECURRENCE-ID` overrides and all-day
events over a ±120/200-day window.

Notes:

- Saving the file usually hot-reloads; if events don't appear within a
  minute, restart the shell (`kill $(qs list --all | grep -A5
  'openagentisland/shell.qml' | grep 'Process ID' | awk '{print $3}')` —
  qs-keep relaunches it immediately). Editors that save via rename can drop
  the file watch.
- If events suddenly vanish, the secret address may have been reset (Google
  rotates it) or the network can't reach `calendar.google.com`.
- The installer never touches an existing `calendars.json` — fresh installs
  only create an empty template when it's absent, and installs, updates and
  rollbacks preserve your file byte-for-byte.

## Safety / backups / rollback

- Engine runs as the normal user and refuses root; only `pacman` package
  installation escalates (`pkexec`).
- Before every replaced/edited file is changed, it is backed up under
  `~/.local/state/driftwm-rice/backups/<timestamp>/` with a JSON manifest of
  original/absent paths and new hashes. Symlink targets and directories are
  recorded for restore.
- Atomic writes; `driftwm --check-config` validation after config edits with
  automatic restore on failure.
- Failed install/activation restores the backup automatically. Rollback is
  also available manually from the GUI or CLI; no default config/bind is
  silently overwritten (conflicts are reported and skipped unless explicitly
  requested in `overwriteConflicts`).
- Uninstall restores the state from before the first install.

## Settings / options (automation)

```json
{
  "components": {
    "openagentisland": true,
    "driftwmWs": true,
    "riceAssets": true,
    "icons": true,
    "fonts": true,
    "scripts": true,
    "driftwmConfig": "merge",
    "agentBridge": {"enable": true, "claude": true, "opencode": true, "hermes": true},
    "sideButtons": false,
    "performance": true,
    "runtime": true
  },
  "config": {
    "applyPerformance": true,
    "applyBackground": true,
    "keybindings": true,
    "autostart": true,
    "blurWindowRules": true,
    "overwriteConflicts": []
  },
  "performance": {"preset": "frosted"},
  "buildDriftwmWs": "auto",
  "reload": true
}
```

`buildDriftwmWs`: `auto` (cargo if available, else bundled binary), `source`,
or `binary`. `--options-file` / `--options` accept a JSON file or inline JSON.

## Building a release

```sh
scripts/package-payload.sh      # snapshot ~/openagentisland + ~/driftwm-ws, sanitize, manifest
scripts/release.sh              # dist/driftwm-rice-v<ver>.tar.zst + SHA256SUMS + latest.json
```

`--version`, `--base-url`, `--notes`, `--out`, `--skip-payload` are available
for release tests/self-hosting. Payload sanitization refuses personal paths,
calendar URLs, and private data.

## Tests

```sh
python3 -m unittest discover -s tests -v
```

Covers TOML/JSON merge + conflicts, path placeholder expansion, settings
presets, backups + rollback roundtrip, plan/preview, payload sanitize gate,
fixture-home end-to-end install/rollback, and updater end-to-end with local
release archives + local HTTP/file feeds (checksum mismatch, offline file,
preserved settings/config, skip-version, rollback).
