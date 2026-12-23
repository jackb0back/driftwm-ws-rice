import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var preset: app ? app.perfPreset : "frosted"
    readonly property bool frosted: app ? app.perfFrosted : true
    readonly property int shaderFps: app ? app.perfShaderFps : 30
    readonly property int blurRadius: app ? app.perfBlurRadius : 4
    readonly property real blurStrength: app ? app.perfBlurStrength : 0.9
    readonly property int blurFps: app ? app.perfBlurFps : 10
    readonly property string agentAnim: app ? app.perfAgentAnimations : "calm"

    function edit() {
        if (app)
            app.markCustom();
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: "Performance & frost"
            subtitle: "One settings file (~/.config/driftwm-rice/settings.json) drives both Quickshell configs and driftwm effects. Changes take effect live."
            badge: app ? app.formatPerfLabel() : ""
            badgeFg: Theme.accent
            badgeBg: Theme.accentSoft
            badgeBorder: Theme.accent
        }

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: contentCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: contentCol
                width: flick.width - 14
                spacing: 12

                Card {
                    Layout.fillWidth: true
                    title: "Presets"
                    subtitle: "Frosted is the default. Solid / Fast is one click for integrated or weak GPUs."

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        OptionCard {
                            Layout.fillWidth: true
                            title: "Frosted"
                            detail: "Blur + translucent frost over an animated shader background. Shader 30 fps · blur radius 4, strength 0.9, 10 fps · calm agent animations."
                            tag: "default"
                            selected: root.preset === "frosted"
                            onClicked: if (app) app.setPreset("frosted")
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Solid / Fast"
                            detail: "Opaque solid surfaces, frost off, shader slowed to 5 fps, blur 2 fps. Cool and low idle GPU cost."
                            selected: root.preset === "solid"
                            onClicked: if (app) app.setPreset("solid")
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Custom"
                            detail: "Tune each control below yourself."
                            selected: root.preset === "custom"
                            onClicked: if (app) app.setPreset("custom")
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Frosted glass & live controls"

                    ToggleRow {
                        Layout.fillWidth: true
                        title: "Frosted glass"
                        detail: root.frosted
                            ? "On — translucent frost surfaces with BackgroundEffect blur regions enabled in both QML configs."
                            : "Off — opaque solid #FF1E1F22 surfaces, no blur regions attached (Solid look)."
                        checked: root.frosted
                        onToggled: value => {
                            if (app) {
                                app.perfFrosted = value;
                                root.edit();
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.borderSoft
                    }

                    // shader fps
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        ColumnLayout {
                            Layout.preferredWidth: 210
                            spacing: 1
                            Text {
                                text: "Wallpaper shader animation"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }
                            Text {
                                text: "animate_fps · 0 = frozen/static"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }
                        Slider {
                            Layout.fillWidth: true
                            from: 0
                            to: 60
                            stepSize: 1
                            value: root.shaderFps
                            onValueChanged: {
                                const v = Math.round(value);
                                if (app && v !== app.perfShaderFps) {
                                    app.perfShaderFps = v;
                                    root.edit();
                                }
                            }
                        }
                        Text {
                            Layout.preferredWidth: 58
                            horizontalAlignment: Text.AlignRight
                            text: root.shaderFps + " fps"
                            color: Theme.accent
                            font.family: Theme.fontMono
                            font.pixelSize: 12
                        }
                    }

                    // blur fps
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        ColumnLayout {
                            Layout.preferredWidth: 210
                            spacing: 1
                            Text {
                                text: "Blur animation rate"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }
                            Text {
                                text: "animate_blur_fps"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }
                        Slider {
                            Layout.fillWidth: true
                            from: 0
                            to: 30
                            stepSize: 1
                            value: root.blurFps
                            onValueChanged: {
                                const v = Math.round(value);
                                if (app && v !== app.perfBlurFps) {
                                    app.perfBlurFps = v;
                                    root.edit();
                                }
                            }
                        }
                        Text {
                            Layout.preferredWidth: 58
                            horizontalAlignment: Text.AlignRight
                            text: root.blurFps + " fps"
                            color: Theme.accent
                            font.family: Theme.fontMono
                            font.pixelSize: 12
                        }
                    }

                    // blur radius
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        ColumnLayout {
                            Layout.preferredWidth: 210
                            spacing: 1
                            Text {
                                text: "Blur radius"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }
                            Text {
                                text: "blur_radius (1–8)"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }
                        Slider {
                            Layout.fillWidth: true
                            from: 1
                            to: 8
                            stepSize: 1
                            value: root.blurRadius
                            onValueChanged: {
                                const v = Math.round(value);
                                if (app && v !== app.perfBlurRadius) {
                                    app.perfBlurRadius = v;
                                    root.edit();
                                }
                            }
                        }
                        Text {
                            Layout.preferredWidth: 58
                            horizontalAlignment: Text.AlignRight
                            text: "" + root.blurRadius
                            color: Theme.accent
                            font.family: Theme.fontMono
                            font.pixelSize: 12
                        }
                    }

                    // blur strength
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        ColumnLayout {
                            Layout.preferredWidth: 210
                            spacing: 1
                            Text {
                                text: "Blur strength"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }
                            Text {
                                text: "blur_strength (0.0–1.0)"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }
                        Slider {
                            Layout.fillWidth: true
                            from: 0
                            to: 1
                            stepSize: 0.05
                            value: root.blurStrength
                            onValueChanged: {
                                const v = Math.round(value * 100) / 100;
                                if (app && Math.abs(v - app.perfBlurStrength) > 0.001) {
                                    app.perfBlurStrength = v;
                                    root.edit();
                                }
                            }
                        }
                        Text {
                            Layout.preferredWidth: 58
                            horizontalAlignment: Text.AlignRight
                            text: root.blurStrength.toFixed(2)
                            color: Theme.accent
                            font.family: Theme.fontMono
                            font.pixelSize: 12
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.borderSoft
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        ColumnLayout {
                            Layout.preferredWidth: 210
                            spacing: 1
                            Text {
                                text: "Agent animations"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }
                            Text {
                                text: "agentAnimations"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Calm"
                            detail: "Reduce motion and animation noise."
                            selected: root.agentAnim === "calm"
                            onClicked: {
                                if (app) {
                                    app.perfAgentAnimations = "calm";
                                    root.edit();
                                }
                            }
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Normal"
                            detail: "Full island animations."
                            selected: root.agentAnim === "normal"
                            onClicked: {
                                if (app) {
                                    app.perfAgentAnimations = "normal";
                                    root.edit();
                                }
                            }
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Apply & preview"
                    subtitle: "Writes ~/.config/driftwm-rice/settings.json with a backup and reloads live effects. Safe to press before installing to try a look."
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        AppButton {
                            text: app && app.inPreview ? "Applying..." : "Apply & preview"
                            bgColor: Theme.accentSoft
                            borderColor: Theme.accent
                            themeColor: Theme.accent
                            enabled: app && !app.engBusy
                            onClicked: if (app) app.applyPerformancePreview()
                        }
                        Text {
                            Layout.fillWidth: true
                            text: "Current: " + (root.frosted ? "Frosted glass on" : "Solid surfaces")
                                + " · shader " + root.shaderFps + " fps"
                                + " · blur r" + root.blurRadius + ", s" + root.blurStrength.toFixed(2) + ", " + root.blurFps + " fps"
                                + " · agents " + root.agentAnim
                            color: Theme.textMuted
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Measured cost note"
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: warnText.implicitHeight + 22
                        radius: 10
                        color: Theme.warnSoft
                        border.width: 1
                        border.color: Theme.warn
                        Text {
                            id: warnText
                            anchors.fill: parent
                            anchors.margins: 11
                            text: "On integrated/weak GPUs, frosted glass over an animated shader cost ~40-60% idle GPU on the dev laptop; on a discrete GPU it should be fine. If it feels heavy, switch to Solid/Fast or freeze the shader animation (fps 0)."
                            color: Theme.text
                            font.family: Theme.fontMain
                            font.pixelSize: 12
                            wrapMode: Text.WordWrap
                            lineHeight: 1.25
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            AppButton {
                text: "← Back"
                subtle: true
                enabled: app && !app.engBusy
                onClicked: if (app) app.page = "components"
            }
            Item { Layout.fillWidth: true }
            AppButton {
                text: "Review →"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                enabled: app && !app.engBusy
                onClicked: if (app) app.page = "review"
            }
        }
    }
}
