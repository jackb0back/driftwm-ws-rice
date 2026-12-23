import QtQuick
import Quickshell
import qs
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets

QuickToggleModel {
    name: Translation.tr("Color picker")
    hasStatusText: false
    toggled: false
    icon: "palette"

    mainAction: () => {
        GlobalStates.sidebarRightOpen = false;
        delayedActionTimer.start();
    }
    Timer {
        id: delayedActionTimer
        interval: 300
        repeat: false
        onTriggered: {
            // hyprpicker is Hyprland-only; driftwm gets a grab-and-sample picker
            Quickshell.execDetached([Quickshell.env("HOME") + "/.local/bin/driftwm-colorpick"]);
        }
    }

    tooltipText: Translation.tr("Color picker\nMove the mouse over a color, click to copy its hex")
}
