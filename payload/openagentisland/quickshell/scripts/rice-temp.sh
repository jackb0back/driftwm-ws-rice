#!/bin/sh
# Portable CPU temperature probe for the bottom-left stats island.
# Prints JSON {"text": "45°C"} parsed by BottomLeftIsland.qml.
# Prefers lm_sensors (same source as the old waybar script), falls back to
# /sys/class/hwmon and /sys/class/thermal so it works without lm_sensors.
python3 - <<'PY'
import glob, json, os, subprocess

def emit(c):
    print(json.dumps({"text": f"{round(c)}\u00b0C"}))

# 1) lm_sensors JSON, package/temp1 or first input in a cpu/coretemp chip
try:
    out = subprocess.run(["sensors", "-j"], capture_output=True, text=True, timeout=2).stdout
    data = json.loads(out)
    for chip, vals in data.items():
        if not isinstance(vals, dict):
            continue
        if "coretemp" not in chip.lower() and "cpu" not in chip.lower() and "k10temp" not in chip.lower() and "zenpower" not in chip.lower():
            continue
        for sub, subval in vals.items():
            if not isinstance(subval, dict):
                continue
            if "package" in sub.lower():
                for k, v in subval.items():
                    if k.endswith("_input") and isinstance(v, (int, float)):
                        emit(v); raise SystemExit
        for sub, subval in vals.items():
            if not isinstance(subval, dict):
                continue
            for k, v in subval.items():
                if k.endswith("_input") and isinstance(v, (int, float)):
                    emit(v); raise SystemExit
except Exception:
    pass

# 2) hwmon: prefer cpu-ish chips, any temp*_input
best = None
for d in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
    try:
        name = open(os.path.join(d, "name")).read().strip().lower()
    except OSError:
        continue
    if not any(x in name for x in ("coretemp", "k10temp", "zenpower", "cpu", "soc")):
        continue
    for f in sorted(glob.glob(os.path.join(d, "temp*_input"))):
        try:
            c = int(open(f).read().strip()) / 1000.0
        except (OSError, ValueError):
            continue
        best = c if best is None else max(best, c)
    if best is not None:
        break

# 3) thermal zones fallback
if best is None:
    for f in sorted(glob.glob("/sys/class/thermal/thermal_zone*/temp")):
        try:
            c = int(open(f).read().strip()) / 1000.0
        except (OSError, ValueError):
            continue
        best = c if best is None else max(best, c)

if best is None:
    print(json.dumps({"text": "N/A"}))
else:
    emit(best)
PY
