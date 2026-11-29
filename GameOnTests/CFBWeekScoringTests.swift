import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct CFBWeekScoringTests {
    func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: CFBWeekFixtureProtocol.self).url(forResource: "cfb-week1-fsu-smu", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func provider(board: [String: Any]? = nil, summary: [String: Any]? = nil,
                  failedDay: String? = nil, repeatMonday: Bool = false) throws -> ESPNBestBallWeeklyScoringProvider {
        let data = try fixture()
        CFBWeekFixtureProtocol.board = try JSONSerialization.data(withJSONObject: board ?? data["board"]!)
        CFBWeekFixtureProtocol.summary = try JSONSerialization.data(withJSONObject: summary ?? data["summary"]!)
        CFBWeekFixtureProtocol.failedDay = failedDay
        CFBWeekFixtureProtocol.repeatMonday = repeatMonday
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CFBWeekFixtureProtocol.self]
        return ESPNBestBallWeeklyScoringProvider(session: URLSession(configuration: config))
    }

    var start: Date { ISO8601DateFormatter().date(from: "2026-09-01T04:00:00Z")! }
    var end: Date { ISO8601DateFormatter().date(from: "2026-09-07T08:00:00Z")! }
    let knight = "cfb-5121750"
    let robinson = "cfb-4870922"

    @Test func mondayFinalCountsForBulkAndLiveMemberScoring() async throws {
        let scorer = try provider()
        let result = try await scorer.fetchWeeklyAllPlayerStats(sport: "CFB", weekStartDate: start, weekEndDate: end,
                                                               restrictToPlayerIDs: [knight, robinson])
        #expect(abs(try #require(result.playerPoints[knight]) - 8.9) < 0.001)
        #expect(abs(try #require(result.playerPoints[robinson]) - 1.3) < 0.001)
        #expect(result.playerStats[knight]?["REC"] == 6)
        #expect(result.playerStats[knight]?["FUM"] == 1)
        #expect(result.playerStats[robinson]?["RYDS"] == -12)
        #expect(result.allGamesFinal)
        #expect(result.playerStats[knight]?["_CFB_FINAL"] == 1)
        #expect(result.dailyBreakdown.keys.sorted() == ["20260907"])
        let live = try await scorer.fetchWeeklyPointsWithStats(sport: "CFB", playerIDs: [knight, robinson],
                                                              weekStartDate: start, weekEndDate: end)
        #expect(live.playerPoints == result.playerPoints)
        #expect(live.playerStats == result.playerStats)
    }

    @Test func positiveProvisionalResultsStillRequireFinalCatchUp() {
        func row(_ result: String, final: Bool) -> BestBallWeeklyScore {
            BestBallWeeklyScore(id: "row", leagueID: "league", memberID: "member", week: 1,
                                totalPoints: 147.58, scoringPlayerIDs: [knight], playerPoints: [knight: 8.9],
                                playerStats: [knight: ["_V": 2, "_CFB_FINAL": final ? 1 : 0]],
                                opponentMemberID: "opponent", matchupResult: result)
        }
        #expect(!row("loss", final: false).isFinalized(for: "CFB"))
        #expect(!row("pending", final: true).isFinalized(for: "CFB"))
        #expect(row("win", final: true).isFinalized(for: "CFB"))
        #expect(row("tie", final: true).isFinalized(for: "CFB"))
        #expect(row("loss", final: false).isFinalized(for: "NFL"))
    }

    @Test func duplicateScoreboardAppearanceDoesNotDoubleCountMonday() async throws {
        let scorer = try provider(repeatMonday: true)
        let result = try await scorer.fetchWeeklyAllPlayerStats(sport: "CFB", weekStartDate: start, weekEndDate: end,
                                                               restrictToPlayerIDs: [knight])
        #expect(abs(try #require(result.playerPoints[knight]) - 8.9) < 0.001)
    }

    @Test func failedMondayRequestCannotFinalizeOrOverwriteSundayScores() async throws {
        let scorer = try provider(failedDay: "20260907")
        await #expect(throws: URLError.self) {
            _ = try await scorer.fetchWeeklyAllPlayerStats(sport: "CFB", weekStartDate: start, weekEndDate: end)
        }
    }

    @Test func partialFinalBoxScoreIsRetried() async throws {
        var summary = try #require(try fixture()["summary"] as? [String: Any])
        var box = summary["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        var groups = teams[0]["statistics"] as! [[String: Any]]
        let index = groups.firstIndex { $0["name"] as? String == "receiving" }!
        groups[index]["athletes"] = []
        teams[0]["statistics"] = groups
        box["players"] = teams
        summary["boxscore"] = box
        let scorer = try provider(summary: summary)
        await #expect(throws: URLError.self) {
            _ = try await scorer.fetchWeeklyAllPlayerStats(sport: "CFB", weekStartDate: start, weekEndDate: end)
        }
    }

    @Test func mondayStillLiveKeepsTheWeekUnfinished() async throws {
        var data = try fixture()
        var board = data["board"] as! [String: Any]
        var events = board["events"] as! [[String: Any]]
        var competitions = events[0]["competitions"] as! [[String: Any]]
        let status: [String: Any] = ["type": ["state": "in"], "period": 4, "displayClock": "0:30"]
        competitions[0]["status"] = status
        events[0]["competitions"] = competitions
        board["events"] = events
        var summary = data["summary"] as! [String: Any]
        var header = summary["header"] as! [String: Any]
        competitions = header["competitions"] as! [[String: Any]]
        competitions[0]["status"] = status
        header["competitions"] = competitions
        summary["header"] = header
        data["summary"] = summary
        let scorer = try provider(board: board, summary: summary)
        let result = try await scorer.fetchWeeklyAllPlayerStats(sport: "CFB", weekStartDate: start, weekEndDate: end,
                                                               restrictToPlayerIDs: [knight])
        #expect(result.playerPoints[knight] != nil)
        #expect(!result.allGamesFinal)
        #expect(result.playerStats[knight]?["_CFB_FINAL"] == nil)
    }

    @Test func extraCollegeAthleteAliasDoesNotBlockTheEntireWeek() throws {
        let summary = try #require(try fixture()["aliasSummary"] as? [String: Any])
        #expect(!footballFinalBoxScoreIsComplete(summary))
        #expect(footballFinalBoxScoreIsComplete(summary, allowExtraAthleteRows: true))
    }
}

private final class CFBWeekFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var board = Data()
    nonisolated(unsafe) static var summary = Data()
    nonisolated(unsafe) static var failedDay: String?
    nonisolated(unsafe) static var repeatMonday = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let day = query.first { $0.name == "dates" }?.value
        let isBoard = url.path.hasSuffix("scoreboard")
        let fullFBS = query.contains { $0.name == "groups" && $0.value == "80" }
            && query.contains { $0.name == "limit" && $0.value == "400" }
        let failure = isBoard && (day == Self.failedDay || !fullFBS)
        let payload = isBoard
            ? (day == "20260907" || (Self.repeatMonday && day == "20260906") ? Self.board : Data("{\"events\":[]}".utf8))
            : Self.summary
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: failure ? 503 : 200,
                                                            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
