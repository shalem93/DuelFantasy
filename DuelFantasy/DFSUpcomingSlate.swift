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
                    && ((sameTeam(game.awayTeam, published.away) && sameTeam(game.homeTeam, published.home))
                        || (sameTeam(game.awayTeam, published.home) && sameTeam(game.homeTeam, published.away)))
            }
            guard hits.count == 1, ids.insert(hits[0].id).inserted else { return nil }
        }
        return ids
    }

    private func sameTeam(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            let s = s.uppercased()
            if ["EPL", "UCL", "WC"].contains(sport) {
                // ESPN MUN is Bayern; MAN is Manchester United. Keep them
                // distinct while resolving DK's MU/BAY and other club codes.
                return ["MU": "MAN", "MUN": "BAY", "ATL": "ATM", "SLO": "SLB", "ASK": "LAS", "MCI": "MNC"][s] ?? s
            }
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
                // Every game with published classic prices can supply a
                // showdown pool, even when DK hasn't posted a showdown board.
                if tournament.isSingleGame { return tournament.gameID.map(ids.contains) == true }
                guard !posted.isSingleGame else { return false }
                return Set(tournament.windowGameIDs ?? slate.includedGames.map(\.id)) == ids
            }
        }
    }
}

/// Discovery loads the real provider before advertising a date. Navigation
/// reuses that snapshot rather than making a second, fallible slate request.
@MainActor @Observable
final class DFSUpcomingCatalog {
    typealias Discovery = @Sendable (String) async -> [DFSUpcomingSlate]
    private(set) var slates: [String: [DFSUpcomingSlate]] = [:]
    @ObservationIgnored private var prepared: [String: [Date: DFSSlate]] = [:]
    @ObservationIgnored private var checkedAt: [String: Date] = [:]
    @ObservationIgnored private var revisions: [String: UUID] = [:]
    @ObservationIgnored private let discover: Discovery

    init(discover: @escaping Discovery = { await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: $0) }) {
        self.discover = discover
    }

    func slate(sport: String, day: Date, now: Date = Date()) -> DFSSlate? {
        guard let loaded = prepared[sport]?[day] else { return nil }
        return Self.prepare(loaded, published: slates[sport] ?? [], now: now)
    }

    func refresh(source: DFSViewModel, force: Bool = false) async {
        await refresh(sport: source.sport, force: force) { try await source.fetchSlateForDate($0) }
    }

    func refresh(sport: String, force: Bool = false, now: Date = Date(),
                 load: @MainActor (Date) async throws -> DFSSlate) async {
        guard force || now.timeIntervalSince(checkedAt[sport] ?? .distantPast) >= 300 else { return }
        let revision = UUID()
        revisions[sport] = revision
        checkedAt[sport] = now
        let posted = await discover(sport).filter { $0.sport == sport && $0.isUpcoming(at: now) }
        var ready: [Date: DFSSlate] = [:]
        var available: [DFSUpcomingSlate] = []
        for day in Set(posted.map(\.day)).sorted() {
            guard !Task.isCancelled, revisions[sport] == revision else { return }
            let boards = posted.filter { $0.day == day }
            do {
                let loaded = try await load(day)
                guard let supported = Self.prepare(loaded, published: boards, now: now) else { continue }
                ready[day] = supported
                available += boards.filter { !DFSUpcomingSlate.supportedTournaments(in: supported, published: [$0]).isEmpty }
            } catch {
                // A posted board is not an offer until the app can build it.
                print("[DFS-Upcoming] \(sport) \(DFSSlateDateScope.key(day)) unavailable: \(error.localizedDescription)")
            }
        }
        guard !Task.isCancelled, revisions[sport] == revision else {
            if revisions[sport] == revision { checkedAt[sport] = nil }
            return
        }
        prepared[sport] = ready
        slates[sport] = available
    }

    private static func prepare(_ slate: DFSSlate, published: [DFSUpcomingSlate], now: Date) -> DFSSlate? {
        let supported = DFSUpcomingSlate.supportedTournaments(in: slate, published: published.filter { $0.start > now })
            .filter { tournament in
                let pool: [DFSPlayer]
                if let id = tournament.gameID {
                    pool = slate.singleGamePlayers[id] ?? []
                } else if let ids = tournament.windowGameIDs {
                    pool = slate.players.filter { ids.contains($0.gameID ?? "") }
                } else {
                    pool = slate.players
                }
                return Set(pool.filter { $0.salary > 0 }.map(\.id)).count >= tournament.lineupSize
            }
        guard !supported.isEmpty else { return nil }
        return DFSSlate(tournaments: supported, includedGames: slate.includedGames, players: slate.players,
                        singleGamePlayers: slate.singleGamePlayers, realShowdownGameIDs: slate.realShowdownGameIDs)
    }
}
