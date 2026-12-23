pragma Singleton

import QtQuick
import Quickshell

// Which screen's driftwm tool panel is open. The workspace strip morphs into
// the panel on the screen the user opened it from; only one screen shows it
// at a time (matching the notch's one-surface rule).
Singleton {
    id: root

    /// Output name with the panel open, "" while closed.
    property string openOutput: ""
    /// Pin keeps the panel open when the pointer leaves.
    property bool pinned: false

    function isOpen(name) {
        return name !== "" && root.openOutput === name;
    }

    function open(name) {
        if (!name)
            return;
        root.openOutput = name;
    }

    function close() {
        root.openOutput = "";
        root.pinned = false;
    }

    function toggle(name) {
        if (root.isOpen(name))
            root.close();
        else
            root.open(name);
    }
}
