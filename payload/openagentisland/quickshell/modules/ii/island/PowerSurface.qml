pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell

// Power surface (USECASE 1): in-notch session actions. Mouse + keyboard
// (←/→ to move, Enter to activate, Esc to close).
//
// PORTED TO DRIFTWM. The original actions were Hyprland-only and silently did
// nothing on driftwm (no error, no effect), so they were replaced:
//   Lock     <- an external locker (the shell's own WlSessionLock crashes
//               during unlock teardown here).
//   Sleep    <- systemctl suspend
//   Log out  <- `loginctl terminate-session` with NO id argument: it acts on
//               the caller's session, so it can't be broken by an empty
//               $XDG_SESSION_ID in the exec environment.
//   Reboot / Shut down use systemctl.
// The old "Night" entry is gone: wlsunset isn't installed and driftwm's IPC
// exposes no gamma/temperature control, so it could only ever notify "not
// installed". Matches the rice dropping nightlight from the settings panel.
//
// SAFETY: Log out / Reboot / Shut down hit the REAL machine even from the nested
// dev window. Wired but DO NOT trigger them while developing.
FocusScope {
    id: surf
    focus: true

    readonly property var actions: [
        { "icon": "lock",               "label": "Lock",      "destructive": false, "kind": "exec",  "cmd": ["bash", "-c", "if [ -x \"$HOME/.config/driftwm/scripts/lock.sh\" ]; then exec \"$HOME/.config/driftwm/scripts/lock.sh\"; else exec swaylock -f; fi"] },
        { "icon": "bedtime",            "label": "Sleep",     "destructive": false, "kind": "exec",  "cmd": ["bash", "-c", "systemctl suspend || loginctl suspend"] },
        { "icon": "logout",             "label": "Log out",   "destructive": true,  "kind": "exec",  "cmd": ["bash", "-c", "loginctl terminate-session"] },
        { "icon": "restart_alt",        "label": "Reboot",    "destructive": true,  "kind": "exec",  "cmd": ["systemctl", "reboot"] },
        { "icon": "power_settings_new", "label": "Shut down", "destructive": true,  "kind": "exec",  "cmd": ["systemctl", "poweroff"] }
    ]
    property int sel: 0

    function activate(i) {
        const a = surf.actions[i];
        if (a.cmd && a.cmd.length > 0)
            Quickshell.execDetached(a.cmd);
        Island.close();
    }

    Keys.onLeftPressed: surf.sel = (surf.sel + surf.actions.length - 1) % surf.actions.length
    Keys.onRightPressed: surf.sel = (surf.sel + 1) % surf.actions.length
    Keys.onReturnPressed: surf.activate(surf.sel)
    Keys.onEnterPressed: surf.activate(surf.sel)
    Keys.onEscapePressed: Island.close()

    RowLayout {
        anchors.centerIn: parent
        spacing: 10
        Repeater {
            model: surf.actions
            delegate: Rectangle {
                id: btn
                required property int index
                required property var modelData
                readonly property bool active: surf.sel === btn.index
                implicitWidth: 52
                implicitHeight: 62
                radius: 12
                color: active ? (modelData.destructive ? Qt.rgba(0.9, 0.3, 0.3, 0.22) : Qt.rgba(0.54, 0.70, 0.97, 0.20))
                              : Qt.rgba(1, 1, 1, 0.05)
                border.width: 1
                border.color: active ? (modelData.destructive ? "#E06A6A" : IslandStyle.accent) : "transparent"
                Behavior on color { ColorAnimation { duration: 120 } }

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 4
                    MaterialSymbol {
                        Layout.alignment: Qt.AlignHCenter
                        text: btn.modelData.icon
                        iconSize: 24
                        fill: btn.active ? 1 : 0
                        color: btn.modelData.destructive && btn.active ? "#E06A6A" : IslandStyle.textColor
                    }
                    StyledText {
                        Layout.alignment: Qt.AlignHCenter
                        text: btn.modelData.label
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: IslandStyle.subtextColor
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    onEntered: surf.sel = btn.index
                    onClicked: surf.activate(btn.index)
                }
            }
        }
    }
}
