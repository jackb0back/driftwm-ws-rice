import QtQuick
import QtQuick.Controls

Button {
    id: root
    property color themeColor: "#4FC3F7"
    property color bgColor: "#23252A"
    property color fgColor: "#F2F3F5"
    property color borderColor: "#3A3D45"
    property bool subtle: false
    property string hint: ""

    implicitHeight: 38
    implicitWidth: Math.max(96, label.implicitWidth + 34)
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: enabled ? 1.0 : 0.45

    contentItem: Text {
        id: label
        text: root.text
        color: root.fgColor
        font.family: "Google Sans Flex"
        font.pixelSize: 14
        font.weight: Font.Medium
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    background: Rectangle {
        radius: 10
        color: {
            if (root.subtle)
                return root.down ? "#2A2C31" : (root.hovered ? "#24262B" : "transparent");
            if (root.down)
                return Qt.darker(root.bgColor, 1.15);
            if (root.hovered)
                return Qt.lighter(root.bgColor, 1.12);
            return root.bgColor;
        }
        border.width: root.subtle ? 0 : 1
        border.color: root.activeFocus ? root.themeColor : root.borderColor
        Behavior on color { ColorAnimation { duration: 90 } }
    }
}
