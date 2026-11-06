import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NCAAMContestRecoveryTests {
    private let ids = ["5060732", "5165276", "5243345", "5177353", "5240267", "5185443"].map { "ncaam-" + $0 }
    private func payload() throws -> [String: Any] {
        let url = try #require(Bundle(for: NCAAMFinalFixtureProtocol.self).url(forResource: "ncaam-uapb-ark-final-20261103", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func provider(_ payload: [String: Any]) throws -> ESPNNCAAMDFSLiveScoringProvider {
        NCAAMFinalFixtureProtocol.data = try JSONSerialization.data(withJSONObject: payload)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NCAAMFinalFixtureProtocol.self]
        return ESPNNCAAMDFSLiveScoringProvider(session: URLSession(configuration: config))
    }
    private var game: DFSSlateGame {
        .init(id: "401929372", awayTeam: "", homeTeam: "", startTime: .distantPast, state: "unknown")
    }
    private func finalSnapshot() async throws -> DFSScoreSnapshot {
        try await provider(payload()).fetchScoreSnapshot(for: [game])
    }

    @Test func reportedArkansasGameHasRealPlayerStatsWithoutTodaysSalaryPool() async throws {
        let snapshot = try await finalSnapshot()
        #expect(snapshot.allGamesFinal)
        #expect(snapshot.gameLiveInfo[game.id]?.awayTeam == "UAPB")
        #expect(snapshot.gameLiveInfo[game.id]?.homeTeam == "ARK")
        #expect(snapshot.playerFantasyPoints["ncaam-5165276"] == 48)
        #expect(snapshot.playerLiveStats["ncaam-5165276"]?.points == 23)
        #expect(snapshot.playerLiveStats["ncaam-5165276"]?.steals == 5)
        #expect(snapshot.playerLiveStats["ncaam-5060732"]?.name == "Billy Richmond III")
        #expect(ids.allSatisfy { snapshot.playerFantasyPoints[$0] != nil })
        let total = ids.enumerated().reduce(0.0) { $0 + snapshot.playerFantasyPoints[$1.element]! * ($1.offset == 0 ? 1.5 : 1) }
        #expect(total == 160)
    }

    @Test func finalBoxScoresPreserveGameTeamColorAndJerseyWithoutTodaysRoster() async throws {
        var json = try payload()
        var box = json["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        for t in teams.indices {
            var categories = teams[t]["statistics"] as! [[String: Any]]
            for c in categories.indices {
                var athletes = categories[c]["athletes"] as! [[String: Any]]
                for a in athletes.indices {
                    var athlete = athletes[a]["athlete"] as! [String: Any]
                    athlete["jersey"] = "24"
                    athletes[a]["athlete"] = athlete
                }
                categories[c]["athletes"] = athletes
            }
            teams[t]["statistics"] = categories
        }
        box["players"] = teams; json["boxscore"] = box
        let snapshot = try await provider(json).fetchScoreSnapshot(for: [game])
        let billy = try #require(snapshot.playerLiveStats["ncaam-5060732"])
        #expect(billy.team == "ARK" && billy.jersey == "24" && billy.teamColorHex == "a32136")
        #expect(billy.portraitIdentity?.matches(name: "Billy Richmond III") == true)
        let vm = DFSViewModel(sport: "NCAAM")
        vm.pastTournamentPlayerTeams["ncaam-5060732"] = "ANOTHER TEAM"
        vm.pastTournamentPlayerStats = snapshot.playerLiveStats
        #expect(vm.teamForPastPlayer("ncaam-5060732") == "ARK")
    }

    @Test func aFinalHeaderWithMissingTeamStatsCannotSettle() async throws {
        var json = try payload()
        var box = json["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        teams[0]["statistics"] = []
        box["players"] = teams
        json["boxscore"] = box
        #expect(try await !provider(json).fetchScoreSnapshot(for: [game]).allGamesFinal)
        json["boxscore"] = ["players": []]
        #expect(try await !provider(json).fetchScoreSnapshot(for: [game]).allGamesFinal)
    }

    @Test func anUnfetchedGameCannotBeAssumedFinalAfterEightHours() async throws {
        let missing = DFSSlateGame(id: "missing", awayTeam: "A", homeTeam: "B", startTime: .distantPast, state: "post")
        #expect(try await !provider(payload()).fetchScoreSnapshot(for: [game, missing]).allGamesFinal)
        #expect(try await !provider(payload()).fetchScoreSnapshot(for: []).allGamesFinal)
    }

    @Test func collegeRecoverySurvivesNextSlateSelectionAndKeepsLineupsDistinct() {
        let vm = DFSViewModel(sport: "NCAAM")
        vm.userID = "me"
        vm.activeTournamentID = "ncaam-20261104-2000"
        let tid = "ncaam-20261103-sg-401929372-2000"
        let entries = (1...2).map { n in
            DFSEntryRecord(id: "entry-\(n)", tournamentID: tid, userID: "me", lineupPlayerIDs: ids,
                submittedAt: nil, lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: n)
        }
        let now = DFSSlateDateScope.parseInstant("2026-11-04T04:30:00Z")!
        #expect(vm.recentRecoveryCandidates(from: entries, now: now).map(\.tournamentID) == [tid])
        #expect(vm.userEntryRecords.isEmpty && vm.activeTournamentID == "ncaam-20261104-2000")
    }

    private func model(snapshot: DFSScoreSnapshot, pause: Bool = false) -> (DFSViewModel, ContestScoreProbe, DFSTournament) {
        let probe = ContestScoreProbe(snapshot: snapshot, pause: pause)
        let vm = DFSViewModel(sport: "NCAAM", scoringProvider: ContestScoreProbeProvider(probe: probe))
        vm.userID = "me"
        let start = Date().addingTimeInterval(-86400)
        let day = DFSSlateDateScope.key(DFSSlateDateScope.slateDay(start))
        let t = DFSTournament(id: "ncaam-\(day)-sg-401929372-2", title: "UAPB @ ARK", league: "NCAAM", entryCount: 2,
            lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: game.id)
        vm.tournaments = [t]; vm.activeTournamentID = t.id; vm.enteredTournamentIDs = [t.id]
        vm.slateGames = [.init(id: game.id, awayTeam: "UAPB", homeTeam: "ARK", startTime: start, state: "post")]
        vm.players = ids.map { .init(id: $0, name: snapshot.playerLiveStats[$0]?.name ?? $0,
            team: "ARK", position: "F", salary: 4000, projectedPoints: 10, gameID: game.id) }
        vm.singleGamePlayers[game.id] = vm.players
        let entryID = UUID()
        let entry = DFSEntryRecord(id: entryID.uuidString, tournamentID: t.id, userID: "me", lineupPlayerIDs: ids,
            submittedAt: nil, lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil,
            lineupPlayerNames: vm.players.map(\.name), lineupNumber: 1)
        vm.userEntryRecords[t.id] = [entry]
        vm.fieldEntries = [.init(id: entryID, name: "You", playerIDs: ids, isCurrentUser: true),
                           .init(id: UUID(), name: "Frozen Bot", playerIDs: Array(ids.reversed()), isCurrentUser: false)]
        return (vm, probe, t)
    }

    @Test func pullRefreshPublishesPointsAndRankWithoutBuildingOrReplacingTheField() async throws {
        let (vm, probe, t) = model(snapshot: try await finalSnapshot())
        let frozen = vm.fieldEntries
        #expect(vm.leaderboardEntries.isEmpty)
        await vm.refreshMyContestScores()
        #expect(vm.fieldEntries == frozen)
        #expect(vm.activeTournamentID == t.id && vm.activeLineupNumber == 1)
        #expect(vm.livePlayerPoints["ncaam-5165276"] == 48)
        #expect(vm.leaderboardEntries.first { $0.isCurrentUser }?.points == 160)
        #expect(vm.cachedLiveRanks["\(t.id)-1"] != nil)
        #expect(await probe.requestedIDs() == [[game.id]])
    }

    @Test func pointsLoadBeforeTheFieldAndOnlyTheEnteredGameIsRequested() async throws {
        let (vm, probe, _) = model(snapshot: try await finalSnapshot())
        vm.fieldEntries = []
        vm.slateGames.append(.init(id: "unrelated-live-game", awayTeam: "A", homeTeam: "B",
            startTime: vm.slateGames[0].startTime, state: "in"))
        await vm.refreshMyContestScores()
        #expect(vm.livePlayerPoints["ncaam-5165276"] == 48)
        #expect(vm.livePlayerStats["ncaam-5165276"]?.steals == 5)
        #expect(vm.fieldEntries.isEmpty && vm.leaderboardEntries.isEmpty)
        #expect(await probe.requestedIDs() == [[game.id]])
    }

    @Test func missingScoresRetainTheExistingCardsInsteadOfReplacingThemWithZeros() async {
        let empty = DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: false)
        let (vm, _, _) = model(snapshot: empty)
        vm.livePlayerPoints = [ids[0]: 19]
        await vm.refreshMyContestScores()
        #expect(vm.livePlayerPoints == [ids[0]: 19])
        #expect(vm.leaderboardEntries.isEmpty)
    }

    @Test func aResultFromThePreviousAccountCannotPublishAfterSignOut() async throws {
        let (vm, probe, _) = model(snapshot: try await finalSnapshot(), pause: true)
        let load = Task { await vm.refreshMyContestScores() }
        await probe.waitUntilStarted()
        vm.userID = "someone-else"
        await probe.release()
        await load.value
        #expect(vm.livePlayerPoints.isEmpty && vm.leaderboardEntries.isEmpty)
    }
}

private actor ContestScoreProbe {
    let snapshot: DFSScoreSnapshot
    let pause: Bool
    private var requests: [[String]] = []
    private var started: CheckedContinuation<Void, Never>?
    private var pending: CheckedContinuation<Void, Never>?
    init(snapshot: DFSScoreSnapshot, pause: Bool) { self.snapshot = snapshot; self.pause = pause }
    func score(_ games: [DFSSlateGame]) async -> DFSScoreSnapshot {
        requests.append(games.map(\.id))
        started?.resume(); started = nil
        if pause { await withCheckedContinuation { pending = $0 } }
        return snapshot
    }
    func waitUntilStarted() async {
        if requests.isEmpty { await withCheckedContinuation { started = $0 } }
    }
    func release() { pending?.resume(); pending = nil }
    func requestedIDs() -> [[String]] { requests }
}
private struct ContestScoreProbeProvider: DFSLiveScoringProvider {
    let probe: ContestScoreProbe
    @concurrent func fetchScoreSnapshot(for games: [DFSSlateGame]) async throws -> DFSScoreSnapshot { await probe.score(games) }
}
private final class NCAAMFinalFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url!.query?.contains("missing") == true {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
