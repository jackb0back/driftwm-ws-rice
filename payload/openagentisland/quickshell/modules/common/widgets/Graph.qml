import QtQuick
import qs.modules.common
import qs.modules.common.functions

/*
 * Simple one value line graph
 */
Canvas {
    id: root

    enum Alignment { Left, Right }

    required property list<real> values
    property int points: values.length
    property color color: Appearance.colors.colPrimary
    property real fillOpacity: 0.5
    property var alignment: Graph.Alignment.Left

    onValuesChanged: () => {
        // values mutate a list property; repaint on a modest cadence instead
        // of per notification — each paint marks the whole island window
        // damaged (full-screen layer window)
        root._dirty = true
    }

    property bool _dirty: false
    Timer {
        interval: 1000
        running: root.visible && root._dirty
        repeat: true
        onTriggered: if (root._dirty) {
            root._dirty = false;
            root.requestPaint();
        }
    }
    // Canvas doesn't repaint itself on visibility restore, so if the
    // underlying values didn't change while hidden, it stays blank until the
    // next unrelated value update. Cover both re-showing an existing Canvas
    // (tab switch) and a freshly created one (notch reopened) picking up
    // already-fetched data.
    onVisibleChanged: if (root.visible) root.requestPaint()
    Component.onCompleted: root.requestPaint()
    onPaint: {
        var ctx = getContext("2d")
        ctx.clearRect(0, 0, width, height)
        if (!root.values || root.values.length < 2)
            return

        var n = root.points
        var dx = width / (n - 1)
        ctx.strokeStyle = root.color
        ctx.fillStyle = ColorUtils.transparentize(root.color, 1 - root.fillOpacity)
        ctx.lineWidth = 2
        ctx.beginPath()
        for (var i = 0; i < n; ++i) {
            var valueIndex = (root.alignment === Graph.Alignment.Right) ? root.values.length - n + i : i
            if (valueIndex < 0 || valueIndex >= root.values.length) {
                continue; // No data for this point
            }
            var x = i * dx
            var norm = root.values[valueIndex] // already in 0-1 range
            var y = height - norm * height
            if (valueIndex === 0) {
                ctx.moveTo(x, height)
                ctx.lineTo(x, y)
            } else {
                ctx.lineTo(x, y)
            }
        }
        ctx.stroke()
        ctx.lineTo(width, height)
        ctx.fill()
    }
}
