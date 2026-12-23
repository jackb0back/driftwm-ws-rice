import QtQuick
import QtQuick.Layouts
import "../theme"
import "." as C

Rectangle {
    id: root
    property string title: ""
    property string detail: ""
    property string tag: ""
    property bool selected: false
    property bool enabled: true
    signal clicked()

    implicitHeight: content.implicitHeight + 26
    implicitWidth: 180
    radius: 12
    color: selected ? Theme.accentSoft : (hover.hovered ? Theme.panelRaised : Theme.panel)
    border.width: selected ? 1.5 : 1
    border.color: selected ? Theme.accent : Theme.border
    opacity: enabled ? 1.0 : 0.5

    Behavior on color { ColorAnimation { duration: 100 } }

    HoverHandler { id: hover; cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor }
    MouseArea {
        anchors.fill: parent
        enabled: root.enabled
        onClicked: root.clicked()
    }

    ColumnLayout {
        id: content
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: 13
        }
        spacing: 4

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Text {
                text: root.title
                color: Theme.text
                font.family: Theme.fontMain
                font.pixelSize: 13
                font.weight: Font.DemiBold
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
            Rectangle {
                visible: root.selected
                width: 16
                height: 16
                radius: 8
                color: Theme.accent
                Text {
                    anchors.centerIn: parent
                    text: "✓"
                    color: "#0E0E10"
                    font.pixelSize: 11
                    font.weight: Font.Bold
                }
            }
        }
        Text {
            visible: root.detail.length > 0
            text: root.detail
            color: Theme.textMuted
            font.family: Theme.fontMain
            font.pixelSize: 11
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            lineHeight: 1.2
        }
        C.Badge {
            visible: root.tag.length > 0
            text: root.tag
            fg: Theme.accent
            bg: Theme.accentSoft
            borderColor: Theme.accent
        }
    }
}
