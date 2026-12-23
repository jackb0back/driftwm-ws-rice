import QtQuick

Item {
    id: root
    property bool checked: false
    property bool enabled: true
    signal toggled(bool value)

    implicitWidth: 46
    implicitHeight: 26
    opacity: enabled ? 1.0 : 0.45

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: root.checked ? "#4FC3F7" : "#3A3D43"
        border.width: 1
        border.color: root.checked ? "#6FD0F8" : "#4A4E56"
        Behavior on color { ColorAnimation { duration: 120 } }

        Rectangle {
            width: 20
            height: 20
            radius: 10
            y: 3
            x: root.checked ? parent.width - width - 3 : 3
            color: "#FFFFFF"
            Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        }
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        enabled: root.enabled
        onClicked: root.toggled(!root.checked)
    }
}
