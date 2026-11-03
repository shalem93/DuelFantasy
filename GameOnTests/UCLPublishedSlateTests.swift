import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct UCLPublishedSlateTests {
    private var day: Date { DFSSlateDateScope.parseInstant("2026-11-04T17:45:00Z")! }
    private var now: Date { DFSSlateDateScope.parseInstant("2026-11-03T20:45:00Z")! }
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UCLPublishedFixtureProtocol.self]
        return URLSession(configuration: config)
    }
    private func games() throws -> [DFSSlateGame] {
        let fixture = try uclPublishedFixture()
        let events = ((fixture["scoreboard"] as! [String: Any])["events"] as! [[String: Any]])
        return events.map { event in
            let competitors = ((event["competitions"] as! [[String: Any]])[0]["competitors"] as! [[String: Any]])
            func team(_ side: String) -> String { (competitors.first { $0["homeAway"] as? String == side }!["team"] as! [String: Any])["abbreviation"] as! String }
            return DFSSlateGame(id: event["id"] as! String, awayTeam: team("away"), homeTeam: team("home"),
                startTime: DFSSlateDateScope.parseInstant(event["date"] as! String)!)
        }
    }
    private func boards() async -> [RotoGrindersSalaryProvider.DKClassicSlate] {
        await DFSSlateDateScope.$selectedDate.withValue(day) {
            await RotoGrindersSalaryProvider.shared.fetchClassicSlates(sport: "soc", date: day, session: session())
        }
    }
    private func slate(scope: SoccerPublishedClassicScope, games: [DFSSlateGame]) -> DFSSlate {
        // Published-club fixture exercises game scoping separately from roster
        // ingestion. The live provider probe checks the full real player pool.
        let players = games.flatMap { game in (1...8).map { index in
            DFSPlayer(id: "\(game.id)-\(index)", name: "\(game.awayTeam) Athlete \(index)", team: game.awayTeam,
                position: "MID", salary: 4000, projectedPoints: 10, gameID: game.id)
        } }
        let built = buildMultiTournamentSlate(baseID: "ucl-20261104", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games,
            mainPlayers: players, mainWindowGameIDs: scope.mainGameIDs, windowSlates: scope.windows,
            mainSlateLabel: scope.mainLabel, mainSlateToken: scope.mainToken)
        return .init(tournaments: built.tournaments, includedGames: games, players: players, singleGamePlayers: built.singleGamePlayers)
    }

    @Test func exactClubAliasesCoverAllPublishedNovemberFourthMatches() {
        for (dk, espn) in [("MCI", "MNC"), ("COM", "COMO"), ("LEN", "RCL"), ("BVB", "DOR"),
                           ("CLU", "BRU"), ("VIK", "VFK"), ("POR", "FCP"), ("SLA", "SLP"), ("ROM", "ROMA")] {
            #expect(SoccerTeamCodes.match(dk, espn) && SoccerTeamCodes.match(espn, dk))
        }
        #expect(!SoccerTeamCodes.match("MAN", "MNC"))
        #expect(!SoccerTeamCodes.match("MUN", "MAN"))
        #expect(!SoccerTeamCodes.match("SLA", "SLB"))
        #expect(!SoccerTeamCodes.match("CO", "COMO"))
        #expect(!SoccerTeamCodes.match("", ""))
    }

    @Test func actualSevenGameMainIncludesCityAndKeepsTheEnteredEarlyBoard() async throws {
        let games = try games(), boards = await boards()
        #expect(Set(boards.map(\.id)) == ["155764", "155766"])
        let scope = try #require(SoccerPublishedClassicScope(boards: boards, games: games, sport: "UCL"))
        #expect(scope.mainGameIDs.count == 7 && scope.mainGameIDs.contains("401915306"))
        #expect(scope.mainToken == "dk-155766" && scope.mainLabel == "Main Slate")
        #expect(scope.gameIDs.count == 9)
        #expect(scope.windows.count == 1 && scope.windows[0].token == "dk-155764")
        #expect(Set(scope.windows[0].gameIDs) == ["401915382", "401915383"])
        #expect(scope.salaries["erling haaland"] == 12000)
        let built = slate(scope: scope, games: games)
        #expect(built.tournaments.first { $0.id == "ucl-20261104-dk-155766-2000" }?.windowGameIDs?.count == 7)
        #expect(Set(built.tournaments.first { $0.id == "ucl-20261104-dk-155764-2000" }!.windowGameIDs!) == ["401915382", "401915383"])
        #expect(Set(built.tournaments.filter(\.isSingleGame).compactMap(\.gameID)) == Set(games.map(\.id)))
        #expect(built.tournaments.filter(\.isSingleGame).count == 45)
    }

    @Test func discoveryAndPreparedCatalogRetainMainEarlyAndAllNineSingleGames() async throws {
        let posted = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "UCL", now: now, session: session())
        #expect(Set(posted.map(\.id)) == ["UCL-155764", "UCL-155765", "UCL-155766", "UCL-155767"])
        let games = try games(), boards = await boards()
        let full = try #require(SoccerPublishedClassicScope(boards: boards, games: games, sport: "UCL"))
        let early = try #require(SoccerPublishedClassicScope(boards: boards.filter { $0.id == "155764" }, games: games, sport: "UCL"))
        let catalog = DFSUpcomingCatalog { _ in posted }
        await catalog.refresh(sport: "UCL", now: now) { _ in slate(scope: early, games: games.filter { early.gameIDs.contains($0.id) }) }
        #expect(catalog.slates["UCL"]?.contains { $0.id == "UCL-155766" } == false)
        await catalog.refresh(sport: "UCL", force: true, now: now) { _ in slate(scope: full, games: games) }
        let ready = try #require(catalog.slate(sport: "UCL", day: DFSSlateDateScope.slateDay(day), now: now))
        #expect(ready.tournaments.count == 55)
        #expect(Set(ready.tournaments.filter(\.isSingleGame).compactMap(\.gameID)) == Set(games.map(\.id)))
        #expect(ready.tournaments.contains { $0.id == "ucl-20261104-dk-155764-2000" })
        #expect(ready.tournaments.contains { $0.id == "ucl-20261104-dk-155766-2000" })
    }

    @Test func slaviaShowdownUsesPublishedUTILPricesWhenESPNCallsTheTeamSLP() async {
        let prices = await DFSSlateDateScope.$selectedDate.withValue(day) {
            await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(sport: "soc", awayHashtag: "ARS", homeHashtag: "SLP",
                startTime: DFSSlateDateScope.parseInstant("2026-11-04T20:00:00Z"), session: session())
        }
        #expect(prices["bukayo saka"] == 12000) // never the $18K captain price
        #expect(!prices.isEmpty)
    }

    @Test func aDifferentKickoffOrUnmatchedOpponentStillRejectsTheBoard() async throws {
        let games = try games(), boards = await boards().filter { $0.id == "155766" }
        let wrongDate = games.map { DFSSlateGame(id: $0.id, awayTeam: $0.awayTeam, homeTeam: $0.homeTeam, startTime: $0.startTime.addingTimeInterval(86400)) }
        #expect(SoccerPublishedClassicScope(boards: boards, games: wrongDate, sport: "UCL") == nil)
        let missing = games.filter { $0.id != "401915306" }
        #expect(SoccerPublishedClassicScope(boards: boards, games: missing, sport: "UCL") == nil)
    }
}

private final class UCLPublishedFixtureBundle {}
nonisolated private func uclPublishedFixture() throws -> [String: Any] {
    let url = Bundle(for: UCLPublishedFixtureBundle.self).url(forResource: "ucl-nov4-published-20261103", withExtension: "json")!
    return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
}
private final class UCLPublishedFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let fixture = try uclPublishedFixture(), url = request.url!
            let object: Any
            let status: Int
            if url.path.hasSuffix("soc-master.json") {
                // Tomorrow's file really is absent; today's listing has all boards.
                status = url.path.contains("/2026/11/03/") ? 200 : 404
                object = fixture["master"]!
            } else if url.path.hasSuffix("/scoreboard") {
                status = 200
                object = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "dates" && $0.value == "20261104" } == true
                    ? fixture["scoreboard"]! : ["events": []]
            } else {
                status = 200
                object = (fixture["prices"] as! [String: Any])[url.deletingPathExtension().lastPathComponent] ?? []
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
