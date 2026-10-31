import Foundation

/// Used only when DK has no single-game slate for a covered CFB game.
/// Published per-game UTIL salaries always take precedence in the builder.
nonisolated enum CFBShowdownPricing {
    // Low/mid-range shape from 66 overlapping classic/showdown players in
    // ARIZ–TTU on Oct 31, 2026. The old slot multiplier pushed every $3K
    // classic bench player to $4K+, despite DK listing them from $1K.
    // Upper anchors retain the previous fallback's range for larger slates.
    private static let curve = DFSShowdownPriceCurve(pairs: [], floor: 1000, fallback: [
        (3000, 1000), (3100, 2400), (3200, 2600), (3500, 3200), (3600, 3600),
        (3700, 4000), (3800, 4200), (4000, 4800), (4100, 5200), (4200, 5400),
        (4300, 5800), (4500, 6200), (4900, 6800), (5100, 7200), (5300, 7600),
        (5400, 8000), (5900, 9000), (6400, 9200), (7700, 10000), (8200, 10800),
        (8300, 11600), (10000, 12600), (11000, 13900), (12000, 15200), (13000, 16000)
    ])

    static func salary(from classic: Int) -> Int {
        max(1000, min(16000, Int((Double(curve.price(classic: classic)) / 200).rounded()) * 200))
    }

    /// A stale $4K floor is recognizable only when several players now
    /// have lower salaries. A single legitimate $4K player is insufficient.
    static func hasObsoleteFloor(canonical: [String: Int], current: [String: Int]) -> Bool {
        current.filter { canonical[$0.key] == 4000 && (1000..<4000).contains($0.value) }.count >= 3
    }

    /// With estimates, fix the known floor bug without moving other frozen
    /// prices. Everyone in an entered contest keeps the same star prices,
    /// and no existing lineup becomes more expensive because of this repair.
    static func repairingFloor(canonical: [String: Int], current: [String: Int]) -> [String: Int] {
        current.merging(canonical) { price, frozen in
            frozen == 4000 && (1000..<4000).contains(price) ? price : frozen
        }
    }

    /// Restore real DK-priced depth players trimmed from the classic pool.
    /// These belong to their own showdown only, never to the main slate.
    static func additionalPlayers(roster: [DFSPlayer], classicPool: [DFSPlayer], perGameSalaries: [String: [String: Int]]) -> [DFSPlayer] {
        let present = Set(classicPool.map(\.id))
        return roster.compactMap { player in
            guard !present.contains(player.id), let gid = player.gameID,
                  let prices = perGameSalaries[gid],
                  let price = RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: prices) else { return nil }
            var extra = player
            extra = DFSPlayer(id: player.id, name: player.name, team: player.team, position: player.position,
                              salary: price, projectedPoints: player.projectedPoints, gameID: gid,
                              injuryStatus: player.injuryStatus, battingOrder: player.battingOrder,
                              isConfirmedActive: true, gamesPlayed: player.gamesPlayed)
            extra.playedRecently = player.playedRecently
            extra.isStartingGoalie = player.isStartingGoalie
            extra.nflDepthRank = player.nflDepthRank
            return extra
        }
    }
}
