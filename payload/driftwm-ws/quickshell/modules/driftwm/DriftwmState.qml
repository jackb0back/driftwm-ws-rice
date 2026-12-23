pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

// Live driftwm state for every driftwm-ws surface — one `subscribe`
// connection to the compositor, which pushes coalesced snapshots as state
// changes (camera pans, window opens/closes/moves). Consumers bind to the
// parsed properties instead of polling.
//
// Wire convention (driftwm's docs/ipc.md): canvas points are center-based,
// Y-up; camera is the viewport CENTER; zoom is the view scale.
Singleton {
    id: root

    /// The raw parsed State object (shape: driftwm msg state --json).
    property var state: null
    /// Tileable windows only — widgets, suspended stand-ins and the canvas
    /// overlay decoration are never targets (same filter as the tiler).
    readonly property var windows: {
        const all = state?.windows ?? [];
        return all.filter(w => !w.is_widget && !w.suspended && w.app_id !== "driftwm-ext-overlay");
    }
    /// Viewport center, canvas coords, Y-up.
    readonly property var camera: state?.camera ?? [0, 0]
    readonly property real zoom: state?.zoom ?? 1.0
    readonly property bool fullscreenActive: (state?.fullscreen?.length ?? 0) > 0
    /// Every output's viewport (canvas coords, Y-up), as driftwm reports it.
    readonly property var outputs: state?.outputs ?? []
    /// The focused output (driftwm-ws commands act on it) — driftwm always
    /// marks exactly one active output; the first is a safe fallback.
    readonly property var activeOutput: outputs.find(o => o.active) ?? outputs[0] ?? null
    /// Quickshell's screen object for the focused output, so a surface can
    /// follow the monitor the user is actually on.
    readonly property var activeScreen: screenFor(activeOutput?.name ?? "")

    /// The output record backing a Quickshell screen (matched by name).
    function outputForScreen(screen) {
        const name = screen?.name ?? "";
        if (!name)
            return null;
        return outputs.find(o => o.name === name) ?? null;
    }

    /// The Quickshell screen for an output name.
    function screenFor(outputName) {
        if (!outputName)
            return null;
        return Quickshell.screens.find(s => s.name === outputName) ?? null;
    }

    /// Whether a given output currently has a fullscreen window.
    function fullscreenOn(outputName) {
        if (!outputName)
            return false;
        return (state?.fullscreen ?? []).some(f => (f.output ?? "") === outputName);
    }
    /// driftwm's bookmark registry — `[{name, x, y}]` in canvas points.
    /// Workspace `save` exports one bookmark per workspace, so this doubles
    /// as the canvas overlay's named anchors. Read from driftwm itself
    /// (`msg bookmark --json`), refreshed on a slow timer and explicitly
    /// after any panel mutation.
    property var bookmarks: []

    /// Saved workspace boxes (`driftwm-ws workspace list --json`), shared by
    /// every surface. One poll here replaces what used to be one process
    /// spawn per sidebar/overlay per screen on 4-5s timers; consumers bind
    /// to this property instead of running their own `workspace list`.
    property var workspaces: []

    function refreshWorkspaces() {
        wsProc.running = true;
    }

    function acceptBookmarks(text) {
        try {
            const evt = JSON.parse(text);
            // `msg --json` wraps the reply in Ok; accept the bare map too
            const map = evt?.Ok?.Bookmarks ?? evt?.Bookmarks ?? null;
            if (!map || typeof map !== "object") {
                root.bookmarks = [];
                return;
            }
            const out = [];
            for (const name of Object.keys(map)) {
                const pos = map[name];
                if (Array.isArray(pos) && pos.length >= 2) {
                    out.push({ "name": name, "x": Number(pos[0]), "y": Number(pos[1]) });
                } else if (pos && typeof pos === "object") {
                    out.push({ "name": name, "x": Number(pos.x), "y": Number(pos.y) });
                }
            }
            // numbers are keybinding ordinals: 1, 2, 10 — not 1, 10, 2
            out.sort(function (a, b) {
                const na = Number(a.name), nb = Number(b.name);
                const aNum = !isNaN(na), bNum = !isNaN(nb);
                if (aNum && bNum)
                    return na - nb;
                if (aNum)
                    return -1;
                if (bNum)
                    return 1;
                return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1;
            });
            root.bookmarks = out.filter(b => !isNaN(b.x) && !isNaN(b.y));
        } catch (e) {
            console.warn("driftwmState: bad bookmark list:", e);
        }
    }

    function refreshBookmarks() {
        bmProc.running = true;
    }

    /// Connection health — surfaces can show a degraded state instead of
    /// silently freezing.
    readonly property bool connected: sub.running || subExitTimer.running
    /// Whether the command pallet is open. Module-local stand-in for the
    /// GlobalStates singleton of the config these surfaces were extracted
    /// from — the standalone config has no global state of its own.
    property bool palletOpen: false

    // diagnostics only; surfaces never render this
    property string lastError: ""

    function accept(line) {
        try {
            const evt = JSON.parse(line);
            if (evt.State) {
                root.state = evt.State;
                root.lastError = "";
            }
        } catch (e) {
            root.lastError = "" + e;
        }
    }

    Process {
        id: sub
        command: ["driftwm", "msg", "subscribe", "--json"]
        stdout: SplitParser {
            // splitParser onRead delivers one JSON line per compositor push
            onRead: data => root.accept(data)
        }
        onExited: {
            // the compositor restarted or the socket dropped — reconnect
            // after a pause instead of spinning
            subExitTimer.restart();
        }
    }

    Timer {
        id: subExitTimer
        interval: 2000
        onTriggered: sub.running = true
    }

    // ---- bookmarks + workspaces (external registries) --------------------

    Process {
        id: bmProc
        command: ["driftwm", "msg", "bookmark", "--json"]
        stdout: StdioCollector {
            onStreamFinished: root.acceptBookmarks(text)
        }
    }

    // slow safety net only — anything that mutates workspaces/bookmarks
    // calls refreshBookmarks()/refreshWorkspaces() directly
    Timer {
        interval: 20000
        repeat: true
        running: true
        onTriggered: root.refreshBookmarks()
    }

    Process {
        id: wsProc
        command: ["driftwm-ws", "workspace", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const parsed = JSON.parse(text);
                    if (Array.isArray(parsed))
                        root.workspaces = parsed;
                } catch (e) {
                    console.warn("driftwmState: bad workspace list:", e);
                }
            }
        }
    }

    // the workspace registry is small and changes rarely; one shared poll
    // keeps every sidebar/overlay/panel current without per-surface spawns
    Timer {
        interval: 5000
        repeat: true
        running: true
        onTriggered: root.refreshWorkspaces()
    }

    Component.onCompleted: {
        sub.running = true;
        root.refreshBookmarks();
        root.refreshWorkspaces();
    }
}
