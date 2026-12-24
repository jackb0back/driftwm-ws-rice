import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var res: app ? app.installResult : null
    readonly property var settings: (res && res.settings) ? res.settings : ((app && app.detectData && app.detectData.settings) ? app.detectData.settings : ({}))
    readonly property var warnings: (res && res.warnings) ? res.warnings : []
    readonly property var conflicts: (res && res.conflicts) ? res.conflicts : []
    readonly property string version: (res && res.riceVersion) ? res.riceVersion : ""
    readonly property string backupId: (res && res.backupId) ? res.backupId : ""
    readonly property string backupDir: (res && res.backupDir) ? res.backupDir : ""

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: root.version.length > 0 ? "driftwm-rice v" + root.version + " installed" : "Installation complete"
            subtitle: "The rice is installed and activated. Keep the backup until you are happy with the desktop; you can roll back at any time."
            badge: "installed"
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
                    title: "Summary"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: [
                                { k: "Version", v: root.version.length > 0 ? ("v" + root.version) : "installed" },
                                { k: "Applied performance", v: "frost " + (root.settings.frostedGlass ? "on" : "off")
                                    + " · shader " + (root.settings.shaderAnimateFps !== undefined ? root.settings.shaderAnimateFps : 30) + " fps"
                                    + " · blur radius " + (root.settings.blurRadius !== undefined ? root.settings.blurRadius : 4)
                                    + ", strength " + (root.settings.blurStrength !== undefined ? root.settings.blurStrength : 0.9)
                                    + ", " + (root.settings.blurFps !== undefined ? root.settings.blurFps : 10) + " fps"
                                    + " · agents " + (root.settings.agentAnimations || "calm") },
                                { k: "Settings file", v: "~/.config/driftwm-rice/settings.json" },
                                { k: "Backup", v: root.backupDir.length > 0 ? (root.backupDir + (root.backupId.length > 0 ? " (" + root.backupId + ")" : "")) : "~/.local/state/driftwm-rice/backups" },
                                { k: "Runtime", v: (res && res.runtimePath) ? res.runtimePath : "~/.local/share/driftwm-rice/current" }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 12
                                Text {
                                    Layout.preferredWidth: 160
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
                    visible: root.warnings.length > 0 || root.conflicts.length > 0
                    Layout.fillWidth: true
                    title: "Warnings & skipped conflicts"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        Repeater {
                            model: root.conflicts
                            delegate: Text {
                                required property var modelData
                                Layout.fillWidth: true
                                text: {
                                    if (modelData.type === "keybinding")
                                        return "• keybinding " + modelData.key + " kept existing " + JSON.stringify(modelData.existing);
                                    if (modelData.type === "window_rule")
                                        return "• window rule for " + modelData.app_id + " kept existing rule";
                                    return "• " + JSON.stringify(modelData);
                                }
                                color: Theme.warn
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                wrapMode: Text.WrapAnywhere
                            }
                        }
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
                }

                Card {
                    Layout.fillWidth: true
                    title: "Connect your Google Calendar"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text {
                            Layout.fillWidth: true
                            text: "The calendar tab starts empty until you connect a calendar. In Google Calendar (web): Settings → your calendar → “Integrate calendar” → copy the secret iCal address, then list it in"
                            color: Theme.text
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                            lineHeight: 1.25
                        }
                        Text {
                            Layout.fillWidth: true
                            text: "~/.config/illogical-impulse/calendars.json"
                            color: Theme.accent
                            font.family: Theme.fontMono
                            font.pixelSize: 11
                        }
                        Text {
                            Layout.fillWidth: true
                            text: '{ "calendars": [ { "name": "Personal", "url": "…basic.ics", "color": "" } ] }'
                            color: Theme.textMuted
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            wrapMode: Text.WrapAnywhere
                        }
                        Text {
                            Layout.fillWidth: true
                            text: "The calendar tab itself shows these same instructions while nothing is connected. An existing calendars.json is never modified by install, update or rollback."
                            color: Theme.textMuted
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                            lineHeight: 1.25
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "If something didn't apply live"
                    Text {
                        Layout.fillWidth: true
                        text: "OpenAgentIsland and driftwm-ws are restarted via qs-keep, and driftwm config is reloaded over IPC. If a visual change (new binds, wallpaper shader, shell layout) doesn't appear, log out and back in, or restart driftwm. The RiceSettings watcher picks up settings.json changes live."
                        color: Theme.textMuted
                        font.family: Theme.fontMain
                        font.pixelSize: 11
                        wrapMode: Text.WordWrap
                        lineHeight: 1.25
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Install log"
                    LogConsole {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 220
                        lines: (root.app && root.app.logLines.length > 0) ? root.app.logLines : ["(no log output captured)"]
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
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            AppButton {
                text: "Rollback"
                enabled: app && !app.engBusy
                onClicked: if (app) app.rollbackNow("")
            }
            Item { Layout.fillWidth: true }
            AppButton {
                text: "Open dashboard"
                subtle: true
                enabled: app && !app.engBusy
                onClicked: {
                    if (app) {
                        app.forcedWizardRuntime = false;
                        app.installedMode = true;
                        app.page = "welcome";
                        app.refreshDetect();
                    }
                }
            }
            AppButton {
                text: "Finish"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                enabled: app && !app.engBusy
                onClicked: Qt.quit()
            }
        }
    }
}
