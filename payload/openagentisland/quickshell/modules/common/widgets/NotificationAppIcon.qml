import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import Qt5Compat.GraphicalEffects
import QtQuick
import Quickshell
import Quickshell.Widgets
import Quickshell.Services.Notifications

MaterialShape { // App icon
    id: root
    property var appIcon: ""
    property string appName: ""
    property var summary: ""
    property var urgency: NotificationUrgency.Normal
    property bool isUrgent: urgency === NotificationUrgency.Critical
    property var image: ""
    property real materialIconScale: 0.57
    property real appIconScale: 0.8
    property real smallAppIconScale: 0.49
    property real materialIconSize: implicitSize * materialIconScale
    property real appIconSize: implicitSize * appIconScale
    property real smallAppIconSize: implicitSize * smallAppIconScale

    implicitSize: 38 * scale
    property list<var> urgentShapes: [
        MaterialShape.Shape.VerySunny,
        MaterialShape.Shape.SoftBurst,
    ]
    shape: isUrgent ? urgentShapes[Math.floor(Math.random() * urgentShapes.length)] : MaterialShape.Shape.Circle

    color: isUrgent ? Appearance.colors.colPrimaryContainer : Appearance.colors.colSecondaryContainer

    // Icon name resolution: the client-provided icon first, then the app's
    // desktop entry (many clients send no icon but a recognisable app name).
    readonly property string resolvedIconName: {
        if (root.appIcon && root.appIcon.length > 0)
            return root.appIcon;
        if (!root.appName || root.appName.length === 0)
            return "";
        const entry = DesktopEntries.heuristicLookup(root.appName);
        return entry?.icon ?? "";
    }

    // Single-letter monogram for notifications with no resolvable icon:
    // first alphanumeric character of the app name (or summary).
    readonly property string monogram: {
        const src = (root.appName && root.appName.length > 0) ? root.appName : (root.summary || "");
        for (let i = 0; i < src.length; i++) {
            const ch = src.charAt(i);
            if (/[a-zA-Z0-9]/.test(ch))
                return ch.toUpperCase();
        }
        return "";
    }

    // -- no image, resolvable icon: theme icon with a monogram underneath --
    Loader {
        active: root.image == "" && root.resolvedIconName.length > 0
        anchors.centerIn: parent
        sourceComponent: Item {
            implicitWidth: root.appIconSize
            implicitHeight: root.appIconSize

            IconImage {
                id: appIconImage
                anchors.fill: parent
                asynchronous: true
                visible: status === Image.Ready
                source: Quickshell.iconPath(root.resolvedIconName, "image-missing")
            }
            Text {
                anchors.centerIn: parent
                visible: appIconImage.status !== Image.Ready && root.monogram.length > 0
                text: root.monogram
                font.pixelSize: root.appIconSize * 0.45
                font.weight: Font.DemiBold
                font.family: Appearance?.font.family.main ?? "sans-serif"
                color: root.isUrgent ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSecondaryContainer
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
        }
    }

    // -- no image, no resolvable icon: monogram (or a plain bell) --
    Loader {
        active: root.image == "" && root.resolvedIconName.length == 0
        anchors.fill: parent
        sourceComponent: Item {
            anchors.fill: parent

            Text {
                anchors.centerIn: parent
                visible: root.monogram.length > 0
                text: root.monogram
                font.pixelSize: root.implicitSize * 0.42
                font.weight: Font.DemiBold
                font.family: Appearance?.font.family.main ?? "sans-serif"
                color: root.isUrgent ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSecondaryContainer
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
            MaterialSymbol {
                anchors.centerIn: parent
                visible: root.monogram.length == 0
                iconSize: root.materialIconSize
                color: root.isUrgent ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSecondaryContainer
                text: "notifications"
            }
        }
    }

    // -- notification image with a small app icon badge --
    Loader {
        id: notifImageLoader
        active: root.image != ""
        anchors.fill: parent
        sourceComponent: Item {
            anchors.fill: parent
            StyledImage {
                id: notifImage
                anchors.fill: parent
                readonly property int size: parent.width

                source: root.image
                fillMode: Image.PreserveAspectCrop
                cache: false
                antialiasing: true
                asynchronous: true

                layer.enabled: true
                layer.effect: OpacityMask {
                    maskSource: Rectangle {
                        width: notifImage.size
                        height: notifImage.size
                        radius: Appearance.rounding.full
                    }
                }
            }
            Loader {
                id: notifImageAppIconLoader
                active: root.appIcon != ""
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                sourceComponent: IconImage {
                    implicitSize: root.smallAppIconSize
                    asynchronous: true
                    source: Quickshell.iconPath(root.appIcon, "image-missing")
                }
            }
        }
    }
}
