import QtQuick
import Quickshell
import Quickshell.Io

import qs.modules.common
import qs.modules.ii.background
import qs.modules.ii.bar
import qs.modules.ii.island
import qs.modules.ii.cheatsheet
import qs.modules.ii.dock
import qs.modules.ii.lock
import qs.modules.ii.mediaControls
import qs.modules.ii.notificationPopup
import qs.modules.ii.onScreenDisplay
import qs.modules.ii.onScreenKeyboard
import qs.modules.ii.overview
import qs.modules.ii.polkit
import qs.modules.ii.regionSelector
import qs.modules.ii.screenCorners
import qs.modules.ii.screenTranslator
import qs.modules.ii.sessionScreen
import qs.modules.ii.sidebarRight
import qs.modules.ii.overlay
import qs.modules.ii.verticalBar
import qs.modules.ii.wallpaperSelector
import qs.modules.ii.bottombar
import qs.modules.driftwm

Scope {
    id: root
    readonly property var dashboardTabs: ["widgets", "calendar", "weather", "stocks", "xr"]

    // Keybind/IPC opens target the monitor the pointer/focus is on (driftwm's
    // active output), not always the first screen. Falls back to the first
    // screen while driftwm state is not ready.
    function activeScreenName() {
        const active = DriftwmState.activeOutput?.name ?? "";
        if (active.length > 0)
            return active;
        return Quickshell.screens.length > 0 ? (Quickshell.screens[0].name ?? "") : "";
    }

    // OpenAgentIsland: the full-width Bar is gone for good — the floating
    // islands replaced it at the top, and the bottom bar (below) replaced both
    // it and the user's waybar at the bottom.
    // PanelLoader { extraCondition: !Config.options.bar.vertical && !Config.options.waybar.enable; component: Bar {} }
    // IslandLeft removed (rice): the clock merged into the notch, weather and
    // network moved into the right island's control group.
    PanelLoader { component: IslandNotch {} }
    PanelLoader { component: IslandRight {} }

    // The bottom bar (rice): three notch-styled islands replacing waybar.
    PanelLoader { component: BottomBar {} }

    // Media notch (rice): top-left, only while media plays; cava wave → player manager.
    PanelLoader { component: MediaNotch {} }
    PanelLoader { component: Background {} }
    PanelLoader { component: Cheatsheet {} }
    PanelLoader { extraCondition: Config.options.dock.enable; component: Dock {} }
    PanelLoader { component: Lock {} }
    PanelLoader { component: MediaControls {} }
    PanelLoader { component: NotificationPopup {} }
    // PanelLoader { component: OnScreenDisplay {} }
    PanelLoader { component: OnScreenKeyboard {} }
    PanelLoader { component: Overlay {} }
    PanelLoader { component: Overview {} }
    PanelLoader { component: Polkit {} }
    PanelLoader { component: RegionSelector {} }
    PanelLoader { component: ScreenCorners {} }
    PanelLoader { component: ScreenTranslator {} }
    PanelLoader { component: SessionScreen {} }
    PanelLoader { component: SidebarRight {} }
    PanelLoader { extraCondition: Config.options.bar.vertical; component: VerticalBar {} }
    PanelLoader { component: WallpaperSelector {} }

    // driftwm-ws companion surfaces — REMOVED from this shell: the workspace
    // sidebar, canvas icons/bookmarks, tool panel and command pallet are all
    // provided by the dedicated `qs -c driftwm-ws` daemon (this shell used to
    // carry pre-extraction copies, which rendered as duplicates). The
    // mod+grave / mod+x / mod+s / mod+alt+g binds point at that daemon now.

    IpcHandler {
        target: "notch"

        function toggle(): void {
            Island.toggle("dashboard", root.activeScreenName());
        }

        function open(surface: string): void {
            Island.open(surface, root.activeScreenName());
        }

        // Opens the dashboard surface directly to the named tab, e.g.
        // "notch openTab stocks". Falls back to the current tab on an
        // unrecognized name rather than silently no-opping.
        function openTab(name: string): void {
            const idx = root.dashboardTabs.indexOf((name || "").toLowerCase());
            if (idx !== -1)
                Persistent.states.dashboard.tabIndex = idx;
            Island.open("dashboard", root.activeScreenName());
        }

        // Same key opens/closes: if the dashboard is already open on this monitor
        // showing this tab, close the notch; otherwise open (or switch/move) to it.
        // Lets one keybind (e.g. "mod+k" → "notch toggleTab stocks") act as a real
        // toggle on the active monitor.
        function toggleTab(name: string): void {
            const screen = root.activeScreenName();
            const idx = root.dashboardTabs.indexOf((name || "").toLowerCase());
            const alreadyShowing = Island.openSurface === "dashboard"
                && Island.openScreen === screen
                && (idx === -1 || Persistent.states.dashboard.tabIndex === idx);
            if (alreadyShowing) {
                Island.close();
                return;
            }
            if (idx !== -1)
                Persistent.states.dashboard.tabIndex = idx;
            Island.open("dashboard", screen);
        }
    }
}
