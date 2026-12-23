import qs
import qs.services
import qs.modules.common
import QtQuick
import Quickshell.Io
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: root
    property int sidebarWidth: Appearance.sizes.sidebarWidth
    // The pointer has been inside at least once — the leave timer only arms
    // after that, so a keybind-open with the pointer elsewhere doesn't
    // immediately close the sidebar.
    property bool everHovered: false

    PanelWindow {
        id: panelWindow
        // Keep mapped while the slide-out animation is still running.
        visible: GlobalStates.sidebarRightOpen || sidebarSlide.x < root.sidebarWidth

        function hide() {
            GlobalStates.sidebarRightOpen = false;
        }

        // Auto-close: refuse while a quick-settings dialog is up, while
        // anything inside has active focus (typing a reply), or while the
        // pointer is inside; otherwise close.
        function maybeHide() {
            if (!GlobalStates.sidebarRightOpen)
                return;
            if (!(Config?.options.sidebar.autoClose.enable ?? true))
                return;
            const content = sidebarContentLoader.item;
            if (content && (content.showWifiDialog
                    || content.showBluetoothDialog
                    || content.showAudioOutputDialog
                    || content.showAudioInputDialog
                    || content.showNightLightDialog))
                return;
            if (panelWindow.activeFocusItem)
                return;
            if (panelHover.hovered)
                return;
            panelWindow.hide();
        }

        exclusiveZone: 0
        implicitWidth: sidebarWidth
        // The panel is a compact control-center cluster: sized to its content
        // and floating top-right, not a full-height column.
        implicitHeight: sidebarContentLoader.item ? sidebarContentLoader.item.implicitHeight : 120
        WlrLayershell.namespace: "quickshell:sidebarRight"
        WlrLayershell.keyboardFocus: GlobalStates.sidebarRightOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        color: "transparent"

        anchors {
            top: true
            right: true
        }
        // Open BELOW the floating islands (island strip ≈ 4px margin + 32px pill)
        // so the right island stays clickable to toggle the sidebar closed.
        margins {
            top: 44
            right: 14
        }

        onVisibleChanged: {
            if (visible) {
                GlobalFocusGrab.addDismissable(panelWindow);
                idleTimer.restart();
            } else {
                GlobalFocusGrab.removeDismissable(panelWindow);
                leaveTimer.stop();
            }
        }
        Connections {
            target: GlobalFocusGrab
            function onDismissed() {
                panelWindow.hide();
            }
        }

        HoverHandler {
            id: panelHover
            onHoveredChanged: {
                if (hovered) {
                    root.everHovered = true;
                    leaveTimer.stop();
                    idleTimer.restart();
                } else if (root.everHovered) {
                    leaveTimer.restart();
                }
            }
        }

        Timer {
            id: leaveTimer
            interval: Config?.options.sidebar.autoClose.delay ?? 400
            onTriggered: panelWindow.maybeHide()
        }

        Timer {
            id: idleTimer
            interval: Config?.options.sidebar.autoClose.idle ?? 8000
            onTriggered: panelWindow.maybeHide()
        }

        // Frosted floating islands: blur behind the whole panel area; driftwm
        // masks the frost to surface alpha, so the gaps between islands stay
        // sharp. The region must live OUTSIDE the slide transform — it tracks
        // plain item geometry and would otherwise stay stuck off-screen.
        Item {
            id: frostAreaItem
            anchors.fill: parent
        }
        BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? sidebarBlurRegion : null
        Region {
            id: sidebarBlurRegion
            item: frostAreaItem
        }

        Loader {
            id: sidebarContentLoader
            active: GlobalStates.sidebarRightOpen || Config?.options.sidebar.keepRightSidebarLoaded || sidebarSlide.x < root.sidebarWidth
            width: sidebarWidth - 28
            height: item ? item.implicitHeight : 0
            anchors.horizontalCenter: parent.horizontalCenter

            // Slide in from the right screen edge (and back out on close).
            transform: Translate {
                id: sidebarSlide
                x: GlobalStates.sidebarRightOpen ? 0 : root.sidebarWidth
                Behavior on x {
                    NumberAnimation { duration: 330; easing.type: Easing.OutCubic }
                }
            }

            focus: GlobalStates.sidebarRightOpen
            Keys.onPressed: event => {
                idleTimer.restart();
                if (event.key === Qt.Key_Escape) {
                    panelWindow.hide();
                }
            }

            sourceComponent: SidebarRightContent {}
        }
    }

    IpcHandler {
        target: "sidebarRight"

        function toggle(): void {
            GlobalStates.sidebarRightOpen = !GlobalStates.sidebarRightOpen;
        }

        function close(): void {
            GlobalStates.sidebarRightOpen = false;
        }

        function open(): void {
            GlobalStates.sidebarRightOpen = true;
        }
    }

    GlobalShortcut {
        name: "sidebarRightToggle"
        description: "Toggles right sidebar on press"

        onPressed: {
            GlobalStates.sidebarRightOpen = !GlobalStates.sidebarRightOpen;
        }
    }
    GlobalShortcut {
        name: "sidebarRightOpen"
        description: "Opens right sidebar on press"

        onPressed: {
            GlobalStates.sidebarRightOpen = true;
        }
    }
    GlobalShortcut {
        name: "sidebarRightClose"
        description: "Closes right sidebar on press"

        onPressed: {
            GlobalStates.sidebarRightOpen = false;
        }
    }
}
