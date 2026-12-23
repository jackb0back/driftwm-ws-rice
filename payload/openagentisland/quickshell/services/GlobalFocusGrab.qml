pragma Singleton
import QtQuick
import Quickshell

/**
 * DISABLED for driftwm — HyprlandFocusGrab protocol not supported.
 * This is a no-op replacement that keeps all the signal/slot plumbing
 * working without the Hyprland-specific focus grab logic.
 */
Singleton {
    id: root

    signal dismissed()

    property list<var> persistent: []
    property list<var> dismissable: []

    function dismiss() {
        root.dismissable = [];
        root.dismissed();
    }

    Component.onCompleted: {
        console.log('[GlobalFocusGrab] Disabled for driftwm');
    }

    function addPersistent(window) { }
    function removePersistent(window) { }
    function addDismissable(window) { }
    function removeDismissable(window) { }
    function hasActive(element) { return false; }
}
