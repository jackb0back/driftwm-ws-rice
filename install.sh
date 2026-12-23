#!/usr/bin/env bash
# driftwm-rice installer entry point.
#
#   ./install.sh                 bootstraps quickshell if needed, opens the GUI
#   ./install.sh --cli <cmd...>  run the Python engine directly (detect, plan,
#                                install --options ..., status, rollback ...)
#   ./install.sh --update [args] update an installed rice (see engine.py update;
#                                a bare tarball path becomes --file <path>)
#   ./install.sh --check         print preflight JSON (engine detect)
#
# The GUI is a standalone Quickshell config; nothing is changed on disk until
# the installer's Review -> Install step. See README.md for details.
set -euo pipefail

self="$0"
while [ -L "$self" ]; do
    link="$(readlink "$self")"
    case "$link" in
        /*) self="$link" ;;
        *) self="$(dirname "$self")/$link" ;;
    esac
done
APP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Resolve via self if invoked through a symlink pointing at install.sh.
if [ -f "$self" ]; then
    cand="$(cd "$(dirname "$self")" && pwd)"
    if [ -f "$cand/installer/engine.py" ]; then APP="$cand"; fi
fi

say() { printf 'driftwm-rice: %s\n' "$*"; }
die() { printf 'driftwm-rice: %s\n' "$*" >&2; exit 1; }

command -v python3 >/dev/null 2>&1 || die "python3 is required"

usage() {
    cat <<'EOF'
Usage:
  ./install.sh                  Open the installer / dashboard GUI
  ./install.sh --check          Print detected system / dependency status JSON
  ./install.sh --cli <cmd> ...  Run installer/engine.py directly
  ./install.sh --update [args]  Update an installed rice
                                (./install.sh --update <tarball> works too)
  ./install.sh --help

The installer never installs or upgrades driftwm itself. On Arch-family systems
missing quickshell is bootstrapped with pacman (pkexec/sudo).
EOF
}

ensure_quickshell() {
    if command -v qs >/dev/null 2>&1; then
        return 0
    fi
    if [ "${DRIFTWM_RICE_NO_PACMAN:-0}" = "1" ]; then
        die "quickshell (qs) not found and DRIFTWM_RICE_NO_PACMAN=1"
    fi
    command -v pacman >/dev/null 2>&1 || die "quickshell (qs) not found and pacman is unavailable; install quickshell first"
    say "quickshell not found; installing quickshell via pacman..."
    if command -v pkexec >/dev/null 2>&1; then
        pkexec pacman -S --needed --noconfirm quickshell || die "could not install quickshell (polkit cancelled?)"
    elif command -v sudo >/dev/null 2>&1; then
        sudo pacman -S --needed --noconfirm quickshell || die "could not install quickshell"
    else
        die "quickshell is missing and neither pkexec nor sudo is available"
    fi
    command -v qs >/dev/null 2>&1 || die "pacman finished but qs is still not in PATH"
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

case "${1:-}" in
    --check|--detect)
        shift || true
        exec python3 "$APP/installer/engine.py" detect "$@"
        ;;
    --cli)
        shift
        [ $# -gt 0 ] || die "--cli needs a command (try --cli detect or --cli status)"
        exec python3 "$APP/installer/engine.py" "$@"
        ;;
    --update)
        shift
        args=()
        while [ $# -gt 0 ]; do
            arg="$1"
            case "$arg" in
                -*) args+=("$arg") ;;
                *)
                    if [ -f "$arg" ] || [ -f "${arg/#\~/$HOME}" ]; then
                        args+=(--file "$arg")
                    else
                        args+=("$arg")
                    fi
                    ;;
            esac
            shift
        done
        exec python3 "$APP/installer/engine.py" update "${args[@]}"
        ;;
    --headless)
        # Non-interactive CLI install helper:
        #   ./install.sh --headless --options '<json|file>' [--no-reload]
        shift
        exec python3 "$APP/installer/engine.py" install "$@"
        ;;
    --*)
        die "unknown option: $1 (try --help)"
        ;;
esac

ensure_quickshell
export DRIFTWM_RICE_APP_ROOT="$APP"
if [ "${1:-}" = "--force-wizard" ]; then
    export DRIFTWM_RICE_FORCE_WIZARD=1
fi
exec qs -p "$APP/installer/shell.qml"
