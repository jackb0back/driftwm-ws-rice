import QtQuick
import "../theme"

Rectangle {
    id: root
    property string text: ""
    property color fg: Theme.text
    property color bg: Theme.panelRaised
    property color borderColor: Theme.border

    implicitHeight: 24
    implicitWidth: label.implicitWidth + 18
    radius: height / 2
    color: bg
    border.width: 1
    border.color: borderColor

    Text {
        id: label
        anchors.centerIn: parent
        text: root.text
        color: root.fg
        font.family: Theme.fontMain
        font.pixelSize: 11
        font.weight: Font.Medium
    }
}
