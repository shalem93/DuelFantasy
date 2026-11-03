import Foundation

/// Estimates only for games without a published DK showdown board. The
/// position floors differ: NFL classic RB $4K / WR $3K / TE $2.5K can all
/// become $200 UTIL; classic-floor QBs still cost roughly $6K in showdown.
/// Anchors follow the Nov 1 DEN–KC and Nov 5 JAX–BAL DK/LineupHQ pairs.
nonisolated enum NFLShowdownPricing {
    static func salary(from classic: Int, position: String = "WR") -> Int {
        let anchors: [(Int, Int)]
        switch position.uppercased() {
        case "QB": anchors = [(4000, 6000), (4300, 8400), (5100, 9000), (6000, 10000), (6400, 10600), (8000, 12400), (10000, 14400)]
        case "RB", "FB": anchors = [(4000, 200), (4200, 3200), (4900, 5800), (5300, 7200), (6400, 9800), (6700, 10200), (8800, 11800), (10000, 14000)]
        case "TE": anchors = [(2500, 200), (2900, 4000), (3400, 4400), (4300, 7400), (5000, 8000), (7000, 10400), (9000, 12400)]
        case "DST", "DEF": anchors = [(2000, 2800), (2300, 3200), (3400, 4400), (3900, 5800), (5000, 6800)]
        case "K": anchors = [(2000, 3800), (3000, 4200), (4000, 4800), (5000, 5400)]
        default: anchors = [(3000, 200), (3400, 3800), (3500, 4000), (4200, 7000), (4900, 7800), (5400, 8400), (6300, 9400), (7400, 10400), (9000, 12400), (11000, 14400)]
        }
        let curve = DFSShowdownPriceCurve(pairs: [], floor: 200, fallback: anchors)
        return max(200, min(16000, Int((Double(curve.price(classic: classic)) / 200).rounded()) * 200))
    }

    /// Classic boards compress depth players onto one positional minimum.
    /// Separate that tier with pregame season production and the current role,
    /// never with the salary-derived bot projection or live fantasy points.
    static func salary(for player: DFSPlayer, seasonAverage: Double? = nil) -> Int {
        let position = player.position.uppercased()
        let base = salary(from: player.salary, position: position)
        guard ["RB", "FB", "WR", "TE"].contains(position), base < 2400 else { return base }
        guard !NFLDFSBotPolicy.isUnavailable(player.injuryStatus ?? ""), player.nflDepthRank != 0 else { return 200 }

        let roleBonus: Double
        let productionWeight: Double
        if let rank = player.nflDepthRank, rank > 0 {
            // WR ranks merge the three starting rows; RB/TE have one row.
            let depth = position == "WR" ? max(1, rank - 2) : rank
            switch depth {
            case 1: (roleBonus, productionWeight) = (800, 1)
            case 2: (roleBonus, productionWeight) = (400, 0.9)
            case 3: (roleBonus, productionWeight) = (200, 0.75)
            case 4: (roleBonus, productionWeight) = (0, 0.5)
            default: (roleBonus, productionWeight) = (0, 0.25)
            }
        } else {
            // Missing charts are different from a known absence. Production
            // still distinguishes reserves when the depth feed is unavailable.
            (roleBonus, productionWeight) = (0, 1)
        }
        let average = seasonAverage.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let depthPrice = min(2400, 200 + roleBonus + min(average, 20) * 400 * productionWeight)
        // Join the existing curve as it rises above the cheap range; do not
        // stack a second production premium onto an already higher estimate.
        let price = max(Double(base), depthPrice)
        return max(200, Int((price / 200).rounded()) * 200)
    }

    static func hasObsoleteFloor(canonical: [String: Int], current: [String: Int]) -> Bool {
        current.filter { id, price in
            canonical[id].map { wasOldMinimum($0) && (200..<4000).contains(price) } == true
        }.count >= 3
    }

    /// Repair the old shelf before kickoff without increasing any frozen
    /// star salary or changing a submitted roster. Locked fields stay frozen.
    static func repairingFloor(canonical: [String: Int], current: [String: Int]) -> [String: Int] {
        current.merging(canonical) { price, frozen in
            wasOldMinimum(frozen) && (200..<4000).contains(price) ? price : frozen
        }
    }

    private static func wasOldMinimum(_ price: Int) -> Bool {
        // Generic slot scaling put classic-floor RBs ($4K) at $6,100,
        // while WR/TE minimums sat at $4K–$4.5K.
        (4000...4500).contains(price) || price == 6100
    }

}
