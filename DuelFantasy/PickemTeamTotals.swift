import Foundation

nonisolated enum PickemTeamTotalPeriod: String, CaseIterable {
    case fullGame = "ttot"
    case firstHalf = "h1ttot"

    var title: String { self == .fullGame ? "Full Game Total" : "1st Half Total" }
    var compactTitle: String { self == .fullGame ? "FULL" : "1H" }

    init?(typeName: String) {
        switch typeName {
        case "Team Total Points", "Team Total Runs", "Team Total Goals": self = .fullGame
        case "Team 1st Half Total Points": self = .firstHalf
        default: return nil
        }
    }
}

/// The period is part of a pick's immutable ID; legacy `ttot` picks remain full-game picks.
nonisolated struct PickemTeamTotalMarket {
    let baseID: String
    let period: PickemTeamTotalPeriod
    let teamID: String
    let line: Double

    init?(id: String) {
        let parts = id.components(separatedBy: "|")
        guard parts.count == 4, !parts[0].isEmpty, !parts[2].isEmpty,
              let period = PickemTeamTotalPeriod(rawValue: parts[1]),
              let line = Double(parts[3]), line.isFinite, line >= 0 else { return nil }
        baseID = parts[0]; self.period = period; teamID = parts[2]; self.line = line
    }

    static func displayName(for match: Match) -> String? {
        guard let market = Self(id: match.id) else { return nil }
        return "\(teamName(for: match)) — \(market.period.title)"
    }

    static func compactLabel(for match: Match) -> String? {
        guard let market = Self(id: match.id) else { return nil }
        let team = teamName(for: match).split(separator: " ").last.map { String($0).uppercased() } ?? "TEAM"
        return "\(market.period.compactTitle)\n\(team)"
    }

    private static func teamName(for match: Match) -> String {
        let name = match.awayTeam.components(separatedBy: " — ").first ?? match.awayTeam
        return name.hasSuffix(" Total") ? String(name.dropLast(6)) : name
    }

    /// Wait for a final, complete first-half linescore. Never substitute the final score.
    func firstHalfWinner(summary: [String: Any]) -> String? {
        guard period == .firstHalf,
              let header = summary["header"] as? [String: Any],
              let competition = (header["competitions"] as? [[String: Any]])?.first,
              ((competition["status"] as? [String: Any])?["type"] as? [String: Any])?["state"] as? String == "post",
              let competitors = competition["competitors"] as? [[String: Any]] else { return nil }
        let teams = competitors.filter {
            let team = $0["team"] as? [String: Any]
            return (team?["id"] as? String ?? (team?["id"] as? Int).map(String.init)) == teamID
        }
        guard teams.count == 1, let lines = teams[0]["linescores"] as? [[String: Any]] else { return nil }
        let periods = baseID.contains("basketball_ncaab-") || baseID.contains("basketball_ncaam-") ? 1 : 2
        guard lines.count >= periods else { return nil }
        var total = 0.0
        for period in 1...periods {
            let score: [String: Any]?
            if lines.contains(where: { $0["period"] != nil }) {
                let matching = lines.filter { ($0["period"] as? Int) == period }
                guard matching.count == 1 else { return nil }
                score = matching.first
            } else {
                score = lines[period - 1]
            }
            guard let score,
                  let value = score["value"] as? Double ?? (score["value"] as? Int).map(Double.init)
                    ?? (score["displayValue"] as? String).flatMap(Double.init),
                  value.isFinite, value >= 0, value == value.rounded() else { return nil }
            total += value
        }
        if total == line { return "PUSH" }
        return "\(total > line ? "Over" : "Under") \(pickemFormatLine(line))"
    }
}

nonisolated enum PickemTeamTotalBoard {
    struct Sample {
        let line: Double
        let odds: Double?
    }

    struct Selection {
        let line: Double
        let prices: [Double]
    }

    /// Unpriced alternate ladders do not identify a primary line. In particular,
    /// duplicate Over/Under rows must never make the lowest target the default.
    static func select(_ samples: [Sample]) -> Selection? {
        let groups = Dictionary(grouping: samples.filter { $0.line.isFinite && $0.line >= 0 }, by: \.line)
        var priced: [(selection: Selection, gap: Double)] = []
        for (line, rows) in groups {
            let prices = rows.compactMap(\.odds)
            guard prices.count == 2, prices.allSatisfy({ $0.isFinite && $0 != 0 }) else { continue }
            priced.append((Selection(line: line, prices: prices), abs(pickemImpliedProb(prices[0]) - pickemImpliedProb(prices[1]))))
        }
        if let best = priced.map(\.gap).min() {
            let winners = priced.filter { abs($0.gap - best) < 0.000001 }
            return winners.count == 1 ? winners[0].selection : nil
        }
        guard groups.count == 1, let (line, rows) = groups.first,
              rows.allSatisfy({ $0.odds == nil }) else { return nil }
        return Selection(line: line, prices: [])
    }

    static func matches(for match: Match, items: [[String: Any]], awayTeamID: String, homeTeamID: String) -> [Match] {
        struct Row {
            let teamID: String
            let period: PickemTeamTotalPeriod
            let sample: Sample
        }
        let rows = items.compactMap { item -> Row? in
            guard let name = (item["type"] as? [String: Any])?["name"] as? String,
                  let period = PickemTeamTotalPeriod(typeName: name),
                  let ref = (item["team"] as? [String: Any])?["$ref"] as? String,
                  let tid = URLComponents(string: ref)?.path.split(separator: "/").last.map(String.init),
                  let line = ((item["current"] as? [String: Any])?["target"] as? [String: Any])?["value"] as? Double else { return nil }
            let rawAmerican = (((item["odds"] as? [String: Any])?["american"] as? [String: Any])?["value"] as? String)
                ?? (((item["current"] as? [String: Any])?["over"] as? [String: Any])?["american"] as? String)
            let american = rawAmerican.flatMap { Double($0.replacingOccurrences(of: "+", with: "")) }
            return Row(teamID: tid, period: period, sample: Sample(line: line, odds: american))
        }
        var matches: [Match] = []
        for period in PickemTeamTotalPeriod.allCases {
            for (teamID, name) in [(awayTeamID, match.awayTeam), (homeTeamID, match.homeTeam)] {
                guard let selected = select(rows.filter { $0.teamID == teamID && $0.period == period }.map(\.sample)) else { continue }
                let line = pickemFormatLine(selected.line)
                let options = selected.prices.count == 2
                    ? pickemTwoWayQuotes(nameA: "Over \(line)", oddsA: selected.prices[0], nameB: "Under \(line)", oddsB: selected.prices[1])
                    : [PickOption(team: "Over \(line)", gainRR: 10, lossRR: 10), PickOption(team: "Under \(line)", gainRR: 10, lossRR: 10)]
                guard options.count == 2 else { continue }
                matches.append(Match(id: "\(match.id)|\(period.rawValue)|\(teamID)|\(line)", league: match.league,
                    awayTeam: "\(name) — \(period.title)", homeTeam: "", startsAt: match.startsAt,
                    state: match.state, statusDetail: match.statusDetail, awayScore: nil, homeScore: nil, options: options))
            }
        }
        return matches
    }
}
