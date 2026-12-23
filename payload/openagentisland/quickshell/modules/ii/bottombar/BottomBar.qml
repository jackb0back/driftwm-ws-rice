pragma ComponentBehavior: Bound
import qs
import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Wayland

// The bottom bar — three notch-styled islands replacing waybar (rice):
// left = system stats, middle = taskbar / window previews / app launcher,
// right = tray + workspace dot. All frosted glass (IslandStyle), flush with
// the bottom edge.
//
// A stable Bottom-layer strip reserves exclusive space at the screen's bottom
// so tiled windows keep clear of the islands (same pattern as the top row's
// islandReserve) — the islands themselves float on Top with no exclusion.
Scope {
    id: root

    // screens the top islands show on — the bottom bar mirrors that list
    readonly property var screenList: {
        const screens = Quickshell.screens;
        const list = Config.options.bar.screenList;
        if (!list || list.length === 0)
            return screens;
        return screens.filter(screen => list.includes(screen.name));
    }

    // ---- bottom exclusive-zone reservation (click-through spacer) ----------
    Variants {
        model: root.screenList

        PanelWindow {
            required property var modelData
            screen: modelData
            WlrLayershell.namespace: "quickshell:bottomReserve"
            WlrLayershell.layer: WlrLayer.Bottom
            color: "transparent"
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: 48
            anchors {
                bottom: true
                left: true
                right: true
            }
            implicitHeight: 48
            mask: Region {} // fully click-through — purely a spacer
        }
    }

    // ---- the three islands --------------------------------------------------
    Variants {
        model: root.screenList

        delegate: BottomLeftIsland {
            required property var modelData
            screen: modelData
        }
    }

    Variants {
        model: root.screenList

        delegate: BottomMiddleIsland {
            required property var modelData
            screen: modelData
        }
    }

    Variants {
        model: root.screenList

        delegate: BottomRightIsland {
            required property var modelData
            screen: modelData
        }
    }
}
