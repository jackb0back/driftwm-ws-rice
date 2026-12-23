pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Rice-wide settings — identical schema/reader to openagentisland's
// RiceSettings singleton (each Quickshell config has its own copy). Watched
// live so toggling frosted glass updates the workspace strip, tool panel and
// pallet without restarting driftwm-ws.
//
//   ~/.config/driftwm-rice/settings.json
//
// Missing file = installer defaults (Frosted preset).
Singleton {
    id: root

    readonly property string filePath: {
        const base = Quickshell.env("XDG_CONFIG_HOME") || ((Quickshell.env("HOME") || "") + "/.config");
        return `${base}/driftwm-rice/settings.json`;
    }

    property bool frostedGlass: true
    property int shaderAnimateFps: 30
    property int blurRadius: 4
    property real blurStrength: 0.9
    property int blurFps: 10
    property string agentAnimations: "calm"
    property string todoPath: ""

    function applyText(t) {
        let d;
        try {
            d = JSON.parse(t);
        } catch (e) {
            console.warn("RiceSettings: invalid JSON in", root.filePath, e.message);
            return;
        }
        if (!d || typeof d !== "object")
            return;
        root.frostedGlass = d.frostedGlass !== undefined ? !!d.frostedGlass : true;
        root.shaderAnimateFps = Number.isFinite(Number(d.shaderAnimateFps)) ? Number(d.shaderAnimateFps) : 30;
        root.blurRadius = Number.isFinite(Number(d.blurRadius)) ? Number(d.blurRadius) : 4;
        root.blurStrength = Number.isFinite(Number(d.blurStrength)) ? Number(d.blurStrength) : 0.9;
        root.blurFps = Number.isFinite(Number(d.blurFps)) ? Number(d.blurFps) : 10;
        root.agentAnimations = d.agentAnimations === "normal" ? "normal" : "calm";
        root.todoPath = typeof d.todoPath === "string" ? d.todoPath : "";
    }

    FileView {
        id: settingsFile
        path: root.filePath
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.applyText(settingsFile.text())
        onLoadFailed: error => {
            if (error !== FileViewError.FileNotFound)
                console.warn("RiceSettings: failed to load", root.filePath, error);
        }
    }
}
