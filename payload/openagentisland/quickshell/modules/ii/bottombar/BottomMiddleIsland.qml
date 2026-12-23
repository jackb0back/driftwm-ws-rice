pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.driftwm
import qs.modules.ii.island
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Widgets
import Quickshell.Wayland

// Bottom-middle island — the taskbar, notch-styled: flush with the bottom
// edge (square bottom corners), rounded top corners, frosted glass.
//
//   · Collapsed: a row of open apps (icon + stack dots / count for >4
//     windows). Clicking an app with several windows returns to the most
//     recently focused one.
//   · Hovering an app (350ms dwell — quick brushes must NOT trigger it)
//     morphs the island upward into a preview deck: live window thumbnails
//     (ScreencopyView) above the unchanged app row. Hovering a preview pans
//     the driftwm camera onto that window; leaving the island pans back.
//   · Launcher mode (the search button at the left end, or the `bottomBar`
//     IPC): the island grows into a large rectangle with an auto-focused
//     search and an app grid — the rofi replacement. Arrows move the
//     selection, Enter launches, mouse works too, Esc/toggle closes.
PanelWindow {
    id: root

    screen: modelData

    WlrLayershell.namespace: "quickshell:bottomMiddleIsland"
    WlrLayershell.layer: WlrLayer.Top
    // the launcher needs the keyboard; the taskbar must not steal it
    WlrLayershell.keyboardFocus: root.mode === "launcher"
        ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    // ---- geometry ----------------------------------------------------------
    readonly property int barHeight: 44
    readonly property int previewHeight: 296
    readonly property int launcherHeight: 452
    readonly property int launcherWidth: 700
    readonly property int hoverDwellMs: 350

    property string mode: "taskbar" // "taskbar" | "launcher"
    property var previewApp: null   // TaskbarApps entry whose deck is open

    // ---- deck-driven geometry ------------------------------------------------
    // The island must grow in BOTH dimensions when the deck opens: height to
    // previewHeight, width to hold every card (icons stay centered on screen —
    // the body is screen-centered, so a symmetric width growth never shifts
    // the taskbar row).
    readonly property int taskbarWidth: Math.max(240, taskbarRow.implicitWidth + 20)
    readonly property int deckCardCount: root.previewApp?.toplevels?.length ?? 0
    readonly property int deckWidth: {
        const n = root.deckCardCount;
        if (n === 0)
            return 0;
        const raw = n * 236 + (n - 1) * 12 + 36; // cards + spacing + body margins
        return Math.min(raw, (root.screen?.width ?? 1920) - 40);
    }
    // per-card width once the deck is clamped to the screen
    readonly property real deckCardWidth: root.deckCardCount === 0 ? 236
        : Math.min(236, (root.deckWidth - 36 - 12 * (root.deckCardCount - 1)) / root.deckCardCount)

    // (re)render the deck's window snapshots whenever it opens
    onPreviewAppChanged: {
        if (previewApp !== null)
            startDeckShots();
        else
            shotQueue = [];
    }

    readonly property bool expandedOut: mode === "launcher" || previewApp !== null

    function closeLauncher() {
        mode = "taskbar";
    }
    function openLauncher() {
        previewApp = null;
        mode = "launcher";
        launcherInput.clear(); // fresh search every open
        Qt.callLater(() => launcherInput.forceActiveFocus());
    }    function toggleLauncher() {
        mode === "launcher" ? closeLauncher() : openLauncher();
    }

    // ---- camera preview panning (the mod+s pallet pattern) -----------------
    property var startCamera: null
    property bool cameraMoved: false
    property string pannedTo: ""

    // ---- window preview snapshots ------------------------------------------
    // Quickshell's toplevel screencopy only speaks Hyprland's protocol, so
    // live thumbnails are out; instead the deck asks driftwm to render each
    // window to a PNG when it opens (full chrome, real content), one at a
    // time, and the cards display those.
    property var deckShots: []      // index-aligned with previewApp.toplevels
    property var deckWins: []       // index-aligned driftwm windows (the pairing)
    property var shotQueue: []      // pending { index, driftwmId }
    property var staleShots: []     // previous deck's PNGs, removed on next open
    property int currentShotIndex: 0

    Process {
        id: rmProc
    }

    Process {
        id: shotProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const reply = JSON.parse(text);
                    const path = reply?.Ok?.Screenshot?.path ?? "";
                    if (path !== "") {
                        const arr = root.deckShots.slice();
                        arr[root.currentShotIndex] = path;
                        root.deckShots = arr;
                    }
                } catch (e) {
                    console.warn("preview shot:", e);
                }
                root.runNextShot();
            }
        }
    }

    Process {
        id: stateForDeckProc
        command: ["driftwm", "msg", "state", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const state = JSON.parse(text)?.Ok?.State;
                    const app = root.previewApp;
                    if (!state || !app)
                        return;
                    const wins = (state.windows ?? []).filter(w => !w.is_widget
                        && (w.app_id ?? "").toLowerCase() === (app.appId ?? "").toLowerCase());
                    // greedy UNIQUE pairing: an exact-title match on a still
                    // unused window first, then the first unused window in
                    // order. Both lists are roughly in creation order, so
                    // same-titled windows (four terminals) still pair 1:1 —
                    // the old find() collapsed every card onto wins[0],
                    // giving every preview the same shot and camera target.
                    const used = new Set();
                    const pairings = [];
                    (app.toplevels ?? []).forEach((t, i) => {
                        let w = wins.find(s => !used.has(s.id) && (s.title ?? "") === (t.title ?? ""));
                        if (!w)
                            w = wins.find(s => !used.has(s.id));
                        if (w) {
                            used.add(w.id);
                            pairings[i] = w;
                        }
                    });
                    root.deckWins = pairings;
                    root.shotQueue = pairings.map((w, i) => w ? {
                            index: i,
                            id: w.id
                        } : null).filter(j => j);
                    root.runNextShot();
                } catch (e) {
                    console.warn("deck state parse:", e);
                }
            }
        }
    }

    function runNextShot() {
        const job = root.shotQueue.shift();
        if (!job)
            return;
        root.currentShotIndex = job.index;
        shotProc.command = ["driftwm", "msg", "screenshot", "window", "--id", "" + job.id, "--json"];
        shotProc.running = true;
    }

    function startDeckShots() {
        // driftwm writes the PNGs into its own cwd — sweep the previous
        // deck's files so they don't pile up there
        const stale = root.staleShots.filter(p => p !== "");
        if (stale.length > 0) {
            rmProc.command = ["rm", "-f"].concat(stale);
            rmProc.running = true;
        }
        root.staleShots = root.deckShots.filter(p => p !== "");
        root.deckShots = (root.previewApp?.toplevels ?? []).map(() => "");
        stateForDeckProc.running = true;
    }

    Process {
        id: camProc
    }

    function panToToplevel(index) {
        // the deck's own pairing: each card knows its driftwm window
        const win = root.deckWins[index];
        if (!win || !win.position)
            return;
        const o = DriftwmState.outputForScreen(root.screen);
        const oName = o?.name ?? "";
        // `msg camera` writes to the FOCUSED output — don't drag another
        // monitor's viewport if the pointer wandered
        if (oName && DriftwmState.activeOutput?.name !== oName)
            return;
        if (!root.startCamera) {
            const c = o?.camera ?? DriftwmState.camera;
            root.startCamera = [c[0], c[1]];
        }
        root.cameraMoved = true;
        const winId = "" + win.id;
        if (root.pannedTo === winId)
            return;
        root.pannedTo = winId;
        camProc.command = ["driftwm", "msg", "camera", "" + win.position[0], "" + win.position[1]];
        camProc.running = true;
    }

    function activateDeckWindow(index) {
        // focus the EXACT window by driftwm id (the pallet's proven path) —
        // Toplevel.activate() was ambiguous for same-app windows and drifted
        // to whichever one the compositor picked. Focus owns the view after
        // this, so the pending camera restore is dropped, not run.
        const win = root.deckWins[index];
        root.cameraMoved = false;
        root.startCamera = null;
        root.pannedTo = "";
        root.previewApp = null;
        if (!win)
            return;
        camProc.command = ["driftwm", "msg", "focus", "--id", "" + win.id];
        camProc.running = true;
    }

    function restoreCamera() {
        if (root.cameraMoved && root.startCamera
            && (!root.screen || DriftwmState.activeOutput === DriftwmState.outputForScreen(root.screen))) {
            camProc.command = ["driftwm", "msg", "camera", "" + root.startCamera[0], "" + root.startCamera[1]];
            camProc.running = true;
        }
        root.cameraMoved = false;
        root.startCamera = null;
        root.pannedTo = "";
    }

    // ---- app recency (click → most recent window) --------------------------
    // Toplevel objects expose `activated`; record the freshest activation per
    // app id so a stacked click lands on the window the user last used.
    property var recency: ({})
    Connections {
        target: ToplevelManager.toplevels
        function onValuesChanged() {
            for (const t of ToplevelManager.toplevels.values) {
                if (t.activated)
                    root.recency[(t.appId ?? "").toLowerCase()] = t;
            }
        }
    }

    // ---- app_id → icon name ------------------------------------------------
    // DesktopEntries.byId covers most apps; Electron-style ids (OpenCode's
    // `ai.opencode.desktop`) carry a .desktop suffix and need the entry's
    // StartupWMClass matched against the app_id instead.
    readonly property var iconsByStartupClass: {
        const map = ({});
        for (const e of DesktopEntries.applications.values) {
            if (e.startupClass && e.icon)
                map[e.startupClass.toLowerCase()] = e.icon;
        }
        return map;
    }
    function iconForApp(appId) {
        if (!appId || appId.length === 0)
            return "image-missing";
        const lower = appId.toLowerCase();
        const noSuffix = lower.replace(/\.desktop$/g, "");
        const byId = DesktopEntries.byId(appId)?.icon ?? DesktopEntries.byId(noSuffix)?.icon;
        if (byId)
            return byId;
        if (root.iconsByStartupClass[lower])
            return root.iconsByStartupClass[lower];
        return AppSearch.guessIcon(appId);
    }

    mask: Region { item: body }

    BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? middleBlurRegion : null
    Region { id: middleBlurRegion; item: body }

    Rectangle {
        id: body
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        width: root.mode === "launcher" ? root.launcherWidth
            : root.previewApp !== null ? Math.max(root.taskbarWidth, root.deckWidth)
            : root.taskbarWidth
        height: root.mode === "launcher" ? root.launcherHeight
            : (root.previewApp !== null ? root.previewHeight : root.barHeight)
        color: root.expandedOut ? IslandStyle.notchColorOpen : IslandStyle.notchColor
        topLeftRadius: 22
        topRightRadius: 22
        bottomLeftRadius: 0
        bottomRightRadius: 0
        Behavior on width {
            NumberAnimation { duration: 330; easing.bezierCurve: [0.34, 1.22, 0.64, 1, 1, 1] }
        }
        Behavior on height {
            NumberAnimation { duration: 330; easing.bezierCurve: [0.34, 1.22, 0.64, 1, 1, 1] }
        }
        Behavior on color { ColorAnimation { duration: 160; easing.type: Easing.OutQuad } }

        // leaving the island entirely cancels previews + camera panning
        HoverHandler {
            id: bodyHover
            onHoveredChanged: {
                if (!bodyHover.hovered) {
                    root.previewApp = null;
                    root.restoreCamera();
                }
            }
        }

        // absorb clicks on the body so they don't fall through to the
        // taskbar row's background (which would close things)
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
        }

        // ---- preview deck (above the taskbar row) ----
        Item {
            id: previewArea
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: taskbarRow.top
            anchors.margins: 18
            anchors.bottomMargin: 10
            visible: root.previewApp !== null
            opacity: visible ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutQuad } }

            Row {
                anchors.centerIn: parent
                spacing: 12

                Repeater {
                    model: root.previewApp?.toplevels ?? []

                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        required property int index
                        readonly property bool cardHovered: cardHover.hovered
                        width: root.deckCardWidth
                        height: previewArea.height
                        radius: 14
                        color: cardHovered ? Qt.rgba(1, 1, 1, 0.10) : Qt.rgba(1, 1, 1, 0.045)
                        border.width: 1
                        border.color: cardHovered ? "#4DFFFFFF" : "#1FFFFFFF"
                        Behavior on color { ColorAnimation { duration: 120 } }

                        // hover pans the camera to this window (bring-along)
                        HoverHandler { id: cardHover }
                        onCardHoveredChanged: {
                            if (cardHovered)
                                root.panToToplevel(card.index);
                        }

                        Column {
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 6

                            // window snapshot (driftwm-rendered on deck open)
                            Rectangle {
                                id: thumbFrame
                                width: parent.width
                                height: parent.height - titleText.height - 14
                                radius: 9
                                clip: true
                                color: "#0A0A0A"

                                Image {
                                    anchors.fill: parent
                                    anchors.margins: 2
                                    visible: (root.deckShots[card.index] ?? "") !== ""
                                    source: root.deckShots[card.index] ?? ""
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                    cache: false
                                }

                                // placeholder until the snapshot lands
                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    visible: (root.deckShots[card.index] ?? "") === ""
                                    text: "deployed_code"
                                    iconSize: 22
                                    color: IslandStyle.subtextColor
                                }
                            }

                            StyledText {
                                id: titleText
                                width: parent.width
                                text: card.modelData.title ?? card.modelData.appId ?? ""
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: IslandStyle.subtextColor
                            }
                        }

                        TapHandler {
                            onTapped: root.activateDeckWindow(card.index)
                        }
                    }
                }
            }
        }

        // ---- taskbar row (collapsed strip; stays at the bottom when expanded) ----
        // Anchored to the WINDOW (screen-space), not the body: opening the
        // launcher or the preview deck grows the body around this row, and the
        // icons must not shift with it.
        RowLayout {
            id: taskbarRow
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottomMargin: 5
            height: 34
            spacing: 4

            // launcher toggle (search icon, left end)
            Item {
                Layout.alignment: Qt.AlignVCenter
                Layout.fillHeight: true
                implicitWidth: 34
                Rectangle {
                    anchors.fill: parent
                    radius: 10
                    color: launcherBtnHover.hovered ? Qt.rgba(1, 1, 1, 0.10) : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: "search"
                    iconSize: 20
                    fill: 1
                    color: launcherBtnHover.hovered ? IslandStyle.accent : IslandStyle.textColor
                }
                HoverHandler { id: launcherBtnHover }
                TapHandler { onTapped: root.toggleLauncher() }
            }

            Repeater {
                model: ScriptModel {
                    objectProp: "appId"
                    values: TaskbarApps.apps.filter(a => a.toplevels.length > 0)
                }

                delegate: Item {
                    id: appBtn
                    required property var modelData
                    readonly property string appId: modelData.appId ?? ""
                    readonly property int stackCount: modelData.toplevels.length
                    // most recently focused toplevel of this app (falls back to
                    // the last in the list — map order approximates open order)
                    readonly property var recentToplevel: root.recency[appId] ?? modelData.toplevels[stackCount - 1]

                    Layout.alignment: Qt.AlignVCenter
                    Layout.fillHeight: true
                    implicitWidth: 42

                    // hover dwell → preview deck (350ms; quick brushes ignore)
                    HoverHandler {
                        id: appHover
                        onHoveredChanged: {
                            // moving up INTO the preview deck keeps it open —
                            // only close when the pointer left the island body
                            if (!appHover.hovered && root.previewApp === appBtn.modelData && !bodyHover.hovered)
                                root.previewApp = null;
                        }
                    }
                    Timer {
                        interval: root.hoverDwellMs
                        running: appHover.hovered && root.mode === "taskbar"
                        onTriggered: if (appHover.hovered)
                            root.previewApp = appBtn.modelData
                    }

                    TapHandler {
                        onTapped: {
                            root.previewApp = null;
                            appBtn.recentToplevel?.activate();
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 10
                        color: appHover.hovered ? Qt.rgba(1, 1, 1, 0.10) : "transparent"
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }

                    IconImage {
                        anchors.centerIn: parent
                        source: Quickshell.iconPath(root.iconForApp(appBtn.appId), "image-missing")
                        implicitSize: 26
                    }

                    // stack indicator: ≤4 windows → dots; more → a number
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 1
                        spacing: 3
                        visible: appBtn.stackCount > 1 && appBtn.stackCount <= 4

                        Repeater {
                            model: appBtn.stackCount
                            Rectangle {
                                required property int index
                                width: 4
                                height: 4
                                radius: 2
                                color: appBtn.stackCount > 1 ? IslandStyle.accent : IslandStyle.subtextColor
                            }
                        }
                    }
                    StyledText {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 0
                        visible: appBtn.stackCount > 4
                        text: appBtn.stackCount
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: IslandStyle.subtextColor
                    }

                    // record activation recency for every window of this app
                    Repeater {
                        model: appBtn.modelData.toplevels
                        delegate: Connections {
                            required property var modelData
                            target: modelData
                            function onActivatedChanged() {
                                if (modelData.activated)
                                    root.recency[appBtn.appId] = modelData;
                            }
                        }
                    }
                }
            }
        }

        // ---- launcher surface ----
        Column {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: taskbarRow.top
            anchors.margins: 14
            anchors.bottomMargin: 6
            visible: root.mode === "launcher"
            opacity: visible ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
            spacing: 10

            Rectangle {
                id: launcherInputBox
                width: parent.width
                height: 44
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.07)
                border.width: 1
                border.color: launcherInput.activeFocus ? "#33FFFFFF" : "transparent"

                TextField {
                    id: launcherInput
                    anchors.fill: parent
                    anchors.margins: 8
                    color: "#FFFFFF"
                    font.pixelSize: 15
                    placeholderText: "search apps…"
                    placeholderTextColor: "#66FFFFFF"
                    verticalAlignment: TextInput.AlignVCenter
                    background: Rectangle { color: "transparent" }
                    onTextChanged: launcherGrid.currentIndex = 0

                    // arrows drive the grid (layout-aware — no hand-counted
                    // column math); Enter launches; Esc closes
                    Keys.onUpPressed: launcherGrid.moveCurrentIndexUp()
                    Keys.onDownPressed: launcherGrid.moveCurrentIndexDown()
                    Keys.onLeftPressed: launcherGrid.moveCurrentIndexLeft()
                    Keys.onRightPressed: launcherGrid.moveCurrentIndexRight()
                    Keys.onReturnPressed: launcherGrid.launchCurrent()
                    Keys.onEnterPressed: launcherGrid.launchCurrent()
                    Keys.onEscapePressed: root.closeLauncher()
                }
            }

            GridView {
                id: launcherGrid
                width: parent.width
                height: parent.height - launcherInputBox.height - 10
                clip: true
                cellWidth: 104
                cellHeight: 96
                currentIndex: 0

                function launchCurrent() {
                    const entry = launcherResults[launcherGrid.currentIndex];
                    if (entry)
                        entry.execute();
                    root.closeLauncher();
                }

                readonly property var launcherResults: {
                    const q = launcherInput.text.trim();
                    const all = q.length > 0
                        ? AppSearch.fuzzyQuery(q)
                        : Array.from(DesktopEntries.applications.values)
                            .sort((a, b) => (a.name ?? "").localeCompare(b.name ?? ""));
                    return all; // the grid scrolls — show everything
                }
                model: launcherResults

                delegate: Item {
                    id: appCell
                    required property var modelData
                    required property int index
                    readonly property bool selected: launcherGrid.currentIndex === appCell.index
                    width: launcherGrid.cellWidth
                    height: launcherGrid.cellHeight

                    Rectangle {
                        anchors.centerIn: parent
                        width: 100
                        height: 92
                        radius: 14
                        color: appCell.selected ? Qt.rgba(1, 1, 1, 0.12) : "transparent"
                        border.width: appCell.selected ? 1 : 0
                        border.color: "#33FFFFFF"
                        Behavior on scale { NumberAnimation { duration: 130; easing.type: Easing.OutQuad } }
                        scale: appCell.selected ? 1.06 : 1.0
                    }

                    Column {
                        anchors.centerIn: parent
                        spacing: 6
                        IconImage {
                            anchors.horizontalCenter: parent.horizontalCenter
                            source: Quickshell.iconPath(appCell.modelData.icon ?? AppSearch.guessIcon(appCell.modelData.name ?? ""), "application-x-executable")
                            implicitSize: appCell.selected ? 52 : 44
                            Behavior on implicitSize { NumberAnimation { duration: 130; easing.type: Easing.OutQuad } }
                        }
                        StyledText {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 104
                            visible: appCell.selected
                            text: appCell.modelData.name ?? ""
                            elide: Text.ElideRight
                            horizontalAlignment: Text.AlignHCenter
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: IslandStyle.textColor
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: launcherGrid.currentIndex = appCell.index
                        onClicked: {
                            appCell.modelData.execute();
                            root.closeLauncher();
                        }
                    }
                }
            }
        }
    }

    IpcHandler {
        target: "bottomBar"

        function toggleLauncher(): void {
            root.toggleLauncher();
        }
        function openLauncher(): void {
            root.openLauncher();
        }
        function closeLauncher(): void {
            root.closeLauncher();
        }
    }
}
