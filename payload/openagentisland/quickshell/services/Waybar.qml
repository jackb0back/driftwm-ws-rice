pragma Singleton

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Starts/stops the user's own waybar instance (their pre-openagentisland
 * bottom bar) so it can live alongside the islands instead of being
 * replaced by them. Config.options.waybar.enable is the single source of
 * truth — this singleton just keeps the actual process in sync with it.
 */
Singleton {
    id: root

    property bool running: false

    function args() {
        // waybar's own argv (without the binary) — forwarded through the
        // user's launch script
        const a = [];
        if (Config.options.waybar.configPath.length > 0)
            a.push("-c", Config.options.waybar.configPath);
        if (Config.options.waybar.stylePath.length > 0)
            a.push("-s", Config.options.waybar.stylePath);
        return a;
    }

    function start() {
        // ALWAYS through the user's launch script: it sets the waybar-only
        // fontconfig guard (Bravura, installed for music notation, hijacks
        // the Nerd Font PUA codepoints the bar's icons use — the "treble
        // clef memory icon" bug), and --if-missing keeps a bar that is
        // already up alive instead of restarting it.
        Quickshell.execDetached(["bash", "-c", "exec \"$@\"", "_",
            (Quickshell.env("HOME") || "") + "/.local/bin/waybar-launch.sh", "--if-missing"]
            .concat(root.args()));
        root.running = true;
    }

    function stop() {
        Quickshell.execDetached(["pkill", "-x", "waybar"]);
        root.running = false;
    }

    function apply() {
        if (Config.options.waybar.enable)
            root.start();
        else
            root.stop();
    }

    function fetchState() {
        fetchProc.running = true;
    }

    Process {
        id: fetchProc
        running: true
        command: ["bash", "-c", "pidof waybar"]
        onExited: exitCode => {
            root.running = exitCode === 0;
        }
    }

    Connections {
        target: Config
        function onReadyChanged() {
            if (Config.ready)
                root.apply();
        }
    }

    Connections {
        target: Config.options.waybar
        function onEnableChanged() {
            root.apply();
        }
    }
}
