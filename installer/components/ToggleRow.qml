import QtQuick
import QtQuick.Layouts
import "../theme"
import "." as C

Item {
    id: root
    property string title: ""
    property string detail: ""
    property bool checked: false
    property bool enabled: true
    signal toggled(bool value)

    implicitHeight: Math.max(38, textCol.implicitHeight + 6)
    opacity: enabled ? 1.0 : 0.5

    MouseArea {
        anchors.fill: parent
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: if (root.enabled) root.toggled(!root.checked)
    }

    RowLayout {
        anchors.fill: parent
        spacing: 14

        ColumnLayout {
            id: textCol
            Layout.fillWidth: true
            spacing: 1
            Text {
                text: root.title
                color: Theme.text
                font.family: Theme.fontMain
                font.pixelSize: 13
                font.weight: Font.Medium
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
            Text {
                visible: root.detail.length > 0
                text: root.detail
                color: Theme.textMuted
                font.family: Theme.fontMain
                font.pixelSize: 11
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
        }

        C.ToggleSwitch {
            checked: root.checked
            enabled: root.enabled
            onToggled: value => root.toggled(value)
        }
    }
}
