import Foundation

/// Share of tournament entries rostering each player, independent of scores
/// and the leaderboard's currently displayed page.
nonisolated struct BBTFieldOwnership {
    let entryCount: Int
    let rosterCounts: [String: Int]

    init(entries: [BBTEntry]) {
        var seenEntries = Set<String>()
        var counts: [String: Int] = [:]
        for entry in entries where seenEntries.insert(entry.id).inserted {
            // A malformed duplicate pick must not count twice in one roster.
            for id in Set(entry.picks.map(\.playerID)) { counts[id, default: 0] += 1 }
        }
        entryCount = seenEntries.count
        rosterCounts = counts
    }

    func percentage(for playerID: String) -> Double? {
        guard entryCount > 0 else { return nil }
        return Double(rosterCounts[playerID] ?? 0) * 100 / Double(entryCount)
    }

    func label(for playerID: String) -> String? {
        guard let percent = percentage(for: playerID) else { return nil }
        if percent == 0 { return "0%" }
        if percent < 0.1 { return "<0.1%" }
        if percent == 100 { return "100%" }
        // Never round a nearly universal selection up to literal 100%.
        return String(format: "%.1f%%", min(percent, 99.9))
    }
}
