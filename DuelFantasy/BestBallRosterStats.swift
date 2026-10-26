import Foundation

/// Presentation-only ordering. Each stat appears once; the last page never
/// repeats columns from the previous one just to fill five spaces.
enum BestBallRosterStats {
    static func pages(sport: String, position: String = "QB", isPitcher: Bool = false) -> [[String]] {
        let labels: [String]
        switch sport {
        case "NBA", "NCAAB":
            labels = ["PTS", "REB", "AST", "STL", "BLK", "3PM", "TO", "DD", "TD"]
        case "NFL" where position != "QB", "CFB" where position != "QB":
            labels = position == "RB"
                ? ["CAR", "RYDS", "RTD", "REC", "RECYDS", "RECTD", "RETTD", "PYDS", "PTD", "INT"]
                : ["REC", "RECYDS", "RECTD", "RYDS", "RTD", "CAR", "RETTD", "PYDS", "PTD", "INT"]
        default:
            labels = BestBallLineupConfig.statLabels(for: sport, isPitcher: isPitcher)
        }
        return stride(from: 0, to: labels.count, by: 5).map { Array(labels[$0..<min($0 + 5, labels.count)]) }
    }
}
