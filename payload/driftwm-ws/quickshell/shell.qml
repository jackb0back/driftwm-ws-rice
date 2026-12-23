//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic

import qs.modules.driftwm
import qs.modules.driftwm.pallet
import qs.modules.driftwm.workspacesidebar
import qs.modules.driftwm.canvasicons
import qs.modules.driftwm.canvasbookmarks
import qs.modules.driftwm.toolpanel
import Quickshell
import Quickshell.Io

// driftwm-ws companion surfaces — a standalone Quickshell config shipped by
// this repo (installed to ~/.config/quickshell/driftwm-ws).
//
//   qs -c driftwm-ws ipc call pallet open          # command pallet (mod+x)
//   qs -c driftwm-ws ipc call pallet openWindows   # window search (mod+s)
//   qs -c driftwm-ws ipc call pallet openTiling    # tiling presets (mod+alt+g)
//   qs -c driftwm-ws ipc call driftwmPanel toggle  # tool panel (mod+grave)
//
// The `pallet` IpcHandler lives in Pallet.qml, `driftwmPanel` here. The
// pallet is one surface that follows the focused output when it opens; the
// sidebar, canvas icons, bookmark landmarks and tool panel are instantiated
// once PER SCREEN (Variants over Quickshell.screens), each reading its own
// output's camera. A bare PanelWindow would live only on the default
// screen — the second monitor used to get no sidebar and a pallet on the
// wrong monitor.
ShellRoot {
    Pallet {}

    Variants {
        model: Quickshell.screens
        delegate: WorkspaceSidebar {
            required property var modelData
            screen: modelData
        }
    }

    Variants {
        model: Quickshell.screens
        delegate: CanvasIcons {
            required property var modelData
            screen: modelData
        }
    }

    // bookmark landmarks on the Background layer — under the windows
    Variants {
        model: Quickshell.screens
        delegate: CanvasBookmarks {
            required property var modelData
            screen: modelData
        }
    }

    // declared after the strip so the morphed panel raises over it
    Variants {
        model: Quickshell.screens
        delegate: DriftwmPanel {
            required property var modelData
            screen: modelData
        }
    }

    // Keybind entry point (mod+grave): open on the monitor the user is on.
    IpcHandler {
        target: "driftwmPanel"

        function toggle(): void {
            ToolPanelState.toggle(DriftwmState.activeOutput?.name ?? "");
        }
        function open(): void {
            ToolPanelState.open(DriftwmState.activeOutput?.name ?? "");
        }
        function close(): void {
            ToolPanelState.close();
        }
    }
}
