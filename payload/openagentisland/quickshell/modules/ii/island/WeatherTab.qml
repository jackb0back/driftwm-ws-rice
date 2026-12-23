pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts

// Weather tab: current conditions on a condition-tinted animated backdrop
// (rain streaks / snow / drifting clouds / sun glow / stars), an hourly strip
// for today, and a 7-day row — click a day for its details.
Item {
    id: tab

    readonly property var cur: Meteo.current
    readonly property var desc: cur ? Meteo.describe(cur.code, cur.isDay) : null

    // ---- condition family for the animated backdrop ----
    readonly property string conditionKind: {
        if (!cur)
            return "none";
        const c = cur.code;
        if (c === 0 || c === 1)
            return cur.isDay ? "clearDay" : "clearNight";
        if (c === 2)
            return cur.isDay ? "partlyDay" : "partlyNight";
        if (c === 3 || c === 45 || c === 48)
            return "cloudy";
        if ((c >= 51 && c <= 67) || (c >= 80 && c <= 82))
            return "rain";
        if (c === 95 || c === 96 || c === 99)
            return "storm";
        if ((c >= 71 && c <= 77) || c === 85 || c === 86)
            return "snow";
        return "cloudy";
    }

    // backdrop gradient per condition
    readonly property var backdrop: {
        const nightBase = ["#0B0E14", "#10131B"];
        switch (conditionKind) {
        case "clearDay": return ["#1A2434", "#2C3A50", "#4A4230"];
        case "clearNight": return ["#080B12", "#0E1420", nightBase[1]];
        case "partlyDay": return ["#161F2C", "#242F40", "#33404E"];
        case "partlyNight": return ["#090C13", "#101623", nightBase[1]];
        case "cloudy": return ["#131722", "#1B2230", "#232B3A"];
        case "rain": return ["#0D1420", "#15202F", "#1B2A3A"];
        case "storm": return ["#0A0F18", "#131B29", "#182334"];
        case "snow": return ["#131A26", "#1B2434", "#243045"];
        default: return ["#11141B", "#171B24", "#1D2230"];
        }
    }

    function tempColor(f) {
        if (f < 32) return "#7DD3FC";
        if (f < 50) return "#8AB4F8";
        if (f < 68) return "#81C784";
        if (f < 80) return "#F6BF26";
        if (f < 90) return "#FF8A65";
        return "#E57373";
    }

    function fmtSun(iso) {
        // "2026-12-22T08:12" → "8:12 AM"
        const m = /T(\d{2}):(\d{2})/.exec(iso || "");
        if (!m)
            return "–";
        let h = +m[1];
        const ap = h >= 12 ? "PM" : "AM";
        h = h % 12;
        if (h === 0) h = 12;
        return `${h}:${m[2]} ${ap}`;
    }

    // backdrop gradient
    Rectangle {
        anchors.fill: parent
        radius: 12
        gradient: Gradient {
            GradientStop { position: 0.0; color: tab.backdrop[0] }
            GradientStop { position: 0.55; color: tab.backdrop[1] }
            GradientStop { position: 1.0; color: tab.backdrop[2] }
        }
    }

    // ---------------- animated backdrop ----------------
    Canvas {
        id: fx
        anchors.fill: parent
        contextType: "2d"

        property var particles: []
        property real frame: 0
        property string builtFor: ""

        function seededParticles() {
            particles = [];
            const rnd = () => Math.random();
            if (conditionKind === "rain" || conditionKind === "storm") {
                const n = conditionKind === "storm" ? 110 : 80;
                for (let i = 0; i < n; i++)
                    particles.push({ x: rnd(), y: rnd(), len: 14 + rnd() * 16, sp: 0.020 + rnd() * 0.014, drift: 0.10 });
            } else if (conditionKind === "snow") {
                for (let i = 0; i < 70; i++)
                    particles.push({ x: rnd(), y: rnd(), r: 1.2 + rnd() * 2.2, sp: 0.006 + rnd() * 0.006, sway: rnd() * Math.PI * 2, drift: 0.35 });
            } else if (conditionKind === "cloudy" || conditionKind === "partlyDay" || conditionKind === "partlyNight") {
                for (let i = 0; i < 7; i++)
                    particles.push({ x: rnd(), y: 0.06 + rnd() * 0.5, w: 0.16 + rnd() * 0.24, h: 0.10 + rnd() * 0.10, sp: 0.0004 + rnd() * 0.0008, a: 0.05 + rnd() * 0.06 });
            } else if (conditionKind === "clearNight" || conditionKind === "partlyNight") {
                for (let i = 0; i < 60; i++)
                    particles.push({ x: rnd(), y: rnd() * 0.8, r: 0.5 + rnd() * 1.1, tw: rnd() * Math.PI * 2, sp: 0.02 + rnd() * 0.05 });
            }
            builtFor = conditionKind;
        }

        onPaint: {
            const ctx = getContext("2d");
            if (!ctx)
                return;
            if (builtFor !== conditionKind)
                seededParticles();
            ctx.reset();
            frame += 1;

            if (conditionKind === "rain" || conditionKind === "storm") {
                ctx.strokeStyle = "rgba(140, 180, 230, 0.30)";
                ctx.lineWidth = 1.2;
                ctx.beginPath();
                for (const p of particles) {
                    p.y += p.sp;
                    p.x += p.drift * p.sp;
                    if (p.y > 1.05) { p.y = -0.06; p.x = Math.random(); }
                    const x = p.x * width, y = p.y * height;
                    ctx.moveTo(x, y);
                    ctx.lineTo(x + p.drift * p.len, y + p.len);
                }
                ctx.stroke();
                // storm: lightning flash every ~6 s
                if (conditionKind === "storm") {
                    const phase = frame % 380;
                    if (phase < 14) {
                        ctx.fillStyle = `rgba(220, 230, 255, ${0.10 * (1 - phase / 14)})`;
                        ctx.fillRect(0, 0, width, height);
                    }
                }
            } else if (conditionKind === "snow") {
                ctx.fillStyle = "rgba(225, 240, 255, 0.55)";
                for (const p of particles) {
                    p.y += p.sp;
                    p.sway += 0.03;
                    p.x += Math.sin(p.sway) * 0.0009;
                    if (p.y > 1.05) { p.y = -0.04; p.x = Math.random(); }
                    if (p.x > 1.02) p.x = -0.02;
                    ctx.beginPath();
                    ctx.arc(p.x * width, p.y * height, p.r, 0, Math.PI * 2);
                    ctx.fill();
                }
            } else if (conditionKind === "cloudy" || conditionKind === "partlyDay" || conditionKind === "partlyNight") {
                for (const p of particles) {
                    p.x += p.sp;
                    if (p.x - p.w / 2 > 1.05) p.x = -p.w / 2;
                    const g = ctx.createRadialGradient(p.x * width, p.y * height, 0, p.x * width, p.y * height, p.w * width / 2);
                    g.addColorStop(0, `rgba(200, 214, 235, ${p.a})`);
                    g.addColorStop(1, "rgba(200, 214, 235, 0)");
                    ctx.fillStyle = g;
                    ctx.fillRect(p.x * width - p.w * width / 2, p.y * height - p.h * height, p.w * width, p.h * height * 2);
                }
            } else if (conditionKind === "clearNight" || conditionKind === "partlyNight") {
                for (const p of particles) {
                    p.tw += p.sp;
                    const a = 0.25 + 0.55 * (0.5 + 0.5 * Math.sin(p.tw));
                    ctx.fillStyle = `rgba(235, 240, 255, ${a})`;
                    ctx.beginPath();
                    ctx.arc(p.x * width, p.y * height, p.r, 0, Math.PI * 2);
                    ctx.fill();
                }
            }
        }
    }

    Timer {
        interval: 42
        running: tab.visible && conditionKind !== "none"
        repeat: true
        onTriggered: fx.requestPaint()
    }

    // ---------------- content ----------------
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        // === current conditions ===
        RowLayout {
            Layout.fillWidth: true
            spacing: 14

            MaterialSymbol {
                text: tab.desc ? tab.desc.icon : "cloud_question"
                iconSize: 64
                color: tab.desc ? tab.desc.tint : IslandStyle.subtextColor
            }

            ColumnLayout {
                spacing: 0
                StyledText {
                    text: cur ? Meteo.fmtTemp(cur.temp) : "–°"
                    font.pixelSize: 58
                    font.weight: Font.DemiBold
                    color: "#F2F4F8"
                }
                StyledText {
                    text: tab.desc ? tab.desc.label : (Meteo.lastError !== "" ? Meteo.lastError : "Loading…")
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.DemiBold
                    color: tab.desc ? tab.desc.tint : IslandStyle.subtextColor
                }
            }

            Item { Layout.fillWidth: true }

            // detail chips
            RowLayout {
                spacing: 6
                Repeater {
                    model: cur ? [
                        { icon: "device_thermostat", text: `Feels ${Meteo.fmtTemp(cur.feelsLike)}` },
                        { icon: "humidity_mid", text: `${Math.round(cur.humidity)}%` },
                        { icon: "air", text: `${Math.round(cur.wind)} mph ${Meteo.windDirName(cur.windDir)}` },
                        { icon: "water_drop", text: `${cur.precip.toFixed(2)} in` }
                    ] : []
                    delegate: Rectangle {
                        id: chip
                        required property var modelData
                        implicitHeight: 26
                        implicitWidth: chipRow.implicitWidth + 18
                        radius: 13
                        color: Qt.rgba(1, 1, 1, 0.07)
                        RowLayout {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 5
                            MaterialSymbol { Layout.alignment: Qt.AlignVCenter; text: chip.modelData.icon; iconSize: 14; color: IslandStyle.subtextColor }
                            StyledText { Layout.alignment: Qt.AlignVCenter; text: chip.modelData.text; font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.textColor }
                        }
                    }
                }
            }

            // sunrise / sunset
            ColumnLayout {
                visible: Meteo.daily.length > 0
                spacing: 1
                RowLayout {
                    spacing: 5
                    MaterialSymbol { text: "wb_twilight"; iconSize: 15; color: "#FFB74D" }
                    StyledText { text: tab.fmtSun(Meteo.daily[0]?.sunrise); font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.textColor }
                }
                RowLayout {
                    spacing: 5
                    MaterialSymbol { text: "bedtime"; iconSize: 15; color: "#B39DDB" }
                    StyledText { text: tab.fmtSun(Meteo.daily[0]?.sunset); font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.textColor }
                }
            }
        }

        // === middle: hourly strip (today) or selected-day details ===
        Rectangle {
            id: middleCard
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: 12
            color: Qt.rgba(0, 0, 0, 0.22)

            // hourly strip
            Flickable {
                anchors.fill: parent
                anchors.margins: 8
                visible: tab.selectedDayIndex < 0
                contentWidth: hourRow.implicitWidth
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                Row {
                    id: hourRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4
                    Repeater {
                        model: Meteo.hourly

                        delegate: Item {
                            id: hourCell
                            required property var modelData
                            required property int index
                            width: 58
                            height: middleCard.height - 16

                            readonly property var d: Meteo.describe(modelData.code, modelData.isDay)

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: 3
                                StyledText {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: hourCell.index === 0 ? "Now" : `${hourCell.modelData.time.getHours() % 12 === 0 ? 12 : hourCell.modelData.time.getHours() % 12}${hourCell.modelData.time.getHours() >= 12 ? "PM" : "AM"}`
                                    font.pixelSize: Appearance.font.pixelSize.smallest
                                    color: IslandStyle.subtextColor
                                }
                                MaterialSymbol {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: hourCell.d.icon
                                    iconSize: 20
                                    color: hourCell.d.tint
                                }
                                StyledText {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: Meteo.fmtTemp(hourCell.modelData.temp)
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    font.weight: Font.DemiBold
                                    color: IslandStyle.textColor
                                }
                                RowLayout {
                                    Layout.alignment: Qt.AlignHCenter
                                    visible: hourCell.modelData.pop > 5
                                    spacing: 2
                                    MaterialSymbol { text: "water_drop"; iconSize: 10; color: "#4FC3F7" }
                                    StyledText { text: `${hourCell.modelData.pop}%`; font.pixelSize: Appearance.font.pixelSize.smallest; color: "#4FC3F7" }
                                }
                            }
                        }
                    }
                }
            }

            // selected-day details
            ColumnLayout {
                id: dayDetail
                anchors.fill: parent
                anchors.margins: 12
                visible: tab.selectedDayIndex >= 0
                spacing: 8

                readonly property var day: Meteo.daily[tab.selectedDayIndex] ?? null

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    MaterialSymbol { text: "calendar_month"; iconSize: 18; color: IslandStyle.accent }
                    StyledText {
                        text: dayDetail.day ? `${tab.weekdayName(dayDetail.day.date)} · ${tab.monthName(dayDetail.day.date)} ${dayDetail.day.date.getDate()}` : ""
                        font.pixelSize: Appearance.font.pixelSize.normal
                        font.weight: Font.DemiBold
                        color: IslandStyle.textColor
                    }
                    Item { Layout.fillWidth: true }
                    MaterialSymbol {
                        text: "close"; iconSize: 18; color: IslandStyle.subtextColor
                        MouseArea { anchors.fill: parent; onClicked: tab.selectedDayIndex = -1 }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 18
                    Repeater {
                        model: dayDetail.day ? [
                            { icon: "north", label: "High", value: Meteo.fmtTemp(dayDetail.day.max), tint: tempColor(dayDetail.day.max) },
                            { icon: "south", label: "Low", value: Meteo.fmtTemp(dayDetail.day.min), tint: tempColor(dayDetail.day.min) },
                            { icon: "water_drop", label: "Rain chance", value: `${dayDetail.day.pop}%`, tint: "#4FC3F7" },
                            { icon: "umbrella", label: "Precip", value: `${dayDetail.day.precip.toFixed(2)} in`, tint: "#4FC3F7" },
                            { icon: "air", label: "Wind", value: `${Math.round(dayDetail.day.wind)} mph`, tint: "#9AA0A6" },
                            { icon: "wb_sunny", label: "UV index", value: `${dayDetail.day.uv.toFixed(1)}`, tint: "#F6BF26" }
                        ] : []
                        delegate: ColumnLayout {
                            required property var modelData
                            spacing: 1
                            MaterialSymbol { text: modelData.icon; iconSize: 18; color: modelData.tint }
                            StyledText { text: modelData.value; font.pixelSize: Appearance.font.pixelSize.normal; font.weight: Font.DemiBold; color: IslandStyle.textColor }
                            StyledText { text: modelData.label; font.pixelSize: Appearance.font.pixelSize.smallest; color: IslandStyle.subtextColor }
                        }
                    }
                }

                RowLayout {
                    spacing: 16
                    RowLayout {
                        spacing: 5
                        MaterialSymbol { text: "wb_twilight"; iconSize: 15; color: "#FFB74D" }
                        StyledText { text: `Sunrise ${tab.fmtSun(dayDetail.day?.sunrise)}`; font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.textColor }
                    }
                    RowLayout {
                        spacing: 5
                        MaterialSymbol { text: "bedtime"; iconSize: 15; color: "#B39DDB" }
                        StyledText { text: `Sunset ${tab.fmtSun(dayDetail.day?.sunset)}`; font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.textColor }
                    }
                }
            }
        }

        // === 7-day row ===
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Repeater {
                model: Meteo.daily.length > 7 ? 7 : Meteo.daily.length

                delegate: Rectangle {
                    id: dayCard
                    required property int index
                    readonly property var day: Meteo.daily[index]
                    readonly property bool isSelected: tab.selectedDayIndex === index
                    Layout.fillWidth: true
                    Layout.maximumWidth: (tab.width - 28 - 6 * 6) / 7
                    implicitHeight: 95
                    radius: 10
                    color: isSelected ? Qt.rgba(0.54, 0.70, 0.97, 0.16)
                         : dayHover.hovered ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(1, 1, 1, 0.05)
                    border.width: 1
                    border.color: isSelected ? Qt.rgba(0.54, 0.70, 0.97, 0.5) : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }

                    HoverHandler { id: dayHover }
                    TapHandler { onTapped: tab.selectedDayIndex = dayCard.isSelected ? -1 : dayCard.index }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 2

                        StyledText {
                            Layout.alignment: Qt.AlignHCenter
                            text: dayCard.index === 0 ? "Today" : tab.weekdayShort(dayCard.day.date)
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.DemiBold
                            color: dayCard.index === 0 ? IslandStyle.accent : IslandStyle.textColor
                        }
                        MaterialSymbol {
                            Layout.alignment: Qt.AlignHCenter
                            text: Meteo.describe(dayCard.day.code, true).icon
                            iconSize: 24
                            color: Meteo.describe(dayCard.day.code, true).tint
                        }
                        RowLayout {
                            Layout.alignment: Qt.AlignHCenter
                            spacing: 5
                            StyledText {
                                text: Meteo.fmtTemp(dayCard.day.max)
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.weight: Font.DemiBold
                                color: tempColor(dayCard.day.max)
                            }
                            StyledText {
                                text: Meteo.fmtTemp(dayCard.day.min)
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: IslandStyle.subtextColor
                            }
                        }
                        RowLayout {
                            Layout.alignment: Qt.AlignHCenter
                            visible: dayCard.day.pop > 10
                            spacing: 2
                            MaterialSymbol { text: "water_drop"; iconSize: 10; color: "#4FC3F7" }
                            StyledText { text: `${dayCard.day.pop}%`; font.pixelSize: Appearance.font.pixelSize.smallest; color: "#4FC3F7" }
                        }
                    }
                }
            }
        }
    }

    // selected day index into Meteo.daily (-1 = none → hourly strip)
    property int selectedDayIndex: -1

    function weekdayName(d) {
        return ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][d.getDay()];
    }
    function weekdayShort(d) {
        return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][d.getDay()];
    }
    function monthName(d) {
        return ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][d.getMonth()];
    }
}
