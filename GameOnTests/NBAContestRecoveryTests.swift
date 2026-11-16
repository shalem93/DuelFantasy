import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NBAContestRecoveryTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: NBAFinalFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
    private func payloads() throws -> [String: [String: Any]] {
        try #require(JSONSerialization.jsonObject(with: fixture("nba-main-final-20261106")) as? [String: [String: Any]])
    }
    private func snapshot(_ payloads: [String: [String: Any]], ids: [String]? = nil) async throws -> DFSScoreSnapshot {
        NBAFinalFixtureProtocol.payloads = try payloads.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NBAFinalFixtureProtocol.self]
        let games = (ids ?? payloads.keys.sorted()).map {
            DFSSlateGame(id: $0, awayTeam: "A", homeTeam: "B", startTime: .distantPast, state: "post")
        }
        return try await ESPNDFSLiveScoringProvider(session: URLSession(configuration: config)).fetchScoreSnapshot(for: games)
    }

    @Test func reportedMainSlateHasCompleteFinalStatsAfterRollover() async throws {
        let json = try payloads()
        let result = try await snapshot(json)
        #expect(json.count == 7 && result.allGamesFinal)
        #expect(Set(result.gameLiveInfo.keys) == Set(json.keys))
        #expect(result.playerFantasyPoints.count > 150)
        #expect(result.playerLiveStats.values.allSatisfy { $0.gameFinal && json[$0.gameID ?? ""] != nil })
        #expect(result.playerFantasyPoints["nba-4395725"] != nil)
    }

    @Test func missingGameCannotBeTreatedAsFinalJustBecauseItIsOld() async throws {
        let json = try payloads()
        #expect(try await !snapshot(json, ids: json.keys.sorted() + ["missing"]).allGamesFinal)
        #expect(try await !snapshot(json, ids: []).allGamesFinal)
    }

    @Test func finalHeaderWithoutBothTeamsBoxScoresCannotGrade() async throws {
        var json = try payloads()
        let id = try #require(json.keys.sorted().first)
        var game = try #require(json[id])
        var box = game["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        teams[0]["statistics"] = []
        box["players"] = teams; game["boxscore"] = box; json[id] = game
        #expect(try await !snapshot(json).allGamesFinal)
        game["boxscore"] = ["players": []]; json[id] = game
        #expect(try await !snapshot(json).allGamesFinal)
    }

    @Test func oneStillLiveGameKeepsTheContestOpen() async throws {
        var json = try payloads()
        let id = try #require(json.keys.first)
        var game = json[id]!
        var header = game["header"] as! [String: Any]
        var competitions = header["competitions"] as! [[String: Any]]
        var status = competitions[0]["status"] as! [String: Any]
        status["type"] = ["state": "in"]
        competitions[0]["status"] = status; header["competitions"] = competitions
        game["header"] = header; json[id] = game
        #expect(try await !snapshot(json).allGamesFinal)
    }

    @Test func nbaRecoveryFindsYesterdaysEntriesDespiteTomorrowsLobbySelection() {
        let vm = DFSViewModel(sport: "NBA")
        vm.userID = "me"; vm.activeTournamentID = "nba-20261107-2000"
        func entry(_ id: String, user: String = "me", lineup: Int = 1) -> DFSEntryRecord {
            .init(id: UUID().uuidString, tournamentID: id, userID: user, lineupPlayerIDs: [], submittedAt: nil,
                  lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: lineup)
        }
        let tid = "nba-20261106-2000"
        let entries = [entry(tid), entry(tid, lineup: 2), entry(tid, user: "someone-else"),
                       entry("nba-20261108-2000"), entry("ncaam-20261106-2000")]
        for instant in ["2026-11-07T05:30:00Z", "2026-11-07T15:00:00Z"] {
            #expect(vm.recentRecoveryCandidates(from: entries, now: DFSSlateDateScope.parseInstant(instant)!).map(\.tournamentID) == [tid])
        }
        #expect(vm.activeTournamentID == "nba-20261107-2000" && vm.userEntryRecords.isEmpty)
    }

    @Test func staleBotCacheUsesTheCompleteOriginalBoardWithoutChangingPicks() throws {
        struct Saved: Decodable {
            let salaries: [String: Int]
            let bots: [BotFieldEntry]
            enum CodingKeys: String, CodingKey { case salaries = "player_salaries", bots = "bot_field" }
        }
        let record = try JSONDecoder().decode(Saved.self, from: fixture("nba-main-saved-prices-20261106"))
        #expect(record.bots.count == 3)
        for (i, bot) in record.bots.enumerated() {
            let saved = try #require(bot.playerSalaries)
            let original = bot.playerIDs
            let resolved = try #require(DFSLineupBudget.savedBotSalaries(playerIDs: original, saved: saved,
                contest: record.salaries, salaryCap: 50000, lineupSize: 8, isSingleGame: false))
            #expect(DFSLineupBudget.isValid(playerIDs: original, salaries: resolved, salaryCap: 50000, lineupSize: 8, isSingleGame: false))
            #expect(bot.playerIDs == original)
            let draft = record.salaries.merging(saved) { _, saved in saved }
            let board = i == 0 ? draft : record.salaries
            #expect(original.allSatisfy { resolved[$0] == board[$0] })
            if i > 0 { #expect(DFSLineupBudget.total(playerIDs: original, salaries: draft, isSingleGame: false)! > 50000) }
        }
    }

    @Test func foreignBotPickCannotPassFinalGradingEvenWithSomeRealPoints() {
        // Nov. 14: Kyrie played and scored 60, while the rest of this
        // archived field drew heavily from the following day's player pool.
        let kyrie = "nba-6442"
        let braun = "nba-4702177"
        let hartenstein = "nba-4222252"
        let frozenBoard = [kyrie: 7900, braun: 5100]
        #expect(!NBAContestGrading.matchesFrozenBoard([[kyrie, hartenstein]], salaries: frozenBoard, lineupSize: 2))
        #expect(NBAContestGrading.matchesFrozenBoard([[kyrie, braun]], salaries: frozenBoard, lineupSize: 2))
        #expect(!NBAContestGrading.matchesFrozenBoard([[kyrie, kyrie]], salaries: frozenBoard, lineupSize: 2))
        #expect(!NBAContestGrading.matchesFrozenBoard([[kyrie, braun]], salaries: [:], lineupSize: 2))
    }

    @Test func invalidBoardsNeverMixTheCheapestPricesToPassTheCap() {
        let ids = ["captain", "flex"]
        // Each complete board is $55K. Mixing their cheapest values would be $45K.
        #expect(DFSLineupBudget.savedBotSalaries(playerIDs: ids, saved: ["captain": 10000, "flex": 40000],
            contest: ["captain": 20000, "flex": 25000], salaryCap: 50000, lineupSize: 2, isSingleGame: true) == nil)
        #expect(DFSLineupBudget.savedBotSalaries(playerIDs: ids, saved: ["captain": 40000, "flex": 20000],
            contest: ["captain": 10000], salaryCap: 50000, lineupSize: 2, isSingleGame: true) == nil)
        let legal = DFSLineupBudget.savedBotSalaries(playerIDs: ids, saved: ["captain": 10000, "flex": 35000],
            contest: ["captain": 20000, "flex": 35000], salaryCap: 50000, lineupSize: 2, isSingleGame: true)
        #expect(legal == ["captain": 10000, "flex": 35000])
        let repaired = DFSLineupBudget.savedBotSalaries(playerIDs: ids, saved: ["captain": 20000, "flex": 35000],
            contest: ["captain": 10000, "flex": 35000], salaryCap: 50000, lineupSize: 2, isSingleGame: true)
        #expect(repaired == ["captain": 10000, "flex": 35000])
        #expect(DFSLineupBudget.total(playerIDs: ids, salaries: repaired ?? [:], isSingleGame: true) == 50000)
    }
}

private final class NBAFinalFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var payloads: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "event" }?.value ?? ""
        guard let data = Self.payloads[id] else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
