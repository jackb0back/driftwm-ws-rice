pragma ComponentBehavior: Bound
import qs.modules.common
import qs.modules.common.widgets
import QtQuick

// Circular stat ring for the bottom-left island: a progress ring with a
// metric icon centred (no numbers — the rice wants icons + rings, not
// percentages). `ringColor` drives emphasis (e.g. the temperature ring
// colours itself by how hot it runs).
Item {
    id: root

    property string icon
    property real value: 0
    property color ringColor: "#FFFFFF"
    property int size: 26
    implicitWidth: size
    implicitHeight: size

    CircularProgress {
        anchors.centerIn: parent
        implicitSize: root.size
        lineWidth: 3
        value: Math.max(0, Math.min(1, root.value))
        colPrimary: root.ringColor
        colSecondary: Qt.rgba(1, 1, 1, 0.13)
        enableAnimation: false // 1Hz stat ticks: snap instead of 800ms anim per update
    }
    MaterialSymbol {
        anchors.centerIn: parent
        text: root.icon
        iconSize: 15
        fill: 1
        color: root.ringColor
    }
}
