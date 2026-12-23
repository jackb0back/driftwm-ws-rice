pragma Singleton
pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Io
import QtQuick
import qs.modules.common

// Live-ish stock watchlist backed by Yahoo Finance's unofficial chart API
// (query1.finance.yahoo.com/v8/finance/chart/<SYMBOL>) — no API key needed.
// One Process per in-flight fetch is created dynamically (Weather.qml's
// single reused Process doesn't fit here since N symbols fetch concurrently),
// following the createQmlObject-per-request idiom used by LatexRenderer.qml.
Singleton {
    id: root

    readonly property bool enable: Config.options.stocks.enable
    readonly property list<string> symbols: Config.options.stocks.symbols
    readonly property int fetchInterval: Config.options.stocks.fetchInterval * 1000

    // quotes[symbol] = { symbol, name, price, previousClose, changePercent,
    //                     currency, closesNorm: list<real>, error: string }
    property var quotes: ({})

    readonly property var tickerPattern: /^[A-Za-z.\-]{1,10}$/

    function rangeParams(r) {
        const m = {
            "1d": ["1d", "5m"],
            "1w": ["5d", "30m"],
            "1mo": ["1mo", "1d"],
            "1y": ["1y", "1wk"]
        };
        return m[r] ?? m["1d"];
    }

    function addSymbol(sym) {
        const s = (sym || "").trim().toUpperCase();
        if (s === "" || !root.tickerPattern.test(s))
            return false;
        if (Config.options.stocks.symbols.indexOf(s) !== -1)
            return true;
        Config.options.stocks.symbols = [...Config.options.stocks.symbols, s];
        return true;
    }

    function removeSymbol(sym) {
        Config.options.stocks.symbols = Config.options.stocks.symbols.filter(s => s !== sym);
        const q = Object.assign({}, root.quotes);
        delete q[sym];
        root.quotes = q;
    }

    function fetchAll(range) {
        for (const s of root.symbols)
            root.fetchOne(s, range);
    }

    function fetchOne(symbol, range) {
        if (!root.tickerPattern.test(symbol))
            return;
        const [rng, interval] = root.rangeParams(range ?? Persistent.states.stocks.range);
        const url = `https://query1.finance.yahoo.com/v8/finance/chart/${symbol}?range=${rng}&interval=${interval}`;
        const hash = Qt.md5(symbol + rng + interval + Date.now());
        const processQml = `
            import Quickshell.Io
            Process {
                id: stocksFetch_${hash}
                running: true
                command: ["curl", "-s", "-A", "Mozilla/5.0", "${url}"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        root._handleResult("${symbol}", text);
                        stocksFetch_${hash}.destroy();
                    }
                }
            }
        `;
        Qt.createQmlObject(processQml, root, `StocksFetch_${hash}`);
    }

    function _handleResult(symbol, text) {
        if (!text || text.length === 0) {
            root._setQuote(symbol, { symbol, error: "No response" });
            return;
        }
        try {
            const json = JSON.parse(text);
            const result = json?.chart?.result?.[0];
            if (!result) {
                root._setQuote(symbol, { symbol, error: json?.chart?.error?.description ?? "Not found" });
                return;
            }
            const meta = result.meta ?? {};
            const price = meta.regularMarketPrice ?? null;
            const previousClose = meta.previousClose ?? meta.chartPreviousClose ?? null;
            const changePercent = (price != null && previousClose) ? (price - previousClose) / previousClose * 100 : 0;

            const closesRaw = (result.indicators?.quote?.[0]?.close ?? []).filter(c => c != null);
            let closesNorm = [];
            if (closesRaw.length >= 2) {
                const min = Math.min(...closesRaw);
                const max = Math.max(...closesRaw);
                closesNorm = (max === min) ? closesRaw.map(() => 0.5) : closesRaw.map(c => (c - min) / (max - min));
            }

            root._setQuote(symbol, {
                symbol,
                name: meta.shortName ?? symbol,
                price,
                previousClose,
                changePercent,
                currency: meta.currency ?? "",
                closesNorm,
                error: ""
            });
        } catch (e) {
            root._setQuote(symbol, { symbol, error: "Parse error" });
            console.error(`[Stocks] ${symbol}: ${e.message}`);
        }
    }

    function _setQuote(symbol, data) {
        const q = Object.assign({}, root.quotes);
        q[symbol] = data;
        root.quotes = q;
    }

    onSymbolsChanged: root.fetchAll()

    Timer {
        interval: root.fetchInterval
        running: Config.ready && root.enable && root.symbols.length > 0
        repeat: true
        triggeredOnStart: true
        onTriggered: root.fetchAll()
    }
}
