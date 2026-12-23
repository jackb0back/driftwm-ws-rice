pragma ComponentBehavior: Bound

import qs.modules.driftwm
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets

// The command pallet: a searchable launcher over driftwm-ws commands,
// workspace verbs and tiling presets — plus a windows-only mode (`mod+s`)
// that live-pans the camera to the highlighted window and restores the
// camera on cancel, and a files mode (`mod+space`) over Seeker's index.
//
// Ranking, verb routing and recents all live in `driftwm-ws pallet search`
// (testable Rust); this surface is input, pixels and camera control only.
//
// KEYBOARD-ONLY: the surface passes every pointer event through (empty
// input region) and the rows have no mouse handling at all — an open
// pallet can neither eat a click nor leak one onto the window underneath,
// and no hover ever moves the highlight (which in windows mode would pan
// the camera). Keyboard focus is unaffected: the layer's Exclusive grab
// keeps the pallet holding the keyboard until Esc/Enter closes it.
Scope {
    id: root

    // "commands" | "windows"
    property string mode: "commands"
    property var results: []
    // window-mode candidates, live from DriftwmState's subscribe feed —
    // the old 750ms `driftwm msg state` poll spawned a process per
    // refresh and re-parsed what the singleton had already parsed. Empty
    // unless the pallet is open in window mode, so idle pushes cost
    // nothing.
    readonly property var allWindows: {
        if (!DriftwmState.palletOpen || !root.windowMode)
            return [];
        const wins = [];
        for (const w of DriftwmState.windows) {
            wins.push({
                // string id: the pick is recorded to history as JSON, and
                // serde expects a string there (a numeric id toasted
                // "invalid type: integer")
                id: "" + w.id,
                // stable row key: the title rides along so a renamed
                // window recreates its one row instead of going stale
                key: "" + w.id + ":" + (w.title || w.app_id),
                label: w.title || w.app_id,
                subtitle: w.app_id,
                icon: root.iconFor(w.app_id),
                kind: "window",
                color: null,
                argv: ["driftwm", "msg", "focus", w.app_id],
                focused: w.is_focused,
                position: w.position,
                size: w.size
            });
        }
        return wins;
    }
    property int index: 0
    // camera position when the window search started — restored on cancel
    property var startCamera: null
    // the screen the pallet opened on — captured at open time so moving the
    // mouse to another monitor can't teleport the surface mid-search
    property var targetScreen: null
    // whether window-mode preview panning has moved the camera
    property bool cameraMoved: false
    // id of the window the camera is currently parked on (skip re-pans)
    property string pannedTo: ""
    // the output whose camera a preview pan moved. `msg camera` always acts
    // on the FOCUSED output, so only pan/restore while that output is still
    // the one this pallet opened on — otherwise moving the mouse to another
    // monitor would drag that monitor's camera around instead.
    property string pannedOutput: ""

    readonly property bool windowMode: mode === "windows"
    // files mode: Seeker semantic search over indexed roots; Enter opens
    // the file with its default handler (xdg-open)
    readonly property bool fileMode: mode === "files"

    // app_id → theme icon NAME, resolved once per app. The row delegate
    // runs it through Quickshell.iconPath — and it must stay a name: an
    // already-resolved `image://icon/…` URL re-resolved as a name fails and
    // drops every row onto the fallback icon.
    readonly property var iconCache: ({})

    function iconFor(appId) {
        if (!(appId in iconCache)) {
            iconCache[appId] = AppIcons.guess(appId);
        }
        return iconCache[appId];
    }

    function openPallet(newMode) {
        // reset BEFORE flipping mode/palletOpen: those writes re-evaluate
        // allWindows synchronously and re-run the window filter, which
        // must not then be undone by the resets below
        results = [];
        index = 0;
        startCamera = null;
        cameraMoved = false;
        pannedTo = "";
        pannedOutput = "";
        // open on the monitor the user is actually on (the focused output),
        // pinned for the whole session — a PanelWindow otherwise lives on
        // the default screen and the keybind appears to do nothing when
        // you're looking at the other monitor
        targetScreen = DriftwmState.activeScreen;
        // "tiling" = the old rofi tiling palette: seed the query with the
        // bare verb so the ranked list opens on the tiling presets, and
        // whatever the user types next narrows ("tile grid")
        input.text = (newMode === "tiling") ? "tile " : "";
        mode = (newMode === "windows") ? "windows"
            : (newMode === "files") ? "files" : "commands";
        DriftwmState.palletOpen = true;
        // no stale preview from the last session while the query is empty
        if (mode === "files") {
            updatePreview(null);
        } else if (windowMode) {
            // the list IS the open windows, live from the state feed —
            // the allWindows binding filled when palletOpen flipped, this
            // just (re)applies the filter
            applyWindowFilter();
        } else {
            searchTimer.restart();
        }
    }

    function closePallet() {
        if (windowMode && cameraMoved && startCamera
                && (!pannedOutput || DriftwmState.activeOutput?.name === pannedOutput)) {
            camProc.command = ["driftwm", "msg", "camera", "" + startCamera[0], "" + startCamera[1]];
            camProc.running = true;
        }
        DriftwmState.palletOpen = false;
    }

    IpcHandler {
        target: "pallet"

        function open(): void {
            root.openPallet("commands");
        }
        function openWindows(): void {
            root.openPallet("windows");
        }
        function openTiling(): void {
            root.openPallet("tiling");
        }
        function openFiles(): void {
            root.openPallet("files");
        }
        function close(): void {
            root.closePallet();
        }
        function toggle(): void {
            DriftwmState.palletOpen ? root.closePallet() : root.openPallet("commands");
        }
    }

    // window-mode filtering: substring over title + app_id. Re-runs on
    // every live state push (via onAllWindowsChanged) — the highlight
    // follows the same window across refreshes.
    function applyWindowFilter() {
        const prevId = root.results[root.index]?.id;
        const q = input.text.toLowerCase();
        results = !q
            ? allWindows
            : allWindows.filter(w =>
                (w.label ?? "").toLowerCase().includes(q)
                || (w.subtitle ?? "").toLowerCase().includes(q));
        const at = results.findIndex(w => "" + w.id === "" + prevId);
        index = at >= 0 ? at : 0;
        if (results.length > 0)
            panTo(results[index]);
    }

    onAllWindowsChanged: {
        if (DriftwmState.palletOpen && root.windowMode)
            applyWindowFilter();
    }

    // ---- search (ranked candidates from driftwm-ws) ----------------------

    property real searchSeq: 0

    Process {
        id: searchProc
        property real seq: 0
        stdout: StdioCollector {
            onStreamFinished: {
                if (searchProc.seq !== root.searchSeq)
                    return; // a newer keystroke already answered
                root.applySearch(text);
            }
        }
    }

    function runSearch() {
        if (fileMode) {
            runFileSearch();
            return;
        }
        const q = input.text;
        root.searchSeq++;
        searchProc.seq = root.searchSeq;
        searchProc.command = ["driftwm-ws", "pallet", "search", q];
        searchProc.running = true;
    }

    function applySearch(raw) {
        try {
            const parsed = JSON.parse(raw);
            if (Array.isArray(parsed)) {
                // stable row key for the ScriptModel: rows survive between
                // keystrokes instead of all being recreated (ids come from
                // driftwm-ws; label+position is the fallback — keys must be
                // unique or row reuse is undefined)
                results = parsed.map((r, i) => Object.assign({}, r, {
                    key: r.id ?? ((r.label ?? "") + ":" + i)
                }));
                index = 0;
            }
        } catch (e) {
            console.warn("pallet: bad search reply:", e);
        }
    }

    // ---- files mode: Seeker semantic search over indexed roots -----------

    property real fileSearchSeq: 0

    Process {
        id: seekerProc
        property real seq: 0
        stdout: StdioCollector {
            onStreamFinished: {
                if (seekerProc.seq !== root.fileSearchSeq)
                    return; // a newer keystroke already answered
                root.applyFileSearch(text);
            }
        }
    }

    function runFileSearch() {
        const q = input.text.trim();
        root.fileSearchSeq++;
        const seq = root.fileSearchSeq;
        if (!q) {
            results = [];
            return;
        }
        // fast path: the local Seeker API — the model stays warm there, so
        // a query is ~10-20ms instead of a torch load per keystroke
        const xhr = new XMLHttpRequest();
        xhr.open("GET", "http://127.0.0.1:8377/search?q="
            + encodeURIComponent(q) + "&mode=hybrid&limit=20");
        xhr.timeout = 3000;
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4)
                return;
            if (seq !== root.fileSearchSeq)
                return; // a newer keystroke already answered
            if (xhr.status === 200) {
                root.applyFileSearch(xhr.responseText);
            } else {
                // API not running (status 0) or erroring — fall back to the
                // CLI, which queries the index directly (slower but works)
                root.fileSearchFallback(q, seq);
            }
        };
        xhr.send();
    }

    function fileSearchFallback(q, seq) {
        seekerProc.seq = seq;
        // `seeker` is the wrapper in ~/.local/bin (venv site-packages on
        // PYTHONPATH); --json keeps the parse off the human format
        seekerProc.command = ["seeker", "search", q, "--json", "--limit", "20"];
        seekerProc.running = true;
    }

    function applyFileSearch(raw) {
        try {
            const parsed = JSON.parse(raw);
            const arr = Array.isArray(parsed) ? parsed : (parsed.results ?? []);
            // dedupe by path — a file can match in several chunks; keep the
            // best-scoring chunk per path
            const best = {};
            for (const r of arr) {
                const p = r.path ?? "";
                if (!p)
                    continue;
                if (!(p in best) || (r.score ?? 0) > (best[p].score ?? 0))
                    best[p] = r;
            }
            const base = p => p.split("/").pop() || p;
            results = Object.values(best).map(r => {
                const p = r.path;
                const heading = r.heading ?? "";
                const id = "seeker." + p + ":" + (r.id ?? "");
                return {
                    id: id,
                    key: id,
                    label: base(p) + (heading ? " — " + heading : ""),
                    subtitle: p,
                    // the matching chunk's text — a same-query text preview
                    // until the top-of-file read lands
                    snippet: (r.content ?? "").trim(),
                    icon: "text-x-generic",
                    kind: "file",
                    color: null,
                    argv: ["xdg-open", p]
                };
            });
            index = 0;
            updatePreview(results.length ? results[0] : null);
        } catch (e) {
            console.warn("pallet: bad seeker reply:", e, raw.slice(0, 120));
            results = [];
        }
    }

    // ---- files mode: preview of the highlighted file ---------------------
    // Images render directly from disk; PDFs get their first page
    // rasterized with pdftoppm into /tmp/opencode; text-ish files show the
    // first 2 KB (or the matched chunk's text until that read lands).

    property string previewName: ""
    property string previewPath: ""
    property string previewKind: "none" // image | pdf | text | loading | none
    property string previewSource: ""
    property string previewText: ""
    property real previewSeq: 0

    readonly property var imageExts: ["png", "jpg", "jpeg", "gif", "webp",
        "bmp", "svg", "ico", "xpm", "avif", "tiff", "tif"]
    readonly property var textExts: ["md", "txt", "rst", "org", "adoc",
        "py", "rs", "js", "ts", "tsx", "jsx", "json", "toml", "yaml", "yml",
        "sh", "bash", "zsh", "fish", "c", "h", "cpp", "hpp", "cs", "css",
        "scss", "html", "htm", "xml", "csv", "tsv", "log", "conf", "cfg",
        "ini", "nix", "hs", "lua", "go", "pl", "rb", "java", "kt", "swift",
        "tex", "bib", "sql", "service", "socket", "desktop", "env",
        "gitignore", "qml"]

    function previewKindFor(path) {
        const ext = (path ?? "").toLowerCase().split(".").pop();
        if (imageExts.includes(ext))
            return "image";
        if (ext === "pdf")
            return "pdf";
        if (textExts.includes(ext))
            return "text";
        return "none";
    }

    function updatePreview(cand) {
        root.previewSeq++;
        const seq = root.previewSeq;
        const p = cand?.subtitle ?? "";
        root.previewName = cand ? (cand.label ?? "") : "";
        root.previewPath = p;
        root.previewSource = "";
        root.previewText = (cand?.snippet ?? "");
        if (!p) {
            root.previewKind = "none";
            return;
        }
        const kind = previewKindFor(p);
        if (kind === "image") {
            // per-segment encoding: spaces/#/? in vault filenames must not
            // break the file URL
            root.previewKind = "image";
            root.previewSource = "file://" + p.split("/").map(encodeURIComponent).join("/");
        } else if (kind === "pdf") {
            root.previewKind = "loading";
            requestPdfPreview(p, seq);
        } else if (kind === "text") {
            root.previewKind = "loading";
            requestTextPreview(p, seq);
        } else {
            root.previewKind = "none";
        }
    }

    Process {
        id: pdfProc
        property real seq: 0
        onExited: {
            if (pdfProc.seq !== root.previewSeq)
                return; // the highlight moved on already
            if (exitCode !== 0) {
                root.previewKind = "none";
                return;
            }
            root.previewKind = "pdf";
            root.previewSource = "file:///tmp/opencode/pallet-preview.png";
        }
    }

    function requestPdfPreview(path, seq) {
        pdfProc.seq = seq;
        pdfProc.command = ["sh", "-c",
            "rm -f /tmp/opencode/pallet-preview.png && exec pdftoppm -png -f 1 -l 1 -singlefile -scale-to 700 '"
            + path.replace(/'/g, "'\\''") + "' /tmp/opencode/pallet-preview"];
        pdfProc.running = true;
    }

    Process {
        id: textProc
        property real seq: 0
        stdout: StdioCollector {
            onStreamFinished: {
                if (textProc.seq !== root.previewSeq)
                    return;
                root.previewText = text;
                root.previewKind = "text";
            }
        }
    }

    function requestTextPreview(path, seq) {
        textProc.seq = seq;
        textProc.command = ["head", "-c", "2048", path];
        textProc.running = true;
    }

    // ---- files mode: selection utilities ----------------------------------
    // Tab reveals the selection in Dolphin, Ctrl+C copies the FILE onto the
    // clipboard (text/uri-list — pasting into a file manager copies it),
    // Ctrl+Shift+C copies the plain path. A status pill confirms each.

    property string statusText: ""

    Process {
        id: utilProc
    }

    Timer {
        id: statusTimer
        interval: 1800
        onTriggered: root.statusText = ""
    }

    function showStatus(msg) {
        root.statusText = msg;
        statusTimer.restart();
    }

    readonly property string selectedFilePath: (results[index]?.subtitle ?? "")

    function revealInExplorer() {
        const p = selectedFilePath;
        if (!p)
            return;
        // --select: opens the folder with the file highlighted; the pallet
        // closes because Dolphin maps on a lower layer — it stays invisible
        // behind this surface until the keyboard grab releases
        utilProc.command = ["dolphin", "--select", p];
        utilProc.running = true;
        closePallet();
    }

    function copySelectedFile() {
        const p = selectedFilePath;
        if (!p)
            return;
        const uri = "file://" + p.split("/").map(encodeURIComponent).join("/");
        utilProc.command = ["wl-copy", "--type", "text/uri-list", uri];
        utilProc.running = true;
        showStatus("copied file — paste in dolphin");
    }

    function copySelectedPath() {
        const p = selectedFilePath;
        if (!p)
            return;
        utilProc.command = ["wl-copy", "--type", "text/plain", p];
        utilProc.running = true;
        showStatus("copied path");
    }

    // ---- window mode: the open windows, live from DriftwmState (see
    // allWindows above — the old `driftwm msg state` + 750ms timer pair
    // was a process spawn and re-parse per refresh, duplicating the feed
    // every surface already receives) ---------------------------------------

    // ---- camera control (window mode) ------------------------------------

    Process {
        id: camProc
    }

    function panTo(win) {
        if (!win?.position)
            return;
        const winId = "" + win.id;
        if (winId === pannedTo)
            return; // already parked there
        const o = DriftwmState.outputForScreen(targetScreen);
        const oName = o?.name ?? "";
        // `msg camera` writes to the focused output; if the pointer wandered
        // to another monitor, leave that monitor's viewport alone
        if (oName && DriftwmState.activeOutput?.name !== oName)
            return;
        if (!startCamera) {
            // the camera of the screen this pallet opened on — not whichever
            // output the pointer happens to be over right now
            const c = o?.camera ?? DriftwmState.camera;
            startCamera = [c[0], c[1]];
        }
        cameraMoved = true;
        pannedTo = winId;
        pannedOutput = oName;
        camProc.command = ["driftwm", "msg", "camera", "" + win.position[0], "" + win.position[1]];
        camProc.running = true;
    }

    // ---- executing picks ---------------------------------------------------

    Process {
        id: execProc
    }

    Process {
        id: histProc
        property string payload: ""
        stdinEnabled: false
        onStarted: {
            write(payload);
            stdinEnabled = false;
        }
    }

    function recordHistory(cand) {
        const entry = {
            id: cand.id,
            label: cand.label,
            subtitle: cand.subtitle,
            icon: cand.icon,
            kind: cand.kind,
            color: cand.color,
            argv: cand.argv
        };
        histProc.payload = JSON.stringify(entry);
        histProc.stdinEnabled = true;
        histProc.command = ["driftwm-ws", "pallet", "history", "add"];
        histProc.running = true;
    }

    function execute(cand) {
        if (!cand)
            return;
        execProc.command = cand.argv;
        execProc.running = true;
        recordHistory(cand);
        // a picked window keeps the camera where it panned to — full jump
        startCamera = null;
        cameraMoved = false;
        pannedOutput = "";
        closePallet();
    }

    // ---- the surface --------------------------------------------------------

    PanelWindow {
        id: panel
        visible: DriftwmState.palletOpen
        // follow the focused output (captured at open time); null = default
        screen: root.targetScreen
        color: "transparent"
        WlrLayershell.namespace: "driftwm:pallet"
        WlrLayershell.layer: WlrLayer.Top
        // Exclusive: the compositor hands the pallet the keyboard the moment
        // it maps (driftwm's focus chain: lock > exclusive layer > on-demand
        // layer > window). OnDemand only focuses on CLICK — with sloppy
        // focus the keys kept going to the window under the pointer until
        // the pallet was clicked. Exclusive outranks sloppy focus; closing
        // releases it.
        WlrLayershell.keyboardFocus: DriftwmState.palletOpen
            ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        // Empty input region: the ENTIRE surface is click-through. Clicks
        // and hovers go to the windows below, wherever they land — the
        // pallet itself is driven purely by the keyboard (the Exclusive
        // layer-shell keyboard grab is independent of the input region).
        mask: Region {}

        // Liquid glass: compositor blur behind the box (ext-background-effect-v1;
        // frost is cut to the surface's alpha, so the rounding stays clean).
        BackgroundEffect.blurRegion: RiceSettings.frostedGlass ? palletBlurRegion : null
        Region { id: palletBlurRegion; item: box }

        Rectangle {
            id: box
            width: root.fileMode ? 1010 : 640
            // files mode keeps room for the preview pane even with one hit
            height: root.fileMode
                ? Math.max(list.contentHeight, 380) + inputBox.height + 24
                : list.contentHeight + inputBox.height + 24
            radius: 30
            // dark liquid glass — the old near-solid #F2171717, now ~72% over blur
            color: RiceSettings.frostedGlass ? "#B8121214" : "#FF1E1F22"
            border.color: "#30FFFFFF"
            border.width: 1

            // top sheen: a faint light falling off downward, the "liquid" cue
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#12FFFFFF" }
                    GradientStop { position: 0.35; color: "#05FFFFFF" }
                    GradientStop { position: 1.0; color: "#00FFFFFF" }
                }
            }
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: parent.top
                topMargin: 88
            }

            Column {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8

                Rectangle {
                    id: inputBox
                    width: parent.width
                    height: 44
                    radius: 18
                    color: "#1FFFFFFF"

                    TextField {
                        id: input
                        anchors.fill: parent
                        anchors.margins: 8
                        color: "#FFFFFF"
                        font.pixelSize: 16
                        placeholderText: root.windowMode
                            ? "search open windows…"
                            : root.fileMode
                                ? "search files (seeker)…"
                                : "search commands, workspaces, tiling…"
                        placeholderTextColor: "#66FFFFFF"
                        verticalAlignment: TextInput.AlignVCenter
                        cursorVisible: true
                        // keyboard-only surface: no press-to-focus (there
                        // are no presses), focus comes from forceActiveFocus
                        activeFocusOnPress: false
                        // no app-wide theme here (the standalone config has
                        // none): keep the field transparent so the wrapping
                        // #1FFFFFFF box shows through, with a quiet focus edge
                        background: Rectangle {
                            radius: 10
                            color: "transparent"
                            border.color: input.activeFocus ? "#26FFFFFF" : "transparent"
                            border.width: 1
                        }

                        Timer {
                            id: searchTimer
                            interval: 40
                            onTriggered: root.runSearch()
                        }

                        onTextChanged: {
                            if (!DriftwmState.palletOpen)
                                return;
                            if (root.windowMode)
                                root.applyWindowFilter();
                            else
                                searchTimer.restart();
                        }

                        Keys.onUpPressed: root.moveIndex(-1)
                        Keys.onDownPressed: root.moveIndex(1)
                        Keys.onReturnPressed: root.commit()
                        Keys.onEnterPressed: root.commit()
                        Keys.onEscapePressed: root.closePallet()
                        // Tab never moves focus out of the input — in files
                        // mode it reveals the selection in the file manager
                        Keys.onTabPressed: event => {
                            event.accepted = true;
                            if (root.fileMode)
                                root.revealInExplorer();
                        }
                        Keys.onPressed: event => {
                            // ctrl+n / ctrl+p also walk the list
                            if (event.key === Qt.Key_N && event.modifiers & Qt.ControlModifier) {
                                root.moveIndex(1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_P && event.modifiers & Qt.ControlModifier) {
                                root.moveIndex(-1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_C
                                       && (event.modifiers & Qt.ControlModifier)
                                       && root.fileMode) {
                                // files mode: copy the picked file (plain
                                // path with shift) instead of input text
                                if (event.modifiers & Qt.ShiftModifier)
                                    root.copySelectedPath();
                                else
                                    root.copySelectedFile();
                                event.accepted = true;
                            }
                        }
                    }
                }

                Row {
                    // explicit width: the ListView's non-file-mode width is
                    // parent.width — an implicit Row width would loop
                    width: parent.width
                    spacing: 10

                    ListView {
                    id: list
                    width: root.fileMode ? 470 : parent.width
                    height: Math.min(contentHeight, root.windowMode ? 420 : 480)
                    clip: true
                    // identity-keyed rows: live window-mode refreshes and
                    // repeated searches reuse surviving rows instead of
                    // recreating the whole list (keys must be unique — ids
                    // from driftwm-ws/seeker are)
                    model: ScriptModel {
                        objectProp: "key"
                        values: root.results
                    }
                    currentIndex: root.index
                    spacing: 4
                    boundsBehavior: Flickable.StopAtBounds

 delegate: Rectangle {
                        id: row
                        required property var modelData
                        required property int index
                        width: ListView.view.width
                        height: 46
                        radius: 14
                        // highlight follows the keyboard index only — no
                        // pointer ever reaches this surface
                        color: row.index === root.index ? "#2EFFFFFF" : "transparent"

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 10

                            // workspace rows show their color chip; window
                            // rows show the app icon; commands a theme icon
                            Item {
                                width: 30
                                height: 30
                                anchors.verticalCenter: parent.verticalCenter

                                Rectangle {
                                    visible: (row.modelData.color ?? null) !== null
                                    anchors.fill: parent
                                    radius: 9
                                    color: row.modelData.color ?? "transparent"
                                }
                                IconImage {
                                    visible: (row.modelData.color ?? null) === null
                                    anchors.fill: parent
                                    source: Quickshell.iconPath(
                                        row.modelData.icon?.length
                                            ? row.modelData.icon
                                            : "application-x-executable-symbolic",
                                        "application-x-executable-symbolic")
                                    asynchronous: false
                                }
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 60
                                spacing: 1

                                Text {
                                    width: parent.width
                                    text: row.modelData.label
                                    color: "#F2FFFFFF"
                                    font.pixelSize: 14
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: {
                                        const sub = row.modelData.subtitle ?? "";
                                        const tag = row.modelData.recent ? "recent · " : "";
                                        return tag + sub;
                                    }
                                    color: "#99FFFFFF"
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                    visible: text.length > 0
                                }
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: row.index === root.index ? "↵" : ""
                                color: "#66FFFFFF"
                                font.pixelSize: 13
                            }
                        }
                    }

                    onCurrentIndexChanged: {
                        if (root.windowMode && root.results[currentIndex])
                            root.panTo(root.results[currentIndex]);
                        if (root.fileMode && root.results[currentIndex])
                            root.updatePreview(root.results[currentIndex]);
                        if (currentIndex >= 0)
                            positionViewAtIndex(currentIndex, ListView.Contain);
                    }
                }

                    // the preview pane: header, then image / rendered pdf
                    // page / text snippet for the highlighted file
                    Rectangle {
                        id: previewPane
                        visible: root.fileMode
                        width: root.fileMode ? parent.width - list.width - parent.spacing : 0
                        height: root.fileMode ? Math.max(list.height, 380) : list.height
                        radius: 16
                        color: "#0DFFFFFF"
                        border.color: "#1AFFFFFF"
                        border.width: 1

                        Column {
                            id: previewHeader
                            anchors {
                                top: parent.top
                                left: parent.left
                                right: parent.right
                                margins: 10
                            }
                            spacing: 2

                            Text {
                                width: parent.width
                                text: root.previewName
                                color: "#F2FFFFFF"
                                font.pixelSize: 13
                                font.bold: true
                                elide: Text.ElideMiddle
                                visible: text.length > 0
                            }
                            Text {
                                width: parent.width
                                text: root.previewPath
                                color: "#66FFFFFF"
                                font.pixelSize: 10
                                elide: Text.ElideMiddle
                                visible: text.length > 0
                            }
                        }

                        Item {
                            anchors {
                                top: previewHeader.bottom
                                left: parent.left
                                right: parent.right
                                bottom: parent.bottom
                                margins: 10
                                topMargin: 6
                            }

                            Image {
                                visible: root.previewKind === "image"
                                    || root.previewKind === "pdf"
                                anchors.fill: parent
                                fillMode: Image.PreserveAspectFit
                                source: root.previewSource
                                asynchronous: true
                                cache: false
                            }

                            Text {
                                visible: root.previewKind === "text"
                                anchors.fill: parent
                                text: root.previewText
                                color: "#CCFFFFFF"
                                font.pixelSize: 11
                                wrapMode: Text.WrapAnywhere
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: root.previewKind === "loading"
                                anchors.centerIn: parent
                                text: "loading preview…"
                                color: "#66FFFFFF"
                                font.pixelSize: 11
                            }

                            Text {
                                visible: root.previewKind === "none"
                                anchors.centerIn: parent
                                text: "no preview"
                                color: "#66FFFFFF"
                                font.pixelSize: 11
                            }
                        }
                    }
                }
            }

            // transient feedback for the file-mode copy/reveal actions —
            // anchored to the box itself: a positioner (Column/Row) forbids
            // anchored children
            Rectangle {
                visible: root.statusText.length > 0
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    bottom: parent.bottom
                    bottomMargin: 6
                }
                width: statusLabel.implicitWidth + 20
                height: statusLabel.implicitHeight + 10
                radius: height / 2
                color: "#E81A2B3A"
                border.color: "#33FFFFFF"
                border.width: 1
                z: 10

                Text {
                    id: statusLabel
                    anchors.centerIn: parent
                    text: root.statusText
                    color: "#D8E8FFFF"
                    font.pixelSize: 11
                }
            }

            Keys.onEscapePressed: root.closePallet()

        }

        onVisibleChanged: {
            if (visible)
                input.forceActiveFocus();
        }
    }

    function moveIndex(delta) {
        if (results.length === 0)
            return;
        index = Math.max(0, Math.min(results.length - 1, index + delta));
    }

    function commit() {
        const cand = results[index];
        if (!cand)
            return;
        if (windowMode) {
            // focus precisely by id; recents keep an app_id argv for reuse
            camProc.command = ["driftwm", "msg", "focus", "--id", "" + cand.id];
            camProc.running = true;
            recordHistory(cand);
            startCamera = null;
            cameraMoved = false;
            pannedOutput = "";
            closePallet();
        } else {
            execute(cand);
        }
    }
}
