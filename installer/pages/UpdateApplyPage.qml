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
    readonly property string errorText: app ? app.updateError : ""
    readonly property var meta: app ? app.stagedUpdate : null
    readonly property string targetVersion: (meta && meta.version) ? ("" + meta.version) : ""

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
            title: root.errorText.length > 0
                ? "Update failed"
                : (root.targetVersion.length > 0 ? "Applying update v" + root.targetVersion : "Applying update")
            subtitle: root.errorText.length > 0
                ? "The previous runtime release and your files are restored by the engine. You can retry the staged update or roll back explicitly."
                : "The running installer stays alive while the staged release is applied by the new release's engine. Settings and personal data are preserved."
            badge: root.errorText.length > 0 ? "failed" : "updating..."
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
                            text: "Retry update"
                            bgColor: Theme.accentSoft
                            borderColor: Theme.accent
                            themeColor: Theme.accent
                            enabled: root.app && !root.app.engBusy && !!root.app.stagedUpdate
                            onClicked: if (root.app) root.app.retryUpdate()
                        }
                        AppButton {
                            text: "Rollback"
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.rollbackNow("")
                        }
                        AppButton {
                            text: "Back to dashboard"
                            subtle: true
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.page = "welcome"
                        }
                        Item { Layout.fillWidth: true }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Update progress"
                    Text {
                        visible: root.rows.length === 0
                        text: root.errorText.length > 0 ? "Update stopped." : "Starting update engine..."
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
                    LogConsole {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 260
                        lines: root.logs.length > 0 ? root.logs : ["Waiting for update engine output..."]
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
                    ? "Rollback restores the previous runtime release and backup."
                    : "Keep the window open. Do not interrupt the update."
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
