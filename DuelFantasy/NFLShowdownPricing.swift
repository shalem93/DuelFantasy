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
