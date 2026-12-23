pragma ComponentBehavior: Bound

import qs.modules.driftwm
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

// Bookmark landmarks on the canvas — rendered on the BACKGROUND layer, so
// windows draw over them: they pin the wallpaper like landmarks under the
// work instead of floating on top of everything (that got in the way).
//
// One instance per output (shell.qml keeps them in a Variants over
// Quickshell.screens); each projects through ITS OWN output's camera with
// driftwm's projection:
//
//   screen_x = W/2 + (px - camx) * zoom
//   screen_y = H/2 + (camy - py) * zoom      (wire coords: center-based, Y-up)
//
// Fully click-through (empty input mask). Workspace exports are skipped —
// workspaces draw their own name tabs already.
PanelWindow {
    id: root

    readonly property string outputName: screen?.name ?? ""
    readonly property var output: {
        for (const o of DriftwmState.outputs) {
            if (o.name === outputName)
                return o;
        }
        return null;
    }
    readonly property var camera: output?.camera ?? DriftwmState.camera
    readonly property real zoom: output?.zoom ?? DriftwmState.zoom
    readonly property bool fullscreen: DriftwmState.fullscreenOn(outputName)
    readonly property real screenW: width
    readonly property real screenH: height

    // the background layer is fully covered during fullscreen anyway —
    // unmapping saves the redraw
    visible: output !== null && !fullscreen
    color: "transparent"
    WlrLayershell.namespace: "driftwm:canvasBookmarks"
    WlrLayershell.layer: WlrLayer.Background

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    // empty region = the whole surface passes clicks through to windows
    mask: Region {}

    readonly property string bookmarkIcon: Quickshell.iconPath("bookmark-symbolic", "user-bookmarks")

    // workspace names (to skip their exported bookmarks) — the registry
    // itself comes from DriftwmState (one shared poll per surface set)
    readonly property var workspaces: DriftwmState.workspaces

    // Identity-keyed feed (name only): camera/zoom projection and culling
    // moved into the delegate bindings, so a pan no longer tears down and
    // recreates every marker (the old per-push rebuilt array did).
    readonly property var markers: {
        const out = [];
        if (!visible || screenW <= 0)
            return out;
        const wsNames = {};
        for (const ws of workspaces)
            wsNames[ws.name] = true;
        for (const b of DriftwmState.bookmarks) {
            if (wsNames[b.name])
                continue;
            out.push({ key: b.name, name: b.name });
        }
        return out;
    }

    // live bookmark lookup for the delegates (positions rarely change)
    readonly property var bookmarkMap: {
        const m = {};
        for (const b of DriftwmState.bookmarks)
            m[b.name] = b;
        return m;
    }

    Repeater {
        model: ScriptModel {
            objectProp: "key"
            values: root.markers
        }

        delegate: Item {
            id: bmRoot
            required property var modelData
            readonly property var bm: root.bookmarkMap[modelData.name] ?? null
            readonly property real px: root.screenW / 2 + ((bm?.x ?? 0) - root.camera[0]) * root.zoom
            readonly property real py: root.screenH / 2 + (root.camera[1] - (bm?.y ?? 0)) * root.zoom

            // the pill floats just above/right of the point; the dot stays
            // exactly on it
            x: px
            y: py
            width: 1
            height: 1
            // off-screen culling moved here from the model loop
            visible: bm !== null
                && px > -80 && px < root.screenW + 80
                && py > -80 && py < root.screenH + 80

            Rectangle {
                anchors.centerIn: parent
                width: 7
                height: 7
                radius: 3.5
                color: "#E7C56B"
                border.color: "#000000"
                border.width: 1
            }

            Rectangle {
                x: 7
                y: -24
                width: pillRow.width + 14
                height: 22
                radius: 8
                color: "#CC000000"
                border.color: "#33FFFFFF"
                border.width: 1

                Row {
                    id: pillRow
                    anchors.centerIn: parent
                    spacing: 5

                    IconImage {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12
                        height: 12
                        source: root.bookmarkIcon
                        asynchronous: false
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: bmRoot.modelData.name
                        color: "#F2FFFFFF"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                    }
                }
            }
        }
    }
}
