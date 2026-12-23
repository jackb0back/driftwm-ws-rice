import QtQuick
import QtQuick.Layouts
import "../theme"

Rectangle {
    id: root
    property string title: ""
    property string subtitle: ""
    property int padding: 18
    default property alias content: bodyContent.data

    color: Theme.panel
    radius: Theme.radius
    border.width: 1
    border.color: Theme.border
    implicitHeight: outer.implicitHeight + padding * 2
    implicitWidth: 200

    ColumnLayout {
        id: outer
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: root.padding
        }
        spacing: 8

        Text {
            visible: root.title.length > 0
            text: root.title
            color: Theme.text
            font.family: Theme.fontMain
            font.pixelSize: 16
            font.weight: Font.DemiBold
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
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
        ColumnLayout {
            id: bodyContent
            Layout.fillWidth: true
            spacing: 10
        }
    }
}
