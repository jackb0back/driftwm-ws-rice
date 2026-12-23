pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.driftwm
import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import Quickshell.Services.Mpris

// Media notch — the mirrored twin of the centre notch, hanging from the
// top-left corner (flush with top + left edges, rounded bottom-right).
//
// Resting face: a cava waveform, shown only while media is playing.
// Clicking opens a phone-style player (YouTube Music / Spotify pattern):
// dominant square album art, centred title + artist, a thick seekable
// progress bar with time labels, and a prominent circular play button
// between skip controls. With several MPRIS players running, a chip row
// switches the tracked one.
Scope {
    id: root

    readonly property bool mediaActive: MprisController.activePlayer?.isPlaying ?? false
    property bool open: false
    readonly property bool shown: mediaActive

    // media stopped → fold the manager away too
    onMediaActiveChanged: if (!mediaActive)
        root.open = false

    // open player: landscape — art on the left, info column on the right
    readonly property int collapsedH: 44
    readonly property int openH: 320
    readonly property int collapsedW: 200
    readonly property int openW: 520
    readonly property int barCount: 16
    readonly property list<real> goeyCurve: [0.34, 1.22, 0.64, 1, 1, 1]

    // mm:ss from seconds
    function fmtTime(s: real): string {
        s = Math.max(0, Math.floor(s));
        const m = Math.floor(s / 60);
        const sec = s % 60;
        return `${m}:${sec < 10 ? "0" : ""}${sec}`;
    }

    // ---- cava waveform (same pipeline the centre notch uses) ---------------
    property list<real> visualizerPoints: []
    Process {
        id: cavaProc
        running: root.mediaActive
        onRunningChanged: if (!cavaProc.running)
            root.visualizerPoints = []
        command: ["cava", "-p", `${FileUtils.trimFileProtocol(Directories.scriptPath)}/cava/raw_output_config.txt`]
        stdout: SplitParser {
            onRead: data => {
                root.visualizerPoints = data.split(";").map(p => parseFloat(p.trim())).filter(p => !isNaN(p));
            }
        }
    }
    readonly property var barValues: {
        const pts = root.visualizerPoints;
        let out = [];
        for (let i = 0; i < root.barCount; i++) {
            const idx = pts.length > 0 ? Math.floor(i * pts.length / root.barCount) : 0;
            out.push(Math.max(0, Math.min(1, (pts[idx] ?? 0) / 1000)));
        }
        return out;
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
            id: notchWindow
            required property var modelData
            screen: modelData

            WlrLayershell.namespace: "quickshell:mediaNotch"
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

            readonly property bool ownsOpen: root.open
            Item { id: fullMaskItem; anchors.fill: parent }

            // click-anywhere-outside closes the manager (same as the notch):
            // while open, the input mask widens to the whole screen so the
            // catcher can see those clicks
            MouseArea {
                anchors.fill: parent
                enabled: notchWindow.ownsOpen
                visible: enabled
                acceptedButtons: Qt.AllButtons
                onPressed: root.open = false
            }

            mask: Region { item: notchWindow.ownsOpen ? fullMaskItem : body }

            BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? mediaBlurRegion : null
            Region { id: mediaBlurRegion; item: body }

            Rectangle {
                id: body
                anchors.top: parent.top
                anchors.left: parent.left
                width: root.open ? root.openW : root.collapsedW
                height: root.shown ? (root.open ? root.openH : root.collapsedH) : 0
                opacity: root.shown ? 1 : 0
                visible: opacity > 0 && height > 1
                color: root.open ? IslandStyle.notchColorOpen : IslandStyle.notchColor
                topLeftRadius: 0
                bottomLeftRadius: 0
                topRightRadius: 0
                bottomRightRadius: 18
                clip: true
                Behavior on width {
                    NumberAnimation { duration: 330; easing.bezierCurve: root.goeyCurve }
                }
                Behavior on height {
                    NumberAnimation { duration: 330; easing.bezierCurve: root.goeyCurve }
                }
                Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutQuad } }
                Behavior on color { ColorAnimation { duration: 160; easing.type: Easing.OutQuad } }

                // ---- the wave (always the top strip: resting face + header) ----
                Item {
                    id: wave
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: root.collapsedH

                    Row {
                        anchors.centerIn: parent
                        spacing: 3

                        Repeater {
                            model: root.barCount

                            delegate: Item {
                                id: barCell
                                required property int index
                                width: 8
                                height: root.collapsedH
                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 6
                                    radius: 3
                                    color: IslandStyle.accent
                                    height: Math.max(3, (root.barValues[barCell.index] ?? 0) * 30)
                                    Behavior on height { NumberAnimation { duration: 90; easing.type: Easing.OutQuad } }
                                }
                            }
                        }
                    }

                    TapHandler {
                        onTapped: root.open = !root.open
                    }
                    HoverHandler { id: waveHover }
                    Rectangle {
                        anchors.fill: parent
                        color: waveHover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }
                }

                // ---- the player (below the wave, while open): landscape —
                // art on the left, info column on the right ----
                RowLayout {
                    anchors.top: wave.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 20
                    anchors.rightMargin: 20
                    anchors.bottomMargin: 14
                    anchors.topMargin: 12
                    spacing: 18
                    visible: root.open
                    opacity: root.open ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutQuad } }

                    // dominant album art
                    Rectangle {
                        Layout.preferredWidth: 220
                        Layout.preferredHeight: 220
                        Layout.alignment: Qt.AlignVCenter
                        radius: 18
                        color: Qt.rgba(1, 1, 1, 0.06)
                        border.width: 1
                        border.color: "#22FFFFFF"

                        StyledImage {
                            anchors.fill: parent
                            anchors.margins: 2
                            source: MprisController.activeTrack?.artUrl ?? ""
                            fillMode: Image.PreserveAspectCrop
                            visible: (MprisController.activeTrack?.artUrl ?? "") !== ""
                            layer.enabled: true
                            layer.effect: OpacityMask {
                                maskSource: Rectangle {
                                    width: 216
                                    height: 216
                                    radius: 16
                                }
                            }
                        }
                        MaterialSymbol {
                            anchors.centerIn: parent
                            visible: (MprisController.activeTrack?.artUrl ?? "") === ""
                            text: "music_note"
                            iconSize: 56
                            color: IslandStyle.subtextColor
                        }
                    }

                    // info column: title, seek, transport, player chips
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 13

                        // title + artist
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            StyledText {
                                Layout.fillWidth: true
                                text: MprisController.activeTrack?.title ?? ""
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.normal
                                font.weight: Font.DemiBold
                                color: IslandStyle.textColor
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: MprisController.activeTrack?.artist ?? ""
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: IslandStyle.subtextColor
                            }
                        }

                    // thick progress bar + time labels — full column width
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        // TEMP DEBUG
                        onWidthChanged: console.log("[media] progress width:", width,
                            "implicitW:", implicitWidth, "parentW:", parent.width)

                        Item {
                            id: seekBar
                            Layout.fillWidth: true
                            implicitHeight: 14

                            Rectangle {
                                id: seekTrack
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: 7
                                radius: 3.5
                                color: Qt.rgba(1, 1, 1, 0.15)

                                Rectangle {
                                    width: parent.width * Math.max(0, Math.min(1,
                                        (MprisController.activePlayer?.position ?? 0) / Math.max(1, MprisController.activePlayer?.length ?? 1)))
                                    height: parent.height
                                    radius: 3.5
                                    color: IslandStyle.textColor
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    anchors.margins: -6
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: m => {
                                        const p = MprisController.activePlayer;
                                        if (!p?.canSeek || !p.positionSupported)
                                            return;
                                        p.seek(Math.max(0, Math.min(1, m.x / seekTrack.width)) * p.length);
                                    }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            StyledText {
                                text: root.fmtTime(MprisController.activePlayer?.position ?? 0)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: IslandStyle.subtextColor
                            }
                            Item { Layout.fillWidth: true }
                            StyledText {
                                text: root.fmtTime(MprisController.activePlayer?.length ?? 0)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: IslandStyle.subtextColor
                            }
                        }
                    }

                    // transport: skip — BIG play — skip
                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: 34

                        MaterialSymbol {
                            visible: MprisController.activePlayer?.canGoPrevious ?? false
                            text: "skip_previous"
                            iconSize: 32
                            color: IslandStyle.textColor
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -8
                                cursorShape: Qt.PointingHandCursor
                                onClicked: MprisController.activePlayer?.previous()
                            }
                        }

                        // the prominent circular play/pause
                        Rectangle {
                            implicitWidth: 58
                            implicitHeight: 58
                            radius: 29
                            color: IslandStyle.accent
                            visible: MprisController.activePlayer?.canTogglePlaying ?? false
                            MaterialSymbol {
                                anchors.centerIn: parent
                                text: MprisController.activePlayer?.isPlaying ? "pause" : "play_arrow"
                                iconSize: 32
                                fill: 1
                                color: "#0E0E10"
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: MprisController.activePlayer?.togglePlaying()
                            }
                        }

                        MaterialSymbol {
                            visible: MprisController.activePlayer?.canGoNext ?? false
                            text: "skip_next"
                            iconSize: 32
                            color: IslandStyle.textColor
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -8
                                cursorShape: Qt.PointingHandCursor
                                onClicked: MprisController.activePlayer?.next()
                            }
                        }
                    }

                    // player switcher chips (only when several players run)
                    Row {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: 6
                        visible: MprisController.players.length > 1

                        Repeater {
                            model: MprisController.players

                            delegate: Rectangle {
                                id: chip
                                required property MprisPlayer modelData
                                readonly property bool tracked: MprisController.activePlayer === chip.modelData
                                implicitWidth: chipLabel.implicitWidth + 20
                                implicitHeight: 26
                                radius: 13
                                color: tracked ? IslandStyle.accent : Qt.rgba(1, 1, 1, 0.08)
                                Behavior on color { ColorAnimation { duration: 120 } }

                                StyledText {
                                    id: chipLabel
                                    anchors.centerIn: parent
                                    text: chip.modelData.identity ?? chip.modelData.dbusName ?? "player"
                                    elide: Text.ElideRight
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: chip.tracked ? "#0E0E10" : IslandStyle.subtextColor
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: MprisController.trackedPlayer = chip.modelData
                                }
                            }
                        }
                    }
                    } // info column
                }
            }
        }
    }
}
