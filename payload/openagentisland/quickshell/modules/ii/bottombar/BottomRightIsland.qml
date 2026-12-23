pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.bar
import qs.modules.ii.island
import qs.modules.driftwm
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.SystemTray

// Bottom-right island — system tray, notch-styled: flush with the screen's
// right + bottom edges, rounded on the exposed (left) side, frosted glass.
//
// Left→right: the current-workspace dot (coloured like the workspace dot in
// the left sidebar; neutral grey when the camera is in no workspace), a thin
// separator, then the tray icons (background apps).
PanelWindow {
    id: root

    screen: modelData

    WlrLayershell.namespace: "quickshell:bottomRightIsland"
    WlrLayershell.layer: WlrLayer.Top
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    readonly property int collapsedHeight: 44

    // ---- workspace dot data ------------------------------------------------
    // The driftwm-ws side owns workspaces; borrow its CLI for the list and
    // colour the dot for the workspace containing this output's camera.
    property var workspaces: []
    readonly property color workspaceColor: {
        const cam = DriftwmState.outputForScreen(root.screen)?.camera ?? DriftwmState.camera;
        if (!cam || cam.length < 2)
            return "#80808080";
        for (const ws of root.workspaces) {
            if (cam[0] >= ws.cx - ws.w / 2 && cam[0] <= ws.cx + ws.w / 2
                && cam[1] >= ws.cy - ws.h / 2 && cam[1] <= ws.cy + ws.h / 2)
                return ws.color ?? "#80808080";
        }
        return "#80808080"; // neutral grey when in no workspace
    }

    Process {
        id: wsListProc
        command: ["driftwm-ws", "workspace", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const parsed = JSON.parse(text);
                    if (Array.isArray(parsed))
                        root.workspaces = parsed;
                } catch (e) {
                    console.warn("bottomRight: bad workspace list:", e);
                }
            }
        }
    }
    Timer { interval: 4000; running: true; repeat: true; triggeredOnStart: true; onTriggered: wsListProc.running = true }

    mask: Region { item: body }

    BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? rightBlurRegion : null
    Region { id: rightBlurRegion; item: body }

    Rectangle {
        id: body
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        // flush with the screen edge: no margin, square corners on that side
        width: trayRow.implicitWidth + 20
        height: root.collapsedHeight
        color: IslandStyle.notchColor
        topRightRadius: 0
        bottomRightRadius: 0
        topLeftRadius: 22
        bottomLeftRadius: 0 // flush with the bottom edge — only the free corner rounds

        RowLayout {
            id: trayRow
            anchors.centerIn: parent
            spacing: 8

            // current-workspace dot
            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                width: 12
                height: 12
                radius: 6
                color: root.workspaceColor
                border.width: 1
                border.color: "#33FFFFFF"
            }

            // thin separator between the dot and the tray icons
            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: 1
                implicitHeight: 20
                color: "#33FFFFFF"
            }

            Repeater {
                model: ScriptModel {
                    // items is an ObjectModel — take its .values list
                    values: SystemTray.items.values
                }

                delegate: SysTrayItem {
                    required property SystemTrayItem modelData
                    item: modelData
                    // a touch larger than the component's 20px default
                    implicitWidth: 23
                    implicitHeight: 23
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }
    }
}
