pragma ComponentBehavior: Bound

import qs.modules.driftwm
import qs.modules.driftwm.toolpanel
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

// The driftwm tool panel: what the left workspace strip morphs into.
//
//   Bookmarks  — driftwm's bookmark registry (workspace exports included)
//   Workspaces — saved workspace boxes: jump / move / rename / resize / delete
//   Map        — a driftwm-minimap-style canvas: boxes, windows, viewports,
//                bookmarks; click to jump, drag a box to move it, right-click
//                for per-target actions.
//
// One instance per output (shell.qml wraps it in a Variants over
// Quickshell.screens, like the sidebar). It follows ITS OWN output's camera
// and only ever opens on the screen the user opened it from.
PanelWindow {
    id: root

    // ---- screen + state -------------------------------------------------

    readonly property string outputName: screen?.name ?? ""
    readonly property var output: {
        for (const o of DriftwmState.outputs) {
            if (o.name === outputName)
                return o;
        }
        return null;
    }
    readonly property var cam: output?.camera ?? DriftwmState.camera
    readonly property var camZoom: output?.zoom ?? DriftwmState.zoom
    readonly property bool open: ToolPanelState.isOpen(outputName)

    readonly property int panelWidth: Math.min(400, Math.max(330, Math.round((screen?.width ?? 1920) * 0.30)))
    readonly property int panelHeight: Math.min(720, Math.max(420, (screen?.height ?? 1080) - 160))
    readonly property int margin: 8

    // ---- panel tabs -----------------------------------------------------

    property string tab: "bookmarks"        // bookmarks | workspaces | map
    // saved workspace boxes — DriftwmState's shared feed (one poll for
    // every surface; the panel used to run its own `workspace list` every
    // 4s while open)
    readonly property var workspaces: DriftwmState.workspaces
    property string expandedWs: ""          // workspace row with settings open
    property var menu: null                 // { x, y, items: [{ label, action }] }
    property bool editing: false
    property string editKind: ""            // rename | resize
    property string editName: ""
    property string editValue: ""

    // ---- map state ------------------------------------------------------

    property real mapScale: 0.15
    property var mapCenter: [0, 0]
    property string dragMode: ""
    property var dragWs: null
    property var dragOrigin: [0, 0]
    property var ghost: null
    property var pressCanvas: [0, 0]
    property real pressX: 0
    property real pressY: 0
    property bool dragging: false

    // ---- shell integration ----------------------------------------------

    visible: output !== null
    color: "transparent"
    // frosted glass over the panel body, matching the workspace strip
    // (ext-background-effect-v1; frost is cut to the surface's alpha)
    BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? panelBlurRegion : null
    Region { id: panelBlurRegion; item: body }
    WlrLayershell.namespace: "driftwm:toolPanel"
    WlrLayershell.layer: WlrLayer.Top
    // layer focus stays with the windows unless an inline editor is open
    WlrLayershell.keyboardFocus: root.editing ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0

    mask: Region {
        item: body
    }

    // ---- inline components ----------------------------------------------

    component IconBtn: Rectangle {
        id: btn
        property string icon
        property bool highlighted: false
        signal clicked()

        width: 26
        height: 26
        radius: 8
        color: btn.highlighted ? "#33FFFFFF" : (btnHover.containsMouse ? "#22FFFFFF" : "transparent")

        IconImage {
            anchors.centerIn: parent
            width: 15
            height: 15
            source: Quickshell.iconPath(btn.icon, "image-missing")
            asynchronous: false
        }

        MouseArea {
            id: btnHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: btn.clicked()
        }
    }

    component TextBtn: Rectangle {
        id: tabBtn
        property string label
        property bool active: false
        signal clicked()

        width: tabLabel.implicitWidth + 22
        height: 28
        radius: 8
        color: tabBtn.active ? "#2AFFFFFF" : (tabHover.containsMouse ? "#18FFFFFF" : "transparent")

        Text {
            id: tabLabel
            anchors.centerIn: parent
            text: tabBtn.label
            color: tabBtn.active ? "#FFFFFF" : "#999999"
            font.pixelSize: 12
            font.weight: tabBtn.active ? Font.DemiBold : Font.Normal
        }

        MouseArea {
            id: tabHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: tabBtn.clicked()
        }
    }

    // ---- helpers --------------------------------------------------------

    function run(command) {
        Quickshell.execDetached(command);
    }

    function refreshWorkspaces() {
        DriftwmState.refreshWorkspaces();
    }

    function refreshAll() {
        root.refreshWorkspaces();
        DriftwmState.refreshBookmarks();
    }

    function showMenu(x, y, items) {
        root.menu = {
            "x": x,
            "y": y,
            "items": items
        };
    }

    function hideMenu() {
        root.menu = null;
    }

    /// Normalize user color input to `#RRGGBB` (a missing `#` is added,
    /// case is normalized) — null when it isn't a 6-digit hex. The Rust
    /// side re-validates; this is for the live preview and fast feedback.
    function normHex(s) {
        let t = ("" + s).trim();
        if (t.length < 6)
            return null;
        if (t[0] !== "#")
            t = "#" + t;
        return /^#[0-9a-fA-F]{6}$/.test(t) ? t.toUpperCase() : null;
    }

    function startEdit(kind, name, value) {
        root.editKind = kind;
        root.editName = name;
        root.editValue = value;
        root.editing = true;
        root.hideMenu();
        Qt.callLater(function () {
            editField.forceActiveFocus();
        });
    }

    function commitEdit() {
        if (!root.editing)
            return;
        const value = root.editValue.trim();
        root.editing = false;
        if (!value)
            return;
        if (root.editKind === "rename")
            root.run(["driftwm-ws", "workspace", "rename", root.editName, value]);
        else if (root.editKind === "resize")
            root.run(["driftwm-ws", "workspace", "resize", root.editName, value]);
        refreshTimer.restart();
    }

    function openWorkspaceMenu(x, y, ws) {
        const name = ws.name;
        const items = [
            {
                "label": "Jump to " + name,
                "action": function () {
                    root.run(["driftwm-ws", "workspace", "jump", name]);
                }
            },
            {
                "label": "Move here",
                "action": function () {
                    root.run(["driftwm-ws", "workspace", "move", name, "here"]);
                }
            },
            {
                "label": "Rename…",
                "action": function () {
                    root.startEdit("rename", name, name);
                }
            },
            {
                "label": "Resize grid…",
                "action": function () {
                    root.startEdit("resize", name, (ws.cols || 1) + "x" + (ws.rows || 1));
                }
            },
            {
                "label": "Delete (cannot undo)",
                "action": function () {
                    root.showMenu(x, y, [
                        {
                            "label": "Really delete '" + name + "'?",
                            "action": function () {
                                root.run(["driftwm-ws", "workspace", "remove", name]);
                                refreshTimer.restart();
                            }
                        },
                        {
                            "label": "Cancel",
                            "action": function () {}
                        }
                    ]);
                }
            }
        ];
        root.showMenu(x, y, items);
    }

    function openWindowMenu(x, y, win) {
        const items = [
            {
                "label": "Focus",
                "action": function () {
                    root.run(["driftwm", "msg", "focus", "--id", "" + win.id]);
                }
            },
            {
                "label": "Close window",
                "action": function () {
                    root.run(["driftwm", "msg", "close", "--id", "" + win.id]);
                }
            }
        ];
        for (const ws of root.workspaces) {
            items.push({
                "label": "Send to " + ws.name,
                "action": function () {
                    root.run(["driftwm-ws", "workspace", "send", ws.name, "--id", "" + win.id]);
                }
            });
        }
        root.showMenu(x, y, items);
    }

    // ---- map projection + hit-testing -----------------------------------

    // Y-up canvas → screen: x grows right, y grows down.
    function mapX(canvasX) {
        return mapArea.width / 2 + (canvasX - root.mapCenter[0]) * root.mapScale;
    }

    function mapY(canvasY) {
        return mapArea.height / 2 - (canvasY - root.mapCenter[1]) * root.mapScale;
    }

    function canvasX(screenX) {
        return root.mapCenter[0] + (screenX - mapArea.width / 2) / root.mapScale;
    }

    function canvasY(screenY) {
        return root.mapCenter[1] - (screenY - mapArea.height / 2) / root.mapScale;
    }

    function rectFor(cx, cy, w, h) {
        return {
            "x": root.mapX(cx - w / 2),
            "y": root.mapY(cy + h / 2),
            "w": Math.max(1, w * root.mapScale),
            "h": Math.max(1, h * root.mapScale)
        };
    }

    function hitWorkspace(cx, cy) {
        for (let i = root.workspaces.length - 1; i >= 0; i--) {
            const ws = root.workspaces[i];
            if (Math.abs(cx - ws.cx) <= ws.w / 2 && Math.abs(cy - ws.cy) <= ws.h / 2)
                return ws;
        }
        return null;
    }

    function hitWindow(cx, cy) {
        for (let i = DriftwmState.windows.length - 1; i >= 0; i--) {
            const w = DriftwmState.windows[i];
            const [x, y] = w.position;
            const [ww, wh] = w.size;
            if (Math.abs(cx - x) <= ww / 2 && Math.abs(cy - y) <= wh / 2)
                return w;
        }
        return null;
    }

    function fitAll() {
        const xs = [];
        const ys = [];
        for (const ws of root.workspaces) {
            xs.push(ws.cx - ws.w / 2, ws.cx + ws.w / 2);
            ys.push(ws.cy - ws.h / 2, ws.cy + ws.h / 2);
        }
        for (const w of DriftwmState.windows) {
            const [x, y] = w.position;
            const [ww, wh] = w.size;
            xs.push(x - ww / 2, x + ww / 2);
            ys.push(y - wh / 2, y + wh / 2);
        }
        for (const o of DriftwmState.outputs) {
            const vw = (o.size?.[0] ?? 1920) / (o.zoom || 1);
            const vh = (o.size?.[1] ?? 1080) / (o.zoom || 1);
            xs.push(o.camera[0] - vw / 2, o.camera[0] + vw / 2);
            ys.push(o.camera[1] - vh / 2, o.camera[1] + vh / 2);
        }
        for (const b of root.realBookmarks) {
            xs.push(b.x);
            ys.push(b.y);
        }
        const pad = 30;
        const mapW = Math.max(1, mapArea.width - pad * 2);
        const mapH = Math.max(1, mapArea.height - pad * 2);
        if (xs.length === 0) {
            root.mapCenter = root.cam;
            root.mapScale = 0.15;
            return;
        }
        const minX = Math.min.apply(null, xs);
        const maxX = Math.max.apply(null, xs);
        const minY = Math.min.apply(null, ys);
        const maxY = Math.max.apply(null, ys);
        const spanX = Math.max(1, maxX - minX);
        const spanY = Math.max(1, maxY - minY);
        root.mapScale = Math.max(0.01, Math.min(mapW / spanX, mapH / spanY));
        root.mapCenter = [(minX + maxX) / 2, (minY + maxY) / 2];
    }

    function zoomMapAt(screenX, screenY, factor) {
        const beforeX = root.canvasX(screenX);
        const beforeY = root.canvasY(screenY);
        root.mapScale = Math.max(0.01, Math.min(40, root.mapScale * factor));
        root.mapCenter = [
            beforeX - (screenX - mapArea.width / 2) / root.mapScale,
            beforeY + (screenY - mapArea.height / 2) / root.mapScale
        ];
    }

    // ---- computed render lists ------------------------------------------

    // Identity-keyed feeds for the map's ScriptModels: values carry only
    // static per-item data, and anything that moves with camera/zoom/the
    // state feed is a delegate binding. The old plain-array Repeater
    // models were rebuilt on every state push — tearing down and
    // recreating every map delegate at compositor frame rate, even with
    // the panel closed. The lists are also empty unless the map tab is
    // actually showing, so closed/hidden tabs cost nothing.
    //
    // Workspace `save` exports a same-named bookmark; workspaces are their
    // own thing (named on the canvas, listed in the Workspaces tab), so
    // they are not bookmarks in the panel either.
    readonly property var realBookmarks: {
        if (!root.open)
            return [];
        const wsNames = {};
        for (const ws of root.workspaces)
            wsNames[ws.name] = true;
        return DriftwmState.bookmarks.filter(b => !wsNames[b.name]);
    }

    // live lookups for the delegates — geometry flows through these on
    // every state push without touching the models
    readonly property var windowMap: {
        const m = {};
        for (const w of DriftwmState.windows)
            m[w.id] = w;
        return m;
    }

    readonly property var outputMap: {
        const m = {};
        for (const o of DriftwmState.outputs)
            m[o.name] = o;
        return m;
    }

    readonly property var bmMap: {
        const m = {};
        for (const b of root.realBookmarks)
            m[b.name] = b;
        return m;
    }

    readonly property var wsItems: {
        const out = [];
        if (!root.open || root.tab !== "map")
            return out;
        for (const ws of root.workspaces)
            out.push({
                // geometry folded into the key: a moved/resized box
                // recreates its one delegate instead of going stale
                "key": ws.name + ":" + ws.cx + ":" + ws.cy + ":" + ws.w + ":" + ws.h,
                "name": ws.name,
                "color": ws.color ?? "#4FC3F7",
                "cx": ws.cx,
                "cy": ws.cy,
                "w": ws.w,
                "h": ws.h
            });
        return out;
    }

    readonly property var windowItems: {
        const out = [];
        if (!root.open || root.tab !== "map")
            return out;
        for (const w of DriftwmState.windows)
            out.push({
                // focus state in the key so the highlight can't go stale;
                // position/size are read live from windowMap
                "key": w.id + ":" + (w.is_focused === true ? 1 : 0),
                "id": w.id,
                "focused": w.is_focused === true
            });
        return out;
    }

    readonly property var outputItems: {
        const out = [];
        if (!root.open || root.tab !== "map")
            return out;
        for (const o of DriftwmState.outputs)
            out.push({
                "key": o.name + ":" + (o.active === true ? 1 : 0),
                "name": o.name,
                "active": o.active === true
            });
        return out;
    }

    readonly property var bookmarkItems: {
        const out = [];
        if (!root.open || root.tab !== "map")
            return out;
        for (const b of root.realBookmarks)
            out.push({ "key": b.name, "name": b.name });
        return out;
    }

    // ---- workspace list feed --------------------------------------------
    // (removed — `workspaces` binds to DriftwmState's shared feed, which
    // one 5s timer polls for every surface at once)

    Timer {
        id: refreshTimer
        interval: 400
        onTriggered: root.refreshAll()
    }

    Timer {
        id: mapInitTimer
        interval: 80
        onTriggered: root.fitAll()
    }

    onOpenChanged: {
        if (root.open) {
            root.refreshAll();
            if (root.tab === "map")
                mapInitTimer.restart();
        } else {
            root.menu = null;
            root.editing = false;
            root.expandedWs = "";
        }
    }

    onTabChanged: {
        if (root.tab === "map") {
            root.refreshWorkspaces();
            mapInitTimer.restart();
        } else {
            root.hideMenu();
            root.expandedWs = "";
        }
    }

    Component.onCompleted: root.refreshWorkspaces()

    // ---- leave-to-close -------------------------------------------------

    Timer {
        id: leaveTimer
        interval: 600
        onTriggered: {
            if (root.open && !ToolPanelState.pinned && !root.editing && !bodyHover.hovered)
                ToolPanelState.close();
        }
    }

    Connections {
        target: bodyHover
        function onHoveredChanged() {
            if (bodyHover.hovered)
                leaveTimer.stop();
            else
                leaveTimer.restart();
        }
    }

    // ====================================================================
    // the body
    // ====================================================================

    Rectangle {
        id: body

        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: root.open ? root.panelWidth : 0
        height: root.panelHeight
        visible: width > 0.5

        // frosted dark glass — matches the workspace strip (see
        // WorkspaceSidebar.qml): same tint + glass edge
        color: RiceSettings.frostedGlass ? "#9E1E1F22" : "#FF1E1F22"
        // subtle glass edge
        border.width: 1
        border.color: "#73FFFFFF"
        topLeftRadius: 0
        topRightRadius: 26
        bottomRightRadius: 26
        bottomLeftRadius: 0
        clip: true

        HoverHandler {
            id: bodyHover
        }

        Behavior on width {
            NumberAnimation {
                duration: 190
                easing.type: Easing.OutCubic
            }
        }

        Item {
            id: inner
            width: root.panelWidth
            height: body.height
            opacity: root.open ? 1 : 0

            // ---- header ------------------------------------------------

            Item {
                id: header
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 52

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "driftwm"
                    color: "#FFFFFF"
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                }

                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    IconBtn {
                        icon: "view-refresh"
                        onClicked: root.refreshAll()
                    }

                    IconBtn {
                        icon: "window-pin"
                        highlighted: ToolPanelState.pinned
                        onClicked: {
                            ToolPanelState.pinned = !ToolPanelState.pinned;
                            if (!ToolPanelState.pinned)
                                leaveTimer.restart();
                        }
                    }

                    IconBtn {
                        icon: "window-close"
                        onClicked: ToolPanelState.close()
                    }
                }
            }

            // ---- tabs --------------------------------------------------

            Row {
                id: tabRow
                anchors.top: header.bottom
                anchors.left: parent.left
                anchors.leftMargin: 12
                anchors.right: parent.right
                anchors.rightMargin: 12
                spacing: 4

                TextBtn {
                    label: "Bookmarks"
                    active: root.tab === "bookmarks"
                    onClicked: root.tab = "bookmarks"
                }
                TextBtn {
                    label: "Workspaces"
                    active: root.tab === "workspaces"
                    onClicked: root.tab = "workspaces"
                }
                TextBtn {
                    label: "Map"
                    active: root.tab === "map"
                    onClicked: root.tab = "map"
                }
            }

            Rectangle {
                id: tabRule
                anchors.top: tabRow.bottom
                anchors.topMargin: 8
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                height: 1
                color: "#1FFFFFFF"
            }

            Item {
                id: content
                anchors.top: tabRule.bottom
                anchors.topMargin: 8
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.bottomMargin: 8

                // ======================= BOOKMARKS =======================

                Item {
                    id: bookmarksTab
                    anchors.fill: parent
                    visible: root.tab === "bookmarks"

                    Text {
                        anchors.centerIn: parent
                        visible: root.realBookmarks.length === 0
                        width: parent.width - 30
                        wrapMode: Text.WordWrap
                        horizontalAlignment: Text.AlignHCenter
                        text: "No bookmarks yet.\nSet one with `driftwm msg bookmark <name> <x> <y>`."
                        color: "#777777"
                        font.pixelSize: 12
                    }

                    ListView {
                        anchors.fill: parent
                        model: root.realBookmarks
                        spacing: 4
                        clip: true

                        delegate: Rectangle {
                            id: bmRow
                            required property var modelData
                            width: ListView.view ? ListView.view.width : 0
                            height: 46
                            radius: 10
                            color: bmHover.containsMouse ? "#1FFFFFFF" : "#0AFFFFFF"

                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: 12
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 110
                                text: bmRow.modelData.name
                                color: "#F2FFFFFF"
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.rightMargin: 74
                                anchors.verticalCenter: parent.verticalCenter
                                text: Math.round(bmRow.modelData.x) + ", " + Math.round(bmRow.modelData.y)
                                color: "#777777"
                                font.pixelSize: 10
                            }

                            MouseArea {
                                id: bmHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.run(["driftwm", "msg", "action", "go-to-bookmark", bmRow.modelData.name])
                            }

                            Row {
                                anchors.right: parent.right
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                IconBtn {
                                    icon: "document-save"
                                    onClicked: {
                                        root.run(["driftwm", "msg", "bookmark", bmRow.modelData.name, "" + root.cam[0], "" + root.cam[1]]);
                                        refreshTimer.restart();
                                    }
                                }

                                IconBtn {
                                    icon: "edit-delete"
                                    onClicked: {
                                        root.run(["driftwm", "msg", "bookmark", bmRow.modelData.name, "--delete"]);
                                        refreshTimer.restart();
                                    }
                                }
                            }
                        }
                    }
                }

                // ====================== WORKSPACES =======================

                Item {
                    id: workspacesTab
                    anchors.fill: parent
                    visible: root.tab === "workspaces"

                    Rectangle {
                        id: saveButton
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: 34
                        radius: 9
                        color: saveHover.containsMouse ? "#26FFFFFF" : "#14FFFFFF"

                        Text {
                            anchors.centerIn: parent
                            text: "+  Save current view as workspace"
                            color: "#DDDDDD"
                            font.pixelSize: 12
                        }

                        MouseArea {
                            id: saveHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.run(["driftwm-ws", "workspace", "save"]);
                                refreshTimer.restart();
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: root.workspaces.length === 0
                        text: "No workspaces saved."
                        color: "#777777"
                        font.pixelSize: 12
                    }

                    ListView {
                        anchors.top: saveButton.bottom
                        anchors.topMargin: 6
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        model: root.workspaces
                        spacing: 4
                        clip: true

                        delegate: Rectangle {
                            id: wsRow
                            required property var modelData
                            readonly property bool expanded: root.expandedWs === modelData.name
                            width: ListView.view ? ListView.view.width : 0
                            height: wsRow.expanded ? 52 + wsSettings.height + 10 : 52
                            Behavior on height {
                                NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                            }
                            radius: 10
                            color: wsHover.containsMouse ? "#1FFFFFFF" : "#0AFFFFFF"

                            // ---- header strip (always visible) --------------

                            Item {
                                id: headerStrip
                                anchors.top: parent.top
                                anchors.left: parent.left
                                anchors.right: parent.right
                                height: 52

                                // clicks on the header strip jump / open the
                                // context menu. Declared FIRST so the caret
                                // below stacks on top of it — the other way
                                // around this area swallowed every click and
                                // the caret never expanded.
                                MouseArea {
                                    id: wsHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: function (mouse) {
                                        if (mouse.button === Qt.RightButton) {
                                            // same space rule as the map menu: map
                                            // into menuLayer, where menuBody renders
                                            const p = wsHover.mapToItem(menuLayer, mouse.x, mouse.y);
                                            root.openWorkspaceMenu(p.x, p.y, wsRow.modelData);
                                        } else {
                                            root.run(["driftwm-ws", "workspace", "jump", wsRow.modelData.name]);
                                        }
                                    }
                                }

                                Rectangle {
                                    id: wsDot
                                    anchors.left: parent.left
                                    anchors.leftMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 10
                                    height: 10
                                    radius: 3
                                    color: wsRow.modelData.color ?? "#4FC3F7"
                                }

                                Text {
                                    anchors.left: wsDot.right
                                    anchors.leftMargin: 10
                                    anchors.top: parent.top
                                    anchors.topMargin: 8
                                    width: parent.width - 70
                                    text: wsRow.modelData.name
                                    color: "#F2FFFFFF"
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                Text {
                                    anchors.left: wsDot.right
                                    anchors.leftMargin: 10
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 8
                                    text: (wsRow.modelData.cols || 1) + "×" + (wsRow.modelData.rows || 1)
                                        + "  ·  " + Math.round(wsRow.modelData.w) + "×" + Math.round(wsRow.modelData.h)
                                    color: "#777777"
                                    font.pixelSize: 10
                                }

                                // the caret: expands the settings section
                                // (jumping is the row click; the context menu
                                // also has Jump)
                                Rectangle {
                                    id: caretBtn
                                    anchors.right: parent.right
                                    anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 26
                                    height: 26
                                    radius: 8
                                    color: caretHover.containsMouse ? "#22FFFFFF" : "transparent"

                                    IconImage {
                                        anchors.centerIn: parent
                                        width: 15
                                        height: 15
                                        source: Quickshell.iconPath("arrow-down", "image-missing")
                                        asynchronous: false
                                        rotation: wsRow.expanded ? 0 : -90
                                        Behavior on rotation {
                                            NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
                                        }
                                    }

                                    MouseArea {
                                        id: caretHover
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.expandedWs = wsRow.expanded ? "" : wsRow.modelData.name
                                    }
                                }
                            }

                            // ---- expanded settings --------------------------

                            Column {
                                id: wsSettings
                                anchors.top: headerStrip.bottom
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                visible: wsRow.expanded
                                spacing: 8

                                // rename
                                Row {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 40
                                        text: "Name"
                                        color: "#777777"
                                        font.pixelSize: 11
                                    }

                                    TextField {
                                        id: renameField
                                        width: parent.width - 40 - 52
                                        height: 28
                                        text: wsRow.modelData.name
                                        color: "#F2FFFFFF"
                                        font.pixelSize: 12
                                        selectByMouse: true
                                        // reseed when the list refreshes under it
                                        Component.onCompleted: text = wsRow.modelData.name
                                        onAccepted: wsRow.commitRename()
                                        background: Rectangle {
                                            radius: 7
                                            color: "#0A0A0A"
                                            border.color: renameField.activeFocus ? "#8AB4F8" : "#22FFFFFF"
                                            border.width: 1
                                        }
                                    }

                                    TextBtn {
                                        label: "Save"
                                        anchors.verticalCenter: parent.verticalCenter
                                        onClicked: wsRow.commitRename()
                                    }
                                }

                                // re-color — keep the swatch list in sync with
                                // DOT_PALETTE in src/workspace.rs (the Rust
                                // side validates whatever we send)
                                Row {
                                    width: parent.width
                                    spacing: 5

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 40
                                        text: "Color"
                                        color: "#777777"
                                        font.pixelSize: 11
                                    }

                                    Repeater {
                                        model: ["#4FC3F7", "#FFB74D", "#81C784", "#E57373", "#BA68C8", "#4DD0E1", "#AED581", "#F06292", "#FFD54F", "#90A4AE"]

                                        delegate: Rectangle {
                                            id: swatch
                                            required property string modelData
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 18
                                            height: 18
                                            radius: 5
                                            color: swatch.modelData
                                            border.width: wsRow.modelData.color === swatch.modelData ? 2 : 1
                                            border.color: wsRow.modelData.color === swatch.modelData ? "#FFFFFF" : "#33000000"

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    root.run(["driftwm-ws", "workspace", "color", wsRow.modelData.name, swatch.modelData]);
                                                    refreshTimer.restart();
                                                }
                                            }
                                        }
                                    }
                                }

                                // custom hex — type any #RRGGBB (the leading
                                // # is optional), watch the preview, Enter/Apply
                                Row {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 40
                                        text: "Hex"
                                        color: "#777777"
                                        font.pixelSize: 11
                                    }

                                    TextField {
                                        id: hexField
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - 40 - 18 - 130
                                        height: 26
                                        text: wsRow.modelData.color
                                        color: "#F2FFFFFF"
                                        font.pixelSize: 11
                                        selectByMouse: true
                                        placeholderText: "#RRGGBB"
                                        onAccepted: wsRow.applyHex()
                                        background: Rectangle {
                                            radius: 7
                                            color: "#0A0A0A"
                                            border.color: hexField.activeFocus ? "#8AB4F8" : "#22FFFFFF"
                                            border.width: 1
                                        }
                                    }

                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 18
                                        height: 18
                                        radius: 5
                                        // live preview: the typed color when it
                                        // parses, a red outline when it doesn't
                                        color: root.normHex(hexField.text) ?? "transparent"
                                        border.width: 1
                                        border.color: root.normHex(hexField.text) ? "#66FFFFFF" : "#88E57373"
                                    }

                                    TextBtn {
                                        label: "Apply"
                                        anchors.verticalCenter: parent.verticalCenter
                                        onClicked: wsRow.applyHex()
                                    }

                                    TextBtn {
                                        label: "Auto"
                                        anchors.verticalCenter: parent.verticalCenter
                                        onClicked: {
                                            root.run(["driftwm-ws", "workspace", "color", wsRow.modelData.name, "none"]);
                                            refreshTimer.restart();
                                        }
                                    }
                                }

                                // further actions
                                Row {
                                    width: parent.width
                                    spacing: 6

                                    TextBtn {
                                        label: "Resize grid…"
                                        onClicked: root.startEdit("resize", wsRow.modelData.name,
                                            (wsRow.modelData.cols || 1) + "x" + (wsRow.modelData.rows || 1))
                                    }

                                    TextBtn {
                                        label: "Delete…"
                                        onClicked: {
                                            const p = wsRow.mapToItem(menuLayer, 0, 0);
                                            root.showMenu(p.x + 30, p.y + 30, [
                                                {
                                                    "label": "Really delete '" + wsRow.modelData.name + "'?",
                                                    "action": function () {
                                                        root.run(["driftwm-ws", "workspace", "remove", wsRow.modelData.name]);
                                                        root.expandedWs = "";
                                                        refreshTimer.restart();
                                                    }
                                                },
                                                {
                                                    "label": "Cancel",
                                                    "action": function () {}
                                                }
                                            ]);
                                        }
                                    }
                                }
                            }

                            function commitRename() {
                                const v = renameField.text.trim();
                                if (!v || v === wsRow.modelData.name)
                                    return;
                                root.run(["driftwm-ws", "workspace", "rename", wsRow.modelData.name, v]);
                                root.expandedWs = ""; // the name it was opened under is gone
                                refreshTimer.restart();
                            }

                            function applyHex() {
                                const hex = root.normHex(hexField.text);
                                if (!hex)
                                    return; // invalid input: the red preview says so
                                root.run(["driftwm-ws", "workspace", "color", wsRow.modelData.name, hex]);
                                refreshTimer.restart();
                            }
                        }
                    }
                }

                // ========================= MAP ===========================

                Item {
                    id: mapTab
                    anchors.fill: parent
                    visible: root.tab === "map"

                    Rectangle {
                        anchors.fill: parent
                        radius: 12
                        color: "#0D0D0D"
                        border.color: "#1FFFFFFF"
                        border.width: 1
                    }

                    Item {
                        id: mapArea
                        anchors.fill: parent
                        anchors.margins: 8
                        clip: true

                        // workspace boxes — identity-keyed model, the box
                        // rect is a binding on mapScale/mapCenter so panning
                        // the map only re-runs delegate bindings
                        Repeater {
                            model: ScriptModel {
                                objectProp: "key"
                                values: root.wsItems
                            }
                            delegate: Item {
                                id: wsBox
                                required property var modelData
                                readonly property var r: root.rectFor(
                                    modelData.cx, modelData.cy, modelData.w, modelData.h)
                                x: r.x
                                y: r.y
                                width: r.w
                                height: r.h

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 4
                                    color: Qt.rgba(Qt.color(wsBox.modelData.color).r, Qt.color(wsBox.modelData.color).g, Qt.color(wsBox.modelData.color).b, 0.10)
                                    border.color: wsBox.modelData.color
                                    border.width: 1
                                }

                                Text {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.margins: 3
                                    text: wsBox.modelData.name
                                    color: wsBox.modelData.color
                                    font.pixelSize: 9
                                    font.weight: Font.DemiBold
                                }
                            }
                        }

                        // output viewports — position/size come from
                        // outputMap so per-frame camera pushes never rebuild
                        // the model
                        Repeater {
                            model: ScriptModel {
                                objectProp: "key"
                                values: root.outputItems
                            }
                            delegate: Item {
                                id: vpBox
                                required property var modelData
                                readonly property var o: root.outputMap[modelData.name] ?? null
                                readonly property var r: {
                                    if (!o)
                                        return { "x": 0, "y": 0, "w": 0, "h": 0 };
                                    const vw = (o.size?.[0] ?? 1920) / (o.zoom || 1);
                                    const vh = (o.size?.[1] ?? 1080) / (o.zoom || 1);
                                    return root.rectFor(o.camera[0], o.camera[1], vw, vh);
                                }
                                x: r.x
                                y: r.y
                                width: r.w
                                height: r.h
                                visible: vpBox.o !== null

                                Rectangle {
                                    anchors.fill: parent
                                    color: "transparent"
                                    border.color: vpBox.modelData.active ? "#88FFFFFF" : "#44FFFFFF"
                                    border.width: vpBox.modelData.active ? 2 : 1
                                    radius: 3
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: 3
                                    text: vpBox.modelData.name
                                    color: "#AAAAAA"
                                    font.pixelSize: 9
                                }
                            }
                        }

                        // windows — one stable delegate per window; position
                        // and size stream through windowMap bindings
                        Repeater {
                            model: ScriptModel {
                                objectProp: "key"
                                values: root.windowItems
                            }
                            delegate: Rectangle {
                                id: winBox
                                required property var modelData
                                readonly property var win: root.windowMap[modelData.id] ?? null
                                readonly property var r: win
                                    ? root.rectFor(win.position[0], win.position[1], win.size[0], win.size[1])
                                    : { "x": 0, "y": 0, "w": 0, "h": 0 }
                                visible: winBox.win !== null
                                x: r.x
                                y: r.y
                                width: r.w
                                height: r.h
                                radius: 2
                                color: winBox.modelData.focused ? "#7A8AB4F8" : "#554A90D9"
                                border.color: winBox.modelData.focused ? "#8AB4F8" : "#334A90D9"
                                border.width: 1
                            }
                        }

                        // bookmarks — same pattern as the canvas landmarks
                        Repeater {
                            model: ScriptModel {
                                objectProp: "key"
                                values: root.bookmarkItems
                            }
                            delegate: Item {
                                id: bmDot
                                required property var modelData
                                readonly property var bm: root.bmMap[modelData.name] ?? null
                                readonly property real px: root.mapX(bm ? bm.x : 0)
                                readonly property real py: root.mapY(bm ? bm.y : 0)
                                x: px
                                y: py
                                width: 1
                                height: 1
                                visible: bmDot.bm !== null

                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 5
                                    height: 5
                                    radius: 2.5
                                    color: "#E7C56B"
                                }

                                Text {
                                    x: 5
                                    y: -14
                                    text: bmDot.modelData.name
                                    color: "#E7C56B"
                                    font.pixelSize: 8
                                }
                            }
                        }

                        // drag ghost for a workspace being moved
                        Rectangle {
                            visible: root.ghost !== null
                            x: root.ghost ? root.ghost.x : 0
                            y: root.ghost ? root.ghost.y : 0
                            width: root.ghost ? root.ghost.w : 0
                            height: root.ghost ? root.ghost.h : 0
                            radius: 5
                            color: "#334FC3F7"
                            border.color: "#4FC3F7"
                            border.width: 2
                        }

                        // hint
                        Text {
                            anchors.left: parent.left
                            anchors.bottom: parent.bottom
                            anchors.margins: 6
                            text: "drag box to move · drag empty to pan camera · scroll to pan · pinch or ctrl+scroll zoom · right-click for menu"
                            color: "#555555"
                            font.pixelSize: 9
                        }

                        MouseArea {
                            id: mapMouse
                            anchors.fill: parent
                            acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                            hoverEnabled: true
                            cursorShape: root.dragMode === "pan" ? Qt.ClosedHandCursor : Qt.CrossCursor

                            onPressed: function (mouse) {
                                root.pressX = mouse.x;
                                root.pressY = mouse.y;
                                root.pressCanvas = [root.canvasX(mouse.x), root.canvasY(mouse.y)];
                                root.dragging = false;
                                if (mouse.button === Qt.MiddleButton) {
                                    root.dragMode = "pan";
                                    root.lastPanX = mouse.x;
                                    root.lastPanY = mouse.y;
                                    return;
                                }
                                const ws = root.hitWorkspace(root.pressCanvas[0], root.pressCanvas[1]);
                                const win = root.hitWindow(root.pressCanvas[0], root.pressCanvas[1]);
                                if (mouse.button === Qt.RightButton) {
                                    // menuBody renders in menuLayer's space (it
                                    // fills `content`, below the header/tab row).
                                    // Mapping to `inner` instead put the menu
                                    // ~100px too far down; clamping against
                                    // panelWidth/Height then pinned it to the
                                    // bottom of the map.
                                    const p = mapMouse.mapToItem(menuLayer, mouse.x, mouse.y);
                                    if (win)
                                        root.openWindowMenu(p.x, p.y, win);
                                    else if (ws)
                                        root.openWorkspaceMenu(p.x, p.y, ws);
                                    root.dragMode = "";
                                    return;
                                }
                                if (ws) {
                                    root.dragMode = "ws";
                                    root.dragWs = ws;
                                    root.dragOrigin = [ws.cx, ws.cy];
                                    root.ghost = root.rectFor(ws.cx, ws.cy, ws.w, ws.h);
                                } else {
                                    root.dragMode = win ? "window" : "empty";
                                    root.dragWs = win ?? null;
                                }
                            }

                            onPositionChanged: function (mouse) {
                                if (!pressed)
                                    return;
                                if (Math.abs(mouse.x - root.pressX) + Math.abs(mouse.y - root.pressY) > 4)
                                    root.dragging = true;
                                if (root.dragMode === "pan") {
                                    root.mapCenter = [
                                        root.mapCenter[0] - (mouse.x - root.lastPanX) / root.mapScale,
                                        root.mapCenter[1] + (mouse.y - root.lastPanY) / root.mapScale
                                    ];
                                    root.lastPanX = mouse.x;
                                    root.lastPanY = mouse.y;
                                } else if (root.dragMode === "ws" && root.dragging) {
                                    const cx = root.canvasX(mouse.x);
                                    const cy = root.canvasY(mouse.y);
                                    const ws = root.dragWs;
                                    root.ghost = root.rectFor(
                                        root.dragOrigin[0] + (cx - root.pressCanvas[0]),
                                        root.dragOrigin[1] + (cy - root.pressCanvas[1]),
                                        ws.w, ws.h);
                                }
                            }

                            onReleased: function (mouse) {
                                const wasDragging = root.dragging;
                                const mode = root.dragMode;
                                root.dragMode = "";
                                root.ghost = null;
                                if (mode === "ws") {
                                    if (wasDragging) {
                                        const cx = root.canvasX(mouse.x);
                                        const cy = root.canvasY(mouse.y);
                                        const nx = root.dragOrigin[0] + (cx - root.pressCanvas[0]);
                                        const ny = root.dragOrigin[1] + (cy - root.pressCanvas[1]);
                                        root.run(["driftwm-ws", "workspace", "move", root.dragWs.name,
                                            "" + Math.round(nx), "" + Math.round(ny)]);
                                        refreshTimer.restart();
                                    } else {
                                        root.run(["driftwm-ws", "workspace", "jump", root.dragWs.name]);
                                    }
                                } else if (mode === "window") {
                                    if (!wasDragging && root.dragWs)
                                        root.run(["driftwm", "msg", "focus", "--id", "" + root.dragWs.id]);
                                } else if (mode === "empty" && !wasDragging) {
                                    root.run(["driftwm", "msg", "camera",
                                        "" + Math.round(root.canvasX(mouse.x)),
                                        "" + Math.round(root.canvasY(mouse.y))]);
                                }
                            }

                            onWheel: function (wheel) {
                                // Two devices, two behaviors — mirroring
                                // driftwm's own canvas bindings (finger
                                // scroll pans, notched wheel zooms):
                                //   trackpad: high-res pixelDelta, or smooth
                                //     fractional angleDelta — PAN
                                //   mouse wheel: discrete deltas, always
                                //     multiples of 120 — ZOOM at the pointer
                                // ctrl+scroll zooms regardless of device.
                                const ay = wheel.angleDelta.y;
                                const ax = wheel.angleDelta.x;
                                const fromMouse = (Math.abs(ay) >= 120 && ay % 120 === 0)
                                    || (Math.abs(ax) >= 120 && ax % 120 === 0);
                                if ((wheel.modifiers & Qt.ControlModifier) || fromMouse) {
                                    const d = ay !== 0 ? ay : ax;
                                    root.zoomMapAt(wheel.x, wheel.y, d > 0 ? 1.15 : 1 / 1.15);
                                } else {
                                    let dx, dy;
                                    if (wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0) {
                                        dx = wheel.pixelDelta.x;
                                        dy = wheel.pixelDelta.y;
                                    } else {
                                        // smooth finger deltas — direct px of pan
                                        dx = ax / 2;
                                        dy = ay / 2;
                                    }
                                    root.mapCenter = [
                                        root.mapCenter[0] - dx / root.mapScale,
                                        root.mapCenter[1] + dy / root.mapScale
                                    ];
                                }
                                wheel.accepted = true;
                            }
                        }

                        // trackpad pinch → zoom around the pinch centroid.
                        // Where the compositor doesn't forward pinch at all,
                        // ctrl+scroll and the toolbar buttons remain the
                        // zoom paths. target: null — we drive zoomMapAt
                        // ourselves instead of scaling an item.
                        PinchHandler {
                            id: pinchHandler
                            target: null
                            minimumScale: 0.01
                            maximumScale: 100
                            property real lastScale: 1
                            onActiveChanged: lastScale = 1
                            onScaleChanged: {
                                const f = scale / lastScale;
                                if (f === 1)
                                    return;
                                lastScale = scale;
                                // centroid.position is in the handler's
                                // parent's coordinates — mapArea's
                                root.zoomMapAt(centroid.position.x, centroid.position.y, f);
                            }
                        }
                    }

                    // map toolbar
                    Row {
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: 6
                        spacing: 4

                        IconBtn {
                            icon: "zoom-fit-best"
                            onClicked: root.fitAll()
                        }
                        IconBtn {
                            icon: "zoom-in"
                            onClicked: root.zoomMapAt(mapArea.width / 2, mapArea.height / 2, 1.25)
                        }
                        IconBtn {
                            icon: "zoom-out"
                            onClicked: root.zoomMapAt(mapArea.width / 2, mapArea.height / 2, 0.8)
                        }
                    }
                }

                // ===================== MENU OVERLAY ======================

                Item {
                    id: menuLayer
                    anchors.fill: parent
                    visible: root.menu !== null
                    z: 200

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.hideMenu()
                    }

                    Rectangle {
                        id: menuBody
                        x: Math.max(4, Math.min(root.menu ? root.menu.x : 4, parent.width - width - 4))
                        y: Math.max(4, Math.min(root.menu ? root.menu.y : 4, parent.height - height - 4))
                        width: 210
                        height: menuColumn.height + 12
                        radius: 10
                        color: "#101010"
                        border.color: "#33FFFFFF"
                        border.width: 1

                        Column {
                            id: menuColumn
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 6
                            spacing: 1

                            Repeater {
                                model: root.menu ? root.menu.items : []

                                delegate: Rectangle {
                                    id: menuRow
                                    required property var modelData
                                    width: menuColumn.width
                                    height: 30
                                    radius: 7
                                    color: menuHover.containsMouse ? "#26FFFFFF" : "transparent"

                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 10
                                        anchors.right: parent.right
                                        anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: menuRow.modelData.label
                                        color: "#EEEEEE"
                                        font.pixelSize: 12
                                        elide: Text.ElideRight
                                    }

                                    MouseArea {
                                        id: menuHover
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            const action = menuRow.modelData.action;
                                            root.hideMenu();
                                            action();
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ==================== EDIT OVERLAY =======================

                Item {
                    id: editLayer
                    anchors.fill: parent
                    visible: root.editing
                    z: 210

                    Rectangle {
                        anchors.fill: parent
                        color: "#99000000"
                    }

                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.width - 30
                        height: 102
                        radius: 12
                        color: "#1C1C1C"
                        border.color: "#33FFFFFF"
                        border.width: 1

                        Text {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.margins: 14
                            text: (root.editKind === "rename" ? "Rename '" + root.editName + "'"
                                : "Grid for '" + root.editName + "' (cols x rows)")
                            color: "#CCCCCC"
                            font.pixelSize: 12
                        }

                        TextField {
                            id: editField
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 14
                            anchors.rightMargin: 14
                            anchors.top: parent.top
                            anchors.topMargin: 38
                            height: 30
                            text: root.editValue
                            color: "#FFFFFF"
                            font.pixelSize: 13
                            selectByMouse: true
                            background: Rectangle {
                                radius: 7
                                color: "#0A0A0A"
                                border.color: editField.activeFocus ? "#8AB4F8" : "#33FFFFFF"
                                border.width: 1
                            }
                            onTextChanged: root.editValue = text
                            onAccepted: root.commitEdit()
                            Keys.onEscapePressed: root.editing = false
                        }

                        Row {
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.margins: 10
                            spacing: 6

                            TextBtn {
                                label: "Cancel"
                                onClicked: root.editing = false
                            }
                            TextBtn {
                                label: "Save"
                                active: true
                                onClicked: root.commitEdit()
                            }
                        }
                    }
                }
            }
        }
    }

    // pan drag needs the previous mouse position between moves
    property real lastPanX: 0
    property real lastPanY: 0
}
