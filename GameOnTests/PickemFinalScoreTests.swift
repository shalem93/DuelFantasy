import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct PickemFinalScoreTests {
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
        let score = try #require(PickemFinalScore(event: event, data: fixture("mlb-tor-ath-summary")))
        #expect(score.label == "Final · TOR 0 – ATH 2")
    }

    private func fixture(_ filename: String) throws -> Data {
        let url = try #require(Bundle(for: ScoreFixture.self).url(forResource: filename, withExtension: "json"))
        return try Data(contentsOf: url)
    }
}

private final class ScoreFixture: NSObject {}
