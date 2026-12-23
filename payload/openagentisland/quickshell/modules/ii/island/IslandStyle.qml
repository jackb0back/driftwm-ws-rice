pragma Singleton
import QtQuick
import Quickshell
import qs.modules.common

// Shared design tokens for all three floating islands, so left / notch / right
// stay visually consistent (geometry, solid space-black surface, accents).
Singleton {
    id: root

    // Geometry
    readonly property int margin: 4            // gap from the screen edge (top/left/right)
    readonly property int pillHeight: 36       // island height
    readonly property int hPadding: 10         // inner horizontal padding
    readonly property real radius: Appearance.rounding.full

    // Surface — dark frosted glass: the same near-black the islands used to
    // wear, translucent over a compositor blur. Each island window opts in
    // with `BackgroundEffect.blurRegion` (ext-background-effect-v1, which
    // driftwm implements for layer surfaces); the frost is masked to the
    // surface's own alpha, so rounded corners stay clean.
    //
    // Alpha matters: at ~80% the frost is invisible over the dark desktop —
    // ~62% keeps text readable while the blur clearly reads as glass. The
    // tint itself lives in Appearance.colors.colFrostSurface so popups and
    // tooltips can share the exact same glass.
    readonly property color pillColor: Appearance.colors.colFrostSurface
    // Frosted: translucent near-black over compositor blur; solid: opaque
    // #1E1F22 lifted tone so islands stay visible against dark wallpapers.
    readonly property color notchColor: RiceSettings.frostedGlass ? "#9E111113" : "#FF1E1F22"
    // Notch while a full surface is open: a bit more opaque so content stays
    // readable over bright backdrops — but still frosted (at 90% it read as
    // a solid black slab against the glassy collapsed state).
    readonly property color notchColorOpen: RiceSettings.frostedGlass ? "#CC0E0E10" : "#FF1E1F22"
    readonly property color pillBorder: Appearance.colors.colLayer0Border
    readonly property int borderWidth: 1

    // Content colors
    readonly property color textColor: "#FFFFFF"        // primary text / used indicators
    readonly property color subtextColor: "#9AA0AA"     // secondary text
    readonly property color accent: "#8AB4F8"           // blue tint (current workspace, highlights)
    readonly property real inactiveOpacity: 0.45        // unused / dim elements
}
