import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct FootballFinalTests {
    private func payload(_ college: Bool) throws -> [String: Any] {
        let name = college ? "cfb-miami-famu-final-20260910" : "nfl-49ers-rams-final-20260910"
        let url = try #require(Bundle(for: FootballFinalProtocol.self).url(forResource: name, withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func provider(_ college: Bool, json: [String: Any]) throws -> DFSLiveScoringProvider {
        FootballFinalProtocol.byEvent = [:]
        FootballFinalProtocol.data = try JSONSerialization.data(withJSONObject: json)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FootballFinalProtocol.self]
        let session = URLSession(configuration: config)
        return college ? ESPNNCAAFBDFSLiveScoringProvider(session: session) : ESPNNFLDFSLiveScoringProvider(session: session)
    }

    private func game(_ college: Bool) -> DFSSlateGame {
        // No scoreboard or current slate is needed to read this exact event.
        DFSSlateGame(id: college ? "401858213" : "401872657", awayTeam: "", homeTeam: "", startTime: .distantPast, state: "unknown")
    }

    @Test func miamiFinalScoresBothSubmittedLineups() async throws {
        let snapshot = try await provider(true, json: payload(true)).fetchScoreSnapshot(for: [game(true)])
        #expect(snapshot.allGamesFinal)
        #expect(snapshot.gameLiveInfo[game(true).id]?.homeTeam == "MIA")
        #expect(snapshot.playerFantasyPoints["cfb-5121169"] == 24.2)
        #expect(snapshot.playerFantasyPoints["cfb-5159175"] == 19.6)
        let lineups = [["5159175", "5121169", "4804878", "5156998", "5305431", "4702574"],
                       ["5305431", "5121169", "5159175", "4804878", "4880668", "4877627"]]
        let totals = lineups.map { ids in ids.enumerated().reduce(0.0) {
            $0 + (snapshot.playerFantasyPoints["cfb-" + $1.element] ?? 0) * ($1.offset == 0 ? 1.5 : 1)
        } }
        #expect(abs(totals[0] - 71.2) < 0.001)
        #expect(abs(totals[1] - 64.95) < 0.001)
    }

    @Test func collegeTwoPointPassCreditsBothPlayersWithoutAnExtraTouchdown() async throws {
        var json = try payload(true)
        json["scoringPlays"] = []
        let before = try await provider(true, json: json).fetchScoreSnapshot(for: [game(true)])
        json["scoringPlays"] = [[
            "id": "try", "team": ["abbreviation": "MIA"],
            "text": "Rushing TD (Darian Mensah Pass to Malachi Toney for Two-Point Conversion)"
        ]]
        let after = try await provider(true, json: json).fetchScoreSnapshot(for: [game(true)])
        for id in ["cfb-5121169", "cfb-5159175"] {
            let base = try #require(before.playerFantasyPoints[id])
            let points = try #require(after.playerFantasyPoints[id])
            #expect(abs(points - base - 2) < 0.001)
            #expect(after.playerLiveStats[id]?.extraStats?["2PT"] == 1)
        }
    }

    @Test func ninersFinalContainsPassingRushingAndReceivingBoxScores() async throws {
        let snapshot = try await provider(false, json: payload(false)).fetchScoreSnapshot(for: [game(false)])
        #expect(snapshot.allGamesFinal)
        #expect(snapshot.gameLiveInfo[game(false).id]?.awayTeam == "SF")
        let purdy = try #require(snapshot.playerLiveStats["nfl-4361741"])
        #expect(purdy.points == 205)
        #expect(purdy.rebounds == 29)
        #expect(purdy.gameFinal)
        #expect(snapshot.playerFantasyPoints["nfl-4361741"] == 22.1)
    }

    @Test func missingGameCannotFinalizeTheWholeSlate() async throws {
        for college in [true, false] {
            let provider = try provider(college, json: payload(college))
            let missing = DFSSlateGame(id: "missing", awayTeam: "A", homeTeam: "B", startTime: .distantPast, state: "post")
            #expect(try await !provider.fetchScoreSnapshot(for: [game(college), missing]).allGamesFinal)
            #expect(try await !provider.fetchScoreSnapshot(for: []).allGamesFinal)
        }
    }

    @Test func finalHeaderWithIncompletePlayerRowsWaitsForStats() async throws {
        for college in [true, false] {
            var json = try payload(college)
            var box = json["boxscore"] as! [String: Any]
            var teams = box["players"] as! [[String: Any]]
            var groups = teams[0]["statistics"] as! [[String: Any]]
            groups[0]["athletes"] = []
            teams[0]["statistics"] = groups
            box["players"] = teams
            json["boxscore"] = box
            let snapshot = try await provider(college, json: json).fetchScoreSnapshot(for: [game(college)])
            #expect(snapshot.gameLiveInfo[game(college).id]?.state == "post")
            #expect(!snapshot.allGamesFinal)
            box["players"] = []
            json["boxscore"] = box
            #expect(try await !provider(college, json: json).fetchScoreSnapshot(for: [game(college)]).allGamesFinal)
        }
    }

    @Test func rescheduledGameStaysInTheOriginalContestUntilItsOwnBoxScoreIsFinal() async throws {
        let ids = ["401874320", "401874342", "401874321"]
        let schedule = [ids[0], ids[1], "999"].map {
            DFSSlateGame(id: $0, awayTeam: "", homeTeam: "", startTime: .distantPast, state: "post")
        }
        let games = CFBContestScope.games(ids: ids, in: schedule)
        #expect(games.map(\.id) == ids)
        #expect(games.last?.state == "unknown")
        #expect(CFBContestScope.games(ids: []).isEmpty)
        #expect(CFBContestScope.games(ids: ["1", "1"]).isEmpty)
        let original = try payload(true)
        func summary(_ id: String, state: String = "post", name: String = "STATUS_FINAL",
                     completed: Bool = true, hasBox: Bool = true) throws -> Data {
            var json = original
            var header = try #require(json["header"] as? [String: Any])
            var games = try #require(header["competitions"] as? [[String: Any]])
            games[0]["id"] = id
            games[0]["status"] = ["type": ["state": state, "completed": completed, "name": name] as [String: Any]]
            header["competitions"] = games
            json["header"] = header
            if !hasBox { json.removeValue(forKey: "boxscore") }
            return try JSONSerialization.data(withJSONObject: json)
        }
        let scoring = try provider(true, json: original)
        FootballFinalProtocol.byEvent = try [ids[0]: summary(ids[0]), ids[1]: summary(ids[1])]
        defer { FootballFinalProtocol.byEvent = [:] }
        let partial = try await scoring.fetchScoreSnapshot(for: Array(games.prefix(2)))
        #expect(partial.allGamesFinal)
        #expect(!CFBContestScope.covers(ids, snapshot: partial))
        for data in try [
            summary(ids[2], state: "pre", name: "STATUS_SCHEDULED", completed: false),
            summary(ids[2], state: "in", name: "STATUS_IN_PROGRESS", completed: false),
            summary(ids[2], name: "STATUS_POSTPONED"), summary(ids[2], name: "STATUS_DELAYED"),
            summary(ids[2], completed: false), summary(ids[2], hasBox: false),
            summary(ids[0])
        ] {
            FootballFinalProtocol.byEvent[ids[2]] = data
            let pending = try await scoring.fetchScoreSnapshot(for: games)
            #expect(!pending.allGamesFinal)
            #expect(!CFBContestScope.covers(ids, snapshot: pending))
            #expect(pending.gameLiveInfo[ids[0]]?.state == "post")
        }
        FootballFinalProtocol.byEvent[ids[2]] = try summary(ids[2])
        let final = try await scoring.fetchScoreSnapshot(for: games)
        #expect(CFBContestScope.covers(ids, snapshot: final))
    }

    @Test func serverReopenOverridesCachedFinalWithoutReopeningDraftOrOtherContests() throws {
        let vm = DFSViewModel(sport: "CFB")
        vm.userID = "me"
        let id = "cfb-20270101-2000-test-\(UUID().uuidString)"
        let other = "cfb-20270101-10"
        let now = try #require(ISO8601DateFormatter().date(from: "2027-01-03T21:00:00Z"))
        let entry = DFSEntryRecord(id: "e", tournamentID: id, userID: "me", lineupPlayerIDs: [], submittedAt: nil,
                                   lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)
        vm.settledTournamentData = try JSONEncoder().encode([id, other])
        vm.dfsHistoryData = try JSONEncoder().encode([DFSResult(id: UUID(), tournamentTitle: "CFB",
            rank: 10, totalEntries: 2000, lineupPoints: 20, rrDelta: 10, loggedAt: now, tournamentId: id, lineupNumber: 1)])
        vm.tournaments = [.init(id: id, title: "CFB", league: "CFB", entryCount: 2000, lineupSize: 8, salaryCap: 50000)]
        vm.activeTournamentID = id
        vm.slateGames = [.init(id: "999", awayTeam: "A", homeTeam: "B", startTime: .distantFuture)]
        func record(_ settled: Bool?) -> DFSTournamentRecord {
            .init(id: id, title: "CFB", league: "CFB", lockTime: .distantPast, isSettled: settled,
                  windowGameIDs: ["401874320", "401874342", "401874321"])
        }
        vm.reconcileCFBRecords([record(nil)], today: now)
        #expect(vm.isTournamentFinished(id))
        vm.reconcileCFBRecords([record(false)], today: now)
        #expect(!vm.isTournamentFinished(id))
        #expect(vm.allGamesStarted)
        #expect(vm.isTournamentFinished(other))
        #expect(vm.recentRecoveryCandidates(from: [entry], now: now).count == 1)
        vm.reconcileCFBRecords([record(true)], today: now)
        #expect(vm.isTournamentFinished(id))
    }

    @Test func partialPastBoxScoreIsRetriedAndOnlyCompleteFinalIsCached() async throws {
        let vm = DFSViewModel(sport: "NFL")
        let tid = "nfl-20260910-sg-401872657-2000-test-\(UUID().uuidString)"
        var partial = try payload(false)
        partial["boxscore"] = ["players": []]
        await vm.loadPastTournamentBoxScores(tournamentId: tid, providerOverride: try provider(false, json: partial))
        #expect(!vm.hasCompleteFootballBoxScore(tid))
        #expect(vm.missingFootballStatsText(tournamentID: tid, fantasyPoints: 22.1) == "Stats unavailable")
        await vm.loadPastTournamentBoxScores(tournamentId: tid, providerOverride: try provider(false, json: payload(false)))
        #expect(vm.hasCompleteFootballBoxScore(tid))
        #expect(vm.pastTournamentPlayerStats["nfl-4361741"]?.points == 205)
        #expect(vm.missingFootballStatsText(tournamentID: tid, fantasyPoints: 22.1) == "Stats unavailable")
        #expect(vm.missingFootballStatsText(tournamentID: tid, fantasyPoints: 0) == "Did not play")
    }

    @Test func recoveryFindsFinishedFootballDespiteNewLobbySlate() {
        let now = ISO8601DateFormatter().date(from: "2026-09-11T04:30:00Z")!
        for sport in ["NFL", "CFB"] {
            let vm = DFSViewModel(sport: sport)
            vm.userID = "user"
            vm.activeTournamentID = "\(sport.lowercased())-20260912-2000"
            let tid = "\(sport.lowercased())-20260910-sg-401858213-2000"
            let entries = (1...2).map { (number: Int) in
                DFSEntryRecord(id: "entry-\(number)", tournamentID: tid, userID: "user", lineupPlayerIDs: [], submittedAt: nil,
                               lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: number)
            }
            #expect(vm.recentRecoveryCandidates(from: entries, now: now).map(\.tournamentID) == [tid])
        }
    }

    @Test func secondHumanDisplacesLastBotWithoutChangingAnyLineups() {
        let bots = (1...1999).map { DFSFieldEntry(id: UUID(), name: "Bot \($0)", playerIDs: ["frozen-\($0)"], isCurrentUser: false) }
        let humans = (1...2).map { DFSFieldEntry(id: UUID(), name: "User \($0)", playerIDs: ["human-\($0)"], isCurrentUser: true) }
        let field = DFSViewModel.fieldWithinCapacity(bots + humans, capacity: 2000)
        #expect(field == Array(bots.prefix(1998)) + humans)
    }
}

private final class FootballFinalProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data = Data()
    nonisolated(unsafe) static var byEvent: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let success = url.path.hasSuffix("/summary") && url.query != "event=missing"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: success ? 200 : 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "event" }?.value ?? ""
        client?.urlProtocol(self, didLoad: success ? (Self.byEvent[id] ?? Self.data) : Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
