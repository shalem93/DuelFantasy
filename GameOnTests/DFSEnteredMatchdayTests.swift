import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct DFSEnteredMatchdayTests {
    private func date(_ value: String) -> Date { DFSSlateDateScope.parseInstant(value)! }
    private func fixture() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Bundle(for: EnteredMatchdayFixtureProtocol.self)
            .url(forResource: "ucl-nov3-live-20261103", withExtension: "json")!)) as! [String: Any]
    }
    private func liveGames() throws -> [DFSSlateGame] {
        (try fixture()["games"] as! [[String: String]]).map {
            .init(id: $0["id"]!, awayTeam: $0["away"]!, homeTeam: $0["home"]!, startTime: date($0["start"]!), state: $0["state"]!)
        }
    }
    private func roma() -> DFSTournament {
        .init(id: "ucl-20261103-sg-401915308-2000", title: "ROMA @ MAN", league: "UCL", entryCount: 2000,
              lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "401915308")
    }
    private func future() -> DFSTournament {
        // Use a future year so the lifecycle test remains valid after Nov 4.
        .init(id: "ucl-20991104-sg-401915382-2000", title: "LIV @ FEN", league: "UCL", entryCount: 2000,
              lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "401915382")
    }
    private func entry(_ t: DFSTournament, ids: [String], names: [String]) -> DFSEntryRecord {
        .init(id: "saved-\(t.id)", tournamentID: t.id, userID: "fixture-viewer", lineupPlayerIDs: ids,
              submittedAt: nil, lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil,
              lineupPlayerNames: names, lineupNumber: 1)
    }
    private func model() -> DFSViewModel {
        let vm = DFSViewModel(sport: "UCL")
        vm.userID = "fixture-viewer"
        vm.submittedPlayerStore = DFSSubmittedPlayerStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        return vm
    }

    @Test func novemberThirdPublishedMainStillContainsRomaAndAllSevenLateGames() throws {
        let fixture = try fixture(), games = try liveGames()
        let boards = (fixture["boards"] as! [String: [String: Any]]).map { id, board in
            let matches: [(away: String, home: String, start: Date?)] = (board["games"] as! [[String: String]]).map { game in
                (game["teamAwayHashtag"]!, game["teamHomeHashtag"]!,
                 date(game["date"]!.replacingOccurrences(of: " ", with: "T") + "Z"))
            }
            return RotoGrindersSalaryProvider.DKClassicSlate(id: id, name: board["name"] as! String,
                start: matches.compactMap(\.start).min(), games: matches, salaries: ["bryan mbeumo": 9000])
        }
        let scope = try #require(SoccerPublishedClassicScope(boards: boards, games: games, sport: "UCL"))
        #expect(scope.mainToken == "dk-155762")
        #expect(scope.mainGameIDs.count == 7 && scope.mainGameIDs.contains("401915308"))
        #expect(scope.gameIDs == Set(games.map(\.id)))
        #expect(scope.windows.count == 1 && scope.windows[0].token == "dk-155760")
        #expect(SoccerTeamCodes.match("LIL", "LILL") && SoccerTeamCodes.match("BOD", "BODO"))
        #expect(!SoccerTeamCodes.match("LIL", "LIV") && !SoccerTeamCodes.match("BOD", "BOU"))
    }

    @Test func reportedRomaIDsStillMatchLiveESPNStatsAndProduceScores() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [EnteredMatchdayFixtureProtocol.self]
        let provider = ESPNSoccerDFSLiveScoringProvider(league: .ucl, session: URLSession(configuration: config))
        let t = roma(), vm = model()
        let game = try #require(liveGames().first { $0.id == t.gameID })
        let snapshot = try await provider.fetchScoreSnapshot(for: [game])
        let ids = ["ucl-271170", "ucl-124091", "ucl-259481", "ucl-238902", "ucl-234300", "ucl-169213"]
        #expect(ids.allSatisfy { snapshot.playerFantasyPoints[$0] != nil })
        #expect(snapshot.playerLiveStats["ucl-271170"]?.name == "Bryan Mbeumo")
        #expect(snapshot.gameLiveInfo[game.id]?.state == "in" && !snapshot.allGamesFinal)
        vm.tournaments = [t]; vm.slateGames = [game]
        // Recovered submitted metadata is enough to display the exact picks,
        // even when a refreshed salary board temporarily omits them.
        let players = ids.map { id in
            DFSPlayer(id: id, name: snapshot.playerLiveStats[id]!.name, team: snapshot.playerLiveStats[id]!.team!,
                position: "MID", salary: 4000, projectedPoints: 0, gameID: game.id)
        }
        vm.rememberSubmittedPlayers(players, tournamentID: t.id)
        vm.livePlayerPoints = snapshot.playerFantasyPoints; vm.livePlayerPointsSlatePrefix = "ucl-20261103"
        vm.liveGameInfo = snapshot.gameLiveInfo
        let card = vm.activeContestSnapshot(tournament: t, lineupNumber: 1,
            savedEntry: entry(t, ids: ids, names: players.map(\.name)))
        #expect(card.status == "LIVE" && card.isLive)
        #expect(card.players.map(\.id) == ids && card.players.allSatisfy { $0.points != nil })
        #expect(card.players.allSatisfy { !$0.team.isEmpty && $0.name != $0.id })
        #expect((card.score ?? 0) > 0)
        #expect(card.score == ids.enumerated().reduce(0) { $0 + snapshot.playerFantasyPoints[$1.element]! * ($1.offset == 0 ? 1.5 : 1) })
    }

    @Test func aFutureEntryDoesNotBecomeActiveBecauseTodaysSlateLocked() throws {
        let vm = model(), live = roma(), next = future()
        vm.tournaments = [live, next]; vm.slateGames = try liveGames()
        vm.upcomingContestGames[next.gameID!] = .init(id: next.gameID!, awayTeam: "LIV", homeTeam: "FEN",
            startTime: date("2099-11-04T17:45:00Z"), state: "pre")
        #expect(vm.isTournamentLocked(live) && !vm.isTournamentLocked(next))
        #expect(vm.tournaments.filter { vm.isTournamentLocked($0) }.map(\.id) == [live.id])
        let card = vm.activeContestSnapshot(tournament: next, lineupNumber: 1,
            savedEntry: entry(next, ids: ["ucl-249524"], names: ["Cody Gakpo"]))
        #expect(card.status == "UPCOMING" && !card.isLive)
        #expect(card.slateGameStates == ["pre"] && card.players[0].state == .upcoming)
        #expect(card.timeRemaining?.value == 90)
        #expect(!vm.availableTournaments.contains { $0.id == next.id }) // No future pool in today's builder.
    }

    @Test func aFuturePlaceholderStaysUpcomingBeforeItsScheduleLoads() throws {
        let vm = model(), next = future()
        vm.tournaments = [roma(), next]; vm.slateGames = try liveGames()
        #expect(vm.lockTimeForTournament(next) == .distantFuture)
        let card = vm.activeContestSnapshot(tournament: next, lineupNumber: 1,
            savedEntry: entry(next, ids: ["ucl-249524"], names: ["Cody Gakpo"]))
        #expect(card.status == "UPCOMING" && !card.isLive)
        #expect(card.score == nil && card.rank == nil)
    }

    @Test func futurePreviewsCannotBorrowTheSameAthletesOtherMatchOrPoints() throws {
        let vm = model(), next = future(), id = "ucl-249524"
        vm.tournaments = [roma(), next]; vm.slateGames = try liveGames()
        vm.players = [.init(id: id, name: "Cody Gakpo", team: "OTHER", position: "FWD", salary: 11000,
            projectedPoints: 10, gameID: roma().gameID)]
        vm.rememberSubmittedPlayers([.init(id: id, name: "Cody Gakpo", team: "LIV", position: "FWD", salary: 12000,
            projectedPoints: 10, gameID: next.gameID)], tournamentID: next.id)
        vm.upcomingContestGames[next.gameID!] = .init(id: next.gameID!, awayTeam: "LIV", homeTeam: "FEN",
            startTime: date("2099-11-04T17:45:00Z"), state: "pre")
        vm.livePlayerPoints[id] = 99; vm.livePlayerPointsSlatePrefix = "ucl-20991104"
        let card = vm.activeContestSnapshot(tournament: next, lineupNumber: 1,
            savedEntry: entry(next, ids: [id], names: ["Cody Gakpo"]))
        #expect(card.status == "UPCOMING" && card.players[0].state == .upcoming)
        #expect(card.players[0].team == "LIV" && card.players[0].points == 0)
        #expect(card.score == 0 && card.timeRemaining?.value == 90)
        #expect(vm.players[0].gameID == roma().gameID) // Display recovery cannot mutate the loaded pool.
    }
}

private final class EnteredMatchdayFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let url = Bundle(for: Self.self).url(forResource: "ucl-nov3-live-20261103", withExtension: "json")!
            let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
            let object: Any = request.url!.path.hasSuffix("/summary") ? fixture["summary"]! : [:]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: object))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
