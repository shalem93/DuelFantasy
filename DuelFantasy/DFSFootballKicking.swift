import Foundation

/// Official FG/XP totals are authoritative. ESPN's college game logs sometimes
/// publish zero distance buckets despite nonzero makes, so a missing distance
/// breakdown must never erase the three base points for each made field goal.
nonisolated enum DFSFootballKicking {
    struct Distances: Sendable {
        let mid: Int
        let long: Int
        let longest: Int
        var bonus: Int { mid + long * 2 }
    }

    struct Line: Sendable {
        let name: String
        let team: String
        let made: Int
        let attempted: Int
        let extraPoints: Int
        let extraPointAttempts: Int
        let longest: Int

        func gameLog(id: String, date: String, sortDate: Date, opponent: String,
                     distances: Distances?, live: Bool = false) -> DFSPlayerGameLog {
            let mid = distances?.mid ?? 0, long = distances?.long ?? 0
            let longest = max(self.longest, distances?.longest ?? 0)
            var extras = ["K": 1, "FGM": made, "FGA": attempted,
                          "XPM": extraPoints, "XPA": extraPointAttempts,
                          "FG40": mid, "FG50": long, "LONG": longest]
            if live { extras["_LIVE"] = 1 }
            return DFSPlayerGameLog(
                extraStats: extras, id: id, date: date, sortDate: sortDate,
                opponent: opponent, minutes: "", points: made, rebounds: attempted,
                assists: extraPoints, steals: extraPointAttempts, blocks: mid,
                turnovers: long, fgm: longest, fga: 0, threePM: 0, threePA: 0,
                ftm: 0, fta: 0,
                fantasyPoints: Double(made * 3 + extraPoints + (distances?.bonus ?? 0)))
        }
    }

    static func line(category: [String: Any], athlete: [String: Any], team: String) -> Line? {
        guard (category["name"] as? String)?.lowercased() == "kicking",
              let info = athlete["athlete"] as? [String: Any],
              let name = info["displayName"] as? String,
              let values = athlete["stats"] as? [String] else { return nil }
        let labels = category["labels"] as? [String] ?? []
        let keys = category["keys"] as? [String] ?? []
        func value(labels aliases: Set<String>, keys semantic: Set<String>) -> String? {
            for i in values.indices {
                if (i < labels.count && aliases.contains(labels[i].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()))
                    || (i < keys.count && semantic.contains(keys[i])) { return values[i] }
            }
            return nil
        }
        func pair(_ raw: String?) -> (Int, Int)? {
            guard let raw else { return nil }
            let parts = raw.split(whereSeparator: { $0 == "/" || $0 == "-" })
            guard parts.count == 2, let made = Int(parts[0]), let attempted = Int(parts[1]),
                  made >= 0, attempted >= made else { return nil }
            return (made, attempted)
        }
        let fg = pair(value(labels: ["FG", "FGM/A", "FGM/ATT", "C/ATT"],
                            keys: ["fieldGoalsMade-fieldGoalAttempts", "fieldGoalsMade/fieldGoalAttempts"]))
        let xp = pair(value(labels: ["XP", "XPM/A", "XPM/ATT", "PAT"],
                            keys: ["extraPointsMade-extraPointAttempts", "extraPointsMade/extraPointAttempts"]))
        guard fg != nil || xp != nil else { return nil }
        let longest = Int(value(labels: ["LNG", "LONG"], keys: ["longFieldGoalMade"]) ?? "") ?? 0
        return Line(name: name, team: team, made: fg?.0 ?? 0, attempted: fg?.1 ?? 0,
                    extraPoints: xp?.0 ?? 0, extraPointAttempts: xp?.1 ?? 0, longest: longest)
    }

    static func line(payload: [String: Any], athleteID: String) -> Line? {
        for block in (payload["boxscore"] as? [String: Any])?["players"] as? [[String: Any]] ?? [] {
            let team = (block["team"] as? [String: Any])?["abbreviation"] as? String ?? ""
            for category in block["statistics"] as? [[String: Any]] ?? [] {
                for athlete in category["athletes"] as? [[String: Any]] ?? []
                    where (athlete["athlete"] as? [String: Any])?["id"] as? String == athleteID {
                    if let result = line(category: category, athlete: athlete, team: team) { return result }
                }
            }
        }
        return nil
    }

    /// A complete, unique made-kick list must agree with the official box score.
    /// Do not infer every distance from LNG, or award bonuses from another kicker,
    /// a missed attempt, a duplicate scoring play, or an incomplete feed.
    static func distances(payload: [String: Any], name: String, team: String, made: Int) -> Distances? {
        guard made > 0 else { return Distances(mid: 0, long: 0, longest: 0) }
        guard !team.isEmpty, let plays = payload["scoringPlays"] as? [[String: Any]],
              let pattern = try? NSRegularExpression(pattern: "^\\s*" + NSRegularExpression.escapedPattern(for: name)
                + "\\s+(\\d{1,2})\\s+(?:yd|yard)\\s+field\\s+goal\\b", options: .caseInsensitive) else { return nil }
        var kicks: [String: Int] = [:]
        for play in plays {
            let type = play["type"] as? [String: Any] ?? [:]
            guard (type["id"] as? String == "59" || (type["text"] as? String)?.lowercased() == "field goal good"),
                  (play["team"] as? [String: Any])?["abbreviation"] as? String == team,
                  let id = play["id"] as? String, !id.isEmpty, let text = play["text"] as? String,
                  let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text), let yards = Int(text[range]), yards > 0 else { continue }
            if let prior = kicks[id], prior != yards { return nil }
            kicks[id] = yards
        }
        guard kicks.count == made else { return nil }
        return Distances(mid: kicks.values.filter { (40..<50).contains($0) }.count,
                         long: kicks.values.filter { $0 >= 50 }.count,
                         longest: kicks.values.max() ?? 0)
    }
}
