import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false

    readonly property var tools: (app && app.detectData && app.detectData.tools) ? app.detectData.tools : ({})
    readonly property var planData: app ? app.planData : null
    readonly property var conflicts: (planData && planData.conflicts) ? planData.conflicts : []
    readonly property string diffText: (planData && planData.configDiff) ? planData.configDiff : ""

    function invalidatePreview() {
        if (app)
            app.planData = null;
    }

    function modeDetail(mode) {
        if (mode === "merge")
            return "Keep your existing config and merge rice-owned keys only (effects, background shader, rice + generic desktop keybindings, autostart, blur window rules). Existing differing bindings are reported as conflicts and left untouched.";
        if (mode === "replace")
            return "Replace config.toml with the shipped generic rice config. Your personal outputs, window rules and keybindings are backed up first, but must be re-added afterwards.";
        return "Leave driftwm config completely untouched. Performance settings are still written to settings.json, but driftwm effects/background fields are not changed.";
    }

    onActiveChanged: {
        if (active)
            invalidatePreview();
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: "Components"
            subtitle: "Choose what to install. Defaults match the full rice; nothing changes until Install on the Review page."
            badge: "step 2 of 4"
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
                    title: "Shell & plugin"
                    subtitle: "Both Quickshell configs are installed from the bundled payload."

                    ToggleRow {
                        Layout.fillWidth: true
                        title: "OpenAgentIsland shell"
                        detail: "Replaces ~/.config/quickshell/openagentisland with a real directory (any existing install/symlink is backed up first). Unrelated illogical-impulse settings and your calendars are preserved."
                        checked: app ? app.optOAI : true
                        onToggled: value => {
                            if (app) {
                                app.optOAI = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        title: "driftwm-ws plugin + Quickshell surfaces"
                        detail: "Installs driftwm-ws (binary + menu), the workspace strip, tool panel/side notch, canvas icons and command pallet. Your workspaces.json, pallet-commands.json and settings.json are never overwritten."
                        checked: app ? app.optWs : true
                        onToggled: value => {
                            if (app) {
                                app.optWs = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        visible: app && app.optWs
                        Text {
                            text: "driftwm-ws binary"
                            color: Theme.textMuted
                            font.family: Theme.fontMain
                            font.pixelSize: 12
                            Layout.preferredWidth: 140
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Auto"
                            detail: "Build with cargo if available, otherwise install the bundled binary."
                            selected: app && app.buildDriftwmWs === "auto"
                            onClicked: if (app) app.buildDriftwmWs = "auto"
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Bundled binary"
                            detail: "Fastest; no Rust toolchain needed."
                            selected: app && app.buildDriftwmWs === "binary"
                            onClicked: if (app) app.buildDriftwmWs = "binary"
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Source build"
                            detail: "cargo build --release from the bundled source."
                            selected: app && app.buildDriftwmWs === "source"
                            onClicked: if (app) app.buildDriftwmWs = "source"
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Rice assets"
                    subtitle: "Icons, fonts, helper scripts and the base shader."

                    ToggleRow {
                        Layout.fillWidth: true
                        title: "Install rice assets"
                        detail: "Master toggle for the bundled YAMIS icon theme, fonts, helper scripts and default shader."
                        checked: app ? app.optAssets : true
                        onToggled: value => {
                            if (app) {
                                app.optAssets = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optAssets
                        title: "YAMIS icon theme"
                        detail: "Install bundled YAMIS icons under ~/.local/share/icons/YAMIS and set [Icons] Theme=YAMIS in kdeglobals."
                        checked: app && app.optAssets && app.optIcons
                        onToggled: value => {
                            if (app) {
                                app.optAssets = true;
                                app.optIcons = value;
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optAssets
                        title: "Bundled fonts"
                        detail: "Install custom rice fonts (Google Sans Flex, JetBrains Mono NF, etc.) into ~/.local/share/fonts/driftwm-rice and refresh fontconfig."
                        checked: app && app.optAssets && app.optFonts
                        onToggled: value => {
                            if (app) {
                                app.optAssets = true;
                                app.optFonts = value;
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optAssets
                        title: "Helper scripts + shader"
                        detail: "Install qs-keep and driftwm-colorpick into ~/.local/bin, plus the base blobs shader for the surface background."
                        checked: app && app.optAssets && app.optScripts
                        onToggled: value => {
                            if (app) {
                                app.optAssets = true;
                                app.optScripts = value;
                            }
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "driftwm configuration"
                    subtitle: "How to handle ~/.config/driftwm/config.toml. A timestamped backup is always kept before edits."

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Merge"
                            detail: "Add rice + generic desktop bindings, effects, shader background, autostart and blur window rules; preserve your config."
                            tag: "recommended"
                            selected: app && app.optConfigMode === "merge"
                            onClicked: {
                                if (app) {
                                    app.optConfigMode = "merge";
                                    root.invalidatePreview();
                                }
                            }
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Replace"
                            detail: "Replace with the shipped generic rice config. Personal outputs/window rules/keybinds are backed up, not kept in the file."
                            selected: app && app.optConfigMode === "replace"
                            onClicked: {
                                if (app) {
                                    app.optConfigMode = "replace";
                                    root.invalidatePreview();
                                }
                            }
                        }
                        OptionCard {
                            Layout.fillWidth: true
                            title: "Skip"
                            detail: "Leave config.toml untouched. No effects, background, bindings or autostart changes."
                            selected: app && app.optConfigMode === "skip"
                            onClicked: {
                                if (app) {
                                    app.optConfigMode = "skip";
                                    root.invalidatePreview();
                                }
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.modeDetail(app ? app.optConfigMode : "merge")
                        color: Theme.textMuted
                        font.family: Theme.fontMain
                        font.pixelSize: 11
                        wrapMode: Text.WordWrap
                        lineHeight: 1.2
                    }

                    Rectangle {
                        visible: app && app.optConfigMode === "merge"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.borderSoft
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        visible: app && app.optConfigMode === "merge"
                        title: "Keybindings"
                        detail: "Add rice keybindings (pallet, tool panel, side notch, workspace nav/tile/scratch) and a small generic desktop set. Existing differing binds are reported as conflicts, never overwritten."
                        checked: app ? app.optKeybindings : true
                        onToggled: value => {
                            if (app) {
                                app.optKeybindings = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        visible: app && app.optConfigMode === "merge"
                        title: "Autostart qs-keep entries"
                        detail: "Add ~/.local/bin/qs-keep openagentisland & and ~/.local/bin/qs-keep driftwm-ws & (idempotent; existing entries kept)."
                        checked: app ? app.optAutostart : true
                        onToggled: value => {
                            if (app) {
                                app.optAutostart = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        visible: app && app.optConfigMode === "merge"
                        title: "Apply performance fields ([effects])"
                        detail: "Set blur_radius, blur_strength and animate_blur_fps in config.toml from the Performance page."
                        checked: app ? app.optApplyPerformance : true
                        onToggled: value => {
                            if (app) {
                                app.optApplyPerformance = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        visible: app && app.optConfigMode === "merge"
                        title: "Apply background shader ([background])"
                        detail: "Set type = \"shader\" and point path at ~/.config/driftwm-ws/generated/bg-boxes.glsl with animate_fps from Performance. Turn off to keep your wallpaper."
                        checked: app ? app.optApplyBackground : true
                        onToggled: value => {
                            if (app) {
                                app.optApplyBackground = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        visible: app && app.optConfigMode === "merge"
                        title: "Blur window rules"
                        detail: "Add [[window_rules]] blur = true for foot, kitty and zen (frosted windows)."
                        checked: app ? app.optBlurWindowRules : true
                        onToggled: value => {
                            if (app) {
                                app.optBlurWindowRules = value;
                                root.invalidatePreview();
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        visible: app && app.optConfigMode !== "skip"
                        AppButton {
                            text: app && app.planLoading ? "Computing..." : "Preview config diff"
                            enabled: app && !app.engBusy
                            onClicked: if (app) app.refreshPlan()
                        }
                        Text {
                            visible: app && app.planError.length > 0
                            Layout.fillWidth: true
                            text: app ? app.planError : ""
                            color: Theme.danger
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                        }
                        Item { Layout.fillWidth: true }
                        Badge {
                            visible: root.conflicts.length > 0
                            text: root.conflicts.length + " conflict(s)"
                            fg: Theme.warn
                            bg: Theme.warnSoft
                            borderColor: Theme.warn
                        }
                    }

                    Text {
                        visible: root.diffText.length === 0 && app && app.optConfigMode !== "skip"
                        Layout.fillWidth: true
                        text: "Click Preview config diff to see exactly what will be merged into ~/.config/driftwm/config.toml."
                        color: Theme.textDim
                        font.family: Theme.fontMain
                        font.pixelSize: 10
                        wrapMode: Text.WordWrap
                    }

                    LogConsole {
                        visible: root.diffText.length > 0 && app && app.optConfigMode !== "skip"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 180
                        lines: root.diffText.length > 0 ? root.diffText.split("\n") : []
                        autoScroll: false
                    }

                    ColumnLayout {
                        visible: root.conflicts.length > 0 && app && app.optConfigMode === "merge"
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            text: "Conflicts (existing user values will be kept):"
                            color: Theme.warn
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                        }
                        Repeater {
                            model: root.conflicts
                            delegate: Text {
                                required property var modelData
                                Layout.fillWidth: true
                                text: {
                                    if (modelData.type === "keybinding")
                                        return "• " + modelData.key + ": keeping " + JSON.stringify(modelData.existing) + " (rice ships " + JSON.stringify(modelData.shipped) + ")";
                                    if (modelData.type === "window_rule")
                                        return "• window rule for app_id=" + modelData.app_id + ": keeping existing rule";
                                    return "• " + JSON.stringify(modelData);
                                }
                                color: Theme.textMuted
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                wrapMode: Text.WrapAnywhere
                            }
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Agent bridge hooks"
                    subtitle: "Optional runtime + hooks connecting OpenAgentIsland to coding agents. Detected: "
                        + (root.tools.claude ? "Claude Code " : "")
                        + (root.tools.opencode ? "OpenCode " : "")
                        + (root.tools.hermes ? "Hermes " : "")
                        + ((!root.tools.claude && !root.tools.opencode && !root.tools.hermes) ? "none" : "")

                    ToggleRow {
                        Layout.fillWidth: true
                        title: "Install agent bridge hooks"
                        detail: "Install the shared bridge runtime under ~/.local/share/driftwm-rice/bridge (oai_hook.py supports Claude Code, OpenCode and Hermes-compatible hooks). External agent configs are backed up before any edit."
                        checked: app ? app.optBridge : false
                        onToggled: value => {
                            if (app)
                                app.optBridge = value;
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optBridge
                        title: "Claude Code"
                        detail: root.tools.claude
                            ? "Detected. Backs up ~/.claude/settings.json and enables island hooks via install-hooks.py (reversible)."
                            : "Claude Code not detected; still installs the hook entry if you use ~/.claude later."
                        checked: app && app.optBridge && app.bridgeClaude
                        onToggled: value => {
                            if (app)
                                app.bridgeClaude = value;
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optBridge
                        title: "OpenCode"
                        detail: root.tools.opencode
                            ? "Detected. Backs up ~/.config/opencode/plugin/oai-island.js and installs the island plugin."
                            : "OpenCode not detected; still installs the plugin file under ~/.config/opencode/plugin."
                        checked: app && app.optBridge && app.bridgeOpencode
                        onToggled: value => {
                            if (app)
                                app.bridgeOpencode = value;
                        }
                    }

                    ToggleRow {
                        Layout.fillWidth: true
                        enabled: app && app.optBridge
                        title: "Hermes-compatible runtime"
                        detail: root.tools.hermes
                            ? "Detected. oai_hook.py already supports Hermes event names; existing Hermes hook config is never clobbered."
                            : "Hermes not detected; installs the hook runtime only (no config to edit)."
                        checked: app && app.optBridge && app.bridgeHermes
                        onToggled: value => {
                            if (app)
                                app.bridgeHermes = value;
                        }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    title: "Mouse side-button bridge (optional)"
                    ToggleRow {
                        Layout.fillWidth: true
                        title: "Install side-button bridge"
                        detail: "Unchecked by default. Installs driftwm-ws-buttons, a long-running evdev/uinput bridge for mouse side buttons. Requires your user in the input group and a writable /dev/uinput; back/forward bindings otherwise stay unset."
                        checked: app ? app.optSideButtons : false
                        onToggled: value => {
                            if (app)
                                app.optSideButtons = value;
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
                onClicked: if (app) app.page = "welcome"
            }
            Item { Layout.fillWidth: true }
            Text {
                text: "Tip: conflicts are never overwritten silently."
                color: Theme.textDim
                font.family: Theme.fontMain
                font.pixelSize: 11
            }
            AppButton {
                text: "Continue →"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                enabled: app && !app.engBusy
                onClicked: if (app) app.page = "performance"
            }
        }
    }
}
