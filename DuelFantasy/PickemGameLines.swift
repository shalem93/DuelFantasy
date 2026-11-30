import Foundation

/// Full-game spread and total IDs carry the accepted line for grading.
/// The board groups offers by game and market while picks keep exact IDs.
struct PickemGameLine: Hashable {
    enum Kind: String, CaseIterable {
        case margin = "sprd"
        case total = "tot"
    }

    let gameID: String
    let kind: Kind

    init?(id: String) {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, let kind = Kind(rawValue: String(parts[1])),
              let line = Double(parts[2]), line.isFinite else { return nil }
        self.gameID = String(parts[0])
        self.kind = kind
    }

    static func merge(existing: [Match], fetched: [Match]) -> [String: Match] {
        var byID: [String: Match] = [:]
        var currentID: [PickemGameLine: String] = [:]
        for match in existing + fetched {
            if let market = Self(id: match.id), let replaced = currentID.updateValue(match.id, forKey: market) {
                byID.removeValue(forKey: replaced)
            }
            byID[match.id] = match
        }
        return byID
    }

    static func rows(for game: Match, current: [Match], saved: [String: PickOption]) -> [Match] {
        let attached = current.filter { $0.id.hasPrefix(game.id + "|") && !$0.id.contains("|prop|") }
        let offers = Dictionary(attached.compactMap { match in
            Self(id: match.id).map { ($0.kind, match) }
        }, uniquingKeysWith: { _, last in last })

        var savedByKind: [Kind: String] = [:]
        for id in saved.keys.sorted() {
            guard let line = Self(id: id), line.gameID == game.id else { continue }
            if savedByKind[line.kind] == nil { savedByKind[line.kind] = id }
        }

        let lines = Kind.allCases.compactMap { kind -> Match? in
            let offer = offers[kind]
            // Older builds could accept multiple lines. Keep all picks intact
            // and show the current one if selected, otherwise the first saved.
            let selectedID = offer.flatMap { saved[$0.id] != nil ? $0.id : nil } ?? savedByKind[kind]
            guard let selectedID, let selection = saved[selectedID] else {
                return offer.map { withOptions(game, id: $0.id, options: $0.options) }
            }
            if let offer, offer.id == selectedID {
                let options = offer.options.map { $0.team == selection.team ? selection : $0 }
                return withOptions(game, id: offer.id, options: options)
            }
            // The old offer is no longer available. Show the accepted pick
            // so it can still be removed before lock, using the game's state.
            return withOptions(game, id: selectedID, options: [selection])
        }
        return lines + attached.filter { Self(id: $0.id) == nil }
    }

    private static func withOptions(_ match: Match, id: String, options: [PickOption]) -> Match {
        Match(id: id, league: match.league, awayTeam: match.awayTeam, homeTeam: match.homeTeam,
              startsAt: match.startsAt, state: match.state, statusDetail: match.statusDetail,
              awayScore: match.awayScore, homeScore: match.homeScore, options: options)
    }
}
