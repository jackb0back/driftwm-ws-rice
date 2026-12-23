pragma ComponentBehavior: Bound
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// XR tab — live control surface for xr-own.
//
// Reads the wall's real service state (systemd) and live status
// (`xr-own-ctl status`), and drives it through systemd + xr-own-ctl. All
// controls are fixed argv arrays (no shell), so nothing in the UI can be
// interpreted as a command. A `state` that is inactive/failed shows the
// controls disabled instead of pretending to succeed.
Item {
    id: pane

    property string unitState: "unknown"     // active | inactive | failed | activating | ...
    property var status: ({})                // key=value reply from `xr-own-ctl status`
    property bool ctlOk: false
    property string ctlStatus: ""
    property bool ctlGotReply: false

    property bool busy: false
    property string pendingLabel: ""
    property string feedback: ""
    property bool feedbackOk: true
    property int statusEpoch: 0
    property int ctlFails: 0              // consecutive failed status polls

    readonly property bool running: pane.unitState === "active"
    readonly property bool ctlReady: pane.running && pane.ctlOk && !pane.busy
    readonly property bool canStart: !pane.busy && pane.unitState !== "active" && pane.unitState !== "activating" && pane.unitState !== "reloading"
    readonly property bool canStop: !pane.busy && (pane.unitState === "active" || pane.unitState === "activating" || pane.unitState === "reloading")
    readonly property bool canRestart: !pane.busy

    readonly property string health: pane.ctlOk ? (pane.status.health ?? "UNKNOWN") : "—"
    readonly property string driverText: pane.ctlOk ? ("driver " + (pane.status.driver ?? "?") + " · pose " + (pane.status.pose ?? "?")) : "—"
    readonly property string opticsText: pane.ctlOk ? ("sharp " + Number(pane.status.sharp ?? 0).toFixed(2) + " · contrast " + Number(pane.status.contrast ?? 0).toFixed(2) + " · ca " + Number(pane.status.ca ?? 0).toFixed(2)) : "—"
    readonly property string wallText: {
        if (!pane.ctlOk)
            return "wall status unavailable";
        const prefix = pane.followOn ? ("follow " + pane.followPanel + " · ") : ((pane.status.layout ?? "row") + " · ");
        const d = pane.followOn ? (pane.status.follow_distance ?? pane.status.distance ?? "?") : (pane.status.distance ?? "?");
        const c = pane.followOn ? (pane.status.follow_curve ?? pane.status.curve ?? "?") : (pane.status.curve ?? "?");
        return prefix + d + " m · curve " + c + "° · height " + (pane.status.height ?? "?") + " m";
    }

    readonly property bool sixdofOn: pane.ctlOk && pane.status.sixdof === "on"
    readonly property bool stabilizeOn: pane.ctlOk && pane.status.stabilize === "on"
    readonly property bool hidden: pane.ctlOk && pane.status.hidden === "1"
    readonly property bool columnLayout: pane.ctlOk && pane.status.layout === "column"
    readonly property int followPanel: pane.ctlOk ? (parseInt(pane.status.follow ?? "0") || 0) : 0
    readonly property bool followOn: pane.followPanel > 0
    readonly property real curveValue: {
        if (!pane.ctlOk)
            return 1;
        const raw = pane.followOn ? (pane.status.follow_curve ?? pane.status.curve) : pane.status.curve;
        return parseFloat(raw ?? "1") || 1;
    }
    readonly property real distanceValue: {
        if (!pane.ctlOk)
            return 0.5;
        const raw = pane.followOn ? (pane.status.follow_distance ?? pane.status.distance) : pane.status.distance;
        return parseFloat(raw ?? "0.5") || 0.5;
    }
    readonly property real curveMax: pane.columnLayout ? 30 : 60

    // ---------- reusable bits ----------
    component XrInfoRow: RowLayout {
        id: info
        property string label: ""
        property string value: ""
        property color valueColor: IslandStyle.textColor
        Layout.fillWidth: true
        spacing: 8

        StyledText {
            text: info.label
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: IslandStyle.subtextColor
        }
        Item { Layout.fillWidth: true }
        StyledText {
            Layout.maximumWidth: 190
            text: info.value
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignRight
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: info.valueColor
        }
    }

    component XrButton: Rectangle {
        id: btn
        property string icon: ""
        property string label: ""
        property string hint: ""
        property bool active: false
        property bool accent: false
        signal activated

        Layout.fillWidth: true
        implicitHeight: btn.hint !== "" ? 46 : 32
        radius: 9
        opacity: btn.enabled ? 1.0 : 0.4
        color: btn.active ? Qt.rgba(0.54, 0.70, 0.97, 0.20)
             : btn.accent ? Qt.rgba(0.54, 0.70, 0.97, 0.14)
             : btnHover.hovered ? Qt.rgba(1, 1, 1, 0.10)
             : Qt.rgba(1, 1, 1, 0.05)
        border.width: 1
        border.color: btn.active || btn.accent ? Qt.rgba(0.54, 0.70, 0.97, 0.55)
             : Qt.rgba(1, 1, 1, 0.08)
        Behavior on color { ColorAnimation { duration: 120 } }

        HoverHandler { id: btnHover }
        TapHandler {
            enabled: btn.enabled
            onTapped: btn.activated()
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 9
            anchors.rightMargin: 9
            spacing: 7

            MaterialSymbol {
                visible: btn.icon !== ""
                Layout.alignment: Qt.AlignVCenter
                text: btn.icon
                iconSize: 16
                color: btn.enabled ? IslandStyle.accent : IslandStyle.subtextColor
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: -2
                StyledText {
                    Layout.fillWidth: true
                    text: btn.label
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    font.weight: Font.DemiBold
                    color: btn.enabled ? IslandStyle.textColor : IslandStyle.subtextColor
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: btn.hint !== ""
                    text: btn.hint
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: IslandStyle.subtextColor
                }
            }
        }
    }

    component XrSliderRow: RowLayout {
        id: knob
        property string label: ""
        property real value: 0
        property real minValue: 0
        property real maxValue: 100
        property real step: 1
        property int decimals: 1
        property string unit: ""
        property bool valid: true
        property real shownValue: value
        property bool dragging: false
        property bool editing: false
        signal commit(real value)

        readonly property real fraction: Math.max(0, Math.min(1,
            (knob.shownValue - knob.minValue) / Math.max(0.0001, knob.maxValue - knob.minValue)))

        Layout.fillWidth: true
        spacing: 6
        opacity: knob.enabled ? 1.0 : 0.45

        function formatted(v) {
            return Number(v).toFixed(knob.decimals);
        }
        function updateText() {
            if (!valueInput)
                return;
            valueInput.text = !knob.valid ? "—"
                            : knob.editing ? valueInput.text
                            : knob.formatted(knob.shownValue);
        }
        function snapValue(v) {
            let c = Math.max(knob.minValue, Math.min(knob.maxValue, v));
            if (knob.step > 0) {
                c = Math.round((c - knob.minValue) / knob.step) * knob.step + knob.minValue;
                c = Math.max(knob.minValue, Math.min(knob.maxValue, c));
            }
            return c;
        }
        function valueAt(x, w) {
            const frac = Math.max(0, Math.min(1, x / Math.max(1, w)));
            return knob.snapValue(knob.minValue + frac * (knob.maxValue - knob.minValue));
        }
        function commitValue(v) {
            const target = knob.snapValue(v);
            knob.shownValue = target;
            knob.updateText();
            if (Math.abs(target - knob.value) > 0.0001)
                knob.commit(target);
        }
        function finishEdit() {
            if (!knob.editing)
                return;
            knob.editing = false;
            const v = parseFloat(valueInput.text);
            if (!isFinite(v)) {
                knob.shownValue = knob.value;
                knob.updateText();
            } else {
                knob.commitValue(v);
            }
        }
        function syncFromValue() {
            if (!knob.dragging && !knob.editing) {
                knob.shownValue = knob.value;
                knob.updateText();
            }
        }

        onValueChanged: knob.syncFromValue()
        onShownValueChanged: if (!knob.editing) knob.updateText()
        onValidChanged: knob.updateText()
        onEnabledChanged: {
            if (!knob.enabled) {
                knob.dragging = false;
                knob.editing = false;
                knob.updateText();
            }
        }
        Component.onCompleted: knob.updateText()

        Connections {
            target: pane
            function onStatusEpochChanged() { knob.syncFromValue() }
        }

        StyledText {
            Layout.preferredWidth: 50
            Layout.alignment: Qt.AlignVCenter
            text: knob.label
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: IslandStyle.subtextColor
        }

        Item {
            id: sliderArea
            Layout.fillWidth: true
            implicitHeight: 24

            Rectangle {
                id: track
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                height: 5
                radius: 2.5
                color: Qt.rgba(1, 1, 1, 0.15)
                Rectangle {
                    height: parent.height
                    radius: 2.5
                    width: parent.width * knob.fraction
                    color: IslandStyle.accent
                }
            }
            Rectangle {
                width: 12
                height: 12
                radius: 6
                anchors.verticalCenter: parent.verticalCenter
                x: Math.max(0, Math.min(track.width - width, track.width * knob.fraction - width / 2))
                color: knob.enabled ? IslandStyle.accent : IslandStyle.subtextColor
                border.width: 2
                border.color: Qt.rgba(0.05, 0.06, 0.08, 0.9)
            }
            MouseArea {
                anchors.fill: parent
                enabled: knob.enabled && knob.valid
                preventStealing: true
                onPressed: (m) => {
                    knob.dragging = true;
                    knob.editing = false;
                    knob.shownValue = knob.valueAt(m.x, sliderArea.width);
                    knob.updateText();
                }
                onPositionChanged: (m) => {
                    if (pressed) {
                        knob.shownValue = knob.valueAt(m.x, sliderArea.width);
                        knob.updateText();
                    }
                }
                onReleased: {
                    if (!knob.dragging)
                        return;
                    knob.dragging = false;
                    const target = knob.shownValue;
                    if (Math.abs(target - knob.value) > 0.0001)
                        knob.commit(target);
                    else {
                        knob.shownValue = knob.value;
                        knob.updateText();
                    }
                }
                onCanceled: {
                    knob.dragging = false;
                    knob.shownValue = knob.value;
                    knob.updateText();
                }
            }
        }

        Rectangle {
            Layout.preferredWidth: 48
            Layout.preferredHeight: 24
            radius: 7
            color: Qt.rgba(1, 1, 1, 0.05)
            border.width: 1
            border.color: valueInput.activeFocus ? Qt.rgba(0.54, 0.70, 0.97, 0.65)
                                                 : Qt.rgba(1, 1, 1, 0.08)

            StyledTextInput {
                id: valueInput
                anchors.fill: parent
                anchors.leftMargin: 3
                anchors.rightMargin: 3
                horizontalAlignment: TextInput.AlignHCenter
                verticalAlignment: TextInput.AlignVCenter
                font.pixelSize: Appearance.font.pixelSize.smaller - 1
                color: knob.valid && knob.enabled ? IslandStyle.textColor : IslandStyle.subtextColor
                enabled: knob.enabled && knob.valid
                activeFocusOnPress: true
                selectByMouse: true
                maximumLength: 8
                inputMethodHints: Qt.ImhFormattedNumbersOnly
                onActiveFocusChanged: {
                    if (activeFocus && knob.enabled && knob.valid) {
                        knob.editing = true;
                        valueInput.text = knob.formatted(knob.shownValue);
                        Qt.callLater(() => { if (valueInput.activeFocus) valueInput.selectAll(); });
                    } else if (knob.editing && !activeFocus) {
                        knob.finishEdit();
                    }
                }
                Keys.onReturnPressed: {
                    knob.finishEdit();
                    focus = false;
                }
                Keys.onEnterPressed: {
                    knob.finishEdit();
                    focus = false;
                }
                Keys.onEscapePressed: {
                    knob.editing = false;
                    knob.shownValue = knob.value;
                    knob.updateText();
                    focus = false;
                }
            }
        }

        StyledText {
            Layout.preferredWidth: 11
            Layout.alignment: Qt.AlignVCenter
            text: knob.unit
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: IslandStyle.subtextColor
        }
    }

    function parseStatus(raw) {
        const out = {};
        for (const tok of raw.split(/\s+/)) {
            const eq = tok.indexOf("=");
            if (eq > 0)
                out[tok.slice(0, eq)] = tok.slice(eq + 1);
        }
        return out;
    }

    function stateLabel(state) {
        if (state === "active") return "RUNNING";
        if (state === "inactive") return "STOPPED";
        if (state === "failed") return "FAILED";
        if (state === "activating") return "STARTING";
        if (state === "deactivating") return "STOPPING";
        if (state === "reloading") return "RELOADING";
        return (state || "unknown").toUpperCase();
    }

    function stateColor(state) {
        if (state === "active") return "#A0E7A0";
        if (state === "failed") return "#E77B7B";
        if (state === "activating" || state === "reloading") return "#E7C56B";
        if (state === "deactivating") return "#E7C56B";
        return IslandStyle.subtextColor;
    }

    function stateTint(state) {
        if (state === "active") return Qt.rgba(0.63, 0.91, 0.63, 0.16);
        if (state === "failed") return Qt.rgba(0.91, 0.48, 0.48, 0.18);
        if (state === "activating" || state === "reloading" || state === "deactivating")
            return Qt.rgba(0.91, 0.77, 0.42, 0.18);
        return Qt.rgba(1, 1, 1, 0.06);
    }

    function healthColor(h) {
        if (h === "GOOD") return "#A0E7A0";
        if (h === "DEGRADED") return "#E7C56B";
        if (h === "BAD") return "#E77B7B";
        return IslandStyle.subtextColor;
    }

    function refresh() {
        if (!unitProc.running)
            unitProc.running = true;
        if (pane.running && !pane.busy && !ctlProc.running) {
            pane.ctlGotReply = false;
            ctlProc.running = true;
        }
    }

    function runAction(label, argv) {
        if (actionProc.running || pane.busy)
            return;
        pane.pendingLabel = label;
        pane.busy = true;
        pane.feedback = label + "…";
        pane.feedbackOk = true;
        actionProc.argv = argv;
        actionProc.running = true;
    }

    function serviceAction(verb, label) {
        pane.runAction(label, ["systemctl", "--user", verb, "xr-own"]);
    }

    function ctlAction(label, args) {
        if (!pane.ctlReady)
            return;
        pane.runAction(label, ["timeout", "2", "xr-own-ctl"].concat(args));
    }

    Process {
        id: unitProc
        command: ["systemctl", "--user", "is-active", "xr-own"]
        stdout: StdioCollector {
            id: unitOut
            onStreamFinished: {
                const state = text.trim() || "unknown";
                pane.unitState = state;
                if (state !== "active" && state !== "activating" && state !== "reloading") {
                    pane.ctlOk = false;
                    pane.status = ({});
                    pane.ctlStatus = "";
                    pane.ctlFails = 0;
                }
            }
        }
        onExited: (code) => {
            if (code !== 0 && unitOut.text.trim() === "") {
                pane.unitState = "unknown";
                pane.ctlOk = false;
                pane.status = ({});
            }
        }
    }

    Process {
        id: ctlProc
        // the socket only exists while the daemon runs; a timeout keeps a
        // hung control socket from freezing the tab
        command: ["timeout", "2", "xr-own-ctl", "status"]
        stdout: StdioCollector {
            id: ctlOut
            onStreamFinished: {
                const raw = text.trim();
                if (raw !== "") {
                    pane.ctlStatus = raw;
                    pane.status = pane.parseStatus(raw);
                    pane.ctlOk = true;
                    pane.ctlGotReply = true;
                    pane.ctlFails = 0;
                    pane.statusEpoch += 1;
                }
            }
        }
        onExited: (code) => {
            if (code !== 0 || !pane.ctlGotReply) {
                // A dropped reply is normal under load: the ctl socket only
                // waits 400 ms for the daemon's next frame. Don't blank the
                // whole tab (sliders grey out) on one miss — require several
                // consecutive failures before calling it unavailable. A stopped
                // unit is handled immediately by unitProc above.
                pane.ctlFails += 1;
                if (pane.ctlFails >= 3) {
                    pane.ctlOk = false;
                    pane.status = ({});
                    pane.ctlStatus = code !== 0
                        ? "xr-own-ctl unavailable (exit " + code + ")"
                        : "no reply from xr-own (old build?)";
                }
            }
        }
    }

    Process {
        id: actionProc
        property var argv: []
        command: argv
        stdout: StdioCollector {
            id: actionOut
        }
        stderr: StdioCollector {
            id: actionErr
        }
        onExited: (code) => {
            const out = actionOut.text.trim();
            const err = actionErr.text.trim();
            if (code === 0) {
                // a few ctl queries report an error in their reply while
                // still exiting 0 (e.g. follow with no dwell target)
                pane.feedbackOk = !out.startsWith("follow=error");
                pane.feedback = pane.pendingLabel + (out !== "" ? " — " + out : " ✓");
            } else {
                pane.feedbackOk = false;
                pane.feedback = pane.pendingLabel + " failed: " + (err || out || ("exit " + code));
            }
            pane.pendingLabel = "";
            pane.busy = false;
            feedbackClear.restart();
            pane.refresh();
            refreshSoon.restart();
        }
    }

    Timer {
        id: pollTimer
        interval: 2500
        repeat: true
        running: pane.visible
        onTriggered: pane.refresh()
    }

    Timer {
        id: refreshSoon
        interval: 600
        onTriggered: pane.refresh()
    }

    Timer {
        id: refreshLater
        interval: 2200
        onTriggered: pane.refresh()
    }

    Timer {
        id: feedbackClear
        interval: 5000
        onTriggered: {
            if (!pane.busy)
                pane.feedback = "";
        }
    }

    onVisibleChanged: {
        if (visible)
            pane.refresh();
    }

    Component.onCompleted: {
        pane.refresh();
        refreshLater.restart();
    }

    // ---------- layout ----------
    ColumnLayout {
        anchors.fill: parent
        spacing: 10

        // ---- header ----
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            StyledText {
                text: "xr-own"
                font.pixelSize: Appearance.font.pixelSize.normal
                font.weight: Font.DemiBold
                color: "#FFFFFF"
            }

            Rectangle {
                implicitHeight: 20
                implicitWidth: stateText.implicitWidth + 18
                radius: 10
                color: pane.stateTint(pane.unitState)
                Behavior on color { ColorAnimation { duration: 120 } }

                StyledText {
                    id: stateText
                    anchors.centerIn: parent
                    text: pane.stateLabel(pane.unitState)
                    font.pixelSize: Appearance.font.pixelSize.smaller - 1
                    font.weight: Font.DemiBold
                    color: pane.stateColor(pane.unitState)
                }
            }

            Item { Layout.fillWidth: true }

            StyledText {
                Layout.maximumWidth: 420
                visible: pane.feedback !== ""
                text: pane.feedback
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: pane.feedbackOk ? IslandStyle.subtextColor : "#E77B7B"
            }

            Rectangle {
                implicitWidth: 24
                implicitHeight: 24
                radius: 8
                color: refreshHover.hovered ? Qt.rgba(1, 1, 1, 0.10) : "transparent"
                HoverHandler { id: refreshHover }
                TapHandler { onTapped: pane.refresh() }
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: "refresh"
                    iconSize: 16
                    color: IslandStyle.subtextColor
                }
            }
        }

        // ---- cards ----
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 10

            // --- service + health ---
            Rectangle {
Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.05)
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8
                    StyledText {
                        text: "Service & health"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.DemiBold
                        color: IslandStyle.subtextColor
                    }

                XrInfoRow {
                    label: "systemd"
                    value: pane.unitState
                    valueColor: pane.stateColor(pane.unitState)
                }
                XrInfoRow {
                    label: "health"
                    value: pane.health
                    valueColor: pane.healthColor(pane.health)
                }
                XrInfoRow {
                    label: "driver"
                    value: pane.driverText
                }
                XrInfoRow {
                    label: "optics"
                    value: pane.opticsText
                }

                Item { Layout.fillHeight: true }

                RowLayout {
                    spacing: 6
                    XrButton {
                        label: "Start"
                        icon: "play_arrow"
                        enabled: pane.canStart
                        onActivated: pane.serviceAction("start", "Start xr-own")
                    }
                    XrButton {
                        label: "Stop"
                        icon: "stop"
                        enabled: pane.canStop
                        onActivated: pane.serviceAction("stop", "Stop xr-own")
                    }
                    XrButton {
                        label: "Restart"
                        icon: "restart_alt"
                        enabled: pane.canRestart
                        onActivated: pane.serviceAction("restart", "Restart xr-own")
                    }
                }
            
                }
            }

            // --- calibration + tracking ---
            Rectangle {
Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.05)
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8
                    StyledText {
                        text: "Calibration & tracking"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.DemiBold
                        color: IslandStyle.subtextColor
                    }

                XrButton {
                    label: "Recenter"
                    hint: "Re-anchor wall to current heading"
                    icon: "my_location"
                    accent: true
                    enabled: pane.ctlReady
                    onActivated: pane.ctlAction("Recenter", ["recenter"])
                }
                XrButton {
                    label: "Re-calibrate"
                    hint: "Hold your head level, then level the horizon"
                    icon: "straighten"
                    accent: true
                    enabled: pane.ctlReady
                    onActivated: pane.ctlAction("Re-calibrate", ["calibrate"])
                }

                RowLayout {
                    spacing: 6
                    XrButton {
                        label: "6DoF"
                        icon: "view_in_ar"
                        active: pane.sixdofOn
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction(pane.sixdofOn ? "6DoF off" : "6DoF on", ["sixdof", pane.sixdofOn ? "off" : "on"])
                    }
                    XrButton {
                        label: "Stabilize"
                        icon: "blur_on"
                        active: pane.stabilizeOn
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction(pane.stabilizeOn ? "Stabilize off" : "Stabilize on", ["stabilize", pane.stabilizeOn ? "off" : "on"])
                    }
                }
            
                }
            }

            // --- wall + display ---
            Rectangle {
Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 14
                color: Qt.rgba(1, 1, 1, 0.05)
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8
                    StyledText {
                        text: "Wall & display"
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.DemiBold
                        color: IslandStyle.subtextColor
                    }

                RowLayout {
                    spacing: 6
                    XrButton {
                        label: "Row"
                        icon: "view_column"
                        active: pane.ctlOk && !pane.columnLayout
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction("Row layout", ["layout", "horizontal"])
                    }
                    XrButton {
                        label: "Column"
                        icon: "view_agenda"
                        active: pane.columnLayout
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction("Column layout", ["layout", "vertical"])
                    }
                }

                XrSliderRow {
                    label: "Distance"
                    unit: "m"
                    value: pane.distanceValue
                    minValue: 0.5
                    maxValue: 5.0
                    step: 0.05
                    decimals: 2
                    valid: pane.ctlOk
                    enabled: pane.ctlReady
                    onCommit: (v) => pane.ctlAction(pane.followOn ? "Set follow distance" : "Set distance", ["set", "distance", v.toFixed(2)])
                }
                XrSliderRow {
                    label: "Curve"
                    unit: "°"
                    value: Math.min(pane.curveValue, pane.curveMax)
                    minValue: 1
                    maxValue: pane.curveMax
                    step: 1
                    decimals: 1
                    valid: pane.ctlOk
                    enabled: pane.ctlReady
                    onCommit: (v) => pane.ctlAction(pane.followOn ? "Set follow curve" : "Set curve", ["set", "curve", v.toFixed(1)])
                }

                RowLayout {
                    spacing: 6
                    XrButton {
                        label: pane.hidden ? "Show panels" : "Hide panels"
                        icon: pane.hidden ? "visibility" : "visibility_off"
                        active: pane.hidden
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction(pane.hidden ? "Show panels" : "Hide panels", [pane.hidden ? "show" : "hide"])
                    }
                    XrButton {
                        label: pane.followOn ? ("Follow: panel " + pane.followPanel) : "Follow gaze"
                        icon: "track_changes"
                        active: pane.followOn
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction(pane.followOn ? "Follow off" : "Follow gaze", pane.followOn ? ["follow", "off"] : ["follow"])
                    }
                }

                RowLayout {
                    spacing: 6
                    XrButton {
                        label: "Fit wall"
                        icon: "zoom_out_map"
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction("Fit wall", ["fit"])
                    }
                    XrButton {
                        label: "Reload config"
                        icon: "refresh"
                        enabled: pane.ctlReady
                        onActivated: pane.ctlAction("Reload config", ["reload"])
                    }
                }

                Item { Layout.fillHeight: true }

                StyledText {
                    text: pane.wallText
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: IslandStyle.subtextColor
                }
            
                }
            }
        }
    }
}
