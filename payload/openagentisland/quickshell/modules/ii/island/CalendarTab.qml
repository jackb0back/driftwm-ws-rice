pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts

// Calendar tab: month grid on the right (event dots + connected bars for
// multi-day events), current-date card + selected-day agenda on the left.
// Hovering a grid date previews that date in the agenda header — a separate
// spot from the current-date card, per the rice spec.
Item {
    id: tab

    readonly property date today: DateTime.clock.date
    property int viewYear: today.getFullYear()
    property int viewMonth: today.getMonth() // 0-11
    property date selectedDay: today
    property date previewDay: new Date(0)   // epoch = nothing hovered

    readonly property var monthNames: ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    readonly property var dayNames: ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    function daysInMonth(y, m) {
        return new Date(y, m + 1, 0).getDate();
    }
    function firstWeekday(y, m) {
        return new Date(y, m, 1).getDay();
    }
    function midnight(d) {
        return new Date(d.getFullYear(), d.getMonth(), d.getDate());
    }
    function addDays(d, n) {
        const c = midnight(d);
        c.setDate(c.getDate() + n);
        return c;
    }
    function sameDay(a, b) {
        return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
    }
    function fmtMDY(d) {
        return `${String(d.getMonth() + 1).padStart(2, "0")}/${String(d.getDate()).padStart(2, "0")}/${d.getFullYear()}`;
    }
    function fmtLong(d) {
        return `${tab.dayNames[d.getDay()]} ${tab.monthNames[d.getMonth()]} ${d.getDate()}`;
    }

    // multi-day events render as connected bars instead of dots
    function isSpan(ev) {
        return ev.end.getTime() - ev.start.getTime() > 86400000;
    }

    // multi-day events overlapping the week starting at rowStart, clipped to
    // its 7 columns and packed into lanes
    function weekBars(rowStart) {
        const rowStartMs = rowStart.getTime();
        const rowEndMs = rowStartMs + 7 * 86400000; // exclusive
        const bars = [];
        for (const ev of CalendarEvents.events) {
            if (!isSpan(ev))
                continue;
            const s = ev.start.getTime();
            const e = ev.end.getTime();
            if (e <= rowStartMs || s >= rowEndMs)
                continue;
            const first = Math.max(0, Math.round((s - rowStartMs) / 86400000));
            const last = Math.min(6, Math.round((tab.midnight(new Date(e - 1)).getTime() - rowStartMs) / 86400000));
            bars.push({ ev, startCol: first, endCol: Math.max(first, last) });
        }
        bars.sort((a, b) => a.startCol - b.startCol || (b.endCol - b.startCol) - (a.endCol - a.startCol));
        const laneEnds = [];
        for (const b of bars) {
            let lane = laneEnds.findIndex(end => end < b.startCol);
            if (lane < 0) {
                laneEnds.push(b.endCol);
                lane = laneEnds.length - 1;
            } else {
                laneEnds[lane] = b.endCol;
            }
            b.lane = lane;
        }
        return bars;
    }

    // the agenda header previews the hovered day, else shows the selected day —
    // fully declarative so nothing can break the binding chain
    property date agendaDay: previewDay.getTime() > 0 ? previewDay : selectedDay

    // navigating months invalidates whatever cell the cursor was over
    onViewMonthChanged: previewDay = new Date(0)
    onViewYearChanged: previewDay = new Date(0)

    RowLayout {
        anchors.fill: parent
        spacing: 10

        // === Left: current date + agenda ===
        ColumnLayout {
            Layout.preferredWidth: 308
            Layout.maximumWidth: 308
            Layout.fillHeight: true
            spacing: 8

            // current date — its own dedicated display
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 74
                radius: 12
                color: Qt.rgba(1, 1, 1, 0.05)

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    spacing: 0

                    StyledText {
                        Layout.fillWidth: true
                        text: `${tab.dayNames[tab.today.getDay()]}, ${tab.monthNames[tab.today.getMonth()]} ${tab.today.getDate()}`
                        font.pixelSize: Appearance.font.pixelSize.huge
                        font.weight: Font.DemiBold
                        color: IslandStyle.textColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: tab.fmtMDY(tab.today)
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.family: Appearance.font.family.monospace
                        color: IslandStyle.subtextColor
                    }
                }
            }

            // agenda header — shows the selected day, or the hovered day as a
            // live preview (deliberately NOT the current-date display)
            Rectangle {
                id: agendaHeader
                property date dayDate: tab.agendaDay
                Layout.fillWidth: true
                implicitHeight: 26
                radius: 8
                color: tab.previewDay.getTime() > 0 ? Qt.rgba(0.54, 0.70, 0.97, 0.14) : "transparent"
                Behavior on color { ColorAnimation { duration: 120 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8
                    MaterialSymbol {
                        visible: tab.previewDay.getTime() > 0
                        text: "visibility"; iconSize: 14; color: IslandStyle.accent
                    }
                    StyledText {
                        id: hdrText
                        Layout.fillWidth: true
                        text: {
                            const d = agendaHeader.dayDate;
                            return d.getTime() > 0
                                ? `${tab.fmtLong(d)}  ·  ${tab.fmtMDY(d)}`
                                : " ";
                        }
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.DemiBold
                        color: tab.previewDay.getTime() > 0 ? IslandStyle.accent : IslandStyle.textColor
                        elide: Text.ElideRight
                    }
                }
            }

            // events for the selected day
            Rectangle {
                id: agendaCard
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 12
                color: Qt.rgba(1, 1, 1, 0.05)

                readonly property var dayEvents: {
                    const all = CalendarEvents.eventsOnDay(tab.selectedDay);
                    return all.slice().sort((a, b) => (b.allDay - a.allDay) || (a.start.getTime() - b.start.getTime()));
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 6

                    StyledText {
                        text: "Events"
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.weight: Font.DemiBold
                        font.capitalization: Font.AllUppercase
                        color: IslandStyle.subtextColor
                    }

                    Item {
                        visible: agendaCard.dayEvents.length === 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        // No calendar connected at all — the empty state
                        // doubles as the setup guide so the fix for "why is
                        // this empty" lives where the question gets asked.
                        ColumnLayout {
                            visible: CalendarEvents.sources.length === 0
                            anchors.centerIn: parent
                            spacing: 6
                            width: Math.min(parent.width - 24, 300)

                            MaterialSymbol {
                                Layout.alignment: Qt.AlignHCenter
                                text: "calendar_add_on"
                                iconSize: 30
                                color: IslandStyle.subtextColor
                            }
                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                text: "No calendar connected"
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.weight: Font.DemiBold
                                color: IslandStyle.textColor
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: "In Google Calendar: Settings → your calendar → “Integrate calendar” → copy the secret iCal address, then list it in"
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: IslandStyle.subtextColor
                                wrapMode: Text.WordWrap
                                horizontalAlignment: Text.AlignHCenter
                            }
                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                text: "~/.config/illogical-impulse/calendars.json"
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.family: Appearance.font.family.monospace
                                color: IslandStyle.accent
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: '{ "calendars": [ { "name": "Personal", "url": "…basic.ics", "color": "" } ] }'
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.family: Appearance.font.family.monospace
                                color: IslandStyle.subtextColor
                                wrapMode: Text.WordWrap
                                horizontalAlignment: Text.AlignHCenter
                            }
                        }

                        // Calendars are connected — this day is just free.
                        ColumnLayout {
                            visible: CalendarEvents.sources.length > 0
                            anchors.centerIn: parent
                            spacing: 4
                            MaterialSymbol { Layout.alignment: Qt.AlignHCenter; text: "event_busy"; iconSize: 28; color: IslandStyle.subtextColor }
                            StyledText { Layout.alignment: Qt.AlignHCenter; text: "Nothing planned"; font.pixelSize: Appearance.font.pixelSize.smaller; color: IslandStyle.subtextColor }
                        }
                    }

                    ListView {
                        visible: agendaCard.dayEvents.length > 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 4
                        model: agendaCard.dayEvents
                        boundsBehavior: Flickable.StopAtBounds
                        delegate: Rectangle {
                            id: evRow
                            required property var modelData
                            width: ListView.view.width
                            height: Math.max(34, evText.implicitHeight + 14)
                            radius: 8
                            color: evHover.hovered ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(1, 1, 1, 0.04)

                            HoverHandler { id: evHover }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                spacing: 8

                                Rectangle {
                                    Layout.fillHeight: true
                                    Layout.maximumHeight: 24
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: 3
                                    radius: 1.5
                                    color: evRow.modelData.color
                                }

                                ColumnLayout {
                                    id: evText
                                    Layout.fillWidth: true
                                    spacing: 0

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: {
                                            const ev = evRow.modelData;
                                            if (ev.allDay)
                                                return "All day";
                                            const st = CalendarEvents.formatTime(ev.start);
                                            const en = CalendarEvents.formatTime(ev.end);
                                            return tab.sameDay(ev.start, ev.end) ? `${st} – ${en}` : st;
                                        }
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: IslandStyle.subtextColor
                                        elide: Text.ElideRight
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        text: evRow.modelData.summary
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        font.weight: Font.DemiBold
                                        color: IslandStyle.textColor
                                        wrapMode: Text.WordWrap
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        visible: !tab.sameDay(evRow.modelData.start, evRow.modelData.end)
                                        text: `${tab.monthNames[evRow.modelData.start.getMonth()]} ${evRow.modelData.start.getDate()} – ${tab.monthNames[evRow.modelData.end.getMonth()]} ${evRow.modelData.end.getDate()}`
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: IslandStyle.subtextColor
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // === Right: month grid ===
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: 12
            color: Qt.rgba(1, 1, 1, 0.05)

            ColumnLayout {
                id: calCol
                anchors.fill: parent
                anchors.margins: 12
                spacing: 4

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    MaterialSymbol {
                        text: "chevron_left"; iconSize: 20; color: IslandStyle.subtextColor
                        MouseArea { anchors.fill: parent; onClicked: { if (tab.viewMonth === 0) { tab.viewMonth = 11; tab.viewYear--; } else tab.viewMonth--; } }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: `${tab.monthNames[tab.viewMonth]} ${tab.viewYear}`
                        font.pixelSize: Appearance.font.pixelSize.normal
                        font.weight: Font.DemiBold
                        color: IslandStyle.textColor
                    }
                    MaterialSymbol {
                        text: "today"; iconSize: 18; color: IslandStyle.subtextColor
                        MouseArea { anchors.fill: parent; onClicked: { tab.viewYear = tab.today.getFullYear(); tab.viewMonth = tab.today.getMonth(); tab.selectedDay = tab.today; } }
                    }
                    MaterialSymbol {
                        id: refreshButton
                        text: "refresh"
                        iconSize: 18
                        color: CalendarEvents.fetching ? IslandStyle.accent : IslandStyle.subtextColor
                        opacity: CalendarEvents.fetching ? 0.55 : 1
                        MouseArea {
                            anchors.fill: parent
                            onClicked: CalendarEvents.startRound()
                        }
                        SequentialAnimation on opacity {
                            running: CalendarEvents.fetching
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.3; duration: 500 }
                            NumberAnimation { to: 1; duration: 500 }
                        }
                    }
                    MaterialSymbol {
                        text: "chevron_right"; iconSize: 20; color: IslandStyle.subtextColor
                        MouseArea { anchors.fill: parent; onClicked: { if (tab.viewMonth === 11) { tab.viewMonth = 0; tab.viewYear++; } else tab.viewMonth++; } }
                    }
                }

                // weekday letters — must line up with the 7 grid columns
                Row {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 18
                    Repeater {
                        model: ["S", "M", "T", "W", "T", "F", "S"]
                        delegate: Item {
                            id: wd
                            required property string modelData
                            width: calCol.width / 7
                            height: parent.height
                            StyledText {
                                anchors.centerIn: parent
                                text: wd.modelData
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: IslandStyle.subtextColor
                            }
                        }
                    }
                }

                // 6 week rows; multi-day bars sit behind the day numbers
                ColumnLayout {
                    id: grid
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 2

                    Repeater {
                        model: 6

                        delegate: Item {
                            id: weekRow
                            required property int index
                            readonly property int row: index
                            readonly property date rowStart: tab.addDays(new Date(tab.viewYear, tab.viewMonth, 1), -tab.firstWeekday(tab.viewYear, tab.viewMonth) + row * 7)
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            // --- connected multi-day bars (behind numbers) ---
                            Repeater {
                                model: tab.weekBars(weekRow.rowStart)

                                delegate: Rectangle {
                                    id: bar
                                    required property var modelData
                                    x: modelData.startCol * (weekRow.width / 7) + 2
                                    width: (modelData.endCol - modelData.startCol + 1) * (weekRow.width / 7) - 4
                                    height: 11
                                    y: parent.height - (modelData.lane + 1) * 13 - 1
                                    radius: 6
                                    color: Qt.alpha(modelData.ev.color, 0.30)
                                    border.width: 1
                                    border.color: Qt.alpha(modelData.ev.color, 0.55)
                                    opacity: tab.viewMonth === modelData.ev.start.getMonth() || tab.viewMonth === modelData.ev.end.getMonth() ? 1 : 0.35
                                }
                            }

                            // --- day cells ---
                            Row {
                                anchors.fill: parent
                                Repeater {
                                    model: 7

                                    delegate: Item {
                                        id: cell
                                        required property int index
                                        readonly property int col: index
                                        readonly property date dayDate: tab.addDays(weekRow.rowStart, col)
                                        readonly property bool inMonth: dayDate.getMonth() === tab.viewMonth
                                        readonly property bool isToday: tab.sameDay(dayDate, tab.today)
                                        readonly property bool isSelected: tab.sameDay(dayDate, tab.selectedDay)
                                        readonly property var dayEvents: CalendarEvents.eventsOnDay(dayDate).filter(ev => !tab.isSpan(ev))
                                        width: parent.width / 7
                                        height: parent.height

                                        MouseArea {
                                            id: cellMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            // drive preview from containsMouse: the exit of
                                            // the previous cell can arrive AFTER the next
                                            // cell's enter, so only clear when it's still ours
                                            onContainsMouseChanged: {
                                                if (containsMouse)
                                                    tab.previewDay = cell.dayDate;
                                                else if (tab.sameDay(tab.previewDay, cell.dayDate))
                                                    tab.previewDay = new Date(0);
                                            }
                                            onClicked: tab.selectedDay = cell.dayDate
                                        }

                                        // hover / selection backing
                                        Rectangle {
                                            anchors.fill: parent
                                            anchors.margins: 1
                                            radius: 8
                                            color: cell.isSelected ? Qt.rgba(0.54, 0.70, 0.97, 0.16)
                                                 : cellMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                                        }

                                        // today ring
                                        Rectangle {
                                            anchors.centerIn: numText
                                            width: numText.implicitWidth + 12
                                            height: width
                                            radius: width / 2
                                            visible: cell.isToday
                                            color: "transparent"
                                            border.width: 1.5
                                            border.color: IslandStyle.accent
                                        }

                                        StyledText {
                                            id: numText
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            anchors.verticalCenterOffset: -7
                                            text: cell.dayDate.getDate()
                                            font.pixelSize: Appearance.font.pixelSize.small
                                            font.weight: cell.isToday || cell.isSelected ? Font.DemiBold : Font.Normal
                                            color: !cell.inMonth ? "#55FFFFFF" : cell.isToday ? IslandStyle.accent : IslandStyle.textColor
                                        }

                                        // event dots (single-day events)
                                        Row {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            anchors.top: numText.bottom
                                            anchors.topMargin: 4
                                            spacing: 2
                                            Repeater {
                                                model: Math.min(3, cell.dayEvents.length)
                                                delegate: Rectangle {
                                                    required property int index
                                                    width: 5; height: 5; radius: 2.5
                                                    color: cell.dayEvents[index].color
                                                    opacity: cell.inMonth ? 1 : 0.35
                                                }
                                            }
                                            StyledText {
                                                visible: cell.dayEvents.length > 3
                                                text: `+${cell.dayEvents.length - 3}`
                                                font.pixelSize: 9
                                                color: IslandStyle.subtextColor
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
