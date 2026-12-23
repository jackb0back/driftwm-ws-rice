import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../theme"
import "../components"

Item {
    id: root
    property var app: null
    property bool active: false
    property string updateFilePath: ""

    readonly property var detect: app ? app.detectData : ({})
    readonly property bool installed: !!(app && app.installedMode)
    readonly property var deps: detect && detect.deps ? detect.deps : ({})
    readonly property var flatDeps: {
        const d = deps;
        if (!d || !d.groups)
            return [];
        const out = [];
        for (let i = 0; i < d.groups.length; i++) {
            const g = d.groups[i];
            const items = g.items || [];
            for (let j = 0; j < items.length; j++) {
                const it = items[j];
                out.push({
                    group: g.label || g.id || "",
                    id: it.id || "",
                    label: it.label || it.id || "",
                    installed: !!it.installed,
                    required: !!it.required,
                    installable: !!it.installable,
                    packages: it.packages || [],
                    note: it.note || ""
                });
            }
        }
        return out;
    }
    readonly property var missingRequired: deps.missingRequiredPackages || []
    readonly property var missingOptional: deps.missingOptionalPackages || []

    function formatBytes(b) {
        const n = Number(b);
        if (!isFinite(n) || n <= 0)
            return "unknown";
        return (n / 1073741824).toFixed(1) + " GB free";
    }

    function toolList() {
        const t = (detect && detect.tools) || {};
        const out = [];
        if (t.claude) out.push("Claude Code");
        if (t.opencode) out.push("OpenCode");
        if (t.hermes) out.push("Hermes");
        if (t.cargo) out.push("cargo");
        if (t.pkexec) out.push("pkexec");
        return out.length > 0 ? out.join(", ") : "none detected";
    }

    onActiveChanged: {
        if (active && app && !app.inInstall && !app.inUpdate && !app.detecting)
            app.refreshDetect();
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: root.installed ? "driftwm-rice dashboard" : "Welcome to driftwm-rice"
            subtitle: root.installed
                ? "Installed v" + (root.detect.install && root.detect.install.riceVersion ? root.detect.install.riceVersion : "?")
                  + " — manage updates, rollback, or re-run setup."
                : "Turn this driftwm desktop into the complete rice: OpenAgentIsland shell, driftwm-ws plugin, config import, assets, performance presets and an updater."
            badge: root.installed ? ("installed v" + app.currentVersionLabel) : ""
            badgeFg: Theme.good
            badgeBg: Theme.goodSoft
            badgeBorder: Theme.good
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

                // ============================ INSTALLED DASHBOARD ============================
                Card {
                    visible: root.installed
                    Layout.fillWidth: true
                    title: "Updates"
                    subtitle: {
                        if (!root.app)
                            return "";
                        const chk = root.app.updCheck;
                        if (root.app.updCheckState === "checking")
                            return "Checking the release feed...";
                        if (root.app.updCheckState === "preparing")
                            return "Preparing the update...";
                        if (root.app.updCheckState === "available" && chk)
                            return "New version available: v" + chk.latestVersion + " (installed v" + chk.currentVersion + ")";
                        if (root.app.updCheckState === "uptodate" && chk)
                            return "You are up to date on v" + chk.currentVersion + (chk.checkedAt ? " · checked " + chk.checkedAt : "");
                        if (root.app.updCheckState === "skipped" && chk)
                            return "v" + chk.latestVersion + " is skipped; you are on v" + chk.currentVersion;
                        if (root.app.updCheckState === "error")
                            return root.app.updateError || "Update check failed";
                        return "Check the release feed for a newer rice version. Your settings and personal data are preserved.";
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        AppButton {
                            text: root.app && root.app.updCheckState === "checking" ? "Checking..." : "Check now"
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.checkForUpdates(true)
                        }

                        AppButton {
                            visible: root.app && root.app.updCheckState === "available"
                            text: "Update now"
                            bgColor: Theme.accentSoft
                            borderColor: Theme.accent
                            themeColor: Theme.accent
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.prepareUpdateLatest()
                        }

                        AppButton {
                            visible: root.app && root.app.updCheckState === "available" && root.app.updCheck
                            text: "Skip this version"
                            subtle: true
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.skipUpdate()
                        }

                        Item { Layout.fillWidth: true }
                        Badge {
                            visible: root.app && root.app.updCheckState === "available"
                            text: "update v" + (root.app && root.app.updCheck ? root.app.updCheck.latestVersion : "")
                            fg: Theme.accent
                            bg: Theme.accentSoft
                            borderColor: Theme.accent
                        }
                    }

                    Rectangle {
                        visible: root.app && root.app.updCheckState === "available" && root.app.updCheck && root.app.updCheck.notes
                        Layout.fillWidth: true
                        Layout.preferredHeight: notesText.implicitHeight + 22
                        radius: 10
                        color: Theme.bgSoft
                        border.width: 1
                        border.color: Theme.borderSoft

                        Text {
                            id: notesText
                            anchors.fill: parent
                            anchors.margins: 11
                            text: root.app && root.app.updCheck ? (root.app.updCheck.notes || "") : ""
                            color: Theme.textMuted
                            font.family: Theme.fontMain
                            font.pixelSize: 11
                            wrapMode: Text.WordWrap
                            clip: true
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        Text {
                            text: "Offline update:"
                            color: Theme.textMuted
                            font.family: Theme.fontMain
                            font.pixelSize: 12
                        }
                        TextField {
                            id: fileField
                            Layout.fillWidth: true
                            placeholderText: "/path/to/driftwm-rice-vX.Y.Z.tar.zst"
                            text: root.updateFilePath
                            color: Theme.text
                            placeholderTextColor: Theme.textDim
                            font.family: Theme.fontMono
                            font.pixelSize: 11
                            selectByMouse: true
                            onTextChanged: if (root.app) root.app.updateFilePath = text
                            background: Rectangle {
                                radius: 8
                                color: Theme.bgSoft
                                border.width: 1
                                border.color: fileField.activeFocus ? Theme.accent : Theme.border
                            }
                        }
                        AppButton {
                            text: "Update from file…"
                            enabled: root.app && !root.app.engBusy && fileField.text.trim().length > 0
                            onClicked: {
                                if (root.app)
                                    root.app.prepareUpdateFile(fileField.text);
                            }
                        }
                    }
                }

                // installed status + components
                RowLayout {
                    visible: root.installed
                    Layout.fillWidth: true
                    spacing: 12

                    Card {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignTop
                        title: "System"
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 5
                            Repeater {
                                model: [
                                    { k: "driftwm", v: (root.detect.driftwm && root.detect.driftwm.found) ? (root.detect.driftwm.path || "found") : "not found" },
                                    { k: "quickshell", v: (root.detect.quickshell && root.detect.quickshell.found) ? (root.detect.quickshell.version || root.detect.quickshell.path || "found") : "not found" },
                                    { k: "Wayland / IPC", v: (root.detect.wayland && root.detect.wayland.session) ? "running" : ((root.detect.wayland && root.detect.wayland.enabled === false) ? "headless / checks disabled" : "not detected") },
                                    { k: "arch family", v: root.detect.archFamily ? "yes (pacman)" : "no" },
                                    { k: "tools", v: root.toolList() },
                                    { k: "disk", v: root.detect.space ? root.formatBytes(root.detect.space.freeBytes) : "unknown" }
                                ]
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text {
                                        Layout.preferredWidth: 110
                                        text: modelData.k
                                        color: Theme.textMuted
                                        font.family: Theme.fontMain
                                        font.pixelSize: 11
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.v
                                        color: Theme.text
                                        font.family: Theme.fontMain
                                        font.pixelSize: 11
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    Card {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignTop
                        title: "Installed components"
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 5
                            Repeater {
                                model: [
                                    { k: "OpenAgentIsland", v: root.detect.install && root.detect.install.components ? root.detect.install.components.openagentisland : null },
                                    { k: "driftwm-ws plugin", v: root.detect.install && root.detect.install.components ? root.detect.install.components.driftwmWs : null },
                                    { k: "Rice assets", v: root.detect.install && root.detect.install.components ? root.detect.install.components.riceAssets : null },
                                    { k: "Agent bridge hooks", v: root.detect.install && root.detect.install.components ? root.detect.install.components.agentBridge : null },
                                    { k: "Side-button bridge", v: root.detect.install && root.detect.install.components ? root.detect.install.components.sideButtons : null },
                                    { k: "driftwm config", v: root.detect.install && root.detect.install.components ? root.detect.install.components.driftwmConfig : null }
                                ]
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text {
                                        Layout.preferredWidth: 130
                                        text: modelData.k
                                        color: Theme.textMuted
                                        font.family: Theme.fontMain
                                        font.pixelSize: 11
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: {
                                            const v = modelData.v;
                                            if (v === true) return "enabled";
                                            if (v === false) return "off";
                                            if (typeof v === "string") return v;
                                            if (v && typeof v === "object") {
                                                if (typeof v.enable === "boolean")
                                                    return v.enable ? "enabled" : "off";
                                            }
                                            return "—";
                                        }
                                        color: Theme.text
                                        font.family: Theme.fontMain
                                        font.pixelSize: 11
                                    }
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.detect.install && root.detect.install.installedAt
                                    ? "installed " + root.detect.install.installedAt
                                    : ""
                                color: Theme.textDim
                                font.family: Theme.fontMain
                                font.pixelSize: 10
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                }

                Card {
                    visible: root.installed
                    Layout.fillWidth: true
                    title: "Performance / frost settings"
                    subtitle: {
                        const s = root.detect.settings || {};
                        return "frostedGlass=" + (s.frostedGlass ? "on" : "off")
                            + " · shader " + (s.shaderAnimateFps !== undefined ? s.shaderAnimateFps : 30) + " fps"
                            + " · blur radius " + (s.blurRadius !== undefined ? s.blurRadius : 4)
                            + ", strength " + (s.blurStrength !== undefined ? s.blurStrength : 0.9)
                            + ", " + (s.blurFps !== undefined ? s.blurFps : 10) + " fps"
                            + " · agents " + (s.agentAnimations || "calm");
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        AppButton {
                            text: "Edit performance settings"
                            enabled: root.app && !root.app.engBusy
                            onClicked: {
                                if (root.app) {
                                    root.app.restartWizard();
                                    root.app.page = "performance";
                                }
                            }
                        }
                        AppButton {
                            text: "Customize / reinstall"
                            subtle: true
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.restartWizard()
                        }
                        Item { Layout.fillWidth: true }
                        AppButton {
                            text: "Rollback last install"
                            subtle: true
                            enabled: root.app && !root.app.engBusy
                            onClicked: if (root.app) root.app.rollbackNow("")
                        }
                    }
                    Text {
                        visible: root.app && root.app.rollbackMessage.length > 0
                        Layout.fillWidth: true
                        text: root.app ? root.app.rollbackMessage : ""
                        color: Theme.good
                        font.family: Theme.fontMain
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                    }
                }

                // ============================ FRESH WIZARD WELCOME ============================
                Card {
                    visible: !root.installed
                    Layout.fillWidth: true
                    title: "Preflight checks"
                    subtitle: root.detect && root.detect.isRoot
                        ? "Running as root is refused. Restart the installer as your normal user."
                        : "System, existing installs and dependency status detected before anything is changed."

                    GridLayout {
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: 16
                        rowSpacing: 7

                        Repeater {
                            model: [
                                {
                                    k: "Arch-family + pacman",
                                    ok: !!root.detect.archFamily,
                                    v: root.detect.archFamily ? "pacman detected" : "not Arch-family — package installs unavailable"
                                },
                                {
                                    k: "Not running as root",
                                    ok: root.detect && !root.detect.isRoot,
                                    v: (root.detect && root.detect.isRoot) ? "refused — run as a normal user" : "normal user"
                                },
                                {
                                    k: "driftwm",
                                    ok: !!(root.detect.driftwm && root.detect.driftwm.found),
                                    v: root.detect.driftwm && root.detect.driftwm.found
                                        ? ((root.detect.driftwm.configExists ? "config present: " : "no config yet: ") + (root.detect.driftwm.configPath || ""))
                                        : "not found in PATH — install driftwm first"
                                },
                                {
                                    k: "Wayland / driftwm IPC",
                                    ok: !!(root.detect.wayland && root.detect.wayland.session),
                                    v: root.detect.wayland && root.detect.wayland.session
                                        ? "live Wayland session"
                                        : ((root.detect.wayland && root.detect.wayland.enabled === false) ? "checks disabled (DRIFTWM_RICE_NO_WAYLAND=1)" : "session not detected")
                                },
                                {
                                    k: "Quickshell",
                                    ok: !!(root.detect.quickshell && root.detect.quickshell.found),
                                    v: root.detect.quickshell && root.detect.quickshell.found
                                        ? (root.detect.quickshell.version || root.detect.quickshell.path || "found")
                                        : "missing — run ./install.sh (bootstraps via pacman)"
                                },
                                {
                                    k: "Disk space",
                                    ok: !!(root.detect.space && Number(root.detect.space.freeBytes) > 300 * 1024 * 1024),
                                    v: root.detect.space ? root.formatBytes(root.detect.space.freeBytes) : "unknown"
                                }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 8
                                Rectangle {
                                    width: 16
                                    height: 16
                                    radius: 8
                                    color: modelData.ok ? Theme.goodSoft : Theme.warnSoft
                                    border.width: 1
                                    border.color: modelData.ok ? Theme.good : Theme.warn
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.ok ? "✓" : "!"
                                        color: modelData.ok ? Theme.good : Theme.warn
                                        font.pixelSize: 10
                                        font.weight: Font.Bold
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    Text {
                                        text: modelData.k
                                        color: Theme.text
                                        font.family: Theme.fontMain
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }
                                    Text {
                                        text: modelData.v
                                        color: Theme.textMuted
                                        font.family: Theme.fontMain
                                        font.pixelSize: 10
                                        Layout.fillWidth: true
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }
                    }
                }

                Card {
                    visible: !root.installed
                    Layout.fillWidth: true
                    title: "Existing installs"
                    subtitle: "What is already on this machine and what the installer will do with it."

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        Repeater {
                            model: {
                                const ex = (root.detect && root.detect.existing) || {};
                                const oai = ex.openagentisland || {};
                                const wsc = ex.driftwmWsConfig || {};
                                const wsb = ex.driftwmWsBinary || {};
                                const cfg = ex.driftwmConfig || {};
                                return [
                                    {
                                        k: "OpenAgentIsland config",
                                        v: oai.exists
                                            ? (oai.path || "") + (oai.symlink ? (" → symlink to " + (oai.target || "?")) : " (directory)") + " — will be backed up and replaced with a real directory"
                                            : (oai.path || "~/.config/quickshell/openagentisland") + " — fresh install"
                                    },
                                    {
                                        k: "driftwm-ws config / binary",
                                        v: (wsc.exists ? ("config " + (wsc.path || "") + (wsc.symlink ? " (symlink)" : "")) : "no config yet")
                                            + " · " + (wsb.exists ? ("binary " + (wsb.path || "")) : "no binary yet")
                                    },
                                    {
                                        k: "driftwm config",
                                        v: cfg.exists
                                            ? (cfg.path || "") + " — will be merged (or replaced / skipped per your choice), backup kept"
                                            : (cfg.path || "~/.config/driftwm/config.toml") + " — will be created from the rice config"
                                    },
                                    {
                                        k: "Backups",
                                        v: root.detect.space && root.detect.space.backupDir ? root.detect.space.backupDir : "~/.local/state/driftwm-rice/backups"
                                    }
                                ];
                            }
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 10
                                Text {
                                    Layout.preferredWidth: 160
                                    text: modelData.k
                                    color: Theme.textMuted
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.v
                                    color: Theme.text
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                Card {
                    visible: !root.installed
                    Layout.fillWidth: true
                    title: "Dependencies"
                    subtitle: {
                        if (root.missingRequired.length === 0)
                            return "All required dependencies are installed."
                        return "Missing required packages: " + root.missingRequired.join(", ");
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        Badge {
                            visible: root.missingRequired.length === 0
                            text: "required deps ok"
                            fg: Theme.good
                            bg: Theme.goodSoft
                            borderColor: Theme.good
                        }
                        Badge {
                            visible: root.missingRequired.length > 0
                            text: root.missingRequired.length + " missing required"
                            fg: Theme.warn
                            bg: Theme.warnSoft
                            borderColor: Theme.warn
                        }
                        Badge {
                            visible: root.missingOptional.length > 0
                            text: root.missingOptional.length + " missing optional"
                            fg: Theme.textMuted
                            bg: Theme.panelRaised
                        }
                        Item { Layout.fillWidth: true }
                        AppButton {
                            text: root.missingRequired.length > 0 ? "Install missing" : "Re-check deps"
                            enabled: root.app && !root.app.engBusy && root.missingRequired.length > 0
                            bgColor: Theme.accentSoft
                            borderColor: Theme.accent
                            themeColor: Theme.accent
                            onClicked: if (root.app) root.app.installMissingPackages()
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(depList.contentHeight, 190) + 16
                        radius: 10
                        color: Theme.bgSoft
                        border.width: 1
                        border.color: Theme.borderSoft

                        ListView {
                            id: depList
                            anchors.fill: parent
                            anchors.margins: 8
                            clip: true
                            spacing: 3
                            model: root.flatDeps
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                            delegate: RowLayout {
                                required property var modelData
                                width: depList.width - 14
                                spacing: 8
                                Rectangle {
                                    width: 8
                                    height: 8
                                    radius: 4
                                    color: modelData.installed ? Theme.good : (modelData.required ? Theme.warn : Theme.textDim)
                                }
                                Text {
                                    text: modelData.label
                                    color: modelData.installed ? Theme.text : Theme.textMuted
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                    Layout.preferredWidth: 210
                                    elide: Text.ElideRight
                                }
                                Text {
                                    text: modelData.group
                                    color: Theme.textDim
                                    font.family: Theme.fontMain
                                    font.pixelSize: 10
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                                Badge {
                                    visible: !modelData.installed
                                    text: modelData.required ? "required" : "optional"
                                    fg: modelData.required ? Theme.warn : Theme.textMuted
                                    bg: modelData.required ? Theme.warnSoft : Theme.panelRaised
                                    height: 18
                                }
                            }
                        }
                    }
                }

                Card {
                    visible: !root.installed
                    Layout.fillWidth: true
                    title: "What will be installed"
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        Repeater {
                            model: [
                                { t: "OpenAgentIsland shell", d: "Full Quickshell config, replacing any existing install (backed up; user calendars and unrelated illogical-impulse settings preserved)." },
                                { t: "driftwm-ws plugin", d: "Binary + Quickshell surfaces (workspace strip, tool panel/side notch, canvas icons, command pallet); preserves workspaces.json, pallet-commands.json and settings." },
                                { t: "Rice assets", d: "YAMIS icon theme, bundled fonts, helper scripts (qs-keep, driftwm-colorpick), base shader and default configs." },
                                { t: "driftwm config import", d: "Merge rice-owned bindings, effects, background shader, autostart and generic desktop rules into config.toml (existing differing binds reported, never silently overwritten)." },
                                { t: "Performance presets", d: "One settings file, ~/.config/driftwm-rice/settings.json, with Frosted (default) and Solid/Fast presets plus a live Frosted glass toggle." },
                                { t: "Installed runtime + updater", d: "Versioned runtime under ~/.local/share/driftwm-rice, launcher ~/.local/bin/driftwm-rice, update checks and offline tarball updates with rollback." }
                            ]
                            delegate: ColumnLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 1
                                Text {
                                    text: "• " + modelData.t
                                    color: Theme.text
                                    font.family: Theme.fontMain
                                    font.pixelSize: 12
                                    font.weight: Font.Medium
                                }
                                Text {
                                    text: modelData.d
                                    color: Theme.textMuted
                                    font.family: Theme.fontMain
                                    font.pixelSize: 11
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 12
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                Card {
                    visible: !root.installed
                    Layout.fillWidth: true
                    title: "Safety"
                    subtitle: "Nothing is changed until you press Install on the Review page. Every touched file is backed up under ~/.local/state/driftwm-rice/backups; a failed install or activation rolls back automatically, and the Finish page keeps a Rollback button. driftwm itself is never installed or upgraded."
                }
            }
        }

        // footer
        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            Text {
                visible: !!(root.detect && root.detect.wayland && root.detect.wayland.enabled === false)
                text: "Headless checks enabled (no Wayland session)"
                color: Theme.warn
                font.family: Theme.fontMain
                font.pixelSize: 11
            }
            Item { Layout.fillWidth: true }

            AppButton {
                visible: !root.installed
                text: root.app && root.app.detecting ? "Detecting..." : "Re-check"
                subtle: true
                enabled: root.app && !root.app.engBusy && !root.app.detecting
                onClicked: if (root.app) root.app.refreshDetect()
            }
            AppButton {
                visible: !root.installed
                text: "Continue →"
                bgColor: Theme.accentSoft
                borderColor: Theme.accent
                themeColor: Theme.accent
                enabled: root.app && !!root.app.detectData && !(root.detect && root.detect.isRoot)
                onClicked: if (root.app) root.app.page = "components"
            }
            AppButton {
                visible: root.installed
                text: "Close"
                subtle: true
                onClicked: Qt.quit()
            }
        }
    }
}
