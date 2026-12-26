import Foundation

/// ESPN attaches the successful try to the touchdown's scoring text. The try
/// has its own participants and never changes ordinary yardage, TDs or volume.
nonisolated enum DFSFootballConversions {
    private static let success = try? NSRegularExpression(
        pattern: #"\(([^()]+?)\s+(?:run|rush|pass\s+(?:to|from)\s+([^()]+?))\s+for\s+(?:two|2)[ -]point\s+conversion\)\s*$"#,
        options: .caseInsensitive
    )

    /// Number of successful tries per ESPN athlete ID in this game.
    static func counts(in summary: [String: Any]) -> [String: Int] {
        guard let success, let plays = summary["scoringPlays"] as? [[String: Any]],
              let box = summary["boxscore"] as? [String: Any],
              let teams = box["players"] as? [[String: Any]] else { return [:] }

        var counts: [String: Int] = [:]
        var seen = Set<String>()
        // Keep the latest version if a scoring correction repeats a play ID.
        for play in plays.reversed() {
            guard let id = play["id"] as? String, !id.isEmpty, seen.insert(id).inserted,
                  let text = play["text"] as? String,
                  let match = success.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let team = (play["team"] as? [String: Any])?["abbreviation"] as? String, !team.isEmpty,
                  let block = teams.first(where: { ($0["team"] as? [String: Any])?["abbreviation"] as? String == team }),
                  let groups = block["statistics"] as? [[String: Any]] else { continue }

            // A player can have several box rows. Only credit an unambiguous
            // full name on the scoring team, once per play, even on a self-pass.
            var candidates: [String: Set<String>] = [:]
            for index in 1..<match.numberOfRanges {
                guard let range = Range(match.range(at: index), in: text) else { continue }
                let key = nameKey(String(text[range]))
                if !key.isEmpty { candidates[key] = [] }
            }
            for group in groups {
                for row in group["athletes"] as? [[String: Any]] ?? [] {
                    guard let athlete = row["athlete"] as? [String: Any],
                          let athleteID = athlete["id"] as? String, !athleteID.isEmpty,
                          let name = athlete["displayName"] as? String else { continue }
                    candidates[nameKey(name)]?.insert(athleteID)
                }
            }
            for ids in candidates.values where ids.count == 1 {
                if let athleteID = ids.first { counts[athleteID, default: 0] += 1 }
            }
        }
        return counts
    }

    private static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }
}
