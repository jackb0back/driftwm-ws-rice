#!/usr/bin/env bash
# install.sh — install driftwm-ws from a source checkout or a release tarball.
#
#   ./install.sh [options]
#     (none)       install to ${PREFIX:-$HOME/.local}/bin
#     --build      build from source even when a bundled binary is present
#                  (use when the target's glibc is older than the builder's)
#     --uninstall  remove the installed files
#     --help       this text
#
# Source checkout (Cargo.toml present): cargo build --release, needs
# rustc >= 1.85 (edition 2024). Release tarball (no Cargo.toml): installs the
# bundled prebuilt binary as-is. Both modes also install
# scripts/driftwm-ws-menu, the optional mouse side-button bridge
# (scripts/driftwm-ws-buttons, needs python3 + libevdev), and the Quickshell
# command surfaces (quickshell/ -> ~/.config/quickshell/driftwm-ws) when they
# are present.
# Errors go to stderr with exit code 1.

set -euo pipefail

need_major=1
need_minor=85 # edition 2024

say() { printf '%s\n' "$*"; }
warn() { printf 'install.sh: %s\n' "$*" >&2; }
die() {
  warn "$*"
  exit 1
}

usage() {
  sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

force_build=0
do_uninstall=0
for arg in "$@"; do
  case "$arg" in
  --build) force_build=1 ;;
  --uninstall) do_uninstall=1 ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    die "unknown option '$arg' — see --help"
    ;;
  esac
done

bindir="${PREFIX:-$HOME/.local}/bin"
qsdir="${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/driftwm-ws"

if [ "$do_uninstall" = 1 ]; then
  removed=0
  for f in "$bindir/driftwm-ws" "$bindir/driftwm-ws-menu" "$bindir/driftwm-ws-buttons"; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      rm -f "$f"
      say "removed $f"
      removed=1
    else
      say "not installed: $f"
    fi
  done
  if [ -d "$qsdir" ]; then
    rm -rf "$qsdir"
    say "removed $qsdir"
  else
    say "not installed: $qsdir"
  fi
  [ "$removed" = 1 ] || say "(nothing was installed under $bindir)"
  exit 0
fi

# Pick a mode: build from source when Cargo.toml is here, else install the
# bundled prebuilt binary.
[ "$force_build" = 0 ] || [ -f "$src/Cargo.toml" ] ||
  die "--build but no Cargo.toml here — this is not a source checkout; clone the repo"

if [ -f "$src/Cargo.toml" ]; then
  mode=build
elif [ -x "$src/driftwm-ws" ]; then
  mode=binary
else
  die "nothing to install: no Cargo.toml (source checkout) and no driftwm-ws binary next to install.sh"
fi

if [ "$mode" = build ]; then
  command -v cargo >/dev/null 2>&1 ||
    die "cargo not found — install rustup (https://rustup.rs), or unpack a release tarball and run this script there"
  rustc_out="$(rustc -V 2>/dev/null || true)"
  [ -n "$rustc_out" ] || die "rustc not found (cargo is) — your toolchain is incomplete"
  ver="${rustc_out#rustc }"
  major="${ver%%.*}"
  rest="${ver#*.}"
  minor="${rest%%.*}"
  if [[ ! "$minor" =~ ^[0-9]+$ ]]; then
    warn "could not parse rustc version '$rustc_out' — trying the build anyway"
  elif [ "$major" -lt "$need_major" ] || { [ "$major" -eq "$need_major" ] && [ "$minor" -lt "$need_minor" ]; }; then
    die "rustc ${major}.${minor} is too old — driftwm-ws uses edition 2024 (needs >= ${need_major}.${need_minor})"
  fi
  (cd "$src" && cargo build --release)
  binary="$src/target/release/driftwm-ws"
  [ -x "$binary" ] || die "build finished but $binary is missing"
else
  binary="$src/driftwm-ws"
fi

# The rofi menu is optional; tolerate its absence in odd tarballs.
menu=""
for candidate in "$src/scripts/driftwm-ws-menu" "$src/driftwm-ws-menu"; do
  if [ -f "$candidate" ]; then
    menu="$candidate"
    break
  fi
done

mkdir -p "$bindir"
# rm first: the old README recipe installed a symlink, and install(1) would
# write through it into the repo instead of replacing it.
rm -f "$bindir/driftwm-ws"
install -m 0755 "$binary" "$bindir/driftwm-ws"
if [ -n "$menu" ]; then
  install -m 0755 "$menu" "$bindir/driftwm-ws-menu"
else
  warn "scripts/driftwm-ws-menu not found — skipping the optional rofi menu"
fi

# Optional mouse side-button bridge (back/forward). It is a small Python
# daemon: no compositor patch and no restart.
buttons=""
for candidate in "$src/scripts/driftwm-ws-buttons" "$src/driftwm-ws-buttons"; do
  if [ -f "$candidate" ]; then
    buttons="$candidate"
    break
  fi
done
if [ -n "$buttons" ]; then
  install -m 0755 "$buttons" "$bindir/driftwm-ws-buttons"
  command -v python3 >/dev/null 2>&1 ||
    warn "python3 not found — driftwm-ws-buttons needs it"
  # Capture rather than pipe into `grep -q`: grep's early exit SIGPIPEs
  # ldconfig, and pipefail would then report libevdev as missing.
  libevdev_libs="$(ldconfig -p 2>/dev/null || true)"
  case "$libevdev_libs" in
  *libevdev*) ;;
  *) warn "libevdev not found — driftwm-ws-buttons needs it (it ships with wlroots desktops)" ;;
  esac
else
  warn "scripts/driftwm-ws-buttons not found — skipping the mouse side-button bridge"
fi

# The Quickshell command surfaces: a standalone config under our own name,
# so it never merges with an existing quickshell setup. Replaced wholesale
# on reinstall so removed files don't linger.
if [ -d "$src/quickshell" ]; then
  rm -rf "$qsdir"
  mkdir -p "$(dirname "$qsdir")"
  cp -R "$src/quickshell" "$qsdir"
else
  warn "quickshell/ not found — skipping the command surfaces (the rofi menu still works)"
fi

# Post-install checks: warnings only, the install itself is done.
"$bindir/driftwm-ws" --help >/dev/null 2>&1 || warn "the installed binary does not run — see the error above"

socket=""
if [ -n "${DRIFTWM_SOCKET:-}" ]; then
  socket="$DRIFTWM_SOCKET"
elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then
  socket="$XDG_RUNTIME_DIR/driftwm/ipc-${WAYLAND_DISPLAY:-wayland-0}.sock"
fi
if [ -n "$socket" ] && [ -S "$socket" ]; then
  say "driftwm session found at $socket"
elif [ -n "$socket" ]; then
  warn "no driftwm IPC socket at $socket — run driftwm-ws inside a driftwm session, or set DRIFTWM_SOCKET"
else
  warn "XDG_RUNTIME_DIR is unset, so the driftwm IPC socket can't be located — run driftwm-ws inside a driftwm session, or set DRIFTWM_SOCKET"
fi

case ":$PATH:" in
*":$bindir:"*) ;;
*) say "note: $bindir is not in PATH — add it to your shell's PATH to use the commands" ;;
esac

# Keybind report against the driftwm config — read-only; the user decides
# whether to --apply.
if out=$("$bindir/driftwm-ws" keybinds sync 2>/dev/null); then
  say "$out"
  case "$out" in
  *"dry run"*) say "run: driftwm-ws keybinds sync --apply   # to wire the missing ones" ;;
  esac
fi

say "installed:"
say "  $bindir/driftwm-ws"
[ -n "$menu" ] && say "  $bindir/driftwm-ws-menu"
if [ -d "$src/quickshell" ]; then
  say "  $qsdir (Quickshell surfaces — run: qs -c driftwm-ws)"
fi
say "keybind wiring, the rofi menu and the command pallet: see README.md ('Wiring into driftwm')"
