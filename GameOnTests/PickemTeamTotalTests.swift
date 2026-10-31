import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized) @MainActor
struct PickemTeamTotalTests {
    private let baseID = "espn-americanfootball_nfl-401873035"

    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: TeamTotalFixtureProtocol.self).url(forResource: "nfl-eagles-commanders-team-totals-20261031", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func match(_ id: String? = nil, title: String = "Philadelphia Eagles") -> Match {
        Match(id: id ?? baseID, league: "NFL", awayTeam: title, homeTeam: "Washington Commanders",
              startsAt: .distantFuture, state: "pre", statusDetail: "Scheduled", awayScore: nil, homeScore: nil, options: [])
    }

    private func summary(state: String = "post", complete: Bool = true) -> [String: Any] {
        func team(_ id: String, side: String, name: String, values: [Int]) -> [String: Any] {
            ["homeAway": side, "score": String(values.reduce(0,+)), "team": ["id": id, "displayName": name],
             "linescores": complete ? values.enumerated().map { ["period": $0.offset + 1, "value": $0.element] } : []]
        }
        return ["header": ["competitions": [["status": ["type": ["state": state]], "competitors": [
            team("21", side: "away", name: "Philadelphia Eagles", values: [3,3,7,14]),
            team("28", side: "home", name: "Washington Commanders", values: [7,0,7,10])]]]]]
    }

    private func session(_ data: [String: Any], complete: Bool = true) throws -> URLSession {
        TeamTotalFixtureProtocol.odds = try JSONSerialization.data(withJSONObject: data["odds"]!)
        TeamTotalFixtureProtocol.props = try JSONSerialization.data(withJSONObject: data["props"]!)
        TeamTotalFixtureProtocol.summary = try JSONSerialization.data(withJSONObject: summary(complete: complete))
        let competitions = (summary()["header"] as! [String: Any])["competitions"]!
        TeamTotalFixtureProtocol.scoreboard = try JSONSerialization.data(withJSONObject: ["leagues": [["abbreviation": "NFL"]],
            "events": [["id": "401873035", "date": "2026-11-02T01:20Z", "competitions": competitions]]])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TeamTotalFixtureProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func capturedEaglesBoardReproducesLowestAlternateBugAndKeepsRealHalvesSeparate() async throws {
        let data = try fixture()
        let items = (data["props"] as! [String: Any])["items"] as! [[String: Any]]
        let full = items.filter { ($0["type"] as? [String: Any])?["name"] as? String == "Team Total Points" }
        for (id, oldMinimum) in [("21", 7.5), ("28", 13.5)] {
            let samples = full.filter { ($0["team"] as! [String: Any])["$ref"] as! String == "http://sports.core.api.espn.com/v2/sports/football/leagues/nfl/seasons/2026/teams/\(id)?lang=en&region=us" }.map {
                PickemTeamTotalBoard.Sample(line: (($0["current"] as! [String: Any])["target"] as! [String: Any])["value"] as! Double, odds: nil)
            }
            #expect(samples.map(\.line).min() == oldMinimum)
            #expect(PickemTeamTotalBoard.select(samples) == nil)
        }
        let provider = ESPNPropBoardProvider(session: try session(data))
        let rows = await provider.fetchPropMatches(for: match())
        #expect(rows.filter { $0.id.contains("|ttot|") }.isEmpty)
        let halves = rows.filter { $0.id.contains("|h1ttot|") }
        #expect(halves.map(\.id) == ["\(baseID)|h1ttot|21|7.5", "\(baseID)|h1ttot|28|11.5"])
        let away = try #require(halves.first)
        #expect(away.options.map(\.team) == ["Over 7.5", "Under 7.5"])
        #expect(away.awayTeam == "Philadelphia Eagles — 1st Half Total")
        #expect(rows.contains { $0.id == "\(baseID)|h1tot|20.5" })
    }

    @Test func sourceOrderAndDuplicatesCannotTurnAnAlternateIntoAPrimary() throws {
        let data = try fixture()
        let items = (data["props"] as! [String: Any])["items"] as! [[String: Any]]
        let forward = PickemTeamTotalBoard.matches(for: match(), items: items, awayTeamID: "21", homeTeamID: "28")
        let reverse = PickemTeamTotalBoard.matches(for: match(), items: Array(items.reversed()) + items, awayTeamID: "21", homeTeamID: "28")
        #expect(forward.map(\.id) == reverse.map(\.id))
        #expect(forward.count == 2)
    }

    @Test func onlyUnambiguousOrBalancedPricedLinesCanBeOffered() throws {
        typealias Sample = PickemTeamTotalBoard.Sample
        #expect(PickemTeamTotalBoard.select([Sample(line: 18.5, odds: nil), Sample(line: 18.5, odds: nil)])?.line == 18.5)
        let chosen = try #require(PickemTeamTotalBoard.select([
            Sample(line: 7.5, odds: -900), Sample(line: 7.5, odds: 600),
            Sample(line: 17.5, odds: -110), Sample(line: 17.5, odds: -110)]))
        #expect(chosen.line == 17.5 && chosen.prices == [-110, -110])
        #expect(PickemTeamTotalBoard.select([Sample(line: 7.5, odds: nil), Sample(line: 17.5, odds: nil)]) == nil)
        #expect(PickemTeamTotalBoard.select([Sample(line: 17.5, odds: -110)]) == nil)
        #expect(PickemTeamTotalBoard.select([Sample(line: 17.5, odds: 0), Sample(line: 17.5, odds: 0)]) == nil)
        #expect(PickemTeamTotalBoard.select([Sample(line: .nan, odds: nil)]) == nil)
        #expect(PickemTeamTotalBoard.select([Sample(line: 7.5, odds: -110), Sample(line: 7.5, odds: -110), Sample(line: 17.5, odds: -110), Sample(line: 17.5, odds: -110)]) == nil)
    }

    @Test func fullGameAndFirstHalfTitlesAndIDsStayDistinct() throws {
        let data = try fixture()
        var items = (data["props"] as! [String: Any])["items"] as! [[String: Any]]
        items = items.filter { ($0["type"] as! [String: Any])["name"] as! String != "Team Total Points" }
        let template = ((data["props"] as! [String: Any])["items"] as! [[String: Any]]).first { ($0["type"] as! [String: Any])["name"] as! String == "Team Total Points" }!
        var full = template
        full["current"] = ["target": ["value": 17.5]]
        items += [full, full]
        let rows = PickemTeamTotalBoard.matches(for: match(), items: items, awayTeamID: "21", homeTeamID: "28")
        let fullRow = try #require(rows.first { $0.id == "\(baseID)|ttot|21|17.5" })
        let halfRow = try #require(rows.first { $0.id == "\(baseID)|h1ttot|21|7.5" })
        #expect(PickemTeamTotalMarket.displayName(for: fullRow) == "Philadelphia Eagles — Full Game Total")
        #expect(PickemTeamTotalMarket.compactLabel(for: fullRow) == "FULL\nEAGLES")
        #expect(PickemTeamTotalMarket.compactLabel(for: halfRow) == "1H\nEAGLES")
        #expect(PickemTeamTotalMarket.displayName(for: match("\(baseID)|ttot|21|7.5", title: "Philadelphia Eagles Total")) == "Philadelphia Eagles — Full Game Total")
    }

    @Test func firstHalfUsesTheIdentifiedTeamsFirstTwoQuartersAndIgnoresOvertime() throws {
        let market = try #require(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|21|7.5"))
        #expect(market.firstHalfWinner(summary: summary()) == "Under 7.5") // Final 27 is Over.
        let push = try #require(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|21|6"))
        #expect(push.firstHalfWinner(summary: summary()) == "PUSH")
        let moved = try #require(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|21|5.5"))
        #expect(moved.firstHalfWinner(summary: summary()) == "Over 5.5")
        var json = summary()
        var header = json["header"] as! [String: Any]
        var competitions = header["competitions"] as! [[String: Any]]
        var teams = competitions[0]["competitors"] as! [[String: Any]]
        teams[0]["linescores"] = [["period": 5, "value": 99], ["period": 2, "value": 3], ["period": 1, "value": 3], ["period": 4, "value": 14], ["period": 3, "value": 7]]
        competitions[0]["competitors"] = teams; header["competitions"] = competitions; json["header"] = header
        #expect(market.firstHalfWinner(summary: json) == "Under 7.5")
    }

    @Test func collegeBasketballUsesOneHalfAndIncompleteScoresStayPending() throws {
        let half = try #require(PickemTeamTotalMarket(id: "espn-basketball_ncaab-123|h1ttot|21|5"))
        #expect(half.firstHalfWinner(summary: summary()) == "Under 5") // First half 3, not first two periods 6.
        let nba = try #require(PickemTeamTotalMarket(id: "espn-basketball_nba-123|h1ttot|21|5"))
        #expect(nba.firstHalfWinner(summary: summary()) == "Over 5")
        let nfl = try #require(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|21|7.5"))
        #expect(nfl.firstHalfWinner(summary: summary(state: "in")) == nil)
        #expect(nfl.firstHalfWinner(summary: summary(complete: false)) == nil)
        #expect(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|wrong-team|7.5")?.firstHalfWinner(summary: summary()) == nil)
        #expect(PickemTeamTotalMarket(id: "\(baseID)|ttot|21|7.5")?.firstHalfWinner(summary: summary()) == nil)
        #expect(PickemTeamTotalMarket(id: "\(baseID)|h1ttot|21|nan") == nil)
    }

    @Test func settlementPipelineUsesHalfScoresAndPreservesLegacyFullGameMeaning() async throws {
        let provider = ESPNMatchResultProvider(session: try session(fixture()))
        let full = "\(baseID)|ttot|21|7.5"
        let awayHalf = "\(baseID)|h1ttot|21|7.5"
        let homeHalf = "\(baseID)|h1ttot|28|11.5"
        let gameHalf = "\(baseID)|h1tot|20.5"
        let results = try await provider.fetchCompletedWinners(matchIDs: [full, awayHalf, homeHalf, gameHalf])
        #expect(results[full] == "Over 7.5")
        #expect(results[awayHalf] == "Under 7.5")
        #expect(results[homeHalf] == "Under 11.5")
        #expect(results[gameHalf] == "Under 20.5")
    }

    @Test func settlementRetriesMissingHalfScoresInsteadOfVoidingOrUsingFinalScore() async throws {
        let provider = ESPNMatchResultProvider(session: try session(fixture(), complete: false))
        let half = "\(baseID)|h1ttot|21|7.5"
        let full = "\(baseID)|ttot|21|7.5"
        let results = try await provider.fetchCompletedWinners(matchIDs: [half, full])
        #expect(results[half] == nil)
        #expect(results[full] == "Over 7.5")
    }
}

private final class TeamTotalFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var odds = Data()
    nonisolated(unsafe) static var props = Data()
    nonisolated(unsafe) static var summary = Data()
    nonisolated(unsafe) static var scoreboard = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path.lowercased()
        let data = path.hasSuffix("/odds") ? Self.odds : path.contains("propbets") ? Self.props : path.hasSuffix("/summary") ? Self.summary : Self.scoreboard
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
