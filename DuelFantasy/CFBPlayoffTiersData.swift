import Foundation

nonisolated enum CFBPlayoffTiers {
    static let year = 2026
    static let tournamentID = "cfb-playoffs-\(year)"
    static let title = "CFB Playoff Tiers"
    static let tournamentPrefix = "cfb-playoffs-"

    struct Game: Sendable {
        let id: String
        let kickoff: Date

        init(_ id: String, _ kickoff: String) {
            self.id = id
            self.kickoff = ISO8601DateFormatter().date(from: kickoff)!
        }
    }

    // ESPN's CFP event slots are published before later-round teams are known.
    // Keep the IDs fixed so no regular-season game or non-playoff bowl can score.
    static let games = [
        Game("401874295", "2026-12-19T01:00:00Z"),
        Game("401874296", "2026-12-19T17:00:00Z"),
        Game("401874297", "2026-12-19T20:30:00Z"),
        Game("401874298", "2026-12-20T00:30:00Z"),
        Game("401874299", "2026-12-31T00:30:00Z"),
        Game("401874320", "2027-01-01T17:00:00Z"),
        Game("401874342", "2027-01-01T21:00:00Z"),
        Game("401874321", "2027-01-02T01:00:00Z"),
        Game("401874300", "2027-01-15T00:30:00Z"),
        Game("401874301", "2027-01-16T00:30:00Z"),
        Game("401874322", "2027-01-26T00:30:00Z")
    ]
    static let teams: [String: String] = [
        "61": "UGA", "254": "UTAH", "87": "ND", "154": "WAKE",
        "251": "TEX", "2633": "TENN", "2390": "MIA", "252": "BYU",
        "84": "IU", "2641": "TTU", "2294": "IOWA", "68": "BOIS"
    ]
    static let opensAt = ISO8601DateFormatter().date(from: "2026-12-06T17:08:00Z")!
    static var lockTime: Date { games[0].kickoff }

    static func isInWindow(_ date: Date = Date()) -> Bool {
        date >= opensAt && date < lockTime
    }

    @MainActor static let config = PlayoffTiersSportConfig(
        sport: "CFB",
        tournamentID: tournamentID,
        title: title,
        season: String(year),
        emptyPoolMessage: "The CFP player board is unavailable.",
        botCacheKey: "cfb_playoff_tiers_bots",
        resultLeague: "cfb-playoff-tiers",
        tierLabels: (1...6).map { "Tier \($0)" },
        isInWindow: { isInWindow() },
        generateTiers: { PlayoffTiersEngine.generateTiers(from: $0) },
        provider: ESPNCollegeFootballPlayoffTiersProvider()
    )

    // Frozen on Selection Day using the current ESPN rosters and the last
    // five 2026 games per team. Projections include expected games by seed.
    struct BoardPlayer: Decodable {
        let id: String
        let name: String
        let team: String
        let position: String
        let projectedPoints: Double
        let perGameAvg: Double
        let gamesPlayed: Int

        var tierPlayer: PlayoffTiersPlayer {
            PlayoffTiersPlayer(id: id, name: name, team: team, position: position,
                tier: 0, projectedPoints: projectedPoints, gamesPlayed: gamesPlayed,
                totalFantasyPoints: 0, perGameAvg: perGameAvg, imageURL: nil, isEliminated: false)
        }
    }
}

extension PlayoffTiersSportConfig {
    @MainActor static let cfb = CFBPlayoffTiers.config
}

nonisolated struct CFBPlayoffBoxScore: Sendable {
    let points: [String: Double]
    let eliminatedTeam: String?
    var isFinal: Bool { eliminatedTeam != nil }

    init?(gameID: String, summary: [String: Any]) {
        guard CFBPlayoffTiers.games.contains(where: { $0.id == gameID }),
              let header = summary["header"] as? [String: Any],
              let competition = (header["competitions"] as? [[String: Any]])?.first,
              competition["id"] as? String == gameID,
              let status = (competition["status"] as? [String: Any])?["type"] as? [String: Any],
              let state = status["state"] as? String, state == "in" || state == "post",
              let competitors = competition["competitors"] as? [[String: Any]], competitors.count == 2,
              let players = (summary["boxscore"] as? [String: Any])?["players"] as? [[String: Any]], players.count == 2 else { return nil }

        func teamID(_ record: [String: Any]) -> String? {
            (record["team"] as? [String: Any])?["id"] as? String
        }
        let teams = Set(competitors.compactMap(teamID))
        guard teams.count == 2, teams == Set(players.compactMap(teamID)),
              teams.allSatisfy({ CFBPlayoffTiers.teams[$0] != nil }) else { return nil }

        if state == "post" {
            guard status["completed"] as? Bool == true,
                  let name = status["name"] as? String, name.hasPrefix("STATUS_FINAL"),
                  footballFinalBoxScoreIsComplete(summary, allowExtraAthleteRows: true),
                  competitors.count(where: { $0["winner"] as? Bool == true }) == 1,
                  let loser = competitors.first(where: { $0["winner"] as? Bool != true }),
                  let id = teamID(loser), let team = CFBPlayoffTiers.teams[id] else { return nil }
            eliminatedTeam = team
        } else {
            eliminatedTeam = nil
        }
        let scores = ESPNBestBallWeeklyScoringProvider.parseFootballSummaryEntries(
            json: summary, prefix: "cfb-", restrictTo: nil, dk: true
        )
        guard !scores.isEmpty else { return nil }
        points = Dictionary(uniqueKeysWithValues: scores.map { ($0.fullID, $0.fpts) })
    }
}

actor ESPNCollegeFootballPlayoffTiersProvider: PlayoffTiersDataProviding {
    private let session: URLSession
    private var boxes: [String: CFBPlayoffBoxScore] = [:]
    private var refreshTask: Task<Void, Never>?
    private var lastRefresh = Date.distantPast

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchPlayoffPlayers() async throws -> [PlayoffTiersPlayer] {
        guard let url = Bundle.main.url(forResource: "CFBPlayoffTiers2026Players", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let players = try JSONDecoder().decode([CFBPlayoffTiers.BoardPlayer].self, from: Data(contentsOf: url))
        return players.map(\.tierPlayer)
    }

    func fetchPlayoffLockTime() async -> Date? { CFBPlayoffTiers.lockTime }

    func hasPlayoffGamesStarted() async -> Bool {
        await refresh()
        return !boxes.isEmpty
    }

    func fetchPlayoffScores(playerIDs: Set<String>) async -> [String: Double] {
        await refresh()
        guard !boxes.isEmpty else { return [:] }
        var totals = Dictionary(uniqueKeysWithValues: playerIDs.map { ($0, 0.0) })
        for game in CFBPlayoffTiers.games {
            guard let box = boxes[game.id] else { continue }
            for (id, points) in box.points where playerIDs.contains(id) {
                totals[id, default: 0] += points
            }
        }
        return totals
    }

    func fetchEliminatedTeams() async -> Set<String> {
        Set(boxes.values.compactMap(\.eliminatedTeam))
    }

    func checkPlayoffsComplete() async -> Bool {
        CFBPlayoffTiers.games.allSatisfy { boxes[$0.id]?.isFinal == true }
    }

    private func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastRefresh) >= 15 else { return }
        let pending = CFBPlayoffTiers.games.filter { $0.kickoff <= now && boxes[$0.id]?.isFinal != true }
        guard !pending.isEmpty else { return }
        let session = session
        let task = Task {
            await withTaskGroup(of: (String, CFBPlayoffBoxScore?).self) { group in
                for game in pending {
                    group.addTask {
                        let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/college-football/summary?event=\(game.id)")!
                        let summary = await ESPNJSON.fetchObject(url, session: session)
                        return (game.id, summary.flatMap { CFBPlayoffBoxScore(gameID: game.id, summary: $0) })
                    }
                }
                for await (id, box) in group {
                    if let box { boxes[id] = box }
                }
            }
            lastRefresh = Date()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }
}
