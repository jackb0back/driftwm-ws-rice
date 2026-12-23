import QtQuick
import QtQuick.Layouts
import "../theme"
import "."

Item {
    id: root
    property string title: ""
    property string subtitle: ""
    property string badge: ""
    property color badgeFg: Theme.accent
    property color badgeBg: Theme.accentSoft
    property color badgeBorder: Theme.accent
    implicitHeight: col.implicitHeight

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: 5

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            Text {
                text: root.title
                color: Theme.text
                font.family: Theme.fontMain
                font.pixelSize: 22
                font.weight: Font.DemiBold
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
            Badge {
                visible: root.badge.length > 0
                text: root.badge
                fg: root.badgeFg
                bg: root.badgeBg
                borderColor: root.badgeBorder
            }
        }
        Text {
            visible: root.subtitle.length > 0
            text: root.subtitle
            color: Theme.textMuted
            font.family: Theme.fontMain
            font.pixelSize: 12
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            lineHeight: 1.25
        }
    }
}
