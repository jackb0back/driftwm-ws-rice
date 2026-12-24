pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * GPU stats for the bottom-left island, vendor-detected once at startup.
 *
 * - NVIDIA: nvidia-smi must answer a real query before we commit to it —
 *   the binary being installed without a working driver is common, and a
 *   broken detection would leak error text into every poll.
 * - AMD: amdgpu sysfs (gpu_busy_percent, mem_info_vram_*, hwmon temp). One
 *   `cat` batch per tick, no privileged helpers.
 * - Intel iGPUs expose neither busy percent nor VRAM sysfs: `available`
 *   stays false and the island simply hides its GPU ring/chart.
 *
 * Values: utilization 0..1, VRAM in GB (as displayed elsewhere in the rice),
 * temperature in °C (0 when the vendor exposes nothing readable).
 */
Singleton {
    id: root

    property bool available: false
    property string vendor: ""                  // "nvidia" | "amd"
    property string amdDevicePath: ""
    property real utilization: 0                // 0..1
    property real vramUsedGb: 0
    property real vramTotalGb: 0
    readonly property real vramUsedPercentage: vramTotalGb > 0 ? vramUsedGb / vramTotalGb : 0
    property real temperatureC: 0
    property list<real> usageHistory: []
    readonly property int historyLength: Config?.options.resources.historyLength ?? 60

    function pushHistory() {
        usageHistory = [...usageHistory, utilization];
        if (usageHistory.length > historyLength)
            usageHistory.shift();
    }

    function parsePoll(text) {
        const lines = text.split("\n").map(s => s.trim()).filter(s => s.length > 0);
        if (root.vendor === "nvidia") {
            // util %, mem used MiB, mem total MiB, temp °C
            const parts = (lines[0] || "").split(",").map(s => s.trim());
            if (parts.length >= 4) {
                root.utilization = Math.max(0, Math.min(1, (parseFloat(parts[0]) || 0) / 100));
                root.vramUsedGb = (parseFloat(parts[1]) || 0) / 1024;
                root.vramTotalGb = (parseFloat(parts[2]) || 0) / 1024;
                root.temperatureC = parseFloat(parts[3]) || 0;
            }
        } else if (root.vendor === "amd") {
            // busy %, vram used bytes, vram total bytes, temp millidegrees
            root.utilization = Math.max(0, Math.min(1, (parseFloat(lines[0]) || 0) / 100));
            root.vramUsedGb = (parseFloat(lines[1]) || 0) / 1073741824;
            root.vramTotalGb = (parseFloat(lines[2]) || 0) / 1073741824;
            root.temperatureC = (parseFloat(lines[3]) || 0) / 1000;
        }
        pushHistory();
    }

    // ---- detection (runs once) --------------------------------------------
    Process {
        id: detectProc
        command: ["bash", "-c", `
            if command -v nvidia-smi >/dev/null 2>&1; then
                # nvidia-smi prints its failure text to stdout, so the probe
                # must be a bare integer — "NVIDIA-SMI has failed…" would
                # otherwise pass a naive non-empty check.
                probe=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -1)
                case "$probe" in ''|*[!0-9]*) ;; *) echo "nvidia"; exit 0;; esac
            fi
            for d in /sys/class/drm/card*/device; do
                [ -r "$d/vendor" ] || continue
                if [ "$(cat "$d/vendor" 2>/dev/null)" = "0x1002" ] && [ -r "$d/gpu_busy_percent" ]; then
                    echo "amd $d"; exit 0
                fi
            done
            echo none
        `]
        stdout: StdioCollector {
            onStreamFinished: {
                const out = text.trim();
                if (out === "nvidia") {
                    root.vendor = "nvidia";
                    root.available = true;
                } else if (out.startsWith("amd ")) {
                    root.vendor = "amd";
                    root.amdDevicePath = out.slice(4).trim();
                    root.available = true;
                }
                if (root.available)
                    pollTimer.restart();
            }
        }
    }

    Process {
        id: pollProc
        stdout: StdioCollector {
            onStreamFinished: root.parsePoll(text)
        }
    }

    Timer {
        id: pollTimer
        interval: 3000
        running: false
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!root.available)
                return;
            if (root.vendor === "nvidia") {
                pollProc.command = ["nvidia-smi",
                    "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu",
                    "--format=csv,noheader,nounits"];
            } else {
                const d = root.amdDevicePath;
                pollProc.command = ["bash", "-c",
                    `cat "$d/gpu_busy_percent" 2>/dev/null; cat "$d/mem_info_vram_used" 2>/dev/null; ` +
                    `cat "$d/mem_info_vram_total" 2>/dev/null; cat "$d"/hwmon/hwmon*/temp1_input 2>/dev/null | head -1`];
            }
            pollProc.running = true;
        }
    }

    Component.onCompleted: detectProc.running = true
}
