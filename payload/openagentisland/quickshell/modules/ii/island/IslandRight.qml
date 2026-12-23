pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.bar
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.UPower

// Right floating island — top-right. Pills (left→right):
//   1) control — performance profile · wifi · weather · settings gear.
//      WiFi and weather were merged into this group per the rice. Hovering
//      the wifi icon opens a popdown (NOT a shape change): live ↓/↑ rates,
//      network name, strength, and a password reveal; clicking the wifi icon
//      opens the right sidebar, whose wifi section is the network manager.
//   2) power   — circular session/power button.
// The stats rings moved next to the notch (IslandStats); the clock/date
// merged into the notch itself.
Scope {
    id: root

    // Shared pill background.
    component Pill: Rectangle {
        radius: IslandStyle.radius
        color: IslandStyle.pillColor
        border.width: IslandStyle.borderWidth
        border.color: IslandStyle.pillBorder
    }

    // ---- live network rates (feed the wifi popdown) --------------------------
    // Totals from /proc/net/dev (excluding lo) once per second, differenced.
    property real rxRate: 0
    property real txRate: 0
    property real lastRx: -1
    property real lastTx: -1

    function fmt(b: real): string {
        if (b < 1024)
            return `${Math.round(b)} B/s`;
        if (b < 1048576)
            return `${(b / 1024).toFixed(1)} KB/s`;
        return `${(b / 1048576).toFixed(1)} MB/s`;
    }

    Process {
        id: netProc
        command: ["bash", "-c", "awk 'NR>2 && $1!=\"lo:\"{rx+=$2; tx+=$10} END{print rx, tx}' /proc/net/dev"]
        stdout: SplitParser {
            onRead: data => {
                const p = data.trim().split(/\s+/);
                if (p.length < 2)
                    return;
                const rx = parseFloat(p[0]);
                const tx = parseFloat(p[1]);
                if (root.lastRx >= 0) {
                    root.rxRate = Math.max(0, rx - root.lastRx);
                    root.txRate = Math.max(0, tx - root.lastTx);
                }
                root.lastRx = rx;
                root.lastTx = tx;
            }
        }
    }
    Timer { interval: 1000; running: true; repeat: true; triggeredOnStart: true; onTriggered: netProc.running = true }

    // ---- wifi password reveal (only works for the active connection) --------
    property bool showWifiPassword: false
    property string wifiPassword: ""
    onShowWifiPasswordChanged: {
        if (showWifiPassword && wifiPassword === "")
            passwdProc.running = true;
    }
    Process {
        id: passwdProc
        // nmcli prints the active connection's PSK; strip quotes/whitespace.
        command: ["bash", "-c", "nmcli device wifi show-password 2>/dev/null | sed -n 's/^[pP][aA][sS][sS][wW][oO][rR][dD][sS]*:[ \\t]*//p' | head -1 | tr -d \"'\""]
        stdout: StdioCollector {
            onStreamFinished: root.wifiPassword = text.trim()
        }
    }

    Variants {
        model: {
            const screens = Quickshell.screens;
            const list = Config.options.bar.screenList;
            if (!list || list.length === 0)
                return screens;
            return screens.filter(screen => list.includes(screen.name));
        }

        PanelWindow {
            id: islandWindow
            required property var modelData
            screen: modelData

            WlrLayershell.namespace: "quickshell:islandRight"
            WlrLayershell.layer: WlrLayer.Top
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0

            anchors {
                top: true
                right: true
            }
            margins {
                top: IslandStyle.margin
                right: IslandStyle.margin
            }

            implicitWidth: pillRow.implicitWidth
            implicitHeight: IslandStyle.pillHeight

            // Frosted glass over the pill row (see IslandStyle / IslandNotch).
            BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? rightBlurRegion : null
            Region { id: rightBlurRegion; item: pillRow }

            Row {
                id: pillRow
                anchors.fill: parent
                spacing: 6

                // ---- control pill: power profile · wifi · weather · gear ----
                Pill {
                    id: controlPill
                    height: parent.height
                    width: controlRow.implicitWidth + IslandStyle.hPadding * 2

                    RowLayout {
                        id: controlRow
                        anchors.fill: parent
                        anchors.leftMargin: IslandStyle.hPadding
                        anchors.rightMargin: IslandStyle.hPadding
                        spacing: 11

                        // Performance profile toggle
                        MaterialSymbol {
                            Layout.alignment: Qt.AlignVCenter
                            iconSize: 20
                            fill: 1
                            color: perfHover.hovered ? IslandStyle.accent : IslandStyle.textColor
                            Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutQuad } }
                            text: !PowerProfiles.hasPerformanceProfile ? "airwave"
                                : PowerProfiles.profile === PowerProfile.Performance ? "local_fire_department"
                                : PowerProfiles.profile === PowerProfile.PowerSaver ? "energy_savings_leaf"
                                : "airwave"
                            HoverHandler { id: perfHover }
                            TapHandler {
                                onTapped: {
                                    if (PowerProfiles.hasPerformanceProfile) {
                                        switch (PowerProfiles.profile) {
                                        case PowerProfile.PowerSaver: PowerProfiles.profile = PowerProfile.Balanced; break;
                                        case PowerProfile.Balanced: PowerProfiles.profile = PowerProfile.Performance; break;
                                        case PowerProfile.Performance: PowerProfiles.profile = PowerProfile.PowerSaver; break;
                                        }
                                    } else {
                                        PowerProfiles.profile = PowerProfiles.profile === PowerProfile.Balanced ? PowerProfile.PowerSaver : PowerProfile.Balanced;
                                    }
                                }
                            }
                        }

                        // WiFi — hover: popdown with rates/network/strength/password;
                        // click: right sidebar (its wifi section is the network manager)
                        Item {
                            id: wifiIcon
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: 22
                            implicitHeight: 22

                            MaterialSymbol {
                                anchors.centerIn: parent
                                text: Network.materialSymbol
                                iconSize: 20
                                fill: 1
                                color: wifiHover.hovered ? IslandStyle.accent : IslandStyle.textColor
                                Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutQuad } }
                            }
                            HoverHandler { id: wifiHover }
                            TapHandler {
                                onTapped: GlobalStates.sidebarRightOpen = !GlobalStates.sidebarRightOpen
                            }

                            IslandPopup {
                                anchorItem: wifiIcon
                                shouldShow: wifiHover.hovered || popupHovered
                                // fixed-size popdown: rates and the revealed
                                // password change width, so slot them into a
                                // constant-width card instead of resizing it
                                contentComponent: Component {
                                    Column {
                                        id: wifiContent
                                        width: 236
                                        spacing: 7

                                        RowLayout {
                                            width: parent.width
                                            StyledText {
                                                Layout.preferredWidth: 108
                                                horizontalAlignment: Text.AlignRight
                                                text: `↓ ${root.fmt(root.rxRate)}`
                                                font.pixelSize: Appearance.font.pixelSize.small
                                                color: IslandStyle.textColor
                                            }
                                            StyledText {
                                                Layout.preferredWidth: 108
                                                horizontalAlignment: Text.AlignLeft
                                                text: `↑ ${root.fmt(root.txRate)}`
                                                font.pixelSize: Appearance.font.pixelSize.small
                                                color: IslandStyle.textColor
                                            }
                                        }

                                        RowLayout {
                                            width: parent.width
                                            spacing: 6
                                            MaterialSymbol {
                                                text: Network.active ? "wifi" : "wifi_off"
                                                iconSize: 16
                                                fill: 1
                                                color: IslandStyle.subtextColor
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: Network.active?.ssid ?? Network.networkName ?? "not connected"
                                                elide: Text.ElideRight
                                                font.pixelSize: Appearance.font.pixelSize.small
                                                color: IslandStyle.textColor
                                            }
                                            StyledText {
                                                Layout.preferredWidth: 40
                                                horizontalAlignment: Text.AlignRight
                                                text: Network.active ? `${Network.active.strength}%` : ""
                                                font.pixelSize: Appearance.font.pixelSize.small
                                                color: IslandStyle.subtextColor
                                            }
                                        }

                                        // password reveal — only for the active connection
                                        RowLayout {
                                            width: parent.width
                                            spacing: 6
                                            visible: Network.active
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: {
                                                    if (!root.showWifiPassword)
                                                        return "••••••••";
                                                    return root.wifiPassword !== "" ? root.wifiPassword : "unavailable";
                                                }
                                                elide: Text.ElideMiddle
                                                font.pixelSize: Appearance.font.pixelSize.small
                                                color: IslandStyle.subtextColor
                                            }
                                            Item {
                                                implicitWidth: 16
                                                implicitHeight: 16
                                                MaterialSymbol {
                                                    anchors.centerIn: parent
                                                    text: root.showWifiPassword ? "visibility_off" : "visibility"
                                                    iconSize: 15
                                                    color: IslandStyle.subtextColor
                                                }
                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.showWifiPassword = !root.showWifiPassword
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Weather — icon + temperature, hover: condition details
                        Item {
                            id: weatherIcon
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: weatherRow.implicitWidth
                            implicitHeight: 22

                            Row {
                                id: weatherRow
                                anchors.centerIn: parent
                                spacing: 4
                                MaterialSymbol {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: Icons.getWeatherIcon(Weather.data.wCode) ?? "cloud"
                                    iconSize: 20
                                    fill: 1
                                    color: weatherHover.hovered ? IslandStyle.accent : IslandStyle.textColor
                                    Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutQuad } }
                                }
                                StyledText {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: (Weather.data.temp && Weather.data.temp !== "") ? Weather.data.temp : "--°"
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: IslandStyle.textColor
                                }
                            }
                            HoverHandler { id: weatherHover }

                            IslandPopup {
                                anchorItem: weatherIcon
                                shouldShow: weatherHover.hovered
                                contentComponent: Component {
                                    Column {
                                        spacing: 5
                                        StyledPopupHeaderRow { icon: Icons.getWeatherIcon(Weather.data.wCode) ?? "cloud"; label: Weather.data.city ?? "" }
                                        StyledPopupValueRow { icon: "device_thermostat"; label: "Feels like:"; value: Weather.data.tempFeelsLike ?? "--" }
                                        StyledPopupValueRow { icon: "humidity_mid"; label: "Humidity:"; value: Weather.data.humidity ?? "--" }
                                        StyledPopupValueRow { icon: "air"; label: "Wind:"; value: `${Weather.data.windDir ?? ""} ${Weather.data.wind ?? "--"}` }
                                        StyledPopupValueRow { icon: "wb_twilight"; label: "Sun:"; value: `${Weather.data.sunrise ?? "--"} → ${Weather.data.sunset ?? "--"}` }
                                    }
                                }
                            }
                        }

                        // Settings gear → right sidebar
                        MaterialSymbol {
                            Layout.alignment: Qt.AlignVCenter
                            text: "settings"
                            iconSize: 21
                            fill: 1
                            color: gearHover.hovered ? IslandStyle.accent : IslandStyle.textColor
                            Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutQuad } }
                            HoverHandler { id: gearHover }
                            TapHandler {
                                onTapped: GlobalStates.sidebarRightOpen = !GlobalStates.sidebarRightOpen
                            }
                        }
                    }
                }

                // ---- power pill (circular) ----
                Pill {
                    id: powerPill
                    height: parent.height
                    width: parent.height

                    MaterialSymbol {
                        anchors.centerIn: parent
                        text: "power_settings_new"
                        iconSize: 20
                        fill: 1
                        color: powerHover.hovered ? "#FF6B6B" : IslandStyle.textColor
                        Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutQuad } }
                    }
                    HoverHandler { id: powerHover }
                    TapHandler {
                        onTapped: Island.toggle("power", islandWindow.screen.name)
                    }
                }
            }
        }
    }
}
