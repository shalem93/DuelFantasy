import Foundation
import SwiftUI
import Testing
import os
@testable import DuelFantasy

@MainActor
struct PickemFinalScoreTests {
    @Test func scoreStartsLoadingWhenAHistoryRowHasNoScoreYet() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PickemScoreFixtureProtocol.self]
        let scores = PickemFinalScores(provider: ESPNMatchResultProvider(session: URLSession(configuration: config)))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let row = ProfilePickHistoryRow(title: "Philadelphia Eagles @ Arizona Cardinals", pick: "Philadelphia Eagles",
            date: "Dec 5", status: .lost, rrChange: -18,
            finalScoreMatchID: "espn-americanfootball_nfl-401873104", finalScores: scores)
        window.rootViewController = UIHostingController(rootView: row)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        for _ in 0..<50 {
            if PickemScoreFixtureProtocol.requested.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(PickemScoreFixtureProtocol.requested.withLock { $0 })
    }

    @Test func eaglesMoneylineLossShowsTheFinalAndTheGameDate() throws {
        let id = "espn-americanfootball_nfl-401873104"
        let event = try #require(PickemScoreEvent(matchID: id))
        let score = try #require(PickemFinalScore(event: event, data: fixture("nfl-phi-ari-final-20261206")))
        #expect(ProfilePickStatus.lost.scoreLabel(score, matchID: id) == "L 39–38")
        #expect(ProfilePickStatus.won.scoreLabel(score, matchID: id) == "W 39–38")
        #expect(ProfilePickStatus.won.scoreLabel(score, matchID: id + "|tot|74.5") == nil)
        #expect(score.label == "Final · PHI 38 – ARI 39")
        #expect(score.startsAt == ISO8601DateFormatter().date(from: "2026-12-06T21:05:00Z"))
    }

    @Test func aDerivedPickUsesTheSameFinalScoreAsTheGameWinnerMarket() throws {
        let id = "espn-americanfootball_ncaaf-401858213"
        let game = try #require(PickemScoreEvent(matchID: id))
        #expect(game == PickemScoreEvent(matchID: id + "|tot|68.5"))
        #expect(game == PickemScoreEvent(matchID: id + "|prop|987|rushyds|40.5"))
        #expect(game.summaryURL.path.hasSuffix("/football/college-football/summary"))
        #expect(game.summaryURL.query == "event=401858213")
        #expect(PickemScoreEvent(matchID: "odds-ncaaf-401858213") == nil)

        let score = try #require(PickemFinalScore(event: game, data: fixture("cfb-miami-famu-final-20260910")))
        #expect(score.label == "Final · FAMU 7 – MIA 77")
    }

    @Test func mismatchedUnfinishedAndCanceledGamesDoNotShowAScore() throws {
        let event = try #require(PickemScoreEvent(matchID: "espn-americanfootball_ncaaf-401858213"))
        let data = try fixture("cfb-miami-famu-final-20260910")
        let otherGame = try #require(PickemScoreEvent(matchID: "espn-americanfootball_ncaaf-401858214"))
        #expect(PickemFinalScore(event: otherGame, data: data) == nil)
        for (state, status, hasScore) in [("in", "STATUS_IN_PROGRESS", true), ("post", "STATUS_CANCELED", true), ("post", "STATUS_FINAL", false)] {
            let details: [String: Any] = ["state": state, "completed": true, "name": status]
            let competitors: [[String: Any]] = [
                ["homeAway": "home", "score": "0"], hasScore ? ["homeAway": "away", "score": "0"] : ["homeAway": "away"]
            ]
            let game: [String: Any] = ["id": event.eventID, "status": ["type": details], "competitors": competitors]
            let invalid = try JSONSerialization.data(withJSONObject: ["header": ["competitions": [game]]])
            #expect(PickemFinalScore(event: event, data: invalid) == nil)
        }
    }

    @Test func officialZeroScoresStayVisible() throws {
        let event = try #require(PickemScoreEvent(matchID: "espn-baseball_mlb-401816881"))
        let data = try fixture("mlb-tor-ath-summary")
        let score = try #require(PickemFinalScore(event: event, data: data))
        #expect(score.label == "Final · TOR 0 – ATH 2")
        let game = PickemFinalGame(score: score, data: data)
        #expect(game.result(for: "espn-baseball_mlb-401816881|f5tot|3.5").detail == "After 5 innings · TOR 0 – ATH 2 · 2 total runs")
    }

    @Test func settledMarketsShowTheActualStatOrApplicablePeriod() throws {
        let id = "espn-americanfootball_nfl-401873108"
        let event = try #require(PickemScoreEvent(matchID: id))
        let data = try fixture("nfl-dal-sea-final-20261207")
        let score = try #require(PickemFinalScore(event: event, data: data))
        let game = PickemFinalGame(score: score, data: data)

        #expect(game.result(for: id + "|prop|2577417|payds|255.5").detail == "Actual · 193 passing yds")
        #expect(game.result(for: id + "|prop|4426385|ruyds|76.5").detail == "Actual · 111 rushing yds")
        #expect(game.result(for: id + "|prop|4426385|ruyds|78.5").detail == "Actual · 111 rushing yds")
        #expect(game.result(for: id + "|prop|2977187|reyds|25.5").detail == "Actual · 12 receiving yds")
        #expect(game.result(for: id + "|prop|2977187|anytd|0.5").detail == "Actual · 0 touchdowns")
        #expect(game.result(for: id + "|prop|9999|payds|0.5").detail == "No stats recorded")
        #expect(game.result(for: id + "|h1ttot|6|10.5").detail == "1st half · DAL 10 pts")
        #expect(game.result(for: id + "|h1ttot|26|13.5").detail == "1st half · SEA 30 pts")
        #expect(game.result(for: id + "|h1tot|22.5").detail == "Halftime · DAL 10 – SEA 30 · 40 total pts")
        #expect(game.result(for: id + "|ttot|26|24.5").detail == "Final · SEA 36 pts")
        #expect(game.result(for: id + "|tot|51.5").detail == "Final · DAL 10 – SEA 36 · 46 total pts")
    }

    @Test func aFinalScoreWithoutPeriodOrPlayerDataDoesNotSupplyThoseActuals() throws {
        let id = "espn-americanfootball_nfl-401873104"
        let event = try #require(PickemScoreEvent(matchID: id))
        let data = try fixture("nfl-phi-ari-final-20261206")
        let score = try #require(PickemFinalScore(event: event, data: data))
        let game = PickemFinalGame(score: score, data: data)
        #expect(game.result(for: id + "|h1ml").detail == nil)
        #expect(game.result(for: id + "|prop|1|payds|255.5").detail == nil)
    }

    @Test func firstHalfUsesCollegeBasketballPeriodsEvenWithMultipleOvertimes() throws {
        let id = "espn-basketball_ncaab-12345"
        let event = try #require(PickemScoreEvent(matchID: id))
        let teams: [[String: Any]] = [
            ["homeAway": "away", "score": "87", "team": ["abbreviation": "AWY"],
             "linescores": [["period": 2, "value": 36], ["period": 1, "value": 30], ["period": 3, "value": 10], ["period": 4, "value": 11]]],
            ["homeAway": "home", "score": "89", "team": ["abbreviation": "HME"],
             "linescores": [["value": 33], ["value": 33], ["value": 10], ["value": 13]]]
        ]
        let game: [String: Any] = ["id": event.eventID, "competitors": teams,
                                   "status": ["type": ["state": "post", "completed": true, "name": "STATUS_FINAL"]]]
        let data = try JSONSerialization.data(withJSONObject: ["header": ["competitions": [game]]])
        let score = try #require(PickemFinalScore(event: event, data: data))
        #expect(PickemFinalGame(score: score, data: data).result(for: id + "|h1sprd|1.5").detail == "Halftime · AWY 30 – HME 33")
    }

    private func fixture(_ filename: String) throws -> Data {
        let url = try #require(Bundle(for: ScoreFixture.self).url(forResource: filename, withExtension: "json"))
        return try Data(contentsOf: url)
    }
}

private final class ScoreFixture: NSObject {}

private final class PickemScoreFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let requested = OSAllocatedUnfairLock(initialState: false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let fixture = Bundle(for: ScoreFixture.self).url(forResource: "nfl-phi-ari-final-20261206", withExtension: "json"),
              let data = try? Data(contentsOf: fixture),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if url.query == "event=401873104" { Self.requested.withLock { $0 = true } }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
