import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var res: app ? app.updateResult : null
    readonly property string version: (res && res.version) ? ("" + res.version) : ""
    readonly property string fromVersion: (app && app.updCheck && app.updCheck.currentVersion) ? ("" + app.updCheck.currentVersion) : ""
    readonly property var warnings: (res && res.warnings) ? res.warnings : []
    readonly property var meta: app ? app.stagedUpdate : null

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: root.version.length > 0 ? "Updated to v" + root.version : "Update complete"
            subtitle: "driftwm-rice was updated in place. Your performance/frost settings, workspaces, pallet commands, calendars and personal driftwm config were preserved."
            badge: "up to date"
            badgeFg: Theme.good
            badgeBg: Theme.goodSoft
            badgeBorder: Theme.good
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
                    Layout.fillWidth: true
                    title: "Update summary"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: [
                                { k: "Updated", v: (root.fromVersion.length > 0 ? ("v" + root.fromVersion + " → ") : "") + "v" + (root.version.length > 0 ? root.version : "?") },
                                { k: "Backup", v: (res && res.backupDir) ? ("" + res.backupDir) : "~/.local/state/driftwm-rice/backups" },
                                { k: "Runtime", v: (res && res.runtimePath) ? ("" + res.runtimePath) : "~/.local/share/driftwm-rice/current" },
                                { k: "Preserved", v: "settings.json · workspaces.json · pallet-commands.json · calendars.json · personal config keys/binds/window rules" }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 12
                                Text {
                                    Layout.preferredWidth: 130
                                    text: modelData.k
                                    color: Theme.textMuted
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.v
                                    color: Theme.text
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                Card {
                    visible: root.warnings.length > 0
                    Layout.fillWidth: true
                    title: "Warnings"
                    Repeater {
                        model: root.warnings
                        delegate: Text {
                            required property string modelData
                            Layout.fillWidth: true
                            text: "• " + modelData
                            color: Theme.warn
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                        }
                    }
                }

                Card {
                    visible: root.app && root.app.rollbackMessage.length > 0
                    Layout.fillWidth: true
                    title: "Rollback"
                    Text {
                        Layout.fillWidth: true
                        text: root.app ? root.app.rollbackMessage : ""
                        color: Theme.good
                        font.family: Theme.fontMain
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "What was preserved"
                    Repeater {
                        model: [
                            "settings.json performance / frost choice (no install-time pages were re-run)",
                            "driftwm-ws workspaces.json, pallet-commands.json and runtime settings",
                            "illogical-impulse calendars.json and unrelated user keys",
                            "driftwm config customizations via 3-way merge against previous shipped defaults",
                            "recorded installed components (no component choices re-prompted)"
                        ]
                        delegate: Text {
                            required property string modelData
                            Layout.fillWidth: true
                            text: "✓ " + modelData
                            color: Theme.good
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Update log"
                    LogConsole {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 200
                        lines: (root.app && root.app.logLines.length > 0) ? root.app.logLines : ["(no log output captured)"]
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            AppButton {
                text: "Rollback this update"
                enabled: app && !app.engBusy
                onClicked: if (app) app.rollbackNow("")
            }
            Item { Layout.fillWidth: true }
            AppButton {
                text: "Back to dashboard"
                subtle: true
                enabled: app && !app.engBusy
                onClicked: {
                    if (app) {
                        app.page = "welcome";
                        app.refreshDetect();
                    }
                }
            }
            AppButton {
                text: "Close"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                onClicked: Qt.quit()
            }
        }
    }
}
