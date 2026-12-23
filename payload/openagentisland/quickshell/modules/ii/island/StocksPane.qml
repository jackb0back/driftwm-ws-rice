pragma ComponentBehavior: Bound
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects

// Stocks tab: live-ish watchlist + chart. Two view modes toggled top-left:
// List (watchlist on the left, big chart of the selected symbol on the
// right) and Overview (grid of mini price/chart cards, one per symbol).
// Backed by services/Stocks.qml (Yahoo Finance chart API, no key needed).
Item {
    id: pane

    readonly property color cGreen: "#7EE787"
    readonly property color cRed: "#E05561"
    readonly property var ranges: ["1d", "1w", "1mo", "1y"]
    readonly property var rangeLabels: ({ "1d": "1D", "1w": "1W", "1mo": "1M", "1y": "1Y" })

    function changeColor(q) {
        return (q?.changePercent ?? 0) >= 0 ? pane.cGreen : pane.cRed;
    }
    function fmtPrice(q) {
        if (!q || q.price == null)
            return "—";
        return (q.currency === "USD" ? "$" : "") + q.price.toFixed(2);
    }
    function fmtChange(q) {
        if (!q || q.changePercent == null)
            return "";
        const c = q.changePercent;
        return (c >= 0 ? "+" : "") + c.toFixed(2) + "%";
    }

    // small pill-style toggle button, reused for view mode + range switches
    component Pill: Rectangle {
        id: pill
        property bool selected: false
        property string label: ""
        property string icon: ""
        signal clicked
        implicitHeight: 26
        implicitWidth: pillRow.implicitWidth + 20
        radius: height / 2
        color: pill.selected ? Qt.rgba(1, 1, 1, 0.14) : pillHover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
        Behavior on color { ColorAnimation { duration: 120 } }
        HoverHandler { id: pillHover }
        TapHandler { onTapped: pill.clicked() }
        RowLayout {
            id: pillRow
            anchors.centerIn: parent
            spacing: 4
            MaterialSymbol {
                visible: pill.icon !== ""
                text: pill.icon
                iconSize: 15
                color: pill.selected ? IslandStyle.textColor : IslandStyle.subtextColor
            }
            StyledText {
                visible: pill.label !== ""
                text: pill.label
                font.pixelSize: Appearance.font.pixelSize.smaller
                font.weight: pill.selected ? Font.DemiBold : Font.Normal
                color: pill.selected ? IslandStyle.textColor : IslandStyle.subtextColor
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10

        // ---- top bar: view toggle (left) + range pills (right, list mode only) ----
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Pill {
                selected: !Persistent.states.stocks.overviewMode
                icon: "view_list"
                onClicked: Persistent.states.stocks.overviewMode = false
            }
            Pill {
                selected: Persistent.states.stocks.overviewMode
                icon: "grid_view"
                onClicked: Persistent.states.stocks.overviewMode = true
            }

            Item { Layout.fillWidth: true }

            RowLayout {
                visible: !Persistent.states.stocks.overviewMode
                spacing: 4
                Repeater {
                    model: pane.ranges
                    delegate: Pill {
                        required property string modelData
                        label: pane.rangeLabels[modelData]
                        selected: Persistent.states.stocks.range === modelData
                        onClicked: {
                            Persistent.states.stocks.range = modelData;
                            if (Persistent.states.stocks.selectedSymbol !== "")
                                Stocks.fetchOne(Persistent.states.stocks.selectedSymbol, modelData);
                        }
                    }
                }
            }
        }

        // ---- content ----
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Loader {
                anchors.fill: parent
                sourceComponent: Persistent.states.stocks.overviewMode ? overviewComp : listComp
            }
        }
    }

    // ===================== LIST VIEW =====================
    Component {
        id: listComp
        RowLayout {
            anchors.fill: parent
            spacing: 10

            // --- watchlist (left) ---
            ColumnLayout {
                Layout.preferredWidth: 190
                Layout.maximumWidth: 190
                Layout.fillWidth: false
                Layout.fillHeight: true
                spacing: 8

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 34
                    radius: 10
                    color: Qt.rgba(1, 1, 1, 0.06)
                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 6
                        MaterialSymbol { text: "add"; iconSize: 16; color: IslandStyle.subtextColor }
                        StyledTextInput {
                            id: addInput
                            Layout.fillWidth: true
                            verticalAlignment: TextInput.AlignVCenter
                            Keys.onReturnPressed: { Stocks.addSymbol(text); text = ""; }
                            Keys.onEnterPressed: { Stocks.addSymbol(text); text = ""; }
                        }
                        StyledText {
                            visible: addInput.text === ""
                            text: "Add ticker…"
                            color: IslandStyle.subtextColor
                            font.pixelSize: Appearance.font.pixelSize.smaller
                        }
                    }
                }

                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentHeight: watchCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: watchCol
                        width: parent.width
                        spacing: 6

                        Repeater {
                            model: Stocks.symbols
                            delegate: Rectangle {
                                id: row
                                required property string modelData
                                readonly property var q: Stocks.quotes[row.modelData] ?? null
                                readonly property bool selected: Persistent.states.stocks.selectedSymbol === row.modelData
                                Layout.fillWidth: true
                                implicitHeight: 58
                                radius: 10
                                color: row.selected ? Qt.rgba(1, 1, 1, 0.07) : rowHover.hovered ? Qt.rgba(1, 1, 1, 0.05) : Qt.rgba(1, 1, 1, 0.03)
                                Behavior on color { ColorAnimation { duration: 100 } }
                                HoverHandler { id: rowHover }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: Persistent.states.stocks.selectedSymbol = row.modelData
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 6
                                    anchors.topMargin: 6
                                    anchors.bottomMargin: 6
                                    spacing: 2

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: row.modelData
                                            elide: Text.ElideRight
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            font.weight: Font.DemiBold
                                            color: IslandStyle.textColor
                                        }
                                        StyledText {
                                            text: pane.fmtPrice(row.q)
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: IslandStyle.textColor
                                        }
                                        MaterialSymbol {
                                            visible: rowHover.hovered
                                            text: "close"
                                            iconSize: 14
                                            color: IslandStyle.subtextColor
                                            MouseArea { anchors.fill: parent; onClicked: Stocks.removeSymbol(row.modelData) }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        spacing: 6

                                        StyledText {
                                            Layout.preferredWidth: 36
                                            text: row.q?.error ? "—" : pane.fmtChange(row.q)
                                            font.pixelSize: Appearance.font.pixelSize.smallest
                                            color: row.q?.error ? IslandStyle.subtextColor : pane.changeColor(row.q)
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Graph {
                                                anchors.fill: parent
                                                values: row.q?.closesNorm ?? []
                                                color: pane.changeColor(row.q)
                                                fillOpacity: 0.3
                                                visible: (row.q?.closesNorm ?? []).length >= 2
                                            }
                                            StyledText {
                                                anchors.centerIn: parent
                                                visible: row.q?.error ? true : false
                                                text: "!"
                                                color: IslandStyle.subtextColor
                                                font.pixelSize: Appearance.font.pixelSize.smaller
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // --- detail (right) ---
            Item {
                id: detail
                Layout.fillWidth: true
                Layout.fillHeight: true
                readonly property string sym: Persistent.states.stocks.selectedSymbol
                readonly property var q: detail.sym !== "" ? (Stocks.quotes[detail.sym] ?? null) : null

                DashboardPlaceholder {
                    anchors.fill: parent
                    visible: detail.sym === "" || Stocks.symbols.indexOf(detail.sym) === -1
                    icon: "show_chart"
                    label: Stocks.symbols.length === 0 ? "Add a ticker to get started" : "Select a stock"
                }

                ColumnLayout {
                    anchors.fill: parent
                    visible: !(detail.sym === "" || Stocks.symbols.indexOf(detail.sym) === -1)
                    spacing: 6

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        ColumnLayout {
                            spacing: 0
                            StyledText {
                                text: detail.q?.name ?? detail.sym
                                font.pixelSize: Appearance.font.pixelSize.large
                                font.weight: Font.DemiBold
                                color: IslandStyle.textColor
                            }
                            StyledText {
                                text: detail.q?.error ?? ""
                                visible: (detail.q?.error ?? "") !== ""
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: pane.cRed
                            }
                        }
                        Item { Layout.fillWidth: true }
                        StyledText {
                            text: pane.fmtPrice(detail.q)
                            font.pixelSize: Appearance.font.pixelSize.huge
                            font.weight: Font.DemiBold
                            color: IslandStyle.textColor
                        }
                        Rectangle {
                            visible: (detail.q?.error ?? "") === "" && detail.q != null
                            implicitHeight: 22
                            implicitWidth: chText.implicitWidth + 16
                            radius: 6
                            color: Qt.rgba(pane.changeColor(detail.q).r, pane.changeColor(detail.q).g, pane.changeColor(detail.q).b, 0.18)
                            StyledText {
                                id: chText
                                anchors.centerIn: parent
                                text: pane.fmtChange(detail.q)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: pane.changeColor(detail.q)
                            }
                        }
                    }

                    Rectangle {
                        id: chartBg
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 14
                        color: Qt.rgba(1, 1, 1, 0.05)
                        layer.enabled: true
                        layer.effect: OpacityMask {
                            maskSource: Rectangle {
                                width: chartBg.width
                                height: chartBg.height
                                radius: chartBg.radius
                            }
                        }
                        Graph {
                            anchors.fill: parent
                            anchors.margins: 12
                            values: detail.q?.closesNorm ?? []
                            color: pane.changeColor(detail.q)
                            fillOpacity: 0.35
                            visible: (detail.q?.closesNorm ?? []).length >= 2
                        }
                    }
                }
            }
        }
    }

    // ===================== OVERVIEW (GRID) VIEW =====================
    Component {
        id: overviewComp
        Item {
            id: ov
            anchors.fill: parent
            readonly property int cols: Math.min(3, Math.max(1, Math.ceil(Math.sqrt(Math.max(1, Stocks.symbols.length)))))

            DashboardPlaceholder {
                anchors.fill: parent
                visible: Stocks.symbols.length === 0
                icon: "grid_view"
                label: "Add a ticker to get started"
            }

            GridLayout {
                anchors.fill: parent
                visible: Stocks.symbols.length > 0
                columns: ov.cols
                rowSpacing: 8
                columnSpacing: 8

                Repeater {
                    model: Stocks.symbols
                    delegate: Rectangle {
                        id: card
                        required property string modelData
                        readonly property var q: Stocks.quotes[card.modelData] ?? null
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 14
                        color: cardHover.hovered ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(1, 1, 1, 0.05)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        HoverHandler { id: cardHover }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                Persistent.states.stocks.selectedSymbol = card.modelData;
                                Persistent.states.stocks.overviewMode = false;
                            }
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 4

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6
                                StyledText {
                                    text: card.modelData
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    font.weight: Font.DemiBold
                                    color: IslandStyle.textColor
                                }
                                Item { Layout.fillWidth: true }
                                StyledText {
                                    text: card.q?.error ? "—" : pane.fmtChange(card.q)
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: card.q?.error ? IslandStyle.subtextColor : pane.changeColor(card.q)
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: "transparent"
                                Graph {
                                    anchors.fill: parent
                                    values: card.q?.closesNorm ?? []
                                    color: pane.changeColor(card.q)
                                    fillOpacity: 0.3
                                    visible: (card.q?.closesNorm ?? []).length >= 2
                                }
                            }

                            StyledText {
                                text: pane.fmtPrice(card.q)
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: IslandStyle.textColor
                            }
                        }
                    }
                }
            }
        }
    }
}
