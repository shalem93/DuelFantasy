import Foundation
import SwiftUI

nonisolated struct PickemSettledResult: Sendable {
    let matchID: String
    let score: PickemFinalScore
    let detail: String?
}

nonisolated struct PickemFinalGame: Sendable {
    let score: PickemFinalScore
    let data: Data

    func result(for matchID: String) -> PickemSettledResult {
        PickemSettledResult(matchID: matchID, score: score, detail: detail(for: matchID))
    }

    private func detail(for matchID: String) -> String? {
        let parts = matchID.components(separatedBy: "|")
        guard parts.count > 1 else { return score.label }
        switch parts[1] {
        case "sprd":
            return score.label
        case "tot":
            return "\(score.label) · \(score.away + score.home) total \(scoringUnit)"
        default:
            break
        }

        guard var summary = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let competition = PickemFinalScore.competition(in: summary, event: score.event),
              var header = summary["header"] as? [String: Any] else { return nil }
        header["competitions"] = [competition]
        summary["header"] = header

        switch parts[1] {
        case "h1ttot", "ttot":
            guard let market = PickemTeamTotalMarket(id: matchID),
                  let competitor = market.competitor(in: competition),
                  let side = competitor["homeAway"] as? String, side == "home" || side == "away" else { return nil }
            let team = side == "home" ? score.homeTeam : score.awayTeam
            if market.period == .firstHalf {
                let periods = pickemFirstHalfPeriodCount(sportKey: score.event.sportKey)
                guard let points = pickemPeriodPoints(for: competitor, periods: periods) else { return nil }
                return "1st half · \(team) \(points) pts"
            }
            let points = side == "home" ? score.home : score.away
            return "Final · \(team) \(points) \(scoringUnit)"
        case "h1ml", "h1sprd", "h1tot":
            guard let half = pickemFirstHalfScores(summary: summary, sportKey: score.event.sportKey) else { return nil }
            return periodLabel("Halftime", away: half.away, home: half.home, showsTotal: parts[1] == "h1tot")
        case "f5ml", "f5sprd", "f5tot":
            guard let innings = pickemF5Scores(summary: summary) else { return nil }
            return periodLabel("After 5 innings", away: innings.away, home: innings.home, showsTotal: parts[1] == "f5tot")
        case "prop":
            guard parts.count == 5 else { return nil }
            return propDetail(summary: summary, athleteID: parts[2], statKey: parts[3])
        default:
            return nil
        }
    }

    private var scoringUnit: String {
        switch score.event.sportPath {
        case "baseball": "runs"
        case "soccer", "hockey": "goals"
        default: "pts"
        }
    }

    private func periodLabel(_ period: String, away: Int, home: Int, showsTotal: Bool) -> String {
        let label = "\(period) · \(score.awayTeam) \(away) – \(score.homeTeam) \(home)"
        return showsTotal ? "\(label) · \(away + home) total \(scoringUnit)" : label
    }

    private func propDetail(summary: [String: Any], athleteID: String, statKey: String) -> String? {
        let value: Double?
        if score.event.sportPath == "football" {
            switch pickemFootballPropVerdict(summary: summary, athleteID: athleteID, statKey: statKey) {
            case .value(let actual): value = actual
            case .noParticipationRecorded: return "No stats recorded"
            case .unknown: return nil
            }
        } else if score.event.sportPath == "soccer", let statNames = pickemSoccerStatNames(for: statKey) {
            switch pickemSoccerPropVerdict(summary: summary, athleteID: athleteID, statNames: statNames) {
            case .value(let actual): value = actual
            case .confirmedDNP: return "Did not play"
            case .unknown: return nil
            }
        } else {
            value = pickemPropStat(summary: summary, athleteID: athleteID, statKey: statKey)
        }
        guard let value, value.isFinite, let unit = Self.propUnit(for: statKey, isSingular: value == 1) else { return nil }
        return "Actual · \(value.formatted(.number.precision(.fractionLength(0...1)))) \(unit)"
    }

    private static func propUnit(for statKey: String, isSingular: Bool) -> String? {
        switch statKey {
        case "payds": "passing yds"
        case "ruyds": "rushing yds"
        case "reyds": "receiving yds"
        case "rec": isSingular ? "reception" : "receptions"
        case "anytd": isSingular ? "touchdown" : "touchdowns"
        case "h": isSingular ? "hit" : "hits"
        case "hr": isSingular ? "home run" : "home runs"
        case "r": isSingular ? "run" : "runs"
        case "hrr": "hits + runs + RBI"
        case "k": isSingular ? "strikeout" : "strikeouts"
        case "pts", "hpts": isSingular ? "point" : "points"
        case "reb": isSingular ? "rebound" : "rebounds"
        case "ast", "sa": isSingular ? "assist" : "assists"
        case "pra": "pts + reb + ast"
        case "g": isSingular ? "goal" : "goals"
        case "sog": isSingular ? "shot on goal" : "shots on goal"
        case "sv", "gsv": isSingular ? "save" : "saves"
        case "sh": isSingular ? "shot" : "shots"
        case "st": isSingular ? "shot on target" : "shots on target"
        default: nil
        }
    }
}

struct PickemResultContent<Content: View>: View {
    let matchID: String?
    var finalScores: PickemFinalScores = .shared
    @ViewBuilder let content: (PickemSettledResult?) -> Content
    @State private var loadedResult: PickemSettledResult?

    var body: some View {
        content(loadedResult?.matchID == matchID ? loadedResult : nil)
            .task(id: matchID) {
                guard let matchID, let event = PickemScoreEvent(matchID: matchID) else { return }
                let result = await finalScores.result(for: matchID, event: event)
                if !Task.isCancelled { loadedResult = result }
            }
    }
}

struct PickemResultDetailLabel: View {
    let detail: String

    var body: some View {
        Text(detail)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
