# Changelog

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
