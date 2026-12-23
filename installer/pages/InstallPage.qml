import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var rows: app ? app.progressRows : []
    readonly property var logs: app ? app.logLines : []
    readonly property string errorText: app ? app.installError : ""
    readonly property bool busy: app ? app.engBusy || app.inInstall : false

    function rowColor(status) {
        if (status === "done")
            return "#7BD88F";
        if (status === "running")
            return "#4FC3F7";
        if (status === "skipped")
            return "#737982";
        if (status === "error" || status === "failed")
            return "#F07178";
        return "#A2A8B0";
    }

    function rowIcon(status) {
        if (status === "done")
            return "✓";
        if (status === "running")
            return "…";
        if (status === "skipped")
            return "–";
        if (status === "error" || status === "failed")
            return "!";
        return "•";
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: root.errorText.length > 0 ? "Install failed" : "Installing driftwm-rice"
            subtitle: root.errorText.length > 0
                ? "The engine restores its backup automatically on failure. Review the log, then retry or roll back."
                : "Writing files through the engine and streaming progress below. Keep this window open until it finishes."
            badge: root.errorText.length > 0 ? "failed" : (root.busy ? "installing..." : "preparing...")
            badgeFg: root.errorText.length > 0 ? Theme.danger : Theme.accent
            badgeBg: root.errorText.length > 0 ? Theme.dangerSoft : Theme.accentSoft
            badgeBorder: root.errorText.length > 0 ? Theme.danger : Theme.accent
        }

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: contentCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: contentCol
                width: flick.width - 14
                spacing: 12

                Card {
                    visible: root.errorText.length > 0
                    Layout.fillWidth: true
                    title: "What happened"
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: errText.implicitHeight + 22
                        radius: 10
                        color: Theme.dangerSoft
                        border.width: 1
                        border.color: Theme.danger
                        Text {
                            id: errText
                            anchors.fill: parent
                            anchors.margins: 11
                            text: root.errorText
                            color: Theme.text
                            font.family: Theme.fontMono
                            font.pixelSize: 11
                            wrapMode: Text.WrapAnywhere
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        AppButton {
                            text: "Retry install"
                            bgColor: Theme.accentSoft
                            borderColor: Theme.accent
                            themeColor: Theme.accent
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.retryInstall()
                        }
                        AppButton {
                            text: "Rollback"
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.rollbackNow("")
                        }
                        AppButton {
                            text: "Back to Review"
                            subtle: true
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.page = "review"
                        }
                        Item { Layout.fillWidth: true }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Progress"
                    Text {
                        visible: root.rows.length === 0
                        text: root.errorText.length > 0 ? "Install stopped." : "Starting engine..."
                        color: Theme.textMuted
                        font.family: Theme.fontMain
                        font.pixelSize: 12
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: root.rows
                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: rowCol.implicitHeight + 16
                                radius: 9
                                color: Theme.bgSoft
                                border.width: 1
                                border.color: modelData.status === "running" ? Theme.accent : Theme.borderSoft

                                RowLayout {
                                    id: rowCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: 11
                                    anchors.rightMargin: 11
                                    spacing: 10

                                    Rectangle {
                                        width: 20
                                        height: 20
                                        radius: 10
                                        color: Qt.rgba(0, 0, 0, 0)
                                        border.width: 1
                                        border.color: root.rowColor(modelData.status)
                                        Text {
                                            anchors.centerIn: parent
                                            text: root.rowIcon(modelData.status)
                                            color: root.rowColor(modelData.status)
                                            font.family: Theme.fontMain
                                            font.pixelSize: 10
                                            font.weight: Font.Bold
                                        }
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1
                                        Text {
                                            text: (modelData.step || "step")
                                            color: Theme.text
                                            font.family: Theme.fontMono
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                        }
                                        Text {
                                            visible: modelData.message && modelData.message.length > 0
                                            Layout.fillWidth: true
                                            text: modelData.message || ""
                                            color: Theme.textMuted
                                            font.family: Theme.fontMain
                                            font.pixelSize: 11
                                            wrapMode: Text.WordWrap
                                        }
                                    }
                                    Text {
                                        text: modelData.status || ""
                                        color: root.rowColor(modelData.status)
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                    }
                                }
                            }
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Live log"
                    subtitle: "Full log is also saved to ~/.local/state/driftwm-rice/install.log"
                    LogConsole {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 260
                        lines: root.logs.length > 0 ? root.logs : ["Waiting for engine output..."]
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            Text {
                Layout.fillWidth: true
                text: root.errorText.length > 0
                    ? "Rollback restores the pre-install state from the backup."
                    : "Do not close the window while files are being written. A failed install rolls back automatically."
                color: Theme.textDim
                font.family: Theme.fontMain
                font.pixelSize: 11
                wrapMode: Text.WordWrap
            }
            AppButton {
                text: "Rollback now"
                visible: root.errorText.length > 0
                enabled: root.app && !root.app.engBusy
                onClicked: if (root.app) root.app.rollbackNow("")
            }
        }
    }
}
