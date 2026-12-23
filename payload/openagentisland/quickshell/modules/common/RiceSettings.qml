pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Rice-wide settings, written by the driftwm-rice installer / settings app and
// shared by every Quickshell config (openagentisland + driftwm-ws read the same
// file). Watched live: toggling frosted glass or changing the animation
// cadence takes effect without restarting the shell.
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

    // Installer defaults (Frosted preset).
    property bool frostedGlass: true
    property int shaderAnimateFps: 30
    property int blurRadius: 4
    property real blurStrength: 0.9
    property int blurFps: 10
    property string agentAnimations: "calm"
    property string todoPath: ""

    function applyDefaults() {
        root.frostedGlass = true;
        root.shaderAnimateFps = 30;
        root.blurRadius = 4;
        root.blurStrength = 0.9;
        root.blurFps = 10;
        root.agentAnimations = "calm";
        root.todoPath = "";
    }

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
            // No settings file yet (fresh install / manual setup): keep defaults.
            if (error !== FileViewError.FileNotFound)
                console.warn("RiceSettings: failed to load", root.filePath, error);
        }
    }
}
