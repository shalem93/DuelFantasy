import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct DFSPublishedSportsTests {
    private let now = DFSSlateDateScope.parseInstant("2026-11-03T21:30:00Z")!
    private func session(_ type: URLProtocol.Type = PublishedSportsFixtureProtocol.self) -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [type]
        return URLSession(configuration: config)
    }
    private func boards(_ sport: String) async -> [DFSUpcomingSlate] {
        await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: sport, now: now, session: session())
    }
    private func games(_ sport: DFSSport, _ day: String) async throws -> [DFSSlateGame] {
        try await DFSDatedGame.fetch(sport: sport, date: DFSSlateDateScope.parseInstant(day)!, session: session()).map {
            .init(id: $0.id, awayTeam: $0.awayTeam, homeTeam: $0.homeTeam, startTime: $0.startTime, state: $0.state)
        }
    }
    private func rawSlate(sport: String, games: [DFSSlateGame]) -> DFSSlate {
        let players = games.flatMap { game in (0..<12).map { i in
            DFSPlayer(id: "\(game.id)-\(i)", name: "Fixture Player \(game.id) \(i)", team: i < 6 ? game.awayTeam : game.homeTeam,
                position: "UTIL", salary: 4000, projectedPoints: 10, gameID: game.id)
        } }
        let built = buildMultiTournamentSlate(baseID: "\(sport.lowercased())-\(DFSSlateDateScope.key(DFSSlateDateScope.slateDay(games[0].startTime)))",
            league: sport, mainSalaryCap: 50000, mainLineupSize: 8, mainRosterSlots: nil,
            isSingleGameSlate: false, includedGames: games, mainPlayers: players)
        return .init(tournaments: built.tournaments, includedGames: games, players: players, singleGamePlayers: built.singleGamePlayers)
    }

    @Test func nhlMainAndLateMatchKingsWithoutApplyingNFLRamsAlias() async throws {
        let boards = await boards("NHL"), games = try await games(.nhl, "2026-11-04T12:00:00Z")
        let main = try #require(boards.first { $0.id == "NHL-155864" })
        #expect(main.gameIDs(in: games)?.count == 4)
        #expect(boards.first { $0.id == "NHL-155869" }?.gameIDs(in: games)?.count == 2)
        #expect(DFSBoardTeamCodes.match("LAK", "LA", sport: "NHL"))
        #expect(DFSBoardTeamCodes.match("SJS", "SJ", sport: "NHL"))
        #expect(!DFSBoardTeamCodes.match("LAR", "LA", sport: "NHL"))
        #expect(DFSBoardTeamCodes.match("LAR", "LA", sport: "NFL"))
        #expect(!DFSBoardTeamCodes.match("LAK", "LA", sport: "NFL"))
    }

    @Test func saturdayCFBDiscoveryIncludesAllTwelveGamesBeyondESPNsDefaultPage() async throws {
        let posted = await boards("CFB"), games = try await games(.cfb, "2026-11-07T12:00:00Z")
        #expect(games.count == 51) // limit=1000 returned just the first 25.
        let main = try #require(posted.first { $0.id == "CFB-155990" })
        let ids = try #require(main.gameIDs(in: games))
        #expect(ids.count == 12)
        let vanderbilt = try #require(games.first { $0.awayTeam == "VAN" && $0.homeTeam == "MSST" })
        #expect(ids.contains(vanderbilt.id))
        #expect(main.gameIDs(in: Array(games.prefix(25))) == nil)
        #expect(posted.first { $0.id == "CFB-156169" }?.games.count == 3)
        #expect(Set(posted.map { DFSSlateDateScope.key($0.day) }) == ["20261104", "20261107"])
    }

    @Test func PGAUsesThePublishedGolfMaster() async {
        let posted = await boards("PGA")
        #expect(posted.map(\.id) == ["PGA-156094"])
        #expect(posted.first?.playerCount == 12)
    }

    @Test func NHLMainIdentitySurvivesWhileThePostedLateWindowIsAdded() async throws {
        let games = try await games(.nhl, "2026-11-04T12:00:00Z"), posted = await boards("NHL")
        let source = rawSlate(sport: "NHL", games: games)
        let catalog = DFSUpcomingCatalog { _ in posted }
        await catalog.refresh(sport: "NHL", now: now) { _ in source }
        let prepared = try #require(catalog.slate(sport: "NHL", day: posted[0].day, now: now))
        #expect(prepared.tournaments.contains { $0.id == "nhl-20261104-2000" })
        #expect(prepared.tournaments.first { $0.id == "nhl-20261104-dk-155869-2000" }?.windowGameIDs?.count == 2)
        #expect(prepared.players.map(\.id) == source.players.map(\.id))
        #expect(prepared.players.map(\.salary) == source.players.map(\.salary))
        #expect(Set(catalog.slates["NHL"]!.map(\.id)) == Set(posted.map(\.id)))
        let again = try #require(catalog.slate(sport: "NHL", day: posted[0].day, now: now))
        #expect(again.tournaments == prepared.tournaments)
    }

    @Test func oneLoadedFutureShowdownCannotHideTheRestOfThatDatesBoards() async throws {
        let games = try await games(.nhl, "2026-11-04T12:00:00Z"), posted = await boards("NHL")
        let ottawa = try #require(games.first { $0.awayTeam == "OTT" })
        let single = DFSTournament(id: "ottawa", title: "OTT @ BUF", league: "NHL", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: ottawa.id)
        let visible = DFSUpcomingSlate.visible(posted, sport: "NHL", loadedGames: [ottawa], loadedTournaments: [single], now: now)
        #expect(visible.contains { $0.id == "NHL-155864" })
        #expect(!visible.contains { $0.id == "NHL-155868" })
        let onlySingles = rawSlate(sport: "NHL", games: games).tournaments.filter(\.isSingleGame)
        #expect(DFSUpcomingSlate.visible(posted, sport: "NHL", loadedGames: games, loadedTournaments: onlySingles, now: now).contains { $0.id == "NHL-155864" })
    }

    @Test func NBAKeepsEveryPostedTurboWindowIncludingSubsetsOfMain() async throws {
        let games = try await games(.nba, "2026-11-04T12:00:00Z"), posted = await boards("NBA")
        let source = rawSlate(sport: "NBA", games: games)
        let catalog = DFSUpcomingCatalog { _ in posted }
        await catalog.refresh(sport: "NBA", now: now) { _ in source }
        let prepared = try #require(catalog.slate(sport: "NBA", day: posted[0].day, now: now))
        for (id, count) in [("156078", 11), ("156083", 3), ("156084", 3), ("156086", 2), ("156088", 2)] {
            #expect(prepared.tournaments.first { $0.id == "nba-20261104-dk-\(id)-2000" }?.windowGameIDs?.count == count)
        }
        #expect(prepared.tournaments.first { $0.id == "nba-20261104-dk-156083-2000" }?.slateLabel !=
                prepared.tournaments.first { $0.id == "nba-20261104-dk-156084-2000" }?.slateLabel)
        #expect(source.tournaments.first?.windowGameIDs == nil) // Never rewrite the source's accepted scope.
    }

    @Test(arguments: ["NBA", "NHL", "NFL", "CFB", "NCAAM", "WNBA", "MLB", "EPL", "UCL", "WC"])
    func postedWindowsUseTheSameCatalogRuleAcrossTeamSports(sport: String) async throws {
        let start = DFSSlateDateScope.parseInstant("2099-01-09T00:00:00Z")!
        let games = (0..<4).map { DFSSlateGame(id: "event-\($0)", awayTeam: "A\($0)", homeTeam: "H\($0)", startTime: start) }
        let source = rawSlate(sport: sport, games: games)
        let posted = DFSUpcomingSlate(id: "\(sport)-published", sport: sport, name: "Main", isSingleGame: false,
            start: start, games: games.prefix(2).map { .init(away: $0.awayTeam, home: $0.homeTeam, start: start) }, playerCount: 24)
        let catalog = DFSUpcomingCatalog { _ in [posted] }
        await catalog.refresh(sport: sport, now: start.addingTimeInterval(-86400)) { _ in source }
        let prepared = try #require(catalog.slate(sport: sport, day: posted.day, now: start.addingTimeInterval(-86400)))
        #expect(prepared.tournaments.first { !$0.isSingleGame }?.windowGameIDs == ["event-0", "event-1"])
        #expect(prepared.tournaments.filter(\.isSingleGame).allSatisfy { ["event-0", "event-1"].contains($0.gameID ?? "") })
    }

    @Test func transientProviderFailureRetainsAValidatedBoardButWithdrawalRemovesIt() async throws {
        let games = try await games(.nhl, "2026-11-04T12:00:00Z"), posted = await boards("NHL")
        let source = rawSlate(sport: "NHL", games: games)
        PublishedSportsFixtureProtocol.withdrawn = false
        defer { PublishedSportsFixtureProtocol.withdrawn = false }
        let catalog = DFSUpcomingCatalog { _ in
            PublishedSportsFixtureProtocol.withdrawn ? [] : posted
        }
        await catalog.refresh(sport: "NHL", now: now) { _ in source }
        await catalog.refresh(sport: "NHL", force: true, now: now) { _ in throw URLError(.timedOut) }
        #expect(catalog.slate(sport: "NHL", day: posted[0].day, now: now) != nil)
        PublishedSportsFixtureProtocol.withdrawn = true
        await catalog.refresh(sport: "NHL", force: true, now: now) { _ in source }
        #expect(catalog.slates["NHL"]?.isEmpty == true)
        #expect(catalog.slate(sport: "NHL", day: posted[0].day, now: now) == nil)
    }

    @Test func collegeNicknamesResolveBothNeutralSiteTeamsWithoutGuessingIDs() async throws {
        let now = DFSSlateDateScope.parseInstant("2099-01-07T17:00:00Z")!
        CollegeBoardFixtureProtocol.ambiguous = false
        defer { CollegeBoardFixtureProtocol.ambiguous = false }
        let posted = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NCAAM", now: now, session: session(CollegeBoardFixtureProtocol.self))
        #expect(posted.count == 1)
        #expect(posted[0].games.first?.away == "SMC" && posted[0].games.first?.home == "FLA")
        CollegeBoardFixtureProtocol.ambiguous = true
        let ambiguous = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NCAAM", now: now, session: session(CollegeBoardFixtureProtocol.self))
        #expect(ambiguous.isEmpty)
    }
}

private final class PublishedSportsFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var withdrawn = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let fixtureURL = Bundle(for: Self.self).url(forResource: "upcoming-published-sports-20261103", withExtension: "json")!
            let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
            let url = request.url!, object: Any
            if url.path.hasSuffix("-master.json") {
                let sport = url.lastPathComponent.replacingOccurrences(of: "-master.json", with: "")
                object = (fixture["masters"] as! [String: Any])[sport] ?? ["draftkings": [:]]
            } else if url.path.hasSuffix("/scoreboard") {
                let sport = url.path.contains("college-football") ? "CFB" : url.path.contains("hockey") ? "NHL" : url.path.contains("football") ? "NFL" : "NBA"
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
                let day = query.first { $0.name == "dates" }?.value ?? ""
                var board = (fixture["scoreboards"] as! [String: [String: Any]])[sport + "-" + day] ?? ["events": []]
                if query.contains(where: { $0.name == "limit" && $0.value == "1000" }), let events = board["events"] as? [Any] { board["events"] = Array(events.prefix(25)) }
                object = board
            } else { object = (fixture["prices"] as! [String: Any])[url.deletingPathExtension().lastPathComponent] ?? [] }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: object)); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private final class CollegeBoardFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var ambiguous = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!, object: Any
        if url.path.hasSuffix("-master.json") {
            object = ["draftkings": ["college": ["name": "College Main", "type": "classic", "salaryCap": 50000,
                "start": "2099-01-08T19:00:00", "slate_path": "https://fixture.test/college.json",
                "games": [["teamAwayHashtag": "UF", "teamHomeHashtag": "STMRY", "date": "2099-01-09 00:00:00"],
                          ["teamAwayHashtag": "OTHER", "teamHomeHashtag": "SECOND", "date": "2099-01-09 00:00:00"]]]]]
        } else if url.path.hasSuffix("/scoreboard") {
            let day = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "dates" }?.value
            func event(_ id: String, away: String, home: String, awayName: String, homeName: String) -> [String: Any] {
                ["id": id, "name": id, "date": "2099-01-09T00:00:00Z", "status": ["type": ["state": "pre"]],
                 "competitions": [["competitors": [["homeAway": "away", "team": ["abbreviation": away, "name": awayName]],
                                                    ["homeAway": "home", "team": ["abbreviation": home, "name": homeName]]]]]]
            }
            var events = [event("one", away: "SMC", home: "FLA", awayName: "Gaels", homeName: "Gators"),
                          event("two", away: "OTHER", home: "SECOND", awayName: "Other", homeName: "Second")]
            if Self.ambiguous { events.append(event("duplicate", away: "SMC", home: "FLA", awayName: "Gaels", homeName: "Gators")) }
            object = ["events": day == "20990108" ? events : []]
        } else {
            object = (0..<12).map { i in ["player": ["first_name": "Fixture", "last_name": "Player \(i)"],
                "schedule": ["salaries": [["salary": 4000]], "team_away": ["hashtag": "UF", "name": "Gators"], "team_home": ["hashtag": "STMRY", "name": "Gaels"]]] as [String: Any] }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
