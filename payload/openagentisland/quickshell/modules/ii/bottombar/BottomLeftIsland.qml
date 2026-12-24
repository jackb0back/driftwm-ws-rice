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
import Quickshell.Services.UPower

// Bottom-left island — system stats, notch-styled: flush with the screen's
// left + bottom edges (square corners there), rounded on the exposed sides.
//
// Collapsed: icon rings (no percentages) — CPU, RAM, swap, GPU, temperature
// (the temperature ring colours itself by how hot it runs), battery.
// Clicking morphs the island upward (taller) to reveal performance charts +
// detail rows; it collapses again when the mouse leaves.
PanelWindow {
    id: root

    screen: modelData

    WlrLayershell.namespace: "quickshell:bottomLeftIsland"
    WlrLayershell.layer: WlrLayer.Top
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0

    // Full-screen so the morph never moves the window (the islands' no-jitter
    // rule); the mask keeps input on the body only.
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    readonly property int collapsedHeight: 44
    property bool expanded: false

    // ---- ring data ---------------------------------------------------------
    // CPU / RAM / swap come from the ResourceUsage service; temperature uses
    // the bundled portable probe script (lm_sensors or /sys fallback). The GPU
    // ring only appears when the GpuUsage service found something readable
    // (nvidia-smi or amdgpu sysfs) — Intel iGPUs expose neither, so they stay
    // hidden instead of showing a dead ring.
    property real tempC: 0
    readonly property color tempColor: tempC >= 75 ? "#FF6B6B"
        : tempC >= 60 ? "#FFC66B"
        : "#FFFFFF"

    Process {
        id: tempProc
        command: ["bash", Quickshell.shellPath("scripts/rice-temp.sh")]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const v = parseFloat(JSON.parse(text).text);
                    if (!isNaN(v))
                        root.tempC = v;
                } catch (e) {}
            }
        }
    }
    Timer { interval: 5000; running: true; repeat: true; triggeredOnStart: true; onTriggered: tempProc.running = true }

    // ---- chart history -----------------------------------------------------
    property list<real> cpuHistory: []
    property list<real> memHistory: []
    property list<real> gpuHistory: []
    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.cpuHistory.push(ResourceUsage.cpuUsage);
            root.memHistory.push(ResourceUsage.memoryUsedPercentage);
            if (root.cpuHistory.length > 60)
                root.cpuHistory.shift();
            if (root.memHistory.length > 60)
                root.memHistory.shift();
            if (GpuUsage.available) {
                root.gpuHistory.push(GpuUsage.utilization);
                if (root.gpuHistory.length > 60)
                    root.gpuHistory.shift();
            }
        }
    }

    mask: Region { item: body }

    // Frosted glass over the island body.
    BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? leftBlurRegion : null
    Region { id: leftBlurRegion; item: body }

    Rectangle {
        id: body
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        // flush with the screen edge: no margin, square corners on that side
        width: root.expanded
            ? Math.max(chartsRow.implicitWidth + 20, 420)
            : Math.max(ringsRow.implicitWidth + 20, 180)
        // grow from the content, not a fixed number — the old fixed 236 left
        // a dead band above the expanded layout
        height: root.expanded ? contentCol.implicitHeight + 24 : root.collapsedHeight
        color: root.expanded ? IslandStyle.notchColorOpen : IslandStyle.notchColor
        topLeftRadius: 0
        bottomLeftRadius: 0
        topRightRadius: 22
        bottomRightRadius: 0 // flush with the bottom edge — only the free corner rounds
        Behavior on height {
            NumberAnimation { duration: 460; easing.bezierCurve: [0.34, 1.22, 0.64, 1, 1, 1] }
        }
        Behavior on color { ColorAnimation { duration: 160; easing.type: Easing.OutQuad } }

        // collapse when the pointer leaves (only meaningful while expanded)
        HoverHandler {
            id: bodyHover
            onHoveredChanged: if (!bodyHover.hovered && root.expanded)
                root.expanded = false
        }

        // Safety net: the leave transition can be missed (pointer already far
        // away when the expansion happened), and an expanded island costs a
        // full frost recomposite continuously — fold it back if the pointer
        // is elsewhere.
        Timer {
            interval: 2000
            running: root.expanded
            repeat: true
            onTriggered: if (!bodyHover.hovered && root.expanded)
                root.expanded = false
        }

        TapHandler {
            onTapped: root.expanded = !root.expanded
        }

        Column {
            id: contentCol

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 10
            spacing: 8

            // ---- expanded: charts + details ----
            // Never toggles `visible` — an instant unmap made the collapse
            // feel like the content just vanished. It stays mapped and fades;
            // the shrinking body (clip: true) clips it away.
            RowLayout {
                id: chartsRow
                opacity: root.expanded ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 260; easing.type: Easing.OutQuad } }
                enabled: root.expanded
                spacing: 14

                Column {
                    Layout.preferredWidth: 330
                    spacing: 4
                    StyledText {
                        text: "CPU"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: IslandStyle.subtextColor
                    }
                    Graph {
                        width: 330
                        height: 64
                        values: root.cpuHistory
                        color: IslandStyle.accent
                        fillOpacity: 0.35
                    }
                    StyledText {
                        text: "Memory"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: IslandStyle.subtextColor
                    }
                    Graph {
                        width: 330
                        height: 64
                        values: root.memHistory
                        color: "#9CE29C"
                        fillOpacity: 0.35
                    }
                    // GPU chart only when a readable GPU exists — same rule as
                    // the collapsed ring, so the expanded view never shows a
                    // flat line pretending to be data.
                    StyledText {
                        visible: GpuUsage.available
                        text: "GPU"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: IslandStyle.subtextColor
                    }
                    Graph {
                        visible: GpuUsage.available
                        width: 330
                        height: 64
                        values: root.gpuHistory
                        color: "#7986CB"
                        fillOpacity: 0.35
                    }
                }

                Column {
                    // natural width — the fixed 130 made "Charging · 2h 15m"
                    // style rows overflow their box
                    spacing: 6
                    StyledPopupValueRow {
                        icon: "device_thermostat"
                        label: "Temp"
                        value: root.tempC > 0 ? `${Math.round(root.tempC)}°C` : "—"
                    }
                    StyledPopupValueRow {
                        visible: Battery.available
                        icon: Battery.isCharging ? "bolt" : "battery_full"
                        label: Battery.isCharging ? "Charging" : "Battery"
                        value: {
                            if (!Battery.available)
                                return "—";
                            const t = Battery.isCharging ? Battery.timeToFull : Battery.timeToEmpty;
                            const h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60);
                            return `${Math.round(Battery.percentage * 100)}%` + (t > 0 ? ` · ${h > 0 ? h + "h " : ""}${m}m` : "");
                        }
                    }
                    StyledPopupValueRow {
                        icon: "clock_loader_60"
                        label: "Swap"
                        value: ResourceUsage.swapTotal > 0
                            ? `${(ResourceUsage.swapUsed / 1048576).toFixed(1)}/${(ResourceUsage.swapTotal / 1048576).toFixed(1)} GB`
                            : "—"
                    }
                    StyledPopupValueRow {
                        visible: GpuUsage.available
                        icon: "developer_board"
                        label: "GPU"
                        value: `${GpuUsage.vramUsedGb.toFixed(1)}/${GpuUsage.vramTotalGb.toFixed(1)} GB`
                            + (GpuUsage.temperatureC > 0 ? ` · ${Math.round(GpuUsage.temperatureC)}°C` : "")
                    }
                }
            }

            // ---- collapsed ring row (always visible, pinned to the bottom) ----
            RowLayout {
                id: ringsRow
                spacing: 12

                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    icon: "speed"
                    value: ResourceUsage.cpuUsage
                    ringColor: ResourceUsage.cpuUsage > 0.9 ? "#FF6B6B" : IslandStyle.textColor
                }
                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    icon: "memory"
                    value: ResourceUsage.memoryUsedPercentage
                    ringColor: ResourceUsage.memoryUsedPercentage > 0.9 ? "#FF6B6B" : IslandStyle.textColor
                }
                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    visible: ResourceUsage.swapUsedPercentage > 0
                    icon: "swap_horiz"
                    value: ResourceUsage.swapUsedPercentage
                }
                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    visible: GpuUsage.available
                    icon: "developer_board"
                    value: GpuUsage.utilization
                    ringColor: GpuUsage.utilization > 0.95 ? "#FF6B6B" : IslandStyle.textColor
                }
                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    icon: "device_thermostat"
                    value: Math.max(0, Math.min(1, (root.tempC - 30) / 60))
                    ringColor: root.tempColor
                }
                StatRing {
                    Layout.alignment: Qt.AlignVCenter
                    visible: Battery.available
                    icon: Battery.isCharging ? "bolt" : "battery_full"
                    value: Battery.percentage
                    ringColor: (Battery.isLow && !Battery.isCharging) ? "#FF6B6B"
                        : Battery.isCharging ? IslandStyle.accent : IslandStyle.textColor
                }
            }

        }
    }
}
