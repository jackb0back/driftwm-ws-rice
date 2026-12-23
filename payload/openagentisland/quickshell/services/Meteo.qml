pragma Singleton
pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Io
import QtQuick

import qs.modules.common

// Weather from Open-Meteo (key-less, free). Location comes from
// Config.options.bar.weather.city, resolved through Open-Meteo's geocoding
// API; falls back to hard-coded Byron Center MI coordinates if geocoding
// fails. Units follow Config.options.bar.weather.useUSCS (°F / mph / in).
//
// Exposes: current conditions, the next 24 h hourly strip and a 7-day
// daily forecast — everything the Weather tab needs.
Singleton {
    id: root

    readonly property string city: Config.options.bar.weather.city
    readonly property bool useUSCS: Config.options.bar.weather.useUSCS

    // Byron Center, MI fallback
    property real lat: 42.6950
    property real lon: -85.6605
    property string resolvedCity: ""
    property bool ready: false

    property var current: null   // { temp, feelsLike, code, isDay, humidity, wind, windDir, precip, time }
    property var hourly: []      // [{ time: Date, temp, code, pop }]
    property var daily: []       // [{ date: Date, code, max, min, sunrise, sunset, pop, wind, uv, precip }]
    property string lastError: ""

    onCityChanged: geocode()
    onUseUSCSChanged: fetchForecast()

    Component.onCompleted: geocode()

    // geocoding: Open-Meteo rejects queries with state suffixes ("Byron Center
    // MI" → 0 results), so trim trailing words until something matches
    property int _geoWordCount: 0

    function geocode() {
        _geoWordCount = root.city.trim().split(/\s+/).length;
        geocodeAttempt(_geoWordCount);
    }

    function geocodeAttempt(n) {
        if (n < 1) {
            root.lastError = "geocoding found nothing for " + root.city;
            root.fetchForecast(); // fall back to hard-coded coords
            return;
        }
        const q = root.city.trim().split(/\s+/).slice(0, n)
            .map(w => w.replace(/[,:]/g, "")).filter(Boolean).join("+");
        geocoder.command = ["bash", "-c",
            `curl -4 -sSL --max-time 15 'https://geocoding-api.open-meteo.com/v1/search?name=${q}&count=5&language=en&format=json'`];
        geocoder.running = true;
    }

    function fetchForecast() {
        const units = root.useUSCS
            ? "temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch"
            : "temperature_unit=celsius&wind_speed_unit=kmh&precipitation_unit=mm";
        fetcher.command = ["bash", "-c",
            `curl -4 -sSL --max-time 20 'https://api.open-meteo.com/v1/forecast?latitude=${root.lat}&longitude=${root.lon}` +
            `&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,wind_speed_10m,wind_direction_10m` +
            `&hourly=temperature_2m,weather_code,precipitation_probability,is_day` +
            `&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,precipitation_probability_max,wind_speed_10m_max,uv_index_max,precipitation_sum` +
            `&${units}&timezone=auto&forecast_days=8'`];
        fetcher.running = true;
    }

    // WMO weather interpretation codes → { label, icon, tint }
    function describe(code, isDay) {
        if (code === 0)  return { label: "Clear sky", icon: isDay ? "clear_day" : "clear_night", tint: "#F6BF26" };
        if (code === 1)  return { label: "Mainly clear", icon: isDay ? "partly_cloudy_day" : "partly_cloudy_night", tint: "#8AB4F8" };
        if (code === 2)  return { label: "Partly cloudy", icon: isDay ? "partly_cloudy_day" : "partly_cloudy_night", tint: "#8AB4F8" };
        if (code === 3)  return { label: "Overcast", icon: "cloud", tint: "#9AA0A6" };
        if (code === 45 || code === 48) return { label: "Fog", icon: "foggy", tint: "#9AA0A6" };
        if (code >= 51 && code <= 57) return { label: "Drizzle", icon: "rainy", tint: "#4FC3F7" };
        if (code >= 61 && code <= 67) return { label: "Rain", icon: "rainy", tint: "#4FC3F7" };
        if (code >= 71 && code <= 77) return { label: "Snow", icon: "snowing", tint: "#B3E5FC" };
        if (code >= 80 && code <= 82) return { label: "Showers", icon: "rainy", tint: "#4FC3F7" };
        if (code === 85 || code === 86) return { label: "Snow showers", icon: "snowing", tint: "#B3E5FC" };
        if (code >= 95) return { label: "Thunderstorm", icon: "thunderstorm", tint: "#FFB74D" };
        return { label: "Unknown", icon: "cloud_question", tint: "#9AA0A6" };
    }

    function fmtTemp(v) {
        return Math.round(v) + "°";
    }

    function windDirName(deg) {
        const dirs = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"];
        return dirs[Math.round(deg / 22.5) % 16];
    }

    function parseForecast(json) {
        const c = json.current || {};
        root.current = {
            temp: c.temperature_2m ?? 0,
            feelsLike: c.apparent_temperature ?? 0,
            code: c.weather_code ?? 0,
            isDay: (c.is_day ?? 1) === 1,
            humidity: c.relative_humidity_2m ?? 0,
            wind: c.wind_speed_10m ?? 0,
            windDir: c.wind_direction_10m ?? 0,
            precip: c.precipitation ?? 0,
            time: new Date(c.time ?? Date.now())
        };

        // hourly: keep the next 24 hours from now
        const hs = json.hourly?.time ?? [];
        const nowMs = Date.now();
        const hours = [];
        for (let i = 0; i < hs.length; i++) {
            const t = new Date(hs[i]);
            if (t.getTime() < nowMs - 3600000)
                continue;
            hours.push({
                time: t,
                temp: json.hourly.temperature_2m[i] ?? 0,
                code: json.hourly.weather_code[i] ?? 0,
                pop: json.hourly.precipitation_probability?.[i] ?? 0,
                isDay: (json.hourly.is_day?.[i] ?? 1) === 1
            });
            if (hours.length >= 24)
                break;
        }
        root.hourly = hours;

        const ds = json.daily?.time ?? [];
        const days = [];
        for (let i = 0; i < ds.length; i++) {
            const [sy, sm, sd] = ds[i].split("-").map(Number);
            days.push({
                date: new Date(sy, sm - 1, sd),
                code: json.daily.weather_code[i] ?? 0,
                max: json.daily.temperature_2m_max[i] ?? 0,
                min: json.daily.temperature_2m_min[i] ?? 0,
                sunrise: json.daily.sunrise?.[i] ?? "",
                sunset: json.daily.sunset?.[i] ?? "",
                pop: json.daily.precipitation_probability_max?.[i] ?? 0,
                wind: json.daily.wind_speed_10m_max?.[i] ?? 0,
                uv: json.daily.uv_index_max?.[i] ?? 0,
                precip: json.daily.precipitation_sum?.[i] ?? 0
            });
        }
        root.daily = days;
        root.ready = true;
        root.lastError = "";
    }

    Process {
        id: geocoder
        stdout: StdioCollector {
            onStreamFinished: {
                let hit = null;
                try {
                    const json = JSON.parse(text);
                    hit = (json.results || []).find(r => r.country_code === "US") || json.results?.[0] || null;
                } catch (e) {}
                if (hit) {
                    root.lat = hit.latitude;
                    root.lon = hit.longitude;
                    root.resolvedCity = hit.name;
                    root.fetchForecast();
                } else if (root._geoWordCount > 1) {
                    root._geoWordCount--;
                    root.geocodeAttempt(root._geoWordCount);
                } else {
                    root.lastError = "geocoding found nothing for " + root.city;
                    root.fetchForecast(); // fall back to hard-coded coords
                }
            }
        }
    }

    Process {
        id: fetcher
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.length === 0) {
                    root.lastError = "weather fetch returned nothing";
                    return;
                }
                try {
                    root.parseForecast(JSON.parse(text));
                } catch (e) {
                    root.lastError = "weather parse error: " + e.message;
                }
            }
        }
    }

    Timer {
        interval: 15 * 60 * 1000
        running: true
        repeat: true
        triggeredOnStart: false
        onTriggered: root.fetchForecast()
    }
}
