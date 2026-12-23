import QtQuick
import QtQuick.Controls
import "../theme"

Rectangle {
    id: root
    property var lines: []
    property bool autoScroll: true

    color: "#0B0C0E"
    radius: 10
    border.width: 1
    border.color: Theme.borderSoft
    clip: true

    ListView {
        id: list
        anchors.fill: parent
        anchors.margins: 12
        clip: true
        spacing: 2
        model: root.lines
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        delegate: Text {
            width: list.width - 14
            text: modelData
            color: {
                if (typeof modelData !== "string")
                    return Theme.textMuted;
                if (modelData.indexOf("[ERROR]") === 0)
                    return Theme.danger;
                if (modelData.indexOf("[WARNING]") === 0)
                    return Theme.warn;
                if (modelData.indexOf("[SUCCESS]") === 0)
                    return Theme.good;
                return Theme.textMuted;
            }
            font.family: Theme.fontMono
            font.pixelSize: 11
            wrapMode: Text.WrapAnywhere
        }

        onCountChanged: {
            if (root.autoScroll)
                Qt.callLater(list.positionViewAtEnd);
        }
    }
}
