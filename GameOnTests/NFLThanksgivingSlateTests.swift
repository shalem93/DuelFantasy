import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NFLThanksgivingSlateTests {
    private let day = DFSSlateDateScope.parseInstant("2026-11-26T17:00:00Z")!
    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: ThanksgivingFixtureProtocol.self).url(forResource: "nfl-thanksgiving-20261126", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func session(_ payload: [String: Any]) throws -> URLSession {
        ThanksgivingFixtureProtocol.install(try payload.filter { $0.key.hasSuffix(".json") }.mapValues { try JSONSerialization.data(withJSONObject: $0) })
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ThanksgivingFixtureProtocol.self]
        return URLSession(configuration: config)
    }
    private func games(_ payload: [String: Any]) -> [DFSSlateGame] {
        (payload["games"] as! [[String: Any]]).map { event in
            let teams = event["teams"] as! [[String: Any]]
            func code(_ side: String) -> String { (teams.first { $0["homeAway"] as? String == side }!["team"] as! [String: Any])["abbreviation"] as! String }
            return .init(id: event["id"] as! String, awayTeam: code("away"), homeTeam: code("home"), startTime: DFSSlateDateScope.parseInstant(event["date"] as! String)!, state: "pre")
        }
    }
    private func main(_ payload: [String: Any], games: [DFSSlateGame]? = nil) async throws -> RotoGrindersSalaryProvider.DKClassicSlate? {
        await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(games: games ?? self.games(payload), date: day, listingDate: day, session: try session(payload))
    }
    private func roster(_ payload: [String: Any]) throws -> [DFSPlayer] {
        var players: [DFSPlayer] = []
        for game in games(payload) {
            for team in [game.awayTeam, game.homeTeam] {
                let raw = try JSONSerialization.data(withJSONObject: payload["roster-" + team]!)
                let response = try JSONDecoder().decode(NFLRosterResponse.self, from: raw)
                let chartData = try JSONSerialization.data(withJSONObject: payload["depth-" + team]!)
                let ranks = try #require(NFLDFSDepthChart.parse(chartData)).ranks(excludingUnavailable: true)
                for athlete in (response.athletes ?? []).flatMap({ $0.items ?? [] }) {
                    let position = athlete.position?.abbreviation ?? ""
                    guard ["QB", "RB", "WR", "TE", "K"].contains(position) else { continue }
                    var player = DFSPlayer(id: "nfl-\(athlete.id)", name: athlete.displayName ?? athlete.fullName ?? "", team: team,
                        position: position, salary: 0, projectedPoints: 10, gameID: game.id,
                        injuryStatus: athlete.injuries?.first?.status)
                    player.nflDepthRank = ranks[player.id] ?? 0
                    players.append(player)
                }
                players.append(.init(id: "nfl-def-\(team)", name: team, team: team, position: "DST", salary: 0, projectedPoints: 5, gameID: game.id))
            }
        }
        return players
    }
    private func loadedSlate(_ payload: [String: Any], classic: RotoGrindersSalaryProvider.DKClassicSlate) throws -> DFSSlate {
        let games = games(payload)
        let scope = try #require(NFLClassicPricing.mainScope(in: games, matching: classic.games))
        var roster = try roster(payload)
        // The live provider supplies full team names for defenses. DK uses the
        // nickname; preserve that same exact-name/defense matching behavior.
        let names: [String: String] = ["CHI":"Chicago Bears", "DET":"Detroit Lions", "PHI":"Philadelphia Eagles", "DAL":"Dallas Cowboys", "KC":"Kansas City Chiefs", "BUF":"Buffalo Bills"]
        roster = roster.map { player in
            guard player.position == "DST" else { return player }
            return .init(id: player.id, name: names[player.team]!, team: player.team, position: "DST", salary: 0, projectedPoints: 5, gameID: player.gameID)
        }
        let priced = NFLClassicPricing.pricedPlayers(roster, salaries: classic.salaries)
        #expect(Set(priced.compactMap(\.gameID)) == Set(scope.map(\.id)))
        #expect(!priced.contains { $0.position == "K" })
        var showdown: [String: [String: Int]] = [:]
        for (index, sid) in ["157073", "157074", "157075"].enumerated() {
            var salaries: [String: Int] = [:]
            for row in payload[sid + ".json"] as! [[String: Any]] {
                let person = row["player"] as! [String: Any], schedule = row["schedule"] as! [String: Any]
                let name = RotoGrindersSalaryProvider.normalizeName("\(person["first_name"]!) \(person["last_name"]!)")
                salaries[name] = (schedule["salaries"] as! [[String: Any]]).compactMap { $0["salary"] as? Int }.min()
            }
            showdown[games[index].id] = salaries
        }
        let built = buildMultiTournamentSlate(baseID: "nfl-20261126", league: "NFL", mainSalaryCap: 50000, mainLineupSize: 9,
            mainRosterSlots: ["QB","RB","RB","WR","WR","WR","TE","FLEX","DST"], isSingleGameSlate: false,
            includedGames: games, mainPlayers: priced, perGameShowdownSalaries: showdown,
            mainWindowGameIDs: scope.map(\.id), showdownOnlyPlayers: roster.filter { $0.position == "K" })
        return .init(tournaments: built.tournaments, includedGames: games, players: priced,
                     singleGamePlayers: built.singleGamePlayers, realShowdownGameIDs: Set(showdown.keys))
    }

    @Test func thanksgivingMainUsesAllThreePublishedGamesAndTheirClassicPrices() async throws {
        let data = try fixture(), games = games(data)
        #expect(NFLClassicPricing.mainGames(in: games).count == 2) // The old lookup asked for this nonexistent board.
        let classic = try #require(await main(data))
        #expect(classic.id == "156932" && classic.games.count == 3 && classic.salaries.count == 154)
        #expect(ThanksgivingFixtureProtocol.details() == ["156932.json"])
        let loaded = try loadedSlate(data, classic: classic)
        let main = try #require(loaded.tournaments.first { $0.id == "nfl-20261126-2000" })
        #expect(Set(main.windowGameIDs ?? []) == Set(games.map(\.id)))
        #expect(main.lineupSize == 9 && main.salaryCap == 50000 && !main.isSingleGame)
        #expect(loaded.players.contains { $0.team == "KC" && $0.position == "QB" })
        #expect(loaded.players.contains { $0.team == "BUF" && $0.position == "DST" })
        for game in games { #expect((loaded.singleGamePlayers[game.id]?.count ?? 0) >= 12) }
        let gibbs = try #require(loaded.players.first { $0.name == "Jahmyr Gibbs" })
        #expect(gibbs.salary == classic.salaries["jahmyr gibbs"])
        let gen = DFSBotGenerator(sport: "NFL", activeTournamentID: main.id, poolRevision: 1,
            slateGames: loaded.includedGames, startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        let lineup = gen.generateBotLineup(from: loaded.players, salaryCap: main.salaryCap, lineupSize: main.lineupSize, rosterSlots: main.rosterSlots)
        #expect(lineup.count == 9 && Set(lineup).count == 9)
        #expect(loaded.players.filter { lineup.contains($0.id) }.reduce(0) { $0 + $1.salary } <= 50000)
        #expect(loaded.singleGamePlayers[games[0].id]?.first { $0.id == gibbs.id }?.salary != gibbs.salary)
    }

    @Test func missingMainPartialSchedulesAndWrongDatesCannotBorrowAfternoonOrShowdownPrices() async throws {
        var data = try fixture(); let all = games(data)
        var master = (data["nfl-master.json"] as! [String: Any])["draftkings"] as! [String: Any]
        master.removeValue(forKey: "156932"); data["nfl-master.json"] = ["draftkings": master]
        #expect(try await main(data) == nil)
        #expect(try await main(fixture(), games: Array(all.prefix(2))) == nil)
        let wrong = all.dropLast() + [.init(id: all[2].id, awayTeam: all[2].awayTeam, homeTeam: all[2].homeTeam, startTime: all[2].startTime.addingTimeInterval(86400))]
        #expect(try await main(fixture(), games: Array(wrong)) == nil)
    }

    @Test func sundayStillPrefersThePostedDaytimeMainAndExcludesPrimetimeAndCarryOver() async throws {
        let data = try fixture(), master = (data["nfl-master.json"] as! [String: Any])["draftkings"] as! [String: [String: Any]]
        let daytime = (master["157066"]!["games"] as! [[String: Any]]).enumerated().map { i,g in
            DFSSlateGame(id: "sun-\(i)", awayTeam: g["teamAwayHashtag"] as! String, homeTeam: g["teamHomeHashtag"] as! String,
                startTime: DFSSlateDateScope.parseInstant((g["date"] as! String).replacingOccurrences(of: " ", with: "T") + "Z")!)
        }
        let night = DFSSlateGame(id: "snf", awayTeam: "LV", homeTeam: "CLE", startTime: DFSSlateDateScope.parseInstant("2026-11-30T01:20:00Z")!)
        let classic = try #require(await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(games: daytime + [night],
            date: DFSSlateDateScope.parseInstant("2026-11-29T18:00:00Z")!, listingDate: day, session: session(data)))
        #expect(classic.id == "157066")
        #expect(NFLClassicPricing.mainScope(in: daytime + [night], matching: classic.games)?.map(\.id) == daytime.map(\.id))
        let carry = DFSSlateGame(id: "carry", awayTeam: "GB", homeTeam: "LAR", startTime: day.addingTimeInterval(-86400))
        #expect(NFLClassicPricing.mainGameCandidates(in: games(data) + [carry], excluding: [carry.id]).last?.count == 3)
    }

    @Test func upcomingCatalogKeepsThanksgivingMainAndAllThreeSingleGames() async throws {
        let data = try fixture(), classic = try #require(await main(data)), loaded = try loadedSlate(data, classic: classic)
        let now = DFSSlateDateScope.parseInstant("2026-11-25T17:00:00Z")!
        let boards = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NFL", now: now, session: try session(data)).filter { DFSSlateDateScope.key($0.day) == "20261126" }
        let posted = try #require(boards.first { $0.id == "NFL-156932" })
        #expect(posted.gameIDs(in: loaded.includedGames)?.count == 3)
        let catalog = DFSUpcomingCatalog { _ in boards }
        await catalog.refresh(sport: "NFL", now: now) { _ in loaded }
        let prepared = try #require(catalog.slate(sport: "NFL", day: posted.day, now: now))
        #expect(prepared.tournaments.contains { $0.id == "nfl-20261126-2000" })
        #expect(Set(prepared.tournaments.filter(\.isSingleGame).compactMap(\.gameID)) == Set(loaded.includedGames.map(\.id)))
        #expect(prepared.tournaments.contains { Set($0.windowGameIDs ?? []) == Set(loaded.includedGames.dropFirst().map(\.id)) })
    }
}

private final class ThanksgivingFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var payloads: [String: Data] = [:]
    nonisolated(unsafe) private static var detailFiles: [String] = []
    static func install(_ data: [String: Data]) { lock.withLock { payloads = data; detailFiles = [] } }
    static func details() -> [String] { lock.withLock { detailFiles } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let file = request.url!.lastPathComponent
        let data = Self.lock.withLock {
            if request.url!.path.contains("/slates/draftkings/") { Self.detailFiles.append(file) }
            return Self.payloads[file]
        }
        guard let data else { client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
