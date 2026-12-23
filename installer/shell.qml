//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "theme"
import "components"
import "pages"

ShellRoot {
    id: root

    readonly property string appRoot: {
        const envRoot = Quickshell.env("DRIFTWM_RICE_APP_ROOT");
        if (envRoot && envRoot.length > 0)
            return envRoot;
        return Quickshell.shellPath("..");
    }
    readonly property bool forcedWizardInit: {
        const v = Quickshell.env("DRIFTWM_RICE_FORCE_WIZARD");
        return v !== undefined && v !== null && ("" + v) !== "" && ("" + v) !== "0";
    }
    readonly property bool autoUpdateCheck: {
        const v = Quickshell.env("DRIFTWM_RICE_NO_UPDATE_CHECK");
        return !(v !== undefined && v !== null && ("" + v) === "1");
    }

    // ---- detect / navigation state ---------------------------------------
    property var detectData: ({})
    property string detectError: ""
    property bool detecting: false
    property bool defaultsApplied: false
    property bool settingsLoaded: false
    property bool installedMode: false
    property bool autoChecked: false
    property string page: "welcome"
    property bool autoInstallPending: false
    property bool autoUpdatePending: false
    property bool inInstall: false
    property bool inUpdate: false
    property bool inPreview: false
    property string toastText: ""
    property string installError: ""
    property string updateError: ""
    property string rollbackMessage: ""
    property var installResult: null
    property var updateResult: null
    property var stagedUpdate: null
    property var planData: null
    property string planError: ""
    property bool planLoading: false
    property var progressRows: []
    property var logLines: []
    property var updateDevice: ""
    property string updateFilePath: ""
    readonly property bool engBusy: eng.busy

    // ---- update check state ----------------------------------------------
    property string updCheckState: "idle" // idle|checking|available|uptodate|skipped|error|preparing
    property var updCheck: null

    // ---- install options state -------------------------------------------
    property bool optOAI: true
    property bool optWs: true
    property bool optAssets: true
    property bool optIcons: true
    property bool optFonts: true
    property bool optScripts: true
    property bool optBridge: false
    property bool bridgeClaude: false
    property bool bridgeOpencode: false
    property bool bridgeHermes: false
    property bool optSideButtons: false
    property bool optPerformance: true
    property bool optRuntime: true
    property string optConfigMode: "merge"
    property bool optApplyPerformance: true
    property bool optApplyBackground: true
    property bool optKeybindings: true
    property bool optAutostart: true
    property bool optBlurWindowRules: true
    property string buildDriftwmWs: "auto"

    // ---- performance state ------------------------------------------------
    property string perfPreset: "frosted"
    property bool perfFrosted: true
    property int perfShaderFps: 30
    property int perfBlurRadius: 4
    property real perfBlurStrength: 0.9
    property int perfBlurFps: 10
    property string perfAgentAnimations: "calm"

    readonly property var wizardSteps: [
        { key: "welcome", label: "Welcome" },
        { key: "components", label: "Components" },
        { key: "performance", label: "Performance" },
        { key: "review", label: "Review" },
        { key: "install", label: "Install" },
        { key: "finish", label: "Finish" }
    ]
    readonly property var installedSteps: [
        { key: "welcome", label: "Dashboard" },
        { key: "whatsnew", label: "What's new" },
        { key: "applyupdate", label: "Update" },
        { key: "updatedone", label: "Done" }
    ]
    readonly property var sidebarSteps: installedMode ? installedSteps : wizardSteps
    readonly property string sidebarCurrent: {
        if (!installedMode)
            return page;
        if (page === "welcome" || page === "whatsnew" || page === "applyupdate" || page === "updatedone")
            return page;
        return "welcome";
    }
    readonly property bool sidebarAllowNavigate: !eng.busy && !inInstall && !inUpdate

    readonly property string installedVersion: (detectData && detectData.install && detectData.install.riceVersion) ? detectData.install.riceVersion : ""
    readonly property string currentVersionLabel: installedVersion.length > 0 ? installedVersion : "not installed"
    readonly property var installedComponents: (detectData && detectData.install && detectData.install.components) ? detectData.install.components : ({})

    // ---- helpers ----------------------------------------------------------
    function toast(msg) {
        root.toastText = msg;
        toastTimer.restart();
    }

    function firstStderr(text) {
        if (!text)
            return "";
        const lines = ("" + text).trim().split("\n").filter(l => l.trim().length > 0);
        for (let i = lines.length - 1; i >= 0; i--) {
            if (lines[i].indexOf("driftwm-rice:") >= 0 || lines[i].indexOf("error") >= 0)
                return lines[i].replace(/^driftwm-rice:\s*/, "");
        }
        return lines.length > 0 ? lines[lines.length - 1] : "";
    }

    function formatPerfLabel() {
        if (perfPreset === "frosted")
            return "Frosted";
        if (perfPreset === "solid")
            return "Solid / Fast";
        return "Custom";
    }

    function setPreset(name) {
        perfPreset = name;
        if (name === "frosted") {
            perfFrosted = true;
            perfShaderFps = 30;
            perfBlurRadius = 4;
            perfBlurStrength = 0.9;
            perfBlurFps = 10;
            perfAgentAnimations = "calm";
        } else if (name === "solid") {
            perfFrosted = false;
            perfShaderFps = 5;
            perfBlurRadius = 4;
            perfBlurStrength = 0.9;
            perfBlurFps = 2;
            perfAgentAnimations = "calm";
        }
    }

    function markCustom() {
        if (perfPreset !== "custom")
            perfPreset = "custom";
    }

    function loadSettings(s) {
        if (!s || typeof s !== "object")
            return;
        perfFrosted = s.frostedGlass !== undefined ? !!s.frostedGlass : true;
        perfShaderFps = Number.isFinite(Number(s.shaderAnimateFps)) ? Number(s.shaderAnimateFps) : 30;
        perfBlurRadius = Number.isFinite(Number(s.blurRadius)) ? Number(s.blurRadius) : 4;
        perfBlurStrength = Number.isFinite(Number(s.blurStrength)) ? Number(s.blurStrength) : 0.9;
        perfBlurFps = Number.isFinite(Number(s.blurFps)) ? Number(s.blurFps) : 10;
        perfAgentAnimations = s.agentAnimations === "normal" ? "normal" : "calm";
        perfPreset = (perfFrosted && perfShaderFps === 30 && perfBlurRadius === 4 && Math.abs(perfBlurStrength - 0.9) < 0.001 && perfBlurFps === 10 && perfAgentAnimations === "calm") ? "frosted"
            : (!perfFrosted && perfShaderFps === 5 && perfBlurRadius === 4 && Math.abs(perfBlurStrength - 0.9) < 0.001 && perfBlurFps === 2 && perfAgentAnimations === "calm") ? "solid"
            : "custom";
    }

    function applyComponents(comps) {
        if (!comps)
            return;
        if (comps.openagentisland !== undefined) optOAI = !!comps.openagentisland;
        if (comps.driftwmWs !== undefined) optWs = !!comps.driftwmWs;
        if (comps.riceAssets !== undefined) optAssets = !!comps.riceAssets;
        if (comps.icons !== undefined) optIcons = !!comps.icons;
        if (comps.fonts !== undefined) optFonts = !!comps.fonts;
        if (comps.scripts !== undefined) optScripts = !!comps.scripts;
        if (comps.sideButtons !== undefined) optSideButtons = !!comps.sideButtons;
        if (comps.performance !== undefined) optPerformance = !!comps.performance;
        if (comps.runtime !== undefined) optRuntime = !!comps.runtime;
        if (typeof comps.driftwmConfig === "string") optConfigMode = comps.driftwmConfig;
        if (comps.agentBridge !== undefined) {
            const b = comps.agentBridge;
            if (typeof b === "object" && b !== null) {
                optBridge = !!b.enable;
                bridgeClaude = !!b.claude;
                bridgeOpencode = !!b.opencode;
                bridgeHermes = !!b.hermes;
            } else {
                optBridge = !!b;
            }
        }
    }

    function applyConfig(cfg) {
        if (!cfg || typeof cfg !== "object")
            return;
        if (cfg.applyPerformance !== undefined) optApplyPerformance = !!cfg.applyPerformance;
        if (cfg.applyBackground !== undefined) optApplyBackground = !!cfg.applyBackground;
        if (cfg.keybindings !== undefined) optKeybindings = !!cfg.keybindings;
        if (cfg.autostart !== undefined) optAutostart = !!cfg.autostart;
        if (cfg.blurWindowRules !== undefined) optBlurWindowRules = !!cfg.blurWindowRules;
    }

    function applyDetectDefaults(data) {
        if (!defaultsApplied) {
            defaultsApplied = true;
            const tools = data.tools || {};
            optBridge = !!(tools.claude || tools.opencode || tools.hermes);
            bridgeClaude = !!tools.claude;
            bridgeOpencode = !!tools.opencode;
            bridgeHermes = !!tools.hermes;
            if (data.installed) {
                applyComponents(data.install.components);
                applyConfig(data.install.config);
            }
        }
        if (!settingsLoaded) {
            settingsLoaded = true;
            if (data.installed && data.settings)
                loadSettings(data.settings);
        }
    }

    function perfObject() {
        return {
            preset: perfPreset,
            frostedGlass: perfFrosted,
            shaderAnimateFps: perfShaderFps,
            blurRadius: perfBlurRadius,
            blurStrength: perfBlurStrength,
            blurFps: perfBlurFps,
            agentAnimations: perfAgentAnimations
        };
    }

    function buildOptions() {
        return {
            components: {
                openagentisland: optOAI,
                driftwmWs: optWs,
                riceAssets: optAssets,
                icons: optAssets && optIcons,
                fonts: optAssets && optFonts,
                scripts: optAssets && optScripts,
                driftwmConfig: optConfigMode,
                agentBridge: {
                    enable: optBridge,
                    claude: optBridge && bridgeClaude,
                    opencode: optBridge && bridgeOpencode,
                    hermes: optBridge && bridgeHermes
                },
                sideButtons: optSideButtons,
                performance: optPerformance,
                runtime: optRuntime
            },
            config: {
                applyPerformance: optApplyPerformance,
                applyBackground: optApplyBackground,
                keybindings: optKeybindings,
                autostart: optAutostart,
                blurWindowRules: optBlurWindowRules,
                overwriteConflicts: []
            },
            performance: perfObject(),
            buildDriftwmWs: buildDriftwmWs,
            reload: true
        };
    }

    // ---- engine event plumbing -------------------------------------------
    function appendLog(level, message) {
        let prefix = "[INFO]";
        if (level === "warning")
            prefix = "[WARNING]";
        else if (level === "error")
            prefix = "[ERROR]";
        else if (level === "success")
            prefix = "[SUCCESS]";
        const lines = root.logLines.slice();
        lines.push(prefix + " " + (message === undefined || message === null ? "" : ("" + message)));
        while (lines.length > 500)
            lines.shift();
        root.logLines = lines;
    }

    function updateProgress(e) {
        const step = e.step || "step";
        const rows = root.progressRows.slice();
        let found = -1;
        for (let i = 0; i < rows.length; i++) {
            if (rows[i].step === step) {
                found = i;
                break;
            }
        }
        const row = {
            step: step,
            message: e.message || "",
            status: e.status || "running",
            pct: e.pct !== undefined ? e.pct : (rows[found] ? rows[found].pct : null)
        };
        if (found >= 0)
            rows[found] = row;
        else
            rows.push(row);
        root.progressRows = rows;
    }

    function handleEngineEvent(e) {
        if (!e || !e.event)
            return;
        if (e.event === "progress")
            updateProgress(e);
        else if (e.event === "log")
            appendLog(e.level || "info", e.message || "");
        // result events are delivered through onDone
    }

    // ---- detect / update check -------------------------------------------
    function refreshDetect(callback) {
        if (eng.busy)
            return false;
        detecting = true;
        detectError = "";
        return eng.run(["detect"], {
            onDone: function(code, data, stderr) {
                root.detecting = false;
                if (code === 0 && data && typeof data === "object") {
                    root.detectData = data;
                    root.applyDetectDefaults(data);
                    root.installedMode = !!(data.installed && !root.forcedWizardInit && !root.forcedWizardRuntime);
                    if (callback)
                        callback(true, data);
                    if (root.installedMode && root.autoUpdateCheck && !root.autoChecked) {
                        root.autoChecked = true;
                        Qt.callLater(function() { root.checkForUpdates(false); });
                    }
                } else {
                    root.detectError = root.firstStderr(stderr) || "detect failed";
                    if (callback)
                        callback(false, null);
                }
            }
        });
    }

    property bool forcedWizardRuntime: false

    function checkForUpdates(manual) {
        if (eng.busy) {
            if (manual)
                toast("Another operation is running — try again in a moment");
            return false;
        }
        updCheckState = "checking";
        updateError = "";
        return eng.run(["check-update"], {
            onDone: function(code, data, stderr) {
                if (code === 0 && data && typeof data === "object") {
                    root.updCheck = data;
                    if (!data.ok) {
                        root.updCheckState = "error";
                        root.updateError = data.error || "update check failed";
                    } else if (data.available) {
                        root.updCheckState = "available";
                    } else if (data.skipped) {
                        root.updCheckState = "skipped";
                    } else {
                        root.updCheckState = "uptodate";
                    }
                } else {
                    root.updCheckState = "error";
                    root.updateError = root.firstStderr(stderr) || "update check failed";
                }
                if (manual) {
                    if (root.updCheckState === "available")
                        toast("Update available: v" + (root.updCheck ? root.updCheck.latestVersion : ""));
                    else if (root.updCheckState === "uptodate")
                        toast("driftwm-rice is up to date");
                    else if (root.updCheckState === "skipped")
                        toast("Update v" + (root.updCheck ? root.updCheck.latestVersion : "") + " is skipped");
                    else
                        toast("Update check unavailable: " + root.updateError);
                }
            }
        });
    }

    function skipUpdate() {
        if (eng.busy || !updCheck || !updCheck.latestVersion)
            return;
        const v = updCheck.latestVersion;
        eng.run(["skip-update", "--version", "" + v], {
            onDone: function(code, data, stderr) {
                if (code === 0 && data && data.ok) {
                    root.updCheck.available = false;
                    root.updCheck.skipped = true;
                    root.updCheck.state = "skipped";
                    root.updCheckState = "skipped";
                    toast("Skipped update v" + v);
                } else {
                    toast("Could not skip version");
                }
            }
        });
    }

    // ---- install ----------------------------------------------------------
    function startInstall() {
        if (eng.busy || inInstall)
            return;
        installError = "";
        installResult = null;
        progressRows = [];
        logLines = [];
        inInstall = true;
        page = "install";
        autoInstallPending = true;
    }

    function executeInstall() {
        if (eng.busy || !inInstall)
            return;
        installError = "";
        installResult = null;
        eng.run(["install", "--options", JSON.stringify(buildOptions())], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                root.inInstall = false;
                if (code === 0 && data && data.ok) {
                    root.installResult = data;
                    root.installError = "";
                    root.toast("Installed driftwm-rice v" + (data.riceVersion || ""));
                    root.page = "finish";
                } else {
                    root.installError = (data && data.error) ? data.error : (root.firstStderr(stderr) || "Installation failed");
                    root.appendLog("error", root.installError);
                }
            }
        });
    }

    function retryInstall() {
        if (eng.busy)
            return;
        installError = "";
        progressRows = [];
        logLines = [];
        inInstall = true;
        Qt.callLater(function() { root.executeInstall(); });
    }

    function cancelInstall() {
        if (inInstall && eng.busy) {
            // The engine restores its backup synchronously on failure; let the
            // process finish or wait for the failure page. Do not kill mid-write.
            toast("Installation is running — wait for it to finish or fail and roll back");
            return;
        }
        if (page === "install") {
            page = "review";
        }
    }

    function refreshPlan() {
        if (eng.busy) {
            planError = "Another operation is running — try again";
            return;
        }
        planLoading = true;
        planError = "";
        planData = null;
        eng.run(["plan", "--options", JSON.stringify(buildOptions())], {
            onDone: function(code, data, stderr) {
                root.planLoading = false;
                if (code === 0 && data && typeof data === "object") {
                    root.planData = data;
                    root.planError = "";
                } else {
                    root.planError = root.firstStderr(stderr) || "could not compute plan";
                }
            }
        });
    }

    // ---- performance preview ---------------------------------------------
    function applyPerformancePreview() {
        if (eng.busy)
            return;
        inPreview = true;
        progressRows = [];
        logLines = [];
        eng.run(["apply-performance", "--settings", JSON.stringify({ performance: perfObject() })], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                root.inPreview = false;
                if (code === 0 && data && data.ok) {
                    const p = data.preset ? data.preset : root.formatPerfLabel();
                    root.toast("Performance applied & previewed (" + p + ")");
                    if (data.settings)
                        root.loadSettings(data.settings);
                } else {
                    const msg = (data && data.error) ? data.error : (root.firstStderr(stderr) || "performance apply failed");
                    root.appendLog("error", msg);
                    root.toast("Performance apply failed: " + msg);
                }
            }
        });
    }

    // ---- packages ---------------------------------------------------------
    function installMissingPackages() {
        if (eng.busy || !detectData || !detectData.deps)
            return;
        const pkgs = detectData.deps.missingRequiredPackages || [];
        if (pkgs.length === 0) {
            toast("Required packages are already installed");
            return;
        }
        progressRows = [];
        logLines = [];
        eng.run(["install-packages", "--packages", pkgs.join(" ")], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                if (code === 0 && data && data.ok) {
                    root.toast("Packages installed");
                    root.refreshDetect();
                } else {
                    const msg = (data && data.error) ? data.error : (root.firstStderr(stderr) || "package installation failed");
                    root.appendLog("error", msg);
                    root.toast(msg);
                }
            }
        });
    }

    // ---- update flow ------------------------------------------------------
    function prepareUpdateLatest() {
        if (eng.busy)
            return;
        updateError = "";
        stagedUpdate = null;
        progressRows = [];
        logLines = [];
        updCheckState = "preparing";
        eng.run(["prepare-update", "--use-latest"], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                if (code === 0 && data && data.ok) {
                    root.stagedUpdate = data;
                    root.updCheckState = "available";
                    root.page = "whatsnew";
                } else {
                    root.updCheckState = (root.updCheck && root.updCheck.available) ? "available" : "error";
                    root.updateError = (data && data.error) ? data.error : (root.firstStderr(stderr) || "Could not prepare update");
                    root.appendLog("error", root.updateError);
                    root.toast("Update preparation failed");
                }
            }
        });
    }

    function prepareUpdateFile(path) {
        if (eng.busy)
            return;
        const p = ("" + path).trim();
        if (p.length === 0) {
            toast("Enter a path to a release .tar.zst file");
            return;
        }
        updateError = "";
        stagedUpdate = null;
        progressRows = [];
        logLines = [];
        const oldState = updCheckState;
        updCheckState = "preparing";
        eng.run(["prepare-update", "--file", p], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                if (code === 0 && data && data.ok) {
                    root.stagedUpdate = data;
                    root.page = "whatsnew";
                } else {
                    root.updCheckState = oldState;
                    root.updateError = (data && data.error) ? data.error : (root.firstStderr(stderr) || "Could not prepare update from file");
                    root.appendLog("error", root.updateError);
                    root.toast("Update from file failed");
                }
            }
        });
    }

    function startUpdateApply() {
        if (eng.busy || !stagedUpdate)
            return;
        updateError = "";
        updateResult = null;
        progressRows = [];
        logLines = [];
        inUpdate = true;
        page = "applyupdate";
        autoUpdatePending = true;
    }

    function executeUpdate() {
        if (eng.busy || !inUpdate || !stagedUpdate)
            return;
        eng.run(["apply-update", "--staged", "" + stagedUpdate.releaseDir], {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                root.inUpdate = false;
                if (code === 0 && data && data.ok) {
                    root.updateResult = data;
                    root.updateError = "";
                    root.toast("Updated to v" + (data.version || ""));
                    root.page = "updatedone";
                    Qt.callLater(function() { root.refreshDetect(); });
                } else {
                    root.updateError = (data && data.error) ? data.error : (root.firstStderr(stderr) || "Update failed");
                    root.appendLog("error", root.updateError);
                }
            }
        });
    }

    function retryUpdate() {
        if (eng.busy || !stagedUpdate)
            return;
        updateError = "";
        progressRows = [];
        logLines = [];
        inUpdate = true;
        Qt.callLater(function() { root.executeUpdate(); });
    }

    // ---- rollback / navigation -------------------------------------------
    function rollbackNow(backupId) {
        if (eng.busy)
            return;
        progressRows = [];
        logLines = [];
        const args = ["rollback"];
        if (backupId)
            args.push("--backup-id", "" + backupId);
        eng.run(args, {
            onEvent: function(e) { root.handleEngineEvent(e); },
            onDone: function(code, data, stderr) {
                if (code === 0 && data && data.ok) {
                    root.rollbackMessage = "Rolled back to the pre-install state"
                        + (data.previousVersion ? (" (v" + data.previousVersion + ")") : "");
                    root.toast("Rollback complete");
                    root.refreshDetect();
                } else {
                    const msg = (data && data.error) ? data.error : (root.firstStderr(stderr) || "Rollback failed");
                    root.appendLog("error", msg);
                    root.toast("Rollback failed: " + msg);
                }
            }
        });
    }

    function restartWizard() {
        if (eng.busy)
            return;
        forcedWizardRuntime = true;
        installedMode = false;
        planData = null;
        page = "welcome";
    }

    function navigateStep(key) {
        if (eng.busy || inInstall || inUpdate)
            return;
        if (installedMode) {
            if (key === "welcome") {
                page = "welcome";
            } else if (key === "whatsnew" && stagedUpdate) {
                page = "whatsnew";
            } else if (key === "applyupdate" && stagedUpdate) {
                page = "applyupdate";
            } else if (key === "updatedone" && updateResult) {
                page = "updatedone";
            }
            return;
        }
        if (key === "install" || key === "finish")
            return;
        if (key === "welcome" || key === "components" || key === "performance" || key === "review")
            page = key;
    }

    // ---- header/sidebar footer -------------------------------------------------
    Engine {
        id: eng
        appRoot: root.appRoot
    }

    Timer {
        id: toastTimer
        interval: 3800
        repeat: false
        onTriggered: root.toastText = ""
    }

    FloatingWindow {
        id: win
        visible: true
        title: "driftwm-rice Installer"
        implicitWidth: 1120
        implicitHeight: 820
        minimumSize: Qt.size(940, 660)
        color: Theme.bg

        onClosed: Qt.quit()

        Rectangle {
            anchors.fill: parent
            color: Theme.bg

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                // ---- header ----
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 70
                    color: Theme.bgSoft

                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: Theme.borderSoft
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 22
                        anchors.rightMargin: 18
                        spacing: 12

                        Rectangle {
                            width: 38
                            height: 38
                            radius: 11
                            color: Theme.accentSoft
                            border.width: 1
                            border.color: Theme.accent
                            Text {
                                anchors.centerIn: parent
                                text: "❄"
                                color: Theme.accent
                                font.pixelSize: 20
                            }
                        }

                        ColumnLayout {
                            spacing: 1
                            Text {
                                text: "driftwm-rice"
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 19
                                font.weight: Font.DemiBold
                            }
                            Text {
                                text: "OpenAgentIsland shell · driftwm-ws companion · portable rice installer"
                                color: Theme.textMuted
                                font.family: Theme.fontMain
                                font.pixelSize: 11
                            }
                        }

                        Item { Layout.fillWidth: true }

                        Badge {
                            visible: root.installedMode || root.currentVersionLabel !== "not installed"
                            text: "installed v" + root.currentVersionLabel
                            fg: Theme.good
                            bg: Theme.goodSoft
                            borderColor: Theme.good
                        }

                        Badge {
                            visible: root.updCheckState === "available"
                            text: "update v" + (root.updCheck ? root.updCheck.latestVersion : "")
                            fg: Theme.accent
                            bg: Theme.accentSoft
                            borderColor: Theme.accent
                        }

                        Badge {
                            visible: !!(root.detectData && root.detectData.tools && root.detectData.tools.cargo)
                            text: "cargo detected"
                            fg: Theme.textMuted
                            bg: Theme.panel
                        }

                        AppButton {
                            text: "Close"
                            subtle: true
                            onClicked: Qt.quit()
                        }
                    }
                }

                // ---- body ----
                RowLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 0

                    StepSidebar {
                        Layout.preferredWidth: 225
                        Layout.fillHeight: true
                        steps: root.sidebarSteps
                        current: root.sidebarCurrent
                        allowNavigate: root.sidebarAllowNavigate
                        onSelected: key => root.navigateStep(key)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        color: Theme.bg

                        Item {
                            id: pageHost
                            anchors.fill: parent
                            anchors.leftMargin: 22
                            anchors.rightMargin: 22
                            anchors.topMargin: 20
                            anchors.bottomMargin: 18

                            WelcomePage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "welcome"
                                visible: root.page === "welcome"
                            }
                            ComponentsPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "components"
                                visible: root.page === "components"
                            }
                            PerformancePage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "performance"
                                visible: root.page === "performance"
                            }
                            ReviewPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "review"
                                visible: root.page === "review"
                            }
                            InstallPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "install"
                                visible: root.page === "install"
                            }
                            FinishPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "finish"
                                visible: root.page === "finish"
                            }
                            WhatsNewPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "whatsnew"
                                visible: root.page === "whatsnew"
                            }
                            UpdateApplyPage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "applyupdate"
                                visible: root.page === "applyupdate"
                            }
                            UpdateDonePage {
                                anchors.fill: parent
                                app: root
                                active: root.page === "updatedone"
                                visible: root.page === "updatedone"
                            }
                        }

                        // toast banner
                        Rectangle {
                            visible: root.toastText.length > 0
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 16
                            width: Math.min(parent.width - 60, toastLabel.implicitWidth + 36)
                            height: 38
                            radius: 12
                            color: Theme.panelRaised
                            border.width: 1
                            border.color: Theme.accent
                            z: 50
                            Text {
                                id: toastLabel
                                anchors.centerIn: parent
                                text: root.toastText
                                color: Theme.text
                                font.family: Theme.fontMain
                                font.pixelSize: 12
                                elide: Text.ElideRight
                                width: Math.min(implicitWidth, parent.parent.width - 80)
                            }
                        }
                    }
                }
            }
        }
    }

    onAutoInstallPendingChanged: {
        if (autoInstallPending) {
            autoInstallPending = false;
            Qt.callLater(function() { root.executeInstall(); });
        }
    }

    onAutoUpdatePendingChanged: {
        if (autoUpdatePending) {
            autoUpdatePending = false;
            Qt.callLater(function() { root.executeUpdate(); });
        }
    }

    Component.onCompleted: {
        refreshDetect();
    }
}
