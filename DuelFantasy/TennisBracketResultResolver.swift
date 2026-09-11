import Foundation

nonisolated struct TennisBracketResultsSnapshot {
    let results: [String: String]
    /// Same positions as the submitted draw. Only proven first-round
    /// replacements change names; existing picks are never rewritten.
    let drawPlayers: [TennisBracketPlayer]
}

nonisolated enum TennisBracketResultResolver {
    private struct Match {
        let id: String
        let round: Int
        let winner: String
        let loser: String
    }

    static func resolve(competitions: [[String: Any]], draw: [TennisBracketPlayer],
                        drawType: DrawType, notBefore: Date?) -> TennisBracketResultsSnapshot {
        let provider = ESPNTennisResultsProvider()
        let matches: [Match] = competitions.compactMap { comp in
            guard !ESPNTennisResultsProvider.looksLikeNonSinglesCompetition(comp),
                  let sides = comp["competitors"] as? [[String: Any]], sides.count == 2,
                  !sides.contains(where: ESPNTennisResultsProvider.competitorIsMultiPlayer),
                  sides.filter({ $0["winner"] as? Bool == true }).count == 1,
                  let round = (comp["round"] as? [String: Any])?["roundType"] as? Int,
                  (1...7).contains(round) else { return nil }
            // Core indexes can contain both tours and qualifying, doubles,
            // juniors, etc. Main singles round metadata is required.
            if let type = comp["type"] as? [String: Any], let id = type["id"] as? String,
               id != (drawType == .atp ? "1" : "2") { return nil }
            if let notBefore {
                guard let rawDate = comp["date"] as? String,
                      let date = ESPNTennisResultsProvider.parseESPNCompDate(rawDate),
                      date >= notBefore.addingTimeInterval(-12 * 3600) else { return nil }
            }
            func name(_ side: [String: Any]) -> String? {
                let athlete = side["athlete"] as? [String: Any]
                return side["name"] as? String ?? athlete?["displayName"] as? String ?? athlete?["fullName"] as? String
            }
            guard let a = name(sides[0]), let b = name(sides[1]),
                  !a.isEmpty, !b.isEmpty, !a.contains("/"), !b.contains("/") else { return nil }
            let firstWon = sides[0]["winner"] as? Bool == true
            return Match(id: comp["id"] as? String ?? "\(round)|\(a)|\(b)", round: round,
                         winner: firstWon ? a : b, loser: firstWon ? b : a)
        }.sorted { $0.round != $1.round ? $0.round < $1.round : $0.id < $1.id }

        var resolvedDraw = draw
        var results: [String: String] = [:]
        var seenMatches = Set<String>()
        var conflicts = Set<String>()
        for match in matches where seenMatches.insert(match.id).inserted {
            var winners = provider.findDrawPositions(name: match.winner, in: resolvedDraw)
            var losers = provider.findDrawPositions(name: match.loser, in: resolvedDraw)
            let replaceWinner = winners.isEmpty
            let replaceLoser = losers.isEmpty
            // Only a completed, explicitly labeled R1 match with one known
            // participant proves the replacement's exact draw position.
            if match.round == 1 {
                if winners.isEmpty, losers.count == 1 { winners = [partner(of: losers[0])] }
                if losers.isEmpty, winners.count == 1, !replaceWinner { losers = [partner(of: winners[0])] }
            }
            let divisor = 1 << match.round
            let pairs = winners.flatMap { winner in
                losers.compactMap { loser -> (Int, Int)? in
                    guard winner != loser, (1...128).contains(winner), (1...128).contains(loser),
                          (winner - 1) / divisor == (loser - 1) / divisor,
                          (winner - 1) / (divisor / 2) != (loser - 1) / (divisor / 2) else { return nil }
                    return (winner, loser)
                }
            }
            // The opponent and explicit round disambiguate X. Wang's two
            // positions. Never choose the first surname match arbitrarily.
            guard pairs.count == 1, let (winnerPos, loserPos) = pairs.first else { continue }
            let slot = "\(TennisBracketEngine.rounds[match.round - 1])-\((winnerPos - 1) / divisor + 1)"
            guard !conflicts.contains(slot) else { continue }
            let winnerName = replaceWinner ? match.winner : resolvedDraw.first { $0.drawPosition == winnerPos }?.name
            let loserName = replaceLoser ? match.loser : resolvedDraw.first { $0.drawPosition == loserPos }?.name
            guard let winnerName, let loserName else { continue }
            if match.round > 1 {
                guard let sources = TennisBracketEngine.sourceSlots(for: slot),
                      let a = results[sources.0], let b = results[sources.1],
                      Set([TennisBracketEngine.normalizedName(a), TennisBracketEngine.normalizedName(b)])
                        == Set([TennisBracketEngine.normalizedName(winnerName), TennisBracketEngine.normalizedName(loserName)]) else { continue }
            }
            if let existing = results[slot], existing != winnerName {
                results.removeValue(forKey: slot)
                conflicts.insert(slot)
                continue
            }
            if match.round == 1 {
                for (position, name, replaced) in [(winnerPos, winnerName, replaceWinner), (loserPos, loserName, replaceLoser)] where replaced {
                    guard let index = resolvedDraw.firstIndex(where: { $0.drawPosition == position }) else { continue }
                    resolvedDraw[index] = TennisBracketPlayer(seed: nil, drawPosition: position, name: name, country: "", rank: 0)
                }
            }
            results[slot] = winnerName
        }
        return TennisBracketResultsSnapshot(results: TennisBracketEngine.structurallyValidResults(results), drawPlayers: resolvedDraw)
    }

    private static func partner(of position: Int) -> Int { position % 2 == 1 ? position + 1 : position - 1 }
}
