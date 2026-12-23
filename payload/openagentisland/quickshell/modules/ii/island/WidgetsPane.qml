pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import Quickshell.Services.Notifications

// Widgets tab content: media player · notifications · Obsidian todo widget ·
// quick toggles + audio sliders + battery on the right. The power-profile
// slider, night mode chip and calendar are gone (calendar has its own tab).
Item {
    id: pane

    // ---------- reusable bits ----------
    component ToggleChip: Rectangle {
        id: chip
        property string icon
        property string label
        property string sublabel
        property bool active: false
        signal toggled
        Layout.fillWidth: true
        implicitHeight: 40
        radius: 10
        color: active ? Qt.rgba(0.54, 0.70, 0.97, 0.18) : Qt.rgba(1, 1, 1, 0.05)
        border.width: 1
        border.color: active ? Qt.rgba(0.54, 0.70, 0.97, 0.5) : "transparent"
        Behavior on color { ColorAnimation { duration: 120 } }
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 8
            MaterialSymbol {
                text: chip.icon
                iconSize: 18
                fill: chip.active ? 1 : 0
                color: chip.active ? IslandStyle.accent : IslandStyle.textColor
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: -2
                StyledText {
                    Layout.fillWidth: true
                    text: chip.label
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    font.weight: Font.DemiBold
                    color: IslandStyle.textColor
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: chip.sublabel !== ""
                    text: chip.sublabel
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: IslandStyle.subtextColor
                    elide: Text.ElideRight
                }
            }
        }
        MouseArea { anchors.fill: parent; onClicked: chip.toggled() }
    }

    component HSlider: Rectangle {
        id: sl
        property string icon
        property real value: 0
        signal moved(real v)
        Layout.fillWidth: true
        implicitHeight: 30
        radius: 8
        color: Qt.rgba(1, 1, 1, 0.05)
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 12
            spacing: 8
            MaterialSymbol { text: sl.icon; iconSize: 15; color: IslandStyle.textColor }
            Item {
                Layout.fillWidth: true
                implicitHeight: 30
                Rectangle {
                    id: track
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: 5
                    radius: 2.5
                    color: Qt.rgba(1, 1, 1, 0.15)
                    Rectangle {
                        height: parent.height
                        radius: 2.5
                        width: parent.width * Math.max(0, Math.min(1, sl.value))
                        color: IslandStyle.accent
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    onPressed: m => sl.moved(Math.max(0, Math.min(1, m.x / width)))
                    onPositionChanged: m => { if (pressed) sl.moved(Math.max(0, Math.min(1, m.x / width))); }
                }
            }
        }
    }

    // battery: ring + remaining %, time-to-empty/full, health
    component BatteryCard: Rectangle {
        id: batt
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: 12
        color: Qt.rgba(1, 1, 1, 0.05)

        readonly property bool present: Battery.available
        readonly property real pct: Battery.percentage
        readonly property int pctPct: Math.round(pct * 100)
        readonly property color levelColor: !present ? "#9AA0A6"
            : Battery.isCharging ? "#81C784"
            : pctPct <= 15 ? "#E57373"
            : pctPct <= 40 ? "#F6BF26" : "#81C784"

        function fmtRemaining(seconds) {
            if (seconds <= 0 || seconds === Number.POSITIVE_INFINITY)
                return "";
            const h = Math.floor(seconds / 3600);
            const m = Math.round((seconds % 3600) / 60);
            return h > 0 ? `${h}h ${String(m).padStart(2, "0")}m` : `${m}m`;
        }

        RowLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 10

            Item {
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: 72
                implicitHeight: 72
                CircularProgress {
                    anchors.centerIn: parent
                    implicitSize: 72
                    lineWidth: 5
                    value: batt.present ? batt.pct : 0
                    colPrimary: batt.levelColor
                    colSecondary: Qt.rgba(1, 1, 1, 0.12)
                }
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: !batt.present ? "power"
                        : Battery.isCharging ? "bolt" : "battery_full"
                    iconSize: 26
                    color: batt.levelColor
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                StyledText {
                    text: batt.present ? `${batt.pctPct}%` : "AC"
                    font.pixelSize: Appearance.font.pixelSize.title
                    font.weight: Font.DemiBold
                    color: IslandStyle.textColor
                }
                StyledText {
                    Layout.fillWidth: true
                    text: !batt.present ? "No battery"
                        : Battery.isFull ? "Fully charged"
                        : Battery.isCharging ? `Charging${Battery.timeToFull > 0 ? " · " + batt.fmtRemaining(Battery.timeToFull) : ""}`
                        : Battery.timeToEmpty > 0 ? `${batt.fmtRemaining(Battery.timeToEmpty)} left`
                        : "On battery"
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: IslandStyle.subtextColor
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: Battery.health > 0
                    text: `Health ${Math.round(Battery.health)}% · used ${100 - batt.pctPct}%`
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: IslandStyle.subtextColor
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: Battery.energyRate > 0
                    text: `${Battery.energyRate.toFixed(1)} W ${Battery.isCharging ? "in" : "draw"}`
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: IslandStyle.subtextColor
                }
            }
        }
    }

    // ---------- layout ----------
    RowLayout {
        anchors.fill: parent
        spacing: 10


        // === Center: notifications and todo side by side ===
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8

            // --- notifications (restyled: urgency bar, body text, per-row close) ---
            Rectangle {
                id: notifCard
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.05)

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 6

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        MaterialSymbol { text: "notifications"; iconSize: 16; color: IslandStyle.subtextColor }
                        StyledText {
                            text: "Notifications"
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.weight: Font.DemiBold
                            color: IslandStyle.textColor
                        }
                        Rectangle {
                            visible: Notifications.list.length > 0
                            implicitWidth: countText.implicitWidth + 12
                            implicitHeight: 18
                            radius: 9
                            color: Qt.rgba(0.54, 0.70, 0.97, 0.18)
                            StyledText {
                                id: countText
                                anchors.centerIn: parent
                                text: Notifications.list.length
                                font.pixelSize: Appearance.font.pixelSize.smallest
                                font.weight: Font.DemiBold
                                color: IslandStyle.accent
                            }
                        }
                        Item { Layout.fillWidth: true }
                        MaterialSymbol {
                            text: "clear_all"
                            iconSize: 18
                            color: clearArea.hovered ? IslandStyle.textColor : IslandStyle.subtextColor
                            visible: Notifications.list.length > 0
                            HoverHandler { id: clearArea }
                            TapHandler { onTapped: Notifications.discardAllNotifications() }
                        }
                    }

                    // empty state
                    Item {
                        visible: Notifications.list.length === 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 4
                            MaterialSymbol { Layout.alignment: Qt.AlignHCenter; text: "notifications_off"; iconSize: 30; color: IslandStyle.subtextColor }
                            StyledText { Layout.alignment: Qt.AlignHCenter; text: "All caught up"; font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.subtextColor }
                        }
                    }

                    // list
                    ListView {
                        visible: Notifications.list.length > 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 5
                        boundsBehavior: Flickable.StopAtBounds
                        model: Notifications.list
                        delegate: Rectangle {
                            id: nrow
                            required property var modelData
                            width: ListView.view.width
                            height: Math.max(40, ncol.implicitHeight + 12)
                            radius: 9
                            color: nHover.hovered ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(1, 1, 1, 0.04)

                            readonly property color urgencyColor: modelData.urgency === "critical" ? "#E57373"
                                : modelData.urgency === "low" ? "#9AA0A6" : IslandStyle.accent

                            HoverHandler { id: nHover }

                            Rectangle { // urgency bar
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.margins: 6
                                implicitWidth: 3
                                radius: 1.5
                                color: nrow.urgencyColor
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 14
                                anchors.rightMargin: 8
                                spacing: 8

                                NotificationAppIcon {
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitSize: 26
                                    appIcon: nrow.modelData.appIcon
                                    appName: nrow.modelData.appName
                                    image: nrow.modelData.image
                                    summary: nrow.modelData.summary
                                    urgency: nrow.modelData.urgency === "critical" ? NotificationUrgency.Critical
                                        : nrow.modelData.urgency === "low" ? NotificationUrgency.Low
                                        : NotificationUrgency.Normal
                                }

                                ColumnLayout {
                                    id: ncol
                                    Layout.fillWidth: true
                                    spacing: 1
                                    RowLayout {
                                        Layout.fillWidth: true
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: nrow.modelData.appName
                                            font.pixelSize: Appearance.font.pixelSize.smallest
                                            color: IslandStyle.subtextColor
                                            elide: Text.ElideRight
                                        }
                                        StyledText {
                                            visible: nrow.modelData.time > 0
                                            text: {
                                                const t = nrow.modelData.time;
                                                const d = new Date(t > 1e12 ? t : t * 1000);
                                                let h = d.getHours();
                                                const ap = h >= 12 ? "PM" : "AM";
                                                h = h % 12; if (h === 0) h = 12;
                                                return `${h}:${String(d.getMinutes()).padStart(2, "0")} ${ap}`;
                                            }
                                            font.pixelSize: Appearance.font.pixelSize.smallest
                                            color: IslandStyle.subtextColor
                                        }
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        visible: nrow.modelData.summary.length > 0
                                        text: nrow.modelData.summary
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        font.weight: Font.DemiBold
                                        color: IslandStyle.textColor
                                        wrapMode: Text.WordWrap
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        visible: nrow.modelData.body.length > 0
                                        text: nrow.modelData.body
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: IslandStyle.subtextColor
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                MaterialSymbol {
                                    Layout.alignment: Qt.AlignVCenter
                                    visible: nHover.hovered
                                    text: "close"
                                    iconSize: 16
                                    color: IslandStyle.subtextColor
                                    TapHandler { onTapped: Notifications.discardNotification(nrow.modelData.notificationId) }
                                }
                            }
                        }
                    }
                }
            }

            // --- Obsidian todo widget ---
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.05)

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        MaterialSymbol { text: "task_alt"; iconSize: 16; color: IslandStyle.subtextColor }
                        StyledText {
                            text: "Todo"
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.weight: Font.DemiBold
                            color: IslandStyle.textColor
                        }
                        Item { Layout.fillWidth: true }
                        StyledText {
                            text: "workspace-todo.md"
                            font.pixelSize: Appearance.font.pixelSize.smallest
                            color: IslandStyle.subtextColor
                        }
                    }

                    TodoWidget {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                    }
                }
            }
        }

        // === Right column: toggles · sliders · battery ===
        ColumnLayout {
            Layout.preferredWidth: 232
            Layout.maximumWidth: 232
            Layout.fillHeight: true
            spacing: 8

            ToggleChip {
                icon: Network.materialSymbol
                label: "Wi-Fi"
                sublabel: Network.wifiEnabled ? (Network.networkName || "On") : "Off"
                active: Network.wifiEnabled
                onToggled: Network.toggleWifi()
            }
            ToggleChip {
                icon: "bluetooth"
                label: "Bluetooth"
                sublabel: BluetoothStatus.enabled ? (BluetoothStatus.connected ? "Connected" : "On") : "Off"
                active: BluetoothStatus.enabled
                onToggled: { if (Bluetooth.defaultAdapter) Bluetooth.defaultAdapter.enabled = !Bluetooth.defaultAdapter.enabled; }
            }
            ToggleChip {
                icon: "coffee"
                label: "Caffeine"
                sublabel: Idle.inhibit ? "Enabled" : "Disabled"
                active: Idle.inhibit
                onToggled: Idle.toggleInhibit()
            }

            HSlider {
                icon: (Audio.sink?.audio?.muted ?? false) ? "volume_off" : "volume_up"
                value: Audio.sink?.audio?.volume ?? 0
                onMoved: v => { if (Audio.sink?.audio) Audio.sink.audio.volume = v; }
            }
            HSlider {
                icon: (Audio.source?.audio?.muted ?? false) ? "mic_off" : "mic"
                value: Audio.source?.audio?.volume ?? 0
                onMoved: v => { if (Audio.source?.audio) Audio.source.audio.volume = v; }
            }

            BatteryCard {}
        }
    }
}
