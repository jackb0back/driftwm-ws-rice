pragma ComponentBehavior: Bound
import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Wayland

// Rich hover tooltip anchored directly BELOW an item. Loader-based (crash-safe:
// an always-mapped PopupWindow can trigger a Wayland popup protocol error). The
// content is provided as a `contentComponent` and instantiated fresh inside each
// popup (no shared-item reparenting, which was rendering empty boxes). A keep-alive
// timer holds the window open through the slide+fade exit. Drive `shouldShow` from
// a HoverHandler.
Item {
    id: root
    property Item anchorItem
    // Bind `iconHovered || popupHovered` so interactive popdowns stay open
    // while the pointer is inside them. popupHovered is driven from inside
    // the popup component (its HoverHandler's id isn't visible out here).
    property bool shouldShow: false
    property bool popupHovered: false
    property Component contentComponent
    property real padding: 12
    property real gap: 8

    property bool alive: false
    onShouldShowChanged: {
        if (shouldShow) {
            hideTimer.stop();
            alive = true;
        } else {
            hideTimer.restart();
        }
    }
    Timer {
        id: hideTimer
        interval: 220
        onTriggered: root.alive = false
    }

    Loader {
        active: root.alive && !!root.anchorItem
        sourceComponent: PopupWindow {
            visible: true
            color: "transparent"
            // Frosted glass popdown, matching the islands.
            BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? popupBlurRegion : null
            Region { id: popupBlurRegion; item: bg }
            anchor {
                window: root.anchorItem.QsWindow.window
                item: root.anchorItem
                edges: Edges.Bottom
                gravity: Edges.Bottom
            }
            implicitWidth: bg.implicitWidth
            implicitHeight: bg.implicitHeight + root.gap

            Rectangle {
                id: bg
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                radius: 16
                // popdowns are xdg popups — no compositor frost for them yet,
                // so they wear the near-opaque glass instead of the tint
                color: Appearance.colors.colFrostSurfaceSolid
                border.width: IslandStyle.borderWidth
                border.color: IslandStyle.pillBorder
                implicitWidth: (contentLoader.item ? contentLoader.item.implicitWidth : 0) + root.padding * 2
                implicitHeight: (contentLoader.item ? contentLoader.item.implicitHeight : 0) + root.padding * 2

                Loader {
                    id: contentLoader
                    anchors.centerIn: parent
                    sourceComponent: root.contentComponent
                }

                // Slide in from the right + fade. Behaviors only fire on changes AFTER
                // construction, so kick the first change via Qt.callLater.
                opacity: 0
                property real slideX: 16
                transform: Translate { x: bg.slideX }
                Behavior on opacity {
                    NumberAnimation { duration: 165; easing.type: Easing.OutCubic }
                }
                Behavior on slideX {
                    NumberAnimation { duration: 165; easing.type: Easing.OutCubic }
                }
                function sync() {
                    // small debounce: crossing the icon→popup gap dips both
                    // hovers for a frame; don't start the fade for that
                    if (root.shouldShow) {
                        hideSync.stop();
                        bg.opacity = 1;
                        bg.slideX = 0;
                    } else {
                        hideSync.restart();
                    }
                }
                Timer {
                    id: hideSync
                    interval: 120
                    onTriggered: {
                        bg.opacity = 0;
                        bg.slideX = 16;
                    }
                }
                Component.onCompleted: Qt.callLater(bg.sync)
                Connections {
                    target: root
                    function onShouldShowChanged() { bg.sync(); }
                }

                // lets popdowns with interactive content keep themselves open
                HoverHandler {
                    id: bgHover
                    onHoveredChanged: root.popupHovered = hovered
                }
            }
        }
    }
}
