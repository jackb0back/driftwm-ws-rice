# driftwm-ws

Workspaces, viewport tiling, and a scratch area for the
[driftwm](https://github.com/malbiruk/driftwm) infinite-canvas compositor —
implemented entirely outside the compositor, over its IPC socket
(`driftwm msg`, wire protocol in driftwm's `docs/ipc.md`). No recompile, no
fork: the binary is a plain Wayland-adjacent CLI you bind to keys.

The roadmap and design decisions live in **[docs/plan.md](docs/plan.md)** —
read it before extending. The model in one line: workspaces are grids of
display-sized cells, tiling always fills a display-sized region (the
camera's containing cell), and a scratch zone is a 1×1 auto-tiled workspace.

## Install

From a checkout (needs a Rust toolchain, rustc ≥ 1.85 for edition 2024):

```sh
./install.sh
```

`install.sh` builds (when Cargo.toml is present) or installs a bundled
prebuilt binary (when not), and puts `driftwm-ws`, the optional rofi menu
(`driftwm-ws-menu`) and the Quickshell command surfaces
(`~/.config/quickshell/driftwm-ws/`) into place:

```sh
PREFIX=/opt/driftwm ./install.sh   # choose a destination
./install.sh --build               # force a source build
./install.sh --uninstall           # remove the installed files
```

To copy the tool to another driftwm machine without a Rust toolchain there,
pack a tarball here and install it there:

```sh
scripts/release.sh                             # here: dist/driftwm-ws-<version>-<arch>.tar.gz
tar xf driftwm-ws-<version>-<arch>.tar.gz      # there
cd driftwm-ws-<version> && ./install.sh
```

A prebuilt binary needs a glibc as new as the build machine's; if the target
is older, run `./install.sh --build` there (or clone and `./install.sh`).

Requires a running driftwm session (`$XDG_RUNTIME_DIR/driftwm/ipc-$WAYLAND_DISPLAY.sock`,
or `DRIFTWM_SOCKET` to point elsewhere).

## Commands

### Workspaces — boxed clusters

A workspace is a named **grid of display-sized cells** on the canvas plus a
viewing zoom (the plan's D2 model: tiling regions are always display-sized,
so a box is `cols × rows` cells of one viewport each). `save` records the
active output's viewport — snapped to whole cells — and exports a **native
bookmark** under the same name: waybar sees it over `ext-workspace-v1`,
`go-to-bookmark` bindings can target it, and driftwm's `active_bookmark`
tracks it. The zoom (which driftwm's bookmarks don't carry) and the cell
grid live in `~/.config/driftwm-ws/workspaces.json`.

```sh
driftwm-ws workspace save work       # box = current viewport, snapped to cells
driftwm-ws workspace save 2:2        # size spec: a 2x2-display box, auto-named
driftwm-ws workspace save proj 3:2   # named 'proj', a 3x2-display box
driftwm-ws workspace jump work       # frame the whole box (fit zoom + centered)
driftwm-ws workspace jump next       # cycle (prev works too)
driftwm-ws workspace list
driftwm-ws workspace send work --cluster   # focused window (or its cluster) into 'work'
driftwm-ws workspace remove work
driftwm-ws workspace move work here   # reposition the box + its contents
```

`jump` frames the whole box from whichever output is focused — a workspace
is a canvas region, so the saved output (and its cell size) is informational:
if that output is still connected and changed size, `jump` prints a note
suggesting `save` to refresh the cells. `send` lands in the target's saved
camera cell and preserves cluster-relative offsets; the camera is untouched.
A workspace literally named `next` or `prev` is addressed with `=next`
(cycling claims the bare names).

### Rofi power menu

`scripts/driftwm-ws-menu` is a search-and-run menu over the workspace
store: jump (marks the box you're inside), send the focused cluster,
delete (including the exported bookmark), create with a prompted name,
and the tiling verbs. Read-only over the store file — mutations go
through the CLI, so it never races the single-writer rule.

```toml
"mod+x" = "exec pkill rofi || driftwm-ws-menu"
```

### Undo / redo

Every mutation (tiles, retiles, swaps, resizes, splits, sends, workspace
create/remove/resize, zone create/delete, insets) is recorded to a journal
(`$XDG_STATE_HOME/driftwm-ws/journal.json`, last 64 operations) together
with the region's tiling state it changed — undo restores the
arrangement, not just the pixels, including rolling back unjournaled
drags that happened after the operation. Redo re-applies it. New
mutations truncate the redo tail, standard undo semantics.

Window ids are only valid within one compositor session — undo across a
compositor restart restores what it can (the store) and skips windows
whose ids died. ids restart at zero after a restart, so a restored id can
theoretically name a different window; undo is best-effort there, not
guaranteed.

```toml
"mod+z" = "spawn driftwm-ws undo"     # (taken by zoom-reset in the default config)
"mod+y" = "spawn driftwm-ws redo"
```
The power menu (`mod+x`) shows "↶ undo" / "↷ redo" entries with the label
of what they'd act on.

### Box outlines — the background shader, combined

`boxes sync` composes your background shader with an outline overlay for
every saved workspace. Your shader file is **never modified**: the tool
reads it, renames its `main`, appends the overlay, and writes the composed
result to `~/.config/driftwm-ws/generated/bg-boxes.glsl`.

```sh
driftwm-ws boxes sync                    # discovers your shader from driftwm's config
driftwm-ws boxes sync --apply            # also repoint [background] path (backs up config first)
driftwm-ws boxes sync --color #ff5588 --width 3
```

Saving or removing a workspace regenerates the composed shader
automatically once it's active. The overlay always declares `u_zoom`, so
the composed shader renders live (immune to `cache_shader`) and lines stay
screen-constant at every zoom. If your shader has no single `void main(`,
the tool refuses and leaves the last good file — widget-frame windows
(the `driftwm-decal` pattern) are the fallback. Editing your base shader
afterwards needs one `boxes sync` re-run; the daemon will automate that.

`dev/boxcheck.py` verifies the rendering end-to-end with pixel assertions:
all four edges of a throwaway workspace, on driftwm's canvas re-render
*and* on a real `grim` grab of the screen, at two zoom levels (line width
screen-constant via `u_zoom`), fully restoring state afterwards.

### Tiling — to the current region

Lay out the tileable windows intersecting the tiling region — the camera's
cell inside a workspace box, or the tiling zone (skips widgets, suspended
stand-ins and windows a driftwm `tiling_ignore` rule matched; Fit/Fill
windows are included — reclaiming windows placed by other actions is the
tiler's job):

```sh
driftwm-ws tile master            # focused window left, rest stacked right
driftwm-ws tile master --ratio 0.65
driftwm-ws tile grid              # near-square grid
driftwm-ws tile vstrip --gap 0
driftwm-ws tile hstrip --ids 3,5,9
```

**Region rules** (D2 — tiling regions are always display-sized):
- **spatial**: you tile what you're looking at. The camera's cell inside a
  workspace box wins when you're in one — even with a tiling zone open
  elsewhere;
- a **tiling zone** (`mod+n`) wins when the camera is inside it (and it
  still captures bare canvas, so `mod+n` → `mod+g` keeps working after
  panning). Zones are bound to the output they were created on;
- else `mod+g` **refuses** — bare canvas with no zone has no tiling
  region (create a zone or a workspace first). Tiling never scales with
  the viewing zoom: zoomed-out viewports would hand clients 2–4×
  oversized buffers. `tile --region viewport` forces a display-sized
  region centered on the camera regardless.

**Clamp reflow**: clients that refuse a size (their own min/max) keep
their committed size; the remaining windows share what's left so rows and
columns stay tight instead of leaving holes. Master and strips reflow;
grid reports clamps (2D redistribution needs containers — later). When
the committed sizes can't fit the layout at all, the command says so
rather than overlapping windows; manually resized ("pinned") windows keep
their size through reflow and swaps.

**Freeform resizing**: `resize <dir> [px | NN%]` sizes the focused pane —
steps in screen px or a percent of the region (`10%` scales across
displays). Panes may run from ~2% to 98% of the span with a 20px floor;
your clients' own minimum sizes are the practical limit (a refusing
client clamps and the layout reflows around it). The opposite arrow
always undoes the previous step, and the split persists across retiles.

**Nested grid**: the grid is rows of columns with per-row widths. A
resize moves only the boundary to the direct neighbor — widening the
top-left window takes space from its right neighbor and leaves the row
below's widths alone (the old shared column weights dragged the whole
column along). Every pane can also split in any direction, and row
widths survive windows opening and closing.

**Fill** (`mod+m`, `mod+shift+m`): `mod+m` makes the focused window fill
the region **the window itself is in** — the workspace cell, sub-
workspace, or tiling zone containing it; on bare canvas it grows
display-sized exactly where it is (never teleported to the camera, and a
window pulled out of a tiling zone stays out). It's journaled (undo
restores the window) and a pallet command ("Fill region"). A dynamically
tiled zone refuses: its watcher would immediately re-tile the filled
window — tiling is the fill mechanism there. `mod+shift+m` stays
driftwm's native fit-window-snapped, but only when the focused window is
outside a workspace (inside one it refuses and points at `mod+m`);
whole-workspace fills stay script-facing (`fill workspace`) — they get
messy with zoning and tiling.

### Dynamic tiling and the palette

`mod+g` (`tile auto`) is the dynamic-tiling switch for whatever region
you're looking at — a tiling zone, a workspace cell, a sub-workspace
cell:

- **No rule yet** → dynamic tiling starts: the windows place as a grid,
  the rule persists, and a **watcher** spawns detached (its output lands
  in `$XDG_STATE_HOME/driftwm-ws/watch-*.log`). From then on new windows
  in the region split the focused pane, bspwm-style.
- **Rule already there** → nothing is overridden. The command only seats
  windows that aren't tiled yet (reserved split slots fill first) and
  makes sure a watcher is alive — one that died (crash, compositor
  restart) is revived, claiming the region's recorded pid. Watchers also
  work for workspace cells now, not just zones, and they follow the
  region if the workspace moves.

The region's **rule** is its stored layout + order + splits; the region
itself (zone outline, workspace box) is separate and outlives any rule
change.

`mod+alt+g` opens the **tiling view of the command pallet** — the query
comes pre-seeded with `tile`, so every preset is listed immediately and
typing narrows (`tile grid`):

- `auto` — dynamic tiling (same as `mod+g`),
- presets: `master`, `grid`, `columns` (vstrip — your "three windows in
  a row"), `rows` (hstrip), `bsp`, `spiral` — picking one **overrides**
  the rule with that layout's fresh defaults; a running watcher picks up
  the change on its next tick (it re-reads the rule from the store),
- `turn tiling off here` — the watcher stops and the rule clears;
  **windows stay where they are**, the zone/box stays, and undo brings
  the rule back (without a watcher — `mod+g` restarts one). The same
  verb is available directly as `tile off`.

`tile menu --list` prints the rofi palette's entries without opening it
(for scripts and tests); the keybind itself now uses the pallet.

Sizes are visual frames (title bar included), so grids tile exactly across
CSD/SSD windows. Scripted placement bypasses the snap pipeline by design:
the tiler owns its fit-view. Post-tile nudges are the user's
(`resize-to-snap` etc.), or the tiling zone's auto-retile (M4).

### Overlay & UI — Quickshell surfaces (2026-12)

Three companion surfaces ship with this repo as a **standalone Quickshell
config** (`quickshell/`): `install.sh` copies it to
`~/.config/quickshell/driftwm-ws/`, and it runs with `qs -c driftwm-ws`.
They are driven by this CLI as a dumb backend — ranking logic in testable
Rust, pixels and input in QML:

- **Canvas icons** — while zoomed out (zoom < 0.85), every window's app
  icon renders at its top-left on a click-through overlay, sized with the
  window's on-screen footprint (clamped 22–64px). Positions use driftwm's
  own projection, `screen = (canvas − camera) · zoom` with the wire's
  center-based Y-up coords flipped: `sx = W/2 + (px − camx)·z − w·z/2`,
  `sy = H/2 + (camy − py)·z − h·z/2`. State arrives over one live
  `driftwm msg subscribe` feed shared by all three surfaces
  (`DriftwmState.qml`).
- **Command pallet** (`mod+x`, window search `mod+s`, file search `mod+space`) — a launcher over
  `pallet search`'s ranked results: commands, workspace verbs and tiling
  presets; verb prefixes (`del x`, `to x`, `new x`, `tile x`) route the
  query and stay authoritative, kind weights order the bare-name case
  (jump above send above delete), subsequence matching tolerates typos,
  and recent picks boost. On top of the keyword ranking sits a **semantic
  pass**: the query is embedded by `seeker-serve` (`POST /embed`, model
  kept warm) and candidates — their embeddings cached on disk against a
  text fingerprint — are scored by cosine, so "make the wall closer"
  finds `XR: wall closer` and "step the journal back" finds Undo. Serve
  down degrades to keyword-only, quietly.
  Empty query shows the last three picks (`pallet history`). Window mode
  lists only open windows with app icons and **live-pans the camera to
  the highlighted window** (`driftwm msg camera` writes are animated);
  Enter focuses it, Esc returns the camera to where the search started.
  File mode (`mod+space`) queries Seeker — the semantic file index — over
  its local server (`seeker-serve`, 127.0.0.1:8377, model kept warm; the
  `seeker search <q> --json` CLI is the fallback) and opens the picked
  file with `xdg-open`; results dedupe by path and keep the best chunk.
- **Workspace sidebar** — a left-edge notch of colored dots (colors from
  the workspace store, deterministic palette when unset): a quarter of
  the screen high, centered on the edge, that expands on hover to
  name+dot rows. This screen's camera's workspace wears the lighter
  squircle; hovering a row shows a distinct shade. Styled after the user's
  waybar notch (#171717, outer corners rounded). The notch reserves its
  strip via `insets left 44`; the expansion overlays the canvas while
  hovered. Click = `workspace jump`.

**Multi-monitor.** All three surfaces follow the displays: the sidebar and
canvas-icon overlay instantiate once **per screen** (`Variants` over
`Quickshell.screens`), each projecting through *its own* output's
camera/zoom, and the pallet opens on the focused output (then stays pinned
there for that session). Workspaces are canvas regions and work from any
output — `jump`/`send`/`tile` no longer require the output a box was saved
on, and tiling recognizes a workspace box under any output's camera.
Tiling zones remain bound to the output they were created on.

The tiling presets also live in the pallet: `mod+alt+g` opens it with
the query seeded to `tile`, listing every preset — typing narrows
(`tile grid`). The rofi implementation stays available as the `tile menu`
CLI verb for scripts; `scripts/driftwm-ws-menu` likewise remains for
terminal use — the power-menu entries it used to own live in the pallet.

### Scratch — a tiling zone at your camera

`mod+n` creates a **tiling zone**: a display-sized box **centered where
your camera is**, outlined in the background shader, with the visible
windows tiled inside it. New windows opening in the zone adopt
bspwm-style: they split the pane of the window that had focus, taking
half of it (a reserved half from `split` fills first; layouts that can't
express the split fall back to appending). `mod+ctrl+n` **deletes the
zone** — the outline disappears and windows stay where the tiling put
them.

```sh
driftwm-ws scratch on                   # zone at the camera, master layout
driftwm-ws scratch on --scope focused   # just the focused window
driftwm-ws scratch on --layout grid
driftwm-ws scratch status
driftwm-ws scratch off                  # delete the zone
```

Zones never appear as workspaces or bookmarks — they're invisible to the
workspace menu by design, and each zone belongs to the output it was
created on. The zone's watcher process runs until deleted; writing the
camera exits fullscreen — driftwm's policy, not a bug.

## Wiring into driftwm

`driftwm-ws keybinds sync` reports the driftwm-ws keymap against your
driftwm config — what's wired, what's missing, and which keys you've bound
to something else (those are reported as conflicts and never touched).
`--apply` inserts the missing ones at the end of `[keybindings]`, backing
the config up to `config.toml.bak-driftwm-ws` first; driftwm reloads the
config on write:

```sh
driftwm-ws keybinds sync          # report
driftwm-ws keybinds sync --apply  # wire the missing ones
```

The full set it manages (the pallet keys target the shipped Quickshell
config):

```toml
[keybindings]
"mod+x" = "spawn qs -c driftwm-ws ipc call pallet open"
"mod+s" = "spawn qs -c driftwm-ws ipc call pallet openWindows"
"mod+alt+g" = "spawn qs -c driftwm-ws ipc call pallet openTiling"
"mod+g" = "spawn driftwm-ws tile auto"
"mod+m" = "spawn driftwm-ws fill"
"mod+shift+m" = "spawn driftwm-ws fill native"
"mod+j" = "spawn driftwm-ws workspace jump next"
"mod+ctrl+j" = "spawn driftwm-ws workspace jump prev"
"mod+o" = "spawn driftwm-ws workspace send next --cluster"
"mod+n" = "spawn driftwm-ws scratch on"
"mod+ctrl+n" = "spawn driftwm-ws scratch off"
```

(adjust for keys driftwm already uses — `mod+1-4`, `mod+w`, `mod+m`, ...)

`mod+x` opens the command pallet (replacing the old rofi power menu) and
`mod+s` its window-search mode; the Quickshell surfaces are described under
"Overlay & UI" above. Without Quickshell (or without a compositor that runs
it), `scripts/driftwm-ws-menu` is the rofi fallback for the power-menu
entries, and every verb stays available from the CLI. Existing configs that
import `modules/driftwm/` (e.g. the author's `openagentisland`) keep working
unchanged.

### Mouse side buttons

`driftwm-ws back [up|down|left|right]` navigates toward the **nearest screen
edge** (or an explicit direction): it steps to the neighboring sub-workspace
when there is one, else focuses the nearest window that way (wrapping inside
the space). With the pointer nearer the **middle of the screen** than any
edge, it instead centers the focused window's (sub)workspace — the same as
`mod+c`. The zone comes from the pointer's canvas position mapped back
through its output's camera and zoom — exact under fractional scaling — with
`xrandr --query` as the fallback for driftwm builds whose cursor reply has no
canvas coords. No compositor change is needed.

`driftwm-ws-buttons` (installed with the tool) is a small evdev/uinput bridge
that maps the mouse's side buttons onto it, with no compositor patch and no
restart:

- **back** → `driftwm-ws back`
- **forward** → holds Super and left-click while the button is held, so
  driftwm's own `mod+left` anywhere binding pans the canvas

It grabs the physical mouse and forwards everything through a uinput clone,
so the pointer keeps working normally; killing the process releases the grab
and restores the physical device. `/dev/uinput` must be writable and the
device readable (the `input` group is enough). Check what it would bind with
`driftwm-ws-buttons --list`, then add it to driftwm's `autostart` array:

```toml
autostart = [
  # ...
  "~/.local/bin/driftwm-ws-buttons &",
]
```

It is also safe to run by hand (`driftwm-ws-buttons -v` logs the device it
grabs); a lock file keeps a second copy from grabbing the mouse again. To
turn it off, `pkill driftwm-ws-buttons` (the mouse is released immediately)
and drop the `autostart` line; `install.sh --uninstall` removes the script.
`--device /dev/input/eventN` pins a specific mouse, `--once` exits when that
device disappears instead of rescanning.

## Conventions

Everything is center-based with **Y pointing up**, matching every driftwm
`msg` coordinate. `zoom` set is clamped by driftwm (out to fit-all, in to
native resolution); `camera`/`zoom` writes are animated, window
`move`/`resize` are not.

## Status / TODO

- [x] M0 — store versioning, CI, live-smoke harness
- [x] M1 — workspaces (cell model, cycling, cluster send) + `boxes sync`
      shader combining, live-verified
- [x] M2 — tiling v1: `--ratio`, clamp reflow, cell-region tiling
- [x] M3 — scratch v1: display-sized zone at the camera, auto-tiling
      watcher (reworked from the original park+exact-restore design — see
      the plan's decision log)
- [ ] M4 — daemon: subscribe core, drag debounce, auto-retile in `tiling`
      zones, CLI proxying, shader mtime watching
- [ ] M5 — polish: fuzzel pickers, frames-fallback docs, manpage
