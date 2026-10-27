import Foundation

/// The box score beneath a matchup player. These are earned stats, never projections.
nonisolated enum BestBallMatchupStats {
    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    static func summary(sport: String, position: String, stats: [String: Double]) -> String? {
        func n(_ key: String) -> String { number(stats[key] ?? 0) }
        func any(_ keys: [String]) -> Bool { keys.contains { (stats[$0] ?? 0) != 0 } }
        var parts: [String] = []
        if sport == "NFL" || sport == "CFB" {
            if any(["PYDS", "PTD", "INT", "CMP", "PATT"]) || (position == "QB" && stats["PYDS"] != nil) {
                var pass: [String] = []
                if stats["CMP"] != nil, stats["PATT"] != nil { pass.append("\(n("CMP"))/\(n("PATT")) CMP") }
                pass.append("\(n("PYDS")) PASS YD")
                if any(["PTD"]) { pass.append("\(n("PTD")) TD") }
                if any(["INT"]) { pass.append("\(n("INT")) INT") }
                parts.append(pass.joined(separator: ", "))
            }
            if any(["CAR", "RYDS", "RTD"]) || (position == "RB" && stats["CAR"] != nil) {
                var rush = ["\(n("CAR")) CAR", "\(n("RYDS")) YD"]
                if any(["RTD"]) { rush.append("\(n("RTD")) TD") }
                parts.append(rush.joined(separator: ", "))
            }
            if any(["REC", "RECYDS", "RECTD", "TGT"]) || stats["REC"] != nil {
                let catches = stats["TGT"] != nil ? "\(n("REC"))/\(n("TGT")) REC" : "\(n("REC")) REC"
                var rec = [catches, "\(n("RECYDS")) YD"]
                if any(["RECTD"]) { rec.append("\(n("RECTD")) TD") }
                parts.append(rec.joined(separator: ", "))
            }
            if any(["FUM"]) { parts.append("\(n("FUM")) FUM LOST") }
            if any(["RETTD"]) { parts.append("\(n("RETTD")) RET TD") }
        } else {
            let labels: [String]
            switch sport {
            case "NBA", "NCAAB": labels = ["PTS", "REB", "AST", "STL", "BLK", "3PM", "TO"]
            case "MLB" where BestBallLineupConfig.isPitcher(position): labels = ["IP", "K", "ER", "W", "SV"]
            case "MLB": labels = ["H", "AB", "HR", "RBI", "R", "BB", "SB"]
            case "NHL" where position == "G": labels = ["SV", "GA", "W"]
            case "NHL": labels = ["G", "A", "SOG", "BS"]
            case "EPL": labels = ["G", "A", "SOT", "CRS", "TKL", "SV", "GA", "YC", "RC"]
            default: labels = []
            }
            parts = labels.compactMap { key in stats[key].map { "\(number($0)) \(key)" } }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func shortName(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count > 1, let initial = words.first?.first else { return name }
        return "\(initial). " + words.dropFirst().joined(separator: " ")
    }
}

nonisolated struct BBMatchupFixture: Equatable, Sendable {
    var id: String
    var team: String
    var opponent: String
    var home: Bool
    var start: Date
    var state: String
    var period: Int
    var clock: String
    var detail: String = ""
    var teamScore: Int?
    var opponentScore: Int?

    var matchup: String { "\(home ? "vs" : "@") \(opponent)" }
    var isUnavailable: Bool {
        let text = detail.lowercased()
        return ["postpon", "cancel", "suspend", "delay"].contains { text.contains($0) }
    }

    func status(sport: String) -> String {
        if isUnavailable { return detail }
        if state == "post" {
            guard let a = teamScore, let b = opponentScore else { return "Final" }
            return "Final \(a > b ? "W" : (a < b ? "L" : "T")) \(a)-\(b)"
        }
        if state == "in" {
            if sport == "MLB" { return detail.isEmpty ? "Live" : detail }
            let prefix: String
            switch sport {
            case "NHL": prefix = period > 3 ? "OT" : "P\(max(1, period))"
            case "NCAAB": prefix = period > 2 ? "OT" : "\(max(1, period))H"
            case "EPL": prefix = period > 2 ? "ET" : "\(max(1, period))H"
            default: prefix = period > 4 ? "OT" : "Q\(max(1, period))"
            }
            // Some feeds already include the quarter in displayClock.
            let time = clock.hasPrefix(prefix) ? clock : "\(prefix) \(clock)"
            let score = teamScore.flatMap { a in opponentScore.map { " \(a)-\($0)" } } ?? ""
            return time.trimmingCharacters(in: .whitespaces) + score
        }
        return start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// Regulation time remaining; unknown clocks never become invented progress.
    func remainingFraction(sport: String) -> Double? {
        if isUnavailable { return nil }
        if state == "pre" { return 1 }
        if state == "post" { return 0 }
        guard state == "in", ["NFL", "NBA"].contains(sport), period >= 1 else { return nil }
        if period > 4 { return 0 } // OT has no defensible regulation-time forecast.
        let pieces = clock.split(separator: ":").compactMap { Double($0) }
        let minutes = sport == "NFL" ? 15.0 : 12.0
        guard pieces.count == 2, pieces[0] >= 0, pieces[0] <= minutes,
              pieces[1] >= 0, pieces[1] < 60 else { return nil }
        return min(1, max(0, (Double(4 - period) * minutes * 60 + pieces[0] * 60 + pieces[1]) / (4 * minutes * 60)))
    }
}

nonisolated struct BBPlayerForecast: Equatable {
    let pregame: Double
    let expectedTotal: Double
    let isLive: Bool
    let isFinal: Bool
    var displayed: Double { isLive ? expectedTotal : pregame }
    var label: String { isLive ? "Live est." : "Proj" }
}

nonisolated enum BestBallForecast {
    static func player(baseline: Double?, actual: Double?, games: [BBMatchupFixture], sport: String) -> BBPlayerForecast? {
        guard let baseline, baseline.isFinite, baseline >= 0, !games.isEmpty,
              games.allSatisfy({ !$0.isUnavailable }) else { return nil }
        let final = games.allSatisfy { $0.state == "post" }
        let started = games.contains { $0.state == "in" || $0.state == "post" }
        let remaining = games.compactMap { $0.remainingFraction(sport: sport) }
        guard remaining.count == games.count else { return nil }
        // Completed games with missing box scores are pending data, not zeroes.
        if started, actual == nil { return nil }
        return BBPlayerForecast(pregame: baseline * Double(games.count),
                                expectedTotal: (actual ?? 0) + baseline * remaining.reduce(0, +),
                                isLive: started && !final, isFinal: final)
    }

    static func nflPoints(_ stats: [String: Double], dk: Bool) -> Double {
        func g(_ key: String) -> Double { stats[key] ?? 0 }
        // Expected stat lines are fractional. Do not award a certain yardage
        // bonus from an average or use another site's default fantasy score.
        return g("pass_yd") * 0.04 + g("pass_td") * 4 - g("pass_int")
            + g("rush_yd") * 0.1 + g("rush_td") * 6 + g("rec")
            + g("rec_yd") * 0.1 + g("rec_td") * 6 - g("fum_lost") * (dk ? 1 : 2)
            + (g("kr_td") + g("pr_td")) * 6
    }

    static func nbaPoints(_ stats: [String: Double], dk: Bool) -> Double {
        func g(_ key: String) -> Double { stats[key] ?? 0 }
        return g("0") + g("6") * (dk ? 1.25 : 1.2) + g("3") * 1.5
            + (g("2") + g("1")) * (dk ? 2 : 3) - g("11") * (dk ? 0.5 : 1)
            + (dk ? g("17") * 0.5 : 0)
    }

    static func teamKey(_ team: String) -> String {
        let aliases = ["WAS": "WSH", "JAX": "JAC", "GSW": "GS", "NYK": "NY", "NOP": "NO", "SAS": "SA", "PHO": "PHX", "UTH": "UTAH"]
        return aliases[team.uppercased()] ?? team.uppercased()
    }
}

nonisolated struct BBProjectionTable: Sendable {
    struct Row: Sendable {
        let id: String?
        let name: String
        let team: String
        let position: String
        let points: Double
    }
    var rows: [Row] = []
    func points(for pick: BestBallPick) -> Double? {
        if let row = rows.first(where: { $0.id == pick.playerID }) { return row.points }
        let matches = rows.filter {
            bbNormalizeName($0.name) == bbNormalizeName(pick.playerName)
                && BestBallForecast.teamKey($0.team) == BestBallForecast.teamKey(pick.playerTeam)
                && $0.position == pick.playerPosition
        }
        return matches.count == 1 ? matches[0].points : nil
    }
}
