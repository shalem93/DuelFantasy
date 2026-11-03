import Foundation
import Observation

/// A published, priced slate, rather than a date that might have contests.
nonisolated struct DFSUpcomingSlate: Identifiable, Sendable {
    struct Game: Sendable {
        let away: String
        let home: String
        let start: Date
    }
    let id: String
    let sport: String
    let name: String
    let isSingleGame: Bool
    let start: Date
    let games: [Game]
    let playerCount: Int
    var day: Date { DFSSlateDateScope.slateDay(start) }

    func isUpcoming(at now: Date) -> Bool {
        start > now && day > DFSSlateDateScope.slateDay(now)
    }

    /// Match both teams and kickoff; never let a different day's prices
    /// advertise a contest or accept one side of an ambiguous matchup.
    func gameIDs(in games: [DFSSlateGame]) -> Set<String>? {
        guard !self.games.isEmpty else { return nil }
        var ids = Set<String>()
        for published in self.games {
            let hits = games.filter { game in
                abs(game.startTime.timeIntervalSince(published.start)) < 300
                    && ((Self.sameTeam(game.awayTeam, published.away) && Self.sameTeam(game.homeTeam, published.home))
                        || (Self.sameTeam(game.awayTeam, published.home) && Self.sameTeam(game.homeTeam, published.away)))
            }
            guard hits.count == 1, ids.insert(hits[0].id).inserted else { return nil }
        }
        return ids
    }

    private static func sameTeam(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            let s = s.uppercased()
            return ["JAC": "JAX", "WAS": "WSH", "LA": "LAR", "BKN": "BRK", "PHO": "PHX", "MU": "MUN", "MAN": "MUN", "MCI": "MNC" ][s] ?? s
        }
        return RotoGrindersSalaryProvider.teamCodesMatch(key(a), key(b))
    }

    static func visible(_ slates: [Self], sport: String, loadedGames: [DFSSlateGame], now: Date) -> [Self] {
        let loadedDays = Set(loadedGames.map { DFSSlateDateScope.slateDay($0.startTime) })
        return slates.filter { $0.sport == sport && $0.isUpcoming(at: now) && !loadedDays.contains($0.day) }
            .sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    /// Keep only formats backed by the published boards for this future day.
    static func supportedTournaments(in slate: DFSSlate, published: [Self]) -> [DFSTournament] {
        slate.tournaments.filter { tournament in
            published.contains { posted in
                guard posted.sport == tournament.league else { return false }
                if ["PGA", "UFC", "NASCAR"].contains(posted.sport) {
                    return !posted.isSingleGame && tournament.tournamentType == .main
                        && slate.includedGames.contains { DFSSlateDateScope.slateDay($0.startTime) == posted.day }
                }
                guard let ids = posted.gameIDs(in: slate.includedGames) else { return false }
                if posted.isSingleGame { return tournament.isSingleGame && tournament.gameID.map(ids.contains) == true }
                guard !tournament.isSingleGame else { return false }
                return Set(tournament.windowGameIDs ?? slate.includedGames.map(\.id)) == ids
            }
        }
    }
}

/// Discovery is read-only and independent of all live contest VMs.
@MainActor @Observable
final class DFSUpcomingCatalog {
    private(set) var slates: [String: [DFSUpcomingSlate]] = [:]
    @ObservationIgnored private var checkedAt: [String: Date] = [:]

    func refresh(sport: String, force: Bool = false) async {
        guard force || Date().timeIntervalSince(checkedAt[sport] ?? .distantPast) >= 300 else { return }
        checkedAt[sport] = Date()
        let posted = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: sport)
        guard !Task.isCancelled else { checkedAt[sport] = nil; return }
        slates[sport] = posted
    }
}
