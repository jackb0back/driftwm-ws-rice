pragma Singleton
pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Io
import QtQuick

import qs.modules.common

// Google Calendar through private iCal (ICS) links. Calendars are configured
// in ~/.config/illogical-impulse/calendars.json:
//   { "calendars": [ { "name": "Family", "url": "https://…/basic.ics", "color": "" } ] }
// An empty `color` gives every event a stable colour from the Google event
// palette (hash of its UID), so a single calendar still reads as colour-coded.
//
// Parsing is a pragmatic RFC 5545 subset: line unfolding, VEVENT collection,
// DATE / local / UTC datetimes, DURATION, RRULE (DAILY/WEEKLY/MONTHLY/YEARLY
// with INTERVAL, COUNT, UNTIL, BYDAY), EXDATE and RECURRENCE-ID overrides.
// TZID times are treated as local wall-clock — the machine runs in the same
// zone as the calendar owner.
Singleton {
    id: root

    readonly property string configFile: `${Directories.shellConfig}/calendars.json`

    property var sources: []          // [{ name, url, color }]
    property string lastError: ""
    property date lastFetch: new Date(0)

    // Expanded occurrences inside [windowStart, windowEnd); refreshed on
    // fetch, on config change and when the day rolls over.
    property var events: []
    readonly property int windowBackDays: 120
    readonly property int windowForwardDays: 200

    // Google Calendar web event palette — the colours the user knows.
    readonly property var palette: [
        "#D50000", "#E67C73", "#F4511E", "#F6BF26", "#33B679", "#0B8043",
        "#039BE5", "#3F51B5", "#8E24AA", "#7986CB", "#616161"
    ]

    // ---------- public queries ----------
    // Every occurrence overlapping the local day containing `d`.
    function eventsOnDay(d) {
        const dayStart = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
        const dayEnd = dayStart + 86400000;
        return root.events.filter(ev => {
            const s = ev.start.getTime();
            const e = ev.end.getTime();
            if (ev.allDay)
                return s < dayEnd && e > dayStart; // end exclusive
            return s < dayEnd && e > dayStart;
        });
    }

    // Events touching the month of (y, m), keyed by day-of-month.
    function eventsByDayOfMonth(y, m) {
        const map = {};
        const first = new Date(y, m, 1);
        const last = new Date(y, m + 1, 0);
        for (let d = 1; d <= last.getDate(); d++)
            map[d] = [];
        for (const ev of root.events) {
            // walk the days the event covers within this month
            const s = ev.start.getTime();
            const e = ev.end.getTime();
            const cursor = new Date(Math.max(first.getTime(), ev.allDay ? s : s));
            cursor.setHours(0, 0, 0, 0);
            if (cursor.getTime() > last.getTime()) continue;
            const hardEnd = Math.min(last.getTime() + 86400000, ev.allDay ? e : e + 1);
            let guard = 0;
            while (cursor.getTime() < hardEnd && guard++ < 62) {
                if (cursor.getMonth() === m && cursor.getFullYear() === y) {
                    const dom = cursor.getDate();
                    if (map[dom]) map[dom].push(ev);
                }
                cursor.setDate(cursor.getDate() + 1);
            }
        }
        return map;
    }

    function formatTime(d) {
        let h = d.getHours();
        const m = d.getMinutes();
        const ap = h >= 12 ? "PM" : "AM";
        h = h % 12;
        if (h === 0) h = 12;
        return h + (m === 0 ? "" : ":" + String(m).padStart(2, "0")) + " " + ap;
    }

    // ---------- ICS primitives ----------
    function icsUnfold(text) {
        const rawLines = text.replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n");
        const out = [];
        for (const line of rawLines) {
            if ((line.startsWith(" ") || line.startsWith("\t")) && out.length > 0)
                out[out.length - 1] += line.slice(1);
            else
                out.push(line);
        }
        return out;
    }

    function icsProp(line) {
        const i = line.indexOf(":");
        if (i < 0)
            return null;
        const segs = line.slice(0, i).split(";");
        const params = {};
        for (let s = 1; s < segs.length; s++) {
            const eq = segs[s].indexOf("=");
            if (eq > 0)
                params[segs[s].slice(0, eq).toUpperCase()] = segs[s].slice(eq + 1).replace(/^"|"$/g, "");
        }
        return { name: segs[0].toUpperCase(), params, value: line.slice(i + 1) };
    }

    function icsDate(value, params) {
        const v = (value || "").trim();
        if ((params && params.VALUE === "DATE") || /^\d{8}$/.test(v)) {
            if (!/^\d{8}$/.test(v))
                return { date: null, allDay: false };
            return { date: new Date(+v.slice(0, 4), +v.slice(4, 6) - 1, +v.slice(6, 8)), allDay: true };
        }
        const mt = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z?)$/.exec(v);
        if (!mt)
            return { date: null, allDay: false };
        if (mt[7] === "Z")
            return { date: new Date(Date.UTC(+mt[1], +mt[2] - 1, +mt[3], +mt[4], +mt[5], +mt[6])), allDay: false };
        return { date: new Date(+mt[1], +mt[2] - 1, +mt[3], +mt[4], +mt[5], +mt[6]), allDay: false };
    }

    function icsUnescape(s) {
        return s.replace(/\\n/gi, " ").replace(/\\,/g, ",").replace(/\\;/g, ";").replace(/\\\\/g, "\\");
    }

    function icsDuration(s) {
        const m = /^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/.exec(s || "");
        if (!m)
            return 0;
        return ((+m[1] || 0) * 604800 + (+m[2] || 0) * 86400 + (+m[3] || 0) * 3600 + (+m[4] || 0) * 60 + (+m[5] || 0)) * 1000;
    }

    function icsRrule(value) {
        const rule = {};
        (value || "").toUpperCase().split(";").forEach(p => {
            const eq = p.indexOf("=");
            if (eq > 0)
                rule[p.slice(0, eq)] = p.slice(eq + 1);
        });
        return rule.FREQ ? rule : null;
    }

    function colorFor(uid, sourceColor) {
        if (sourceColor && sourceColor.length > 0)
            return sourceColor;
        let h = 0;
        for (let i = 0; i < uid.length; i++)
            h = (h * 31 + uid.charCodeAt(i)) >>> 0;
        return root.palette[h % root.palette.length];
    }

    // ---------- parsing ----------
    function parseICS(text, sourceColor, sourceName) {
        const lines = icsUnfold(text);
        const masters = [];   // recurring events
        const singles = [];   // non-recurring + overrides
        let cur = null;
        for (const line of lines) {
            if (line === "BEGIN:VEVENT") {
                cur = { exdates: [] };
                continue;
            }
            if (line === "END:VEVENT") {
                if (cur && cur.start)
                    (cur.rrule ? masters : singles).push(cur);
                cur = null;
                continue;
            }
            if (!cur)
                continue;
            const p = icsProp(line);
            if (!p)
                continue;
            switch (p.name) {
            case "UID": cur.uid = p.value; break;
            case "SUMMARY": cur.summary = icsUnescape(p.value); break;
            case "LOCATION": cur.location = icsUnescape(p.value); break;
            case "DTSTART": {
                const d = icsDate(p.value, p.params);
                cur.start = d.date;
                cur.allDay = d.allDay;
                break;
            }
            case "DTEND": {
                const d = icsDate(p.value, p.params);
                cur.end = d.date;
                break;
            }
            case "DURATION": cur.durationMs = icsDuration(p.value); break;
            case "RRULE": cur.rrule = icsRrule(p.value); break;
            case "EXDATE":
                p.value.split(",").forEach(v => {
                    const d = icsDate(v, p.params);
                    if (d.date)
                        cur.exdates.push(d.date.getTime());
                });
                break;
            case "RECURRENCE-ID": {
                const d = icsDate(p.value, p.params);
                cur.recurrenceId = d.date;
                break;
            }
            }
        }
        // complete missing ends
        const finish = ev => {
            if (!ev.end) {
                if (ev.allDay)
                    ev.end = new Date(ev.start.getTime() + 86400000);
                else
                    ev.end = new Date(ev.start.getTime() + (ev.durationMs || 3600000));
            }
            if (!ev.uid)
                ev.uid = `${ev.start.getTime()}-${ev.summary || ""}`;
            ev.color = colorFor(ev.uid, sourceColor);
            ev.sourceName = sourceName;
        };
        singles.forEach(finish);
        masters.forEach(finish);
        return { masters, singles };
    }

    function addDays(d, n) {
        const c = new Date(d);
        c.setDate(c.getDate() + n);
        return c;
    }

    // Expand a recurring master into occurrences within the window.
    function expandMaster(ev, overrides, winStart, winEnd) {
        const rule = ev.rrule;
        const interval = Math.max(1, +(rule.INTERVAL || 1));
        const count = rule.COUNT ? +rule.COUNT : Infinity;
        let until = null;
        if (rule.UNTIL) {
            const u = icsDate(rule.UNTIL, {});
            if (u.date)
                until = u.date.getTime() + (u.allDay ? 86399999 : 0);
        }
        const dayIdx = { "SU": 0, "MO": 1, "TU": 2, "WE": 3, "TH": 4, "FR": 5, "SA": 6 };
        const startMs = ev.start.getTime();
        const durMs = ev.end.getTime() - ev.start.getTime();
        const out = [];
        let made = 0, guard = 0;

        const emit = occ => {
            if (guard++ > 2500 || made >= count)
                return;
            const occMs = occ.getTime();
            if (until && occMs > until)
                return;
            if (occMs + durMs < winStart || occMs > winEnd)
                return;
            if (ev.exdates.indexOf(occMs) >= 0)
                return;
            if (overrides[`${ev.uid}@${occMs}`])
                return; // replaced by a RECURRENCE-ID override
            made++;
            out.push({
                start: new Date(occMs),
                end: new Date(occMs + durMs),
                allDay: ev.allDay,
                summary: ev.summary,
                color: ev.color,
                uid: ev.uid,
                sourceName: ev.sourceName
            });
        };

        if (rule.FREQ === "DAILY") {
            const t = new Date(ev.start);
            while (guard < 2500) {
                emit(t);
                if (t.getTime() > winEnd)
                    break;
                t.setDate(t.getDate() + interval);
            }
        } else if (rule.FREQ === "WEEKLY") {
            const days = rule.BYDAY
                ? rule.BYDAY.split(",").map(s => dayIdx[s.slice(-2)]).filter(d => d !== undefined).sort((a, b) => a - b)
                : [ev.start.getDay()];
            const ws = new Date(ev.start);
            ws.setDate(ws.getDate() - ws.getDay()); // back to Sunday of start week
            for (let w = 0; guard < 2500; w++) {
                for (const d of days) {
                    const occ = new Date(ws);
                    occ.setDate(ws.getDate() + w * 7 * interval + d);
                    occ.setHours(ev.start.getHours(), ev.start.getMinutes(), 0, 0);
                    emit(occ);
                    if (occ.getTime() > winEnd)
                        break;
                }
                if (ws.getTime() + w * 7 * interval * 86400000 > winEnd + 7 * 86400000)
                    break;
            }
        } else if (rule.FREQ === "MONTHLY") {
            const t = new Date(ev.start);
            while (guard < 2500) {
                emit(t);
                if (t.getTime() > winEnd)
                    break;
                t.setMonth(t.getMonth() + interval);
            }
        } else if (rule.FREQ === "YEARLY") {
            const t = new Date(ev.start);
            while (guard < 2500) {
                emit(t);
                if (t.getTime() > winEnd)
                    break;
                t.setFullYear(t.getFullYear() + interval);
            }
        } else {
            out.push({
                start: ev.start, end: ev.end, allDay: ev.allDay,
                summary: ev.summary, color: ev.color, uid: ev.uid, sourceName: ev.sourceName
            });
        }
        return out;
    }

    function rebuild() {
        // a fully failed round must not wipe the previously loaded events
        if (root.parsedPerSource.length === 0 && root.events.length > 0)
            return;
        const now = new Date();
        const winStart = new Date(now.getFullYear(), now.getMonth(), now.getDate() - root.windowBackDays).getTime();
        const winEnd = new Date(now.getFullYear(), now.getMonth(), now.getDate() + root.windowForwardDays).getTime();
        const overrides = {};
        const singles = [];
        const masters = [];
        for (const parsed of root.parsedPerSource) {
            parsed.singles.forEach(ev => {
                if (ev.recurrenceId && ev.uid)
                    overrides[`${ev.uid}@${ev.recurrenceId.getTime()}`] = true;
            });
        }
        for (const parsed of root.parsedPerSource) {
            parsed.singles.forEach(ev => singles.push(ev));
            parsed.masters.forEach(ev => expandMaster(ev, overrides, winStart, winEnd).forEach(o => singles.push(o)));
        }
        singles.sort((a, b) => a.start.getTime() - b.start.getTime());
        root.events = singles;
    }

    // ---------- disk cache ----------
    // Last-good ICS body per source, stored in the cache dir. Reloads restore
    // the tab instantly from it; fetches rewrite it only when the content
    // actually differs (Google regenerates DTSTAMP + event order per request,
    // so comparison runs on a normalized key, not raw bytes).
    readonly property string cacheDir: `${Directories.cache}/calendars`
    property var cachedTexts: []       // parallel to sources
    property int _cacheIndex: -1

    function cacheFile(i) {
        return `${root.cacheDir}/src${i}.ics`;
    }

    function normalizedKey(text) {
        return text.replace(/^DTSTAMP:.*$/gm, "")
            .split("END:VEVENT")
            .map(s => s.trim())
            .filter(s => s.includes("BEGIN:VEVENT"))
            .sort()
            .join("\n---\n");
    }

    function loadCache() {
        root.cachedTexts = Array(root.sources.length).fill("");
        root.parsedPerSource = [];
        root._cacheIndex = 0;
        loadNextCache();
    }

    function loadNextCache() {
        if (root._cacheIndex >= root.sources.length) {
            rebuild();
            root.lastFetch = new Date();
            startRound();
            return;
        }
        cacheView.path = root.cacheFile(root._cacheIndex);
    }

    function writeCache(i, text) {
        cacheWriter.path = root.cacheFile(i);
        cacheWriter.setText(text);
    }

    FileView {
        id: cacheView
        onLoaded: {
            const i = root._cacheIndex;
            if (i < 0 || i >= root.sources.length)
                return;
            const cached = cacheView.text();
            root.cachedTexts[i] = cached;
            if (cached.includes("BEGIN:VEVENT")) {
                const src = root.sources[i];
                root.parsedPerSource.push(root.parseICS(cached, src.color, src.name));
            }
            root._cacheIndex++;
            root.loadNextCache();
        }
        onLoadFailed: {
            root._cacheIndex++;
            root.loadNextCache();
        }
    }

    FileView {
        id: cacheWriter
    }

    // ---------- fetching ----------
    property var parsedPerSource: []   // [{ singles, masters }] per configured source
    property var fetchQueue: []        // urls left to fetch this round
    readonly property bool fetching: fetchQueue.length > 0
    property int _failStreak: 0        // consecutive rounds with zero parses

    function startRound() {
        console.log("[cal-svc] startRound, sources:", root.sources.length);
        if (root.sources.length === 0) {
            root.events = [];
            return;
        }
        root.fetchQueue = root.sources.map(s => s.url);
        root.parsedPerSource = [];
        fetchNext();
    }

    function fetchNext() {
        if (root.fetchQueue.length === 0) {
            // A round where nothing parsed (network blip, TLS reset) must not
            // wipe the previously loaded events — keep them and retry soon
            // with backoff instead of waiting for the next 15-minute tick.
            if (root.parsedPerSource.length === 0) {
                root._failStreak = Math.min(root._failStreak + 1, 5);
                retryTimer.interval = Math.min(30000 * Math.pow(2, root._failStreak - 1), 300000);
                retryTimer.restart();
            } else {
                root._failStreak = 0;
            }
            rebuild();
            root.lastFetch = new Date();
            return;
        }
        const url = root.fetchQueue[0];
        const idx = root.sources.findIndex(s => s.url === url);
        const cachePath = root.cacheFile(idx >= 0 ? idx : 0);
        fetcher.command = ["bash", "-c",
            `mkdir -p '${root.cacheDir}' && touch '${cachePath}' && curl -4 -sSL --max-time 20 '${url}'`];
        fetcher.running = true;
    }

    Timer {
        id: retryTimer
        interval: 30000
        onTriggered: root.startRound()
    }

    FileView {
        id: configView
        path: root.configFile
        watchChanges: true
        onLoaded: loadConfig()
        onTextChanged: loadConfig()
        onLoadFailed: {
            root.sources = [];
            root.lastError = "No calendars configured — add " + root.configFile;
            root.rebuild();
        }

        function loadConfig() {
            try {
                const json = JSON.parse(configView.text());
                const list = json.calendars || [];
                const next = list.filter(c => c.url && c.url.length > 0)
                    .map(c => ({ name: c.name || "Calendar", url: c.url, color: c.color || "" }));
                // FileView fires both onLoaded and onTextChanged on the initial
                // load — only restart fetching when the config actually changed,
                // otherwise two fetch rounds pile up and double every event.
                if (JSON.stringify(next) === JSON.stringify(root.sources))
                    return;
                root.sources = next;
                root.lastError = root.sources.length === 0 ? "No calendars configured — add " + root.configFile : "";
                // seed from the disk cache first (instant tab restore), then
                // hit the network
                root.loadCache();
            } catch (e) {
                root.lastError = "calendars.json parse error: " + e.message;
            }
        }
    }

    Process {
        id: fetcher
        stdout: StdioCollector {
            onStreamFinished: {
                console.log("[cal-svc] fetched, len:", text.length, "vevents:", text.includes("BEGIN:VEVENT"));
                const url = root.fetchQueue[0] || "";
                const idx = root.sources.findIndex(s => s.url === url);
                const src = idx >= 0 ? root.sources[idx] : null;
                // ignore strays from aborted/duplicate runs — only the queued
                // head may contribute a parse
                if (url.length > 0 && text.length > 0 && text.includes("BEGIN:VEVENT")) {
                    const parsed = root.parseICS(text, src ? src.color : "", src ? src.name : "Calendar");
                    root.parsedPerSource.push(parsed);
                    root.lastError = "";
                    // cache write only when the calendar actually changed —
                    // Google varies DTSTAMP and event order per request, so
                    // the comparison runs on a normalized key
                    if (idx >= 0) {
                        const cached = root.cachedTexts[idx] || "";
                        if (cached.length === 0 || root.normalizedKey(cached) !== root.normalizedKey(text)) {
                            root.cachedTexts[idx] = text;
                            root.writeCache(idx, text);
                            console.log("[cal-svc] cache updated for source", idx);
                        }
                    }
                } else if (root.fetchQueue.length === root.sources.length) {
                    root.lastError = "Calendar fetch failed (no events in response)";
                }
                if (root.fetchQueue.length > 0)
                    root.fetchQueue.shift();
                root.fetchNext();
            }
        }
    }

    Timer {
        interval: 15 * 60 * 1000
        running: root.sources.length > 0
        repeat: true
        triggeredOnStart: false
        onTriggered: root.startRound()
    }

    // day rollover → refresh window + dots
    Timer {
        interval: 60 * 1000
        running: true
        repeat: true
        onTriggered: {
            const now = new Date();
            if (now.getDate() !== root.lastFetch.getDate() && root.events.length >= 0 && root.lastFetch.getTime() > 0)
                root.rebuild();
        }
    }

    Component.onCompleted: {
        // initial load happens via configView.onLoaded
    }
}
