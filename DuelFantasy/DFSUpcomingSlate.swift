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
        DFSBoardTeamCodes.match(a, b, sport: sport)
    }

    static func visible(_ slates: [Self], sport: String, loadedGames: [DFSSlateGame],
                        loadedTournaments: [DFSTournament]? = nil, now: Date) -> [Self] {
        let loadedDays = Set(loadedGames.map { DFSSlateDateScope.slateDay($0.startTime) })
        return slates.filter { board in
            guard board.sport == sport, board.isUpcoming(at: now) else { return false }
            guard loadedDays.contains(board.day) else { return true }
            if ["PGA", "UFC", "NASCAR"].contains(sport) { return false }
            // One loaded showdown cannot suppress the rest of a priced date.
            guard let ids = board.gameIDs(in: loadedGames) else { return true }
            guard let loadedTournaments else { return false }
            return !loadedTournaments.contains { tournament in
                if board.isSingleGame { return tournament.isSingleGame && tournament.gameID.map(ids.contains) == true }
                return !tournament.isSingleGame && Set(tournament.windowGameIDs ?? loadedGames.map(\.id)) == ids
            }
        }.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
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

    /// Providers may have legacy time-of-day windows, or omit a Turbo/Late
    /// subset of Main. Restore each complete posted classic scope without
    /// changing any existing contest identity or the loaded player pool.
    static func includingPublishedClassics(in slate: DFSSlate, published: [Self]) -> DFSSlate {
        guard let template = slate.tournaments.first(where: { !$0.isSingleGame && $0.tournamentType == .main }),
              !["PGA", "UFC", "NASCAR"].contains(template.league) else { return slate }
        var tournaments = slate.tournaments
        let boards = published.filter { !$0.isSingleGame }.sorted {
            if $0.games.count != $1.games.count { return $0.games.count > $1.games.count }
            return $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        for (index, board) in boards.enumerated() {
            guard board.sport == template.league, let ids = board.gameIDs(in: slate.includedGames), ids.count >= 2 else { continue }
            let exists = tournaments.contains { !$0.isSingleGame && Set($0.windowGameIDs ?? slate.includedGames.map(\.id)) == ids }
            if exists { continue }
            let pool = slate.players.filter { ids.contains($0.gameID ?? "") && $0.salary > 0 }
            guard Set(pool.map(\.id)).count >= template.lineupSize,
                  ids.isSubset(of: Set(pool.compactMap(\.gameID))) else { continue }
            let name = board.name.lowercased()
            let label: String
            if index == 0 { label = "Main Slate" }
            else if name.contains("early") { label = "Early Only Slate" }
            else if name.contains("late") { label = "Late Only Slate" }
            else if name.contains("night") { label = "Night Only Slate" }
            else {
                let time = DFSSlateDateScope.label(board.start, template: "jm")
                label = name.contains("turbo") ? "Turbo · \(time)" : "\(time) Slate"
            }
            let token = board.id.hasPrefix(board.sport + "-") ? String(board.id.dropFirst(board.sport.count + 1)) : board.id
            for size in [2, 3, 5, 10, 2000] {
                let title = size == 2000 ? "\(board.sport) Grand Tournament" : size == 2 ? "Heads Up" : "\(size)-Man"
                tournaments.append(.init(id: "\(board.sport.lowercased())-\(DFSSlateDateScope.key(board.day))-dk-\(token)-\(size)",
                    title: index == 0 ? title : "\(label) \(title)", league: board.sport, entryCount: size,
                    lineupSize: template.lineupSize, salaryCap: template.salaryCap, rosterSlots: template.rosterSlots,
                    tournamentType: index == 0 ? .main : .evening, windowGameIDs: ids.sorted(), slateLabel: label))
            }
        }
        return .init(tournaments: tournaments, includedGames: slate.includedGames, players: slate.players,
            singleGamePlayers: slate.singleGamePlayers, realShowdownGameIDs: slate.realShowdownGameIDs)
    }

}

/// Abbreviations belong to a sport: LA is the Kings in NHL and the Rams
/// in NFL. Applying NFL aliases to every board silently rejected NHL Main.
nonisolated enum DFSBoardTeamCodes {
    static func key(_ raw: String, sport: String) -> String {
        let code = raw.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch sport.uppercased() {
        case "EPL", "UCL", "WC", "SOC": return SoccerTeamCodes.key(code)
        case "NHL", "NBA", "WNBA":
            return RotoGrindersSalaryProvider.LineupHQSlatePlayer.teamKey(code == "BRK" ? "BKN" : code)
        case "NFL": return ["JAC": "JAX", "WAS": "WSH", "LA": "LAR"][code] ?? code
        case "CFB", "NCAAM":
            return ["CINCY": "CIN", "UH": "HOU", "UW": "WASH", "SSU": "SAC", "UMASS": "MASS",
                    "SCAR": "SC", "BAMA": "ALA", "MIZZ": "MIZ", "UCONN": "CONN", "VAND": "VAN",
                    "NCST": "NCSU", "NMST": "NMSU", "JACST": "JVST"][code] ?? code
        default: return code
        }
    }
    static func match(_ a: String, _ b: String, sport: String) -> Bool {
        let a = key(a, sport: sport), b = key(b, sport: sport)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if SoccerTeamCodes.isSoccer(sport) || sport.uppercased() == "NHL" { return a == b }
        return RotoGrindersSalaryProvider.teamCodesMatch(a, b)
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
        defer {
            // A tab switch can interrupt validation halfway through. Retain
            // completed dates, but allow an immediate retry for the rest.
            if Task.isCancelled, revisions[sport] == revision { checkedAt[sport] = nil }
        }
        let posted = await discover(sport).filter { $0.sport == sport && $0.isUpcoming(at: now) }
        guard !Task.isCancelled, revisions[sport] == revision else { return }
        let previous = prepared[sport] ?? [:]
        var ready: [Date: DFSSlate] = [:]
        var available: [DFSUpcomingSlate] = []
        // Keep already validated, still-posted dates visible during a refresh.
        // Withdrawn boards disappear as soon as the new listing arrives.
        for (day, slate) in previous {
            let boards = posted.filter { $0.day == day }
            if let supported = Self.prepare(slate, published: boards, now: now) {
                ready[day] = supported
                available += boards.filter { !DFSUpcomingSlate.supportedTournaments(in: supported, published: [$0]).isEmpty }
            }
        }
        prepared[sport] = ready
        slates[sport] = available
        for day in Set(posted.map(\.day)).sorted() {
            guard !Task.isCancelled, revisions[sport] == revision else { return }
            let boards = posted.filter { $0.day == day }
            let supported: DFSSlate?
            do {
                let loaded = try await load(day)
                supported = Self.prepare(loaded, published: boards, now: now)
            } catch {
                // A posted board is not an offer until the app can build it.
                print("[DFS-Upcoming] \(sport) \(DFSSlateDateScope.key(day)) unavailable: \(error.localizedDescription)")
                let transient: Set<URLError.Code> = [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet]
                if let urlError = error as? URLError, transient.contains(urlError.code), let cached = previous[day] {
                    supported = Self.prepare(cached, published: boards, now: now)
                } else { supported = nil }
            }
            guard !Task.isCancelled, revisions[sport] == revision else { return }
            ready[day] = supported
            available.removeAll { $0.day == day }
            if let supported {
                available += boards.filter { !DFSUpcomingSlate.supportedTournaments(in: supported, published: [$0]).isEmpty }
            }
            // Publish each playable date immediately. A slow later date must
            // not hold the button (or the nearest contests) off screen.
            prepared[sport] = ready
            slates[sport] = available
        }
    }

    private static func prepare(_ slate: DFSSlate, published: [DFSUpcomingSlate], now: Date) -> DFSSlate? {
        let posted = published.filter { $0.start > now }
        let slate = DFSUpcomingSlate.includingPublishedClassics(in: slate, published: posted)
        let supported = DFSUpcomingSlate.supportedTournaments(in: slate, published: posted)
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
