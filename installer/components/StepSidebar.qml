import QtQuick
import QtQuick.Layouts
import "../theme"

Rectangle {
    id: root
    property var steps: []
    property string current: ""
    property bool allowNavigate: true
    signal selected(string key)

    color: Theme.bgSoft
    border.width: 0

    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: Theme.borderSoft
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 18
        spacing: 5

        Text {
            text: "SETUP"
            color: Theme.textDim
            font.family: Theme.fontMain
            font.pixelSize: 10
            font.weight: Font.DemiBold
            font.letterSpacing: 1.4
            Layout.leftMargin: 10
            Layout.bottomMargin: 4
        }

        Repeater {
            model: root.steps
            delegate: Rectangle {
                required property var modelData
                required property int index

                readonly property bool isCurrent: root.current === modelData.key
                readonly property bool isPast: {
                    for (let i = 0; i < root.steps.length; i++) {
                        if (root.steps[i].key === root.current)
                            return index < i;
                    }
                    return false;
                }

                Layout.fillWidth: true
                implicitHeight: 38
                radius: 10
                color: isCurrent ? Theme.accentSoft : (rowHover.hovered && root.allowNavigate ? Theme.panel : "transparent")
                border.width: isCurrent ? 1 : 0
                border.color: Theme.accent

                HoverHandler { id: rowHover; cursorShape: root.allowNavigate ? Qt.PointingHandCursor : Qt.ArrowCursor }
                MouseArea {
                    anchors.fill: parent
                    enabled: root.allowNavigate
                    onClicked: root.selected(modelData.key)
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 10

                    Rectangle {
                        width: 20
                        height: 20
                        radius: 10
                        color: isCurrent ? Theme.accent : (isPast ? Theme.goodSoft : Theme.panelRaised)
                        border.width: isPast && !isCurrent ? 1 : 0
                        border.color: Theme.good
                        Text {
                            anchors.centerIn: parent
                            text: isPast && !isCurrent ? "✓" : "" + (index + 1)
                            color: isCurrent ? "#0E0E10" : (isPast ? Theme.good : Theme.textMuted)
                            font.family: Theme.fontMain
                            font.pixelSize: 10
                            font.weight: Font.Bold
                        }
                    }
                    Text {
                        text: modelData.label
                        color: isCurrent ? Theme.text : (isPast ? Theme.text : Theme.textMuted)
                        font.family: Theme.fontMain
                        font.pixelSize: 12
                        font.weight: isCurrent ? Font.DemiBold : Font.Normal
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                }
            }
        }

        Item { Layout.fillHeight: true }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: infoCol.implicitHeight + 22
            radius: 10
            color: Theme.panel
            border.width: 1
            border.color: Theme.borderSoft

            ColumnLayout {
                id: infoCol
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 12
                }
                spacing: 3
                Text {
                    text: "Frosted default · Solid/Fast"
                    color: Theme.text
                    font.family: Theme.fontMain
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                }
                Text {
                    text: "Backups are kept under ~/.local/state/driftwm-rice/backups so you can roll back at any time."
                    color: Theme.textMuted
                    font.family: Theme.fontMain
                    font.pixelSize: 10
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                    lineHeight: 1.2
                }
            }
        }
    }
}
