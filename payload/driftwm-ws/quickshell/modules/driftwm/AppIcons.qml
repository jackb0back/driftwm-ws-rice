pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell

// app_id → theme icon name for the driftwm surfaces. A compact port of the
// openagentisland AppSearch resolver (desktop-entry lookup, then generic
// normalizations, then Quickshell's heuristic lookup) — always returns a
// name the caller can hand to Quickshell.iconPath with a fallback.
Singleton {
    id: root

    function iconExists(iconName) {
        if (!iconName || iconName.length == 0)
            return false;
        return (Quickshell.iconPath(iconName, true).length > 0)
            && !iconName.includes("image-missing");
    }

    function guess(appId) {
        if (!appId || appId.length == 0)
            return "image-missing";

        // Quickshell's desktop entry lookup
        const entry = DesktopEntries.byId(appId);
        if (entry?.icon)
            return entry.icon;

        // Simple guesses: as-is, lowercased, the reverse-domain tail, and
        // the two kebab normalizations
        const lowercased = appId.toLowerCase();
        const reverseDomainTail = appId.split('.').slice(-1)[0];
        const candidates = [
            appId,
            lowercased,
            reverseDomainTail,
            reverseDomainTail.toLowerCase(),
            lowercased.replace(/\s+/g, "-"),
            lowercased.replace(/_/g, "-")
        ];
        for (const candidate of candidates) {
            if (iconExists(candidate))
                return candidate;
        }

        // Quickshell's heuristic desktop entry lookup
        const heuristicEntry = DesktopEntries.heuristicLookup(appId);
        if (heuristicEntry?.icon)
            return heuristicEntry.icon;

        // Give up
        return "application-x-executable";
    }
}
