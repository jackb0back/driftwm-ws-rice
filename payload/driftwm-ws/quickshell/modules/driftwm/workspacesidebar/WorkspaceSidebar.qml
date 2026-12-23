pragma ComponentBehavior: Bound

import qs.modules.driftwm
import qs.modules.driftwm.toolpanel
import QtQuick
import Quickshell
import Quickshell.Wayland

// The workspace sidebar: a left-edge strip of colored dots — one per
// workspace — that expands on hover to show names. The camera's workspace
// wears a lighter squircle; hovering a row shows a distinct shade. Style
// mirrors the waybar notch (#171717, outer corners rounded, #999999 text).
//
// One instance per output (shell.qml keeps them in a Variants over
// Quickshell.screens), so every monitor gets the strip and each strip
// highlights the workspace its own viewport is inside.
//
// Like the ii vertical bar, the WINDOW is fixed-size and the content slides
// inside it; a mask keeps input on the visible part only, so the collapsed
// strip never eats clicks meant for windows. The strip reserves screen
// space (`driftwm-ws insets left`) so tiling keeps clear of it.
PanelWindow {
    id: root

    // The driftwm output this panel's screen shows — per-output camera and
    // workspace binding. Null until the state feed mentions the screen.
    readonly property string outputName: screen?.name ?? ""
    readonly property var output: {
        for (const o of DriftwmState.outputs) {
            if (o.name === outputName)
                return o;
        }
        return null;
    }

    readonly property int collapsedWidth: 44
    // expanded width fits the longest workspace title, clamped
    readonly property int minExpandedWidth: 240
    readonly property int maxExpandedWidth: Math.min(400, Math.round((screen?.width ?? 1920) / 4))
    // label left margin + row insets + text-to-dot gap + dot slot + slack
    readonly property int rowChrome: 80
    property real maxNameWidth: 0
    readonly property int expandedWidth: Math.max(
        minExpandedWidth,
        Math.min(maxExpandedWidth, Math.ceil(maxNameWidth) + rowChrome))
    // the notch spans a quarter of the screen height, centered on the edge
    readonly property int notchMargin: Math.round((screen?.height ?? 1080) * 3 / 8)

    TextMetrics {
        id: nameMeter
        font.pixelSize: 13  // matches the row labels
    }

    function recomputeMaxNameWidth() {
        let max = 0;
        for (const ws of workspaces) {
            nameMeter.text = ws.name ?? "";
            const w = nameMeter.advanceWidth;
            if (w > max)
                max = w;
        }
        maxNameWidth = max;
    }
    property bool expandedState: false
    // This panel's output viewport — NOT the focused output's. On a second
    // monitor the sidebar must highlight what that monitor is looking at.
    readonly property var cam: output?.camera ?? DriftwmState.camera

    // ---- hairline ("micro") mode -----------------------------------------
    //
    // When a window reaches the strip — a maximized/filled window, a
    // fullscreen one, or a tiled workspace laid over the left edge — the
    // notch shrinks to a hairline with one small tick per workspace.
    // Hovering near/on the hairline reveals the normal notch; clicking it
    // still opens the tool panel.

    readonly property int microWidth: 5
    // how far right of the hairline still counts as "hovering near it"
    readonly property int microHoverWidth: 26
    // a window overlapping this much of the left edge crowds the strip
    readonly property int stripProbeWidth: Math.max(collapsedWidth, microHoverWidth) + 10

    function containsCam(ws) {
        const c = root.cam;
        if (!c || c.length < 2)
            return false;
        return c[0] >= ws.cx - ws.w / 2 && c[0] <= ws.cx + ws.w / 2
            && c[1] >= ws.cy - ws.h / 2 && c[1] <= ws.cy + ws.h / 2;
    }

    // Is any live window lying under the strip's area on THIS output?
    // Windows carry no output tag on the wire, so each is projected through
    // this output's own camera (the same tolerance as the canvas icons — a
    // neighbor output's window bleeding over the shared edge may count).
    readonly property bool crowded: {
        if (output === null)
            return false;
        if (DriftwmState.fullscreenOn(outputName))
            return true;
        const z = output?.zoom ?? DriftwmState.zoom;
        const sw = screen?.width ?? 0;
        const sh = screen?.height ?? 0;
        if (sw <= 0 || z <= 0)
            return false;
        const [cx, cy] = root.cam;
        const grace = 24;
        const bandTop = root.notchMargin - grace;
        const bandBottom = sh - root.notchMargin + grace;
        for (const w of DriftwmState.windows) {
            const [px, py] = w.position;
            const [ww, wh] = w.size;
            const left = sw / 2 + (px - ww / 2 - cx) * z;
            const right = sw / 2 + (px + ww / 2 - cx) * z;
            if (right <= 0 || left >= root.stripProbeWidth)
                continue;
            const wTop = sh / 2 + (cy - (py + wh / 2)) * z;
            const wBottom = sh / 2 + (cy - (py - wh / 2)) * z;
            if (wBottom <= bandTop || wTop >= bandBottom)
                continue;
            return true;
        }
        return false;
    }

    // hover on the strip itself (works through the widened mask in
    // hairline mode too — the mask covers microHoverWidth around it)
    readonly property bool stripHovered: hoverZone.inNotch
    // whether the hairline is engaged. Deliberately NOT derived from
    // crowded && !hovered: on leave the strip first settles back into the
    // plain notch and only then thins out, so the hide doesn't dive
    // straight to the hairline mid-animation.
    property bool micro: false

    onCrowdedChanged: {
        if (root.crowded) {
            if (!root.stripHovered && !root.expandedState)
                root.micro = true;
        } else {
            microDelay.stop();
            root.micro = false;
        }
    }

    WlrLayershell.namespace: "driftwm:wsSidebar"
    WlrLayershell.layer: WlrLayer.Top
    // Frosted glass: translucent tint over a compositor blur requested via
    // ext-background-effect-v1 (driftwm blurs behind the panel body; the frost
    // is cut to the surface's alpha, so the rounded right corners stay clean).
    BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? sidebarBlurRegion : null
    Region { id: sidebarBlurRegion; item: panelBody }
    color: "transparent"
    // a screen driftwm hasn't reported yet has no viewport to follow.
    // While the tool panel is open the strip hides — the panel is the
    // strip morphed, so the two never show side by side.
    readonly property bool panelOpen: ToolPanelState.isOpen(outputName)
    visible: output !== null && !panelOpen

    anchors {
        top: true
        bottom: true
        left: true
    }
    // no layer-shell reservation: the notch is a small centered island, and
    // a left-edge exclusive zone shoved the waybar's left island sideways
    // (the gap its width). The tiling reservation is driftwm-ws insets.
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    implicitWidth: expandedWidth + 26 // rounding overhang, like the ii bar

    // ---- workspace list (from DriftwmState's shared feed — one poll for
    // every surface; the old per-sidebar 4s process spawn is gone) --------

    readonly property var workspaces: DriftwmState.workspaces

    onWorkspacesChanged: recomputeMaxNameWidth()

    // ---- hover expansion ---------------------------------------------------

    Timer {
        id: collapseDelay
        interval: 260
        onTriggered: {
            root.expandedState = false;
            // once the notch has settled, thin out to the hairline if a
            // window is still lying under the strip
            if (root.crowded)
                microDelay.restart();
            else
                root.micro = false;
        }
    }

    // crowded mode: hovering the hairline first reveals the plain notch;
    // names only slide out after a short dwell (hairline→names instantly
    // reads as a jump)
    Timer {
        id: revealDelay
        interval: 280
        onTriggered: root.expandedState = true
    }

    // the second half of the staged hide: notch first, hairline after it
    // has settled
    Timer {
        id: microDelay
        interval: 220
        onTriggered: root.micro = true
    }

    onStripHoveredChanged: {
        if (stripHovered) {
            microDelay.stop();
            collapseDelay.stop();
            root.micro = false;
            if (root.crowded)
                revealDelay.restart();
            else
                root.expandedState = true;
        } else {
            revealDelay.stop();
            // grace so brushing the edge doesn't flicker
            collapseDelay.restart();
        }
    }

    // ---- the panel ---------------------------------------------------------

    MouseArea {
        id: hoverZone
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        // hover counts only on the notch itself (±20px grace), not the
        // whole left edge
        readonly property bool inNotch: containsMouse
            && mouseY >= panelBody.y - 20
            && mouseY <= panelBody.y + panelBody.height + 20

        // near-band clicks in hairline mode: the mask widens past the
        // hairline so hovering near it works, and a click in that band
        // opens the tool panel. Declared before panelBody so the rows
        // stack above it where they overlap.
        MouseArea {
            anchors {
                left: parent.left
                top: parent.top
                bottom: parent.bottom
                topMargin: root.notchMargin
                bottomMargin: root.notchMargin
            }
            width: root.microHoverWidth
            enabled: root.crowded
            cursorShape: Qt.PointingHandCursor
            onClicked: ToolPanelState.toggle(root.outputName)
        }

        Rectangle {
            id: panelBody
            anchors {
                top: parent.top
                bottom: parent.bottom
                left: parent.left
                // a quarter-height notch, centered on the edge
                topMargin: root.notchMargin
                bottomMargin: root.notchMargin
            }
            // hairline under a window, plain notch on hover/open, full
            // width once the names expand
            width: root.expandedState ? root.expandedWidth
                : root.micro ? root.microWidth
                : root.collapsedWidth

            Behavior on width {
                NumberAnimation {
                    duration: 190
                    easing.type: Easing.OutCubic
                }
            }

            // frosted dark glass — matches the main notch family tint
            // (#111113 @ 62%); solid mode uses the opaque #1E1F22 tone.
            color: RiceSettings.frostedGlass ? "#9E111113" : "#FF1E1F22"
            // subtle glass edge only on the expanded (names) strip — the
            // collapsed dot strip and the hairline stay clean, and the tool
            // panel (this strip's full-size form) carries its own border
            border.width: root.expandedState ? 1 : 0
            border.color: "#2EFFFFFF"
            Behavior on border.width { NumberAnimation { duration: 190 } }
            topLeftRadius: 0
            topRightRadius: 26
            bottomRightRadius: 26
            bottomLeftRadius: 0

            // The dark back of the strip (anywhere a workspace row isn't)
            // morphs into the tool panel. Rows are declared after this, so
            // clicking one still jumps rather than opening the panel.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton
                cursorShape: Qt.PointingHandCursor
                onClicked: ToolPanelState.toggle(root.outputName)
            }

            // hairline ticks: one small solid line per workspace — same
            // colors as the dots, no borders (a border over a 3px fill is
            // what made the colors read off), uniform size
            Column {
                anchors.verticalCenter: parent.verticalCenter
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 12
                visible: root.micro

                Repeater {
                    model: root.workspaces

                    delegate: Rectangle {
                        required property var modelData
                        width: 3
                        height: 14
                        radius: 1.5
                        color: modelData.color ?? "#4FC3F7"
                    }
                }
            }

            Column {
                id: rows
                anchors.verticalCenter: parent.verticalCenter
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 12
                visible: !root.micro

                Repeater {
                    model: root.workspaces

                    delegate: Item {
                        id: rowRoot
                        required property var modelData
                        // workspaces are canvas regions and show on every
                        // output; highlight the one THIS screen's camera
                        // is inside (output tags are informational)
                        readonly property bool selected: root.containsCam(modelData)
                        readonly property bool rowHovered: rowMouse.containsMouse

                        width: panelBody.width - 12
                        height: 36

                        Rectangle {
                            anchors.fill: parent
                            radius: 12
                            // selected = lighter squircle; hovered = distinct shade
                            color: rowRoot.selected
                                ? "#30FFFFFF"
                                : (rowRoot.rowHovered ? "#1FFFFFFF" : "transparent")
                            Behavior on color {
                                ColorAnimation {
                                    duration: 120
                                }
                            }
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Quickshell.execDetached([
                                "driftwm-ws", "workspace", "jump", rowRoot.modelData.name
                            ])
                        }

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 12
                            anchors.right: dotSlot.left
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.expandedState
                            text: rowRoot.modelData.name
                            color: rowRoot.selected ? "#FFFFFFFF" : "#999999"
                            font.pixelSize: 13
                            elide: Text.ElideRight
                        }

                        // fixed-width dot slot: CENTERED in the collapsed strip,
                        // right-anchored once names appear (the row is narrower
                        // than slot+margin when collapsed — anchoring right
                        // shoved the dot left of the panel's center)
                        Item {
                            id: dotSlot
                            anchors.verticalCenter: parent.verticalCenter
                            width: 34
                            height: 18
                            // no Behavior here on purpose: x derives from
                            // the panel's own animated width, so it tracks
                            // that single animation exactly — a second
                            // Behavior re-retargets every frame and drifts
                            x: root.expandedState
                                ? parent.width - width - 5
                                : (parent.width - width) / 2

                            Rectangle {
                                anchors.centerIn: parent
                                width: 14
                                height: 14
                                radius: 7
                                color: rowRoot.modelData.color ?? "#4FC3F7"
                            }
                        }
                    }
                }
            }
        }
    }

    // input where the panel body is — plus a narrow band beside the
    // hairline, so hovering near/on the hairline reveals the notch
    Item {
        id: maskShape
        anchors {
            left: parent.left
            top: parent.top
            bottom: parent.bottom
            topMargin: root.notchMargin
            bottomMargin: root.notchMargin
        }
        width: Math.max(panelBody.width, root.crowded ? root.microHoverWidth : 0)
    }

    mask: Region {
        item: maskShape
    }
}
