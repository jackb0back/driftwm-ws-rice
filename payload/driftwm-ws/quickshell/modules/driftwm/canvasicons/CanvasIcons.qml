pragma ComponentBehavior: Bound

import qs.modules.driftwm
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

// Window app-icons over the canvas while zoomed out: each tileable window
// gets its application icon at the window's top-left, sized with the
// window's on-screen footprint — so the zoomed-out overview says which
// window is which.
//
// One instance per output (shell.qml keeps them in a Variants over
// Quickshell.screens). Each overlay projects through ITS OWN output's
// camera/zoom — using the focused output's camera here put the icons on
// the wrong monitor the moment a second screen existed.
//
// The overlay is fully click-through (empty input mask) and renders only
// below a zoom threshold; positions come from DriftwmState's live
// subscribe feed with driftwm's own projection:
//
//   screen_x = W/2 + (px - camx) * zoom - (w * zoom) / 2
//   screen_y = H/2 + (camy - py) * zoom - (h * zoom) / 2
//
// (wire coords are center-based Y-up; screen y grows downward).
PanelWindow {
    id: root

    // The driftwm output this panel's screen shows.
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
    readonly property real zoomThreshold: 0.85
    readonly property real screenW: width
    readonly property real screenH: height

    // The overlay renders only below a zoom threshold — zoomed in, the
    // icons and labels would just clutter the working view.
    visible: output !== null && zoom < zoomThreshold && !fullscreen
    color: "transparent"
    WlrLayershell.namespace: "driftwm:canvasIcons"
    WlrLayershell.layer: WlrLayer.Top

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    // empty region = the whole surface passes clicks through to windows
    mask: Region {}

    // icon size tracks the window's on-screen footprint, clamped — "relative
    // to the screen size to a degree"
    function iconSizeFor(winScreenW, winScreenH) {
        const base = Math.min(winScreenW, winScreenH) * 0.16;
        return Math.max(22, Math.min(64, base));
    }

    function projected(w) {
        const z = root.zoom;
        const [px, py] = w.position;
        const [ww, wh] = w.size;
        const [cx, cy] = root.camera;
        const x = root.screenW / 2 + (px - cx) * z - (ww * z) / 2;
        const y = root.screenH / 2 + (cy - py) * z - (wh * z) / 2;
        return {
            x: x,
            y: y,
            w: ww * z,
            h: wh * z
        };
    }

    // ---- workspace titles (the boxes' name tabs while zoomed out) ------

    // Saved workspace boxes come from the shared DriftwmState feed (one
    // poll for every surface) instead of a per-overlay process.
    readonly property var workspaces: DriftwmState.workspaces

    // Identity-keyed feed for the ScriptModel: only static per-workspace
    // data (name/color/geometry). The projection (font size, screen x/y)
    // lives in the delegate as bindings, so a camera push just re-runs
    // those bindings — the old per-push rebuilt model tore down and
    // recreated every label delegate on every frame of a pan. Geometry is
    // folded into the key so moved/resized boxes recreate their one
    // delegate instead of showing stale bounds.
    readonly property var wsLabels: {
        const out = [];
        if (!visible || screenW <= 0 || zoom >= zoomThreshold)
            return out;
        for (const ws of workspaces) {
            out.push({
                key: ws.name + ":" + ws.cx + ":" + ws.cy + ":" + ws.w + ":" + ws.h,
                name: ws.name,
                color: ws.color ?? "#4FC3F7",
                w: ws.w,
                h: ws.h,
                left: ws.cx - ws.w / 2,
                top: ws.cy + ws.h / 2
            });
        }
        return out;
    }

    // app_id → theme icon, resolved once per app (mutating the cache is
    // fine: iconWindows re-runs on every state push anyway)
    readonly property var iconCache: ({})

    function iconFor(appId) {
        if (!(appId in iconCache)) {
            // the module's resolver: desktop entries, generic
            // normalizations and Quickshell's heuristic lookup — always
            // returns an icon name that exists
            iconCache[appId] = Quickshell.iconPath(
                AppIcons.guess(appId), "image-missing");
        }
        return iconCache[appId];
    }

    // live window lookup for the delegates — the ScriptModel carries only
    // identity, positions flow through these bindings on every state push
    readonly property var windowMap: {
        const m = {};
        for (const w of DriftwmState.windows)
            m[w.id] = w;
        return m;
    }

    // app icons worth rendering: one stable entry per tileable window.
    // On-screen culling and projection are delegate bindings (see
    // wsLabels above) so pans don't rebuild the model.
    readonly property var iconWindows: {
        const out = [];
        if (!visible || screenW <= 0 || zoom >= zoomThreshold)
            return out;
        for (const w of DriftwmState.windows)
            out.push({
                key: "" + w.id,
                id: w.id,
                appId: w.app_id,
                icon: iconFor(w.app_id)
            });
        return out;
    }

    Repeater {
        model: ScriptModel {
            objectProp: "key"
            values: root.wsLabels
        }

        delegate: Item {
            id: labelRoot
            required property var modelData
            // font scales with the box's on-screen height
            readonly property real fontSize: Math.max(13, Math.min(26, modelData.h * root.zoom * 0.09))
            readonly property real labelH: fontSize + 14
            // projected to just above the box's top-left corner (window
            // icons sit INSIDE the boxes, so the tab floats above them)
            readonly property real px: root.screenW / 2 + (modelData.left - root.camera[0]) * root.zoom + 6
            readonly property real py: root.screenH / 2 + (root.camera[1] - modelData.top) * root.zoom - labelH - 4

            x: px
            y: py
            width: labelRow.width + 16
            height: labelH
            // off-screen culling moved here from the model loop
            visible: px + width > 0 && px < root.screenW
                && py + labelH > 0 && py < root.screenH

            Rectangle {
                anchors.fill: parent
                radius: 9
                color: "#B3000000"
                border.color: "#22FFFFFF"
                border.width: 1
            }

            Row {
                id: labelRow
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: 8
                spacing: 7

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: labelRoot.fontSize * 0.62
                    height: width
                    radius: width / 2.6
                    color: labelRoot.modelData.color
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: labelRoot.modelData.name
                    color: "#F2FFFFFF"
                    font.pixelSize: labelRoot.fontSize
                    font.weight: Font.DemiBold
                }
            }
        }
    }

    Repeater {
        model: ScriptModel {
            objectProp: "key"
            values: root.iconWindows
        }

        delegate: Item {
            id: iconRoot
            required property var modelData
            readonly property var win: root.windowMap[modelData.id] ?? null
            readonly property var p: win ? root.projected(win) : null
            readonly property bool onScreen: p !== null
                && p.w >= 40 && p.h >= 40 // too small to label meaningfully
                && p.x + p.w >= -20 && p.x <= root.screenW + 20
                && p.y + p.h >= -20 && p.y <= root.screenH + 20
            readonly property real iconSize: p ? root.iconSizeFor(p.w, p.h) : 0

            x: p ? p.x : 0
            y: p ? p.y : 0
            width: iconSize + 12
            height: iconSize + 12
            visible: onScreen

            // subtle scrim so the icon reads over any wallpaper
            Rectangle {
                anchors.fill: parent
                radius: 10
                color: "#99000000"
                border.color: "#22FFFFFF"
                border.width: 1
            }

            IconImage {
                anchors.centerIn: parent
                width: iconRoot.iconSize
                height: iconRoot.iconSize
                source: iconRoot.modelData.icon
                // delegates now survive state pushes (identity-keyed
                // model), so the load runs once per window — async loading
                // can no longer flash boxes-without-icons mid-pan
                asynchronous: true
            }
        }
    }
}
