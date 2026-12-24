# Changelog

## 0.1.1

- Updater: activation is now headless-aware — updating over SSH/TTY restarts
  shells through the session's qs-keep watcher (or skips with a warning)
  instead of failing activation and rolling back the whole update.
- Updater: a recorded `replace` config mode is downgraded to a 3-way merge on
  update, so the template is never re-rendered over customizations the user
  made after installing.
- GPU support in the bottom-left island: vendor-detected GPU ring
  (`developer_board`, red past 95% utilization), utilization chart and
  VRAM/temperature row in the expanded view. NVIDIA via `nvidia-smi`
  (with a numeric-probe guard against broken drivers), AMD via amdgpu
  sysfs, hidden entirely on GPUs that expose nothing readable
  (e.g. Intel iGPUs).
- Calendar setup guidance: the calendar tab's empty state now walks
  through connecting a Google Calendar (secret iCal address →
  `~/.config/illogical-impulse/calendars.json`), the installer's Finish
  page has a "Connect your Google Calendar" card, and the README has a
  full calendar section.
- Updater feed hardening from 0.1.0 → GitHub releases of this repo with
  asset-based fallbacks.

## 0.1.0

First release of driftwm-rice.

- Quickshell/QML wizard installer (Welcome, Components, Performance, Review,
  Install, Finish) with installed-mode dashboard and update flow.
- Python 3 stdlib engine: `detect`, `plan`, `install`, `apply-performance`,
  `check-update`, `prepare-update`, `apply-update`, `update`, `skip-update`,
  `status`, `rollback`, `uninstall`, `install-packages`, `deps-check`.
- Payload: cleaned OpenAgentIsland config + bridge, driftwm-ws source/prebuilt
  binary/surfaces, YAMIS icon theme, bundled fonts, helper scripts, blobs
  shader, config templates and sanitized default manifestations.
- driftwm config import with Merge (default) / Replace / Skip, comment-
  preserving merge, keybinding/window-rule conflict reporting, shader
  background, effects, autostart and blur window rules.
- Single `~/.config/driftwm-rice/settings.json` performance/frost source of
  truth with Frosted (default), Solid/Fast, and Custom presets + live preview.
- Backups with manifest, atomic writes, validation + automatic rollback,
  ordered migrations, and manual rollback/uninstall.
- Self-updater: GitHub Releases feed (configurable/overridable), staging +
  checksum verification, staged handoff to the new release engine, 3-way
  merge, preserved user state, offline tarball updates, skip-version, and
  release archive builder (`scripts/release.sh`).
