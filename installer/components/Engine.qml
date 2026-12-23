import QtQuick
import Quickshell
import Quickshell.Io

// Runs installer/engine.py and parses its output: NDJSON events for
// install/update/performance, or a single pretty JSON document for
// detect/plan/check-update/status.
Item {
    id: root

    property var appRoot: (Quickshell.env("DRIFTWM_RICE_APP_ROOT") || Quickshell.shellPath(".."))
    readonly property string enginePath: appRoot + "/installer/engine.py"
    property bool busy: false
    property var _eventCb: null
    property var _doneCb: null
    property var _lastResult: null
    property var _rawLines: []
    property var _stderrLines: []
    property string _argsKey: ""

    function run(args, callbacks) {
        if (busy) {
            console.warn("Engine: busy, ignoring", args[0]);
            return false;
        }
        busy = true;
        _eventCb = callbacks && callbacks.onEvent ? callbacks.onEvent : null;
        _doneCb = callbacks && callbacks.onDone ? callbacks.onDone : null;
        _lastResult = null;
        _rawLines = [];
        _stderrLines = [];
        proc.command = ["python3", enginePath].concat(args);
        _argsKey = JSON.stringify(args);
        proc.running = true;
        return true;
    }

    function _handleStdout(line) {
        _rawLines.push(line);
        var trimmed = line.trim();
        if (trimmed.length > 0 && trimmed.startsWith("{") && trimmed.endsWith("}")) {
            try {
                var obj = JSON.parse(trimmed);
                if (obj && typeof obj === "object" && obj.event) {
                    if (obj.event === "result")
                        _lastResult = obj;
                    if (_eventCb)
                        _eventCb(obj);
                }
            } catch (e) {
                // pretty-printed JSON line; parsed at exit
            }
        }
    }

    function _handleStderr(line) {
        _stderrLines.push(line);
    }

    function _finish(code) {
        var data = _lastResult;
        if (!data) {
            var raw = _rawLines.join("\n").trim();
            if (raw.length > 0) {
                try { data = JSON.parse(raw); } catch (e) { data = null; }
            }
        }
        var stderrText = _stderrLines.join("\n");
        var cb = _doneCb;
        var evcb = _eventCb;
        busy = false;
        _eventCb = null;
        _doneCb = null;
        if (cb)
            cb(code, data, stderrText);
    }

    Process {
        id: proc
        running: false
        onRunningChanged: {
            if (!running && root._doneCb) {
                // fall through to onExited
            }
        }
        stdout: SplitParser {
            onRead: line => root._handleStdout(line)
        }
        stderr: SplitParser {
            onRead: line => root._handleStderr(line)
        }
        onExited: (exitCode, exitStatus) => {
            root._finish(exitCode);
        }
    }
}
