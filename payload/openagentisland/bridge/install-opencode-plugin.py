#!/usr/bin/env python3
"""
Install / remove the OpenAgentIsland OpenCode plugin.

The plugin (`oai-island.js`) runs inside OpenCode's server and speaks the same
Unix-socket protocol as `oai_hook.py`, so OpenCode sessions appear in the notch
with their real lifecycle status and permission cards.

Idempotent: install copies the repo's canonical copy to
`~/.config/opencode/plugin/oai-island.js` (backing up an existing file first);
uninstall removes only that file.

Usage:
    python3 install-opencode-plugin.py install
    python3 install-opencode-plugin.py uninstall
    python3 install-opencode-plugin.py status
"""
import os
import shutil
import sys
import time

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "oai-island.js")
PLUGIN_DIR = os.path.expanduser("~/.config/opencode/plugin")
DEST = os.path.join(PLUGIN_DIR, "oai-island.js")


def status():
    if os.path.isfile(DEST):
        print(f"installed: {DEST}")
        return 0
    print(f"not installed ({DEST} missing)")
    return 1


def install():
    if not os.path.isfile(SRC):
        print(f"ERROR: canonical plugin missing at {SRC}")
        return 1
    os.makedirs(PLUGIN_DIR, exist_ok=True)
    if os.path.isfile(DEST):
        stamp = time.strftime("%Y%m%d-%H%M%S")
        backup = f"{DEST}.bak-{stamp}"
        shutil.copy2(DEST, backup)
        print(f"backed up {DEST} -> {backup}")
    shutil.copy2(SRC, DEST)
    print(f"installed {SRC} -> {DEST}")
    print("restart OpenCode (or reload plugins) to pick it up")
    return 0


def uninstall():
    if os.path.isfile(DEST):
        os.remove(DEST)
        print(f"removed {DEST}")
    else:
        print(f"nothing to remove ({DEST} missing)")
    return 0


def main():
    action = sys.argv[1] if len(sys.argv) > 1 else "status"
    if action == "install":
        return install()
    if action == "uninstall":
        return uninstall()
    if action == "status":
        return status()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
