import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var meta: app ? app.stagedUpdate : null
    readonly property string version: (meta && meta.version) ? ("" + meta.version) : ""
    readonly property string fromVersion: (meta && meta.fromVersion) ? ("" + meta.fromVersion) : ((app && app.currentVersionLabel) || "?")
    readonly property string notes: (meta && meta.notes) ? ("" + meta.notes) : ""
    readonly property var changes: (meta && meta.componentChanges) ? meta.componentChanges : []
    readonly property var preserved: (meta && meta.preserved && meta.preserved.length > 0) ? meta.preserved : [
        "settings.json performance / frost choice",
        "driftwm-ws workspaces.json, pallet-commands.json and settings",
        "illogical-impulse calendars.json and custom config keys",
        "personal driftwm outputs, window rules, keybindings and autostart"
    ]

    function componentLabel(name) {
        if (name === "openagentisland")
            return "OpenAgentIsland shell";
        if (name === "driftwm-ws")
            return "driftwm-ws plugin";
        if (name === "rice")
            return "Rice assets & config";
        return name;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: root.version.length > 0 ? "What's new in v" + root.version : "Update available"
            subtitle: "Staged release v" + root.fromVersion + " → v" + root.version
                + " · downloaded and checksum verified before any file is replaced."
            badge: "update staged"
            badgeFg: Theme.accent
            badgeBg: Theme.accentSoft
            badgeBorder: Theme.accent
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
                    title: "Changelog"
                    Text {
                        Layout.fillWidth: true
                        text: root.notes.length > 0 ? root.notes : "No release notes were included with this archive."
                        color: Theme.text
                        font.family: Theme.fontMain
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                        lineHeight: 1.3
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "What changes"
                    subtitle: "Component and file-level diff from the staged release manifest."
                    Repeater {
                        model: root.changes
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Rectangle {
                                width: 8
                                height: 8
                                radius: 4
                                color: modelData.changed ? Theme.accent : Theme.textDim
                            }
                            Text {
                                Layout.preferredWidth: 200
                                text: root.componentLabel(modelData.name)
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 12
                            }
                            Text {
                                Layout.fillWidth: true
                                text: modelData.changed
                                    ? ((modelData.oldHash ? ("" + modelData.oldHash).slice(0, 12) : "—") + " → " + (modelData.newHash ? ("" + modelData.newHash).slice(0, 12) : "—"))
                                    : "unchanged"
                                color: modelData.changed ? Theme.textMuted : Theme.textDim
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                elide: Text.ElideMiddle
                            }
                            Badge {
                                text: modelData.changed ? "changed" : "same"
                                fg: modelData.changed ? Theme.accent : Theme.textDim
                                bg: modelData.changed ? Theme.accentSoft : Theme.panelRaised
                            }
                        }
                    }
                    Text {
                        visible: root.meta && root.meta.newFileCount !== undefined
                        Layout.fillWidth: true
                        text: root.meta ? ("Staged payload manifest lists " + root.meta.newFileCount + " files.") : ""
                        color: Theme.textDim
                        font.family: Theme.fontMain
                        font.pixelSize: 10
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Preserved automatically"
                    subtitle: "Updates re-apply the components you installed and keep your settings and personal data."
                    Repeater {
                        model: root.preserved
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
                    Text {
                        Layout.fillWidth: true
                        text: "Config swaps use 3-way merge against the previous shipped defaults: unchanged defaults move to the new default, your customizations are kept."
                        color: Theme.textMuted
                        font.family: Theme.fontMain
                        font.pixelSize: 11
                        wrapMode: Text.WordWrap
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Release details"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        Repeater {
                            model: [
                                { k: "SHA-256", v: (root.meta && root.meta.sha256) ? ("" + root.meta.sha256) : "not provided" },
                                { k: "Source", v: (root.meta && root.meta.localFile) ? ("local file " + root.meta.localFile) : ((root.meta && root.meta.tarballUrl) ? root.meta.tarballUrl : "—") },
                                { k: "Published", v: (root.meta && root.meta.publishedAt) ? ("" + root.meta.publishedAt) : "—" },
                                { k: "Staged at", v: (root.meta && root.meta.preparedAt) ? ("" + root.meta.preparedAt) : "—" }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 12
                                Text {
                                    Layout.preferredWidth: 90
                                    text: modelData.k
                                    color: Theme.textMuted
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.v
                                    color: Theme.text
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    wrapMode: Text.WrapAnywhere
                                }
                            }
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            AppButton {
                text: "← Not now"
                subtle: true
                enabled: app && !app.engBusy
                onClicked: if (app) app.page = "welcome"
            }
            Item { Layout.fillWidth: true }
            Text {
                text: "The update backs up every touched file and rolls back on failure."
                color: Theme.textDim
                font.family: Theme.fontMain
                font.pixelSize: 11
            }
            AppButton {
                text: "Apply update →"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                enabled: app && !app.engBusy && !!app.stagedUpdate
                onClicked: if (app) app.startUpdateApply()
            }
        }
    }
}
