import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct NFLKickerScoringTests {
    private let chase = "nfl-3150744"
    private let santos = "nfl-17427"
    private var game: DFSSlateGame { .init(id: "401873050", awayTeam: "TB", homeTeam: "CHI", startTime: .distantPast) }

    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: NFLKickerFixtureProtocol.self).url(forResource: "nfl-tb-chi-live-kickers-20261108", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func snapshot(_ json: [String: Any]) async throws -> DFSScoreSnapshot {
        NFLKickerFixtureProtocol.data = try JSONSerialization.data(withJSONObject: json)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NFLKickerFixtureProtocol.self]
        return try await ESPNNFLDFSLiveScoringProvider(session: URLSession(configuration: config)).fetchScoreSnapshot(for: [game])
    }
    private func editKicks(_ json: inout [String: Any], _ edit: (inout [String: Any]) -> Void) {
        var box = json["boxscore"] as! [String: Any]; var teams = box["players"] as! [[String: Any]]
        let teamIndex = teams.firstIndex { ($0["team"] as? [String: Any])?["abbreviation"] as? String == "TB" }!
        var groups = teams[teamIndex]["statistics"] as! [[String: Any]]
        let i = groups.firstIndex { $0["name"] as? String == "kicking" }!
        edit(&groups[i]); teams[teamIndex]["statistics"] = groups; box["players"] = teams; json["boxscore"] = box
    }
    private func setKicks(_ json: inout [String: Any], fg: String, xp: String) {
        editKicks(&json) { group in
            var rows = group["athletes"] as! [[String: Any]]; var values = rows[0]["stats"] as! [String]
            values[0] = fg; values[3] = xp; rows[0]["stats"] = values; group["athletes"] = rows
        }
    }

    @Test func picturedThreeFieldGoalsCountInStatsFantasyPointsAndTheLineupTotal() async throws {
        let result = try await snapshot(fixture())
        let stats = try #require(result.playerLiveStats[chase])
        #expect(result.playerFantasyPoints[chase] == 10)
        #expect(stats.fantasyPoints == 10 && stats.ftm == 3)
        #expect(stats.extraStats?["FGM"] == 3 && stats.extraStats?["FGA"] == 3)
        #expect(stats.extraStats?["XPM"] == 1 && stats.extraStats?["XPA"] == 1)
        #expect(stats.team == "TB" && stats.gameID == game.id)
        #expect(stats.gameStatus == "Q4 11:24" && !stats.gameFinal && !result.allGamesFinal)
        let chips = DFSStatChipBuilder.football(stats)
        #expect(chips.contains { $0.label == "FG" && $0.value == "3/3" })
        #expect(chips.contains { $0.label == "XP" && $0.value == "1/1" })
        #expect(result.playerFantasyPoints[santos] == 6)
        let names = ["Tez Johnson", "Caleb Williams", "D'Andre Swift", "Bucky Irving", "Baker Mayfield", "Chase McLaughlin"]
        let ids = try names.map { name in try #require(result.playerLiveStats.first { $0.value.name == name }?.key) }
        let total = ids.enumerated().reduce(0.0) { $0 + (result.playerFantasyPoints[$1.element] ?? 0) * ($1.offset == 0 ? 1.5 : 1) }
        // Irving's 1 FUM, 0 LOST costs no points (80 rush yards, TD, 3 catches, 21 yards).
        #expect(result.playerFantasyPoints["nfl-4596448"] == 19.1)
        #expect(abs(total - 67.2) < 0.001)
    }

    @Test func labelsSemanticKeysAndLegacyCompoundColumnsAllCountOnce() async throws {
        for label in ["FG", "FGM/A", "FGM/ATT", "C/ATT", "Field goals"] {
            var json = try fixture()
            editKicks(&json) { group in
                var labels = group["labels"] as! [String]; labels[0] = label; labels[3] = "Extra points"; group["labels"] = labels
            }
            let result = try await snapshot(json)
            #expect(result.playerFantasyPoints[chase] == 10, "label \(label)")
            #expect(result.playerLiveStats[chase]?.extraStats?["FGM"] == 3)
        }
        var json = try fixture(); setKicks(&json, fg: "2-3", xp: "1-2")
        #expect(try await snapshot(json).playerFantasyPoints[chase] == 7)
    }

    @Test func missedAttemptsAreDisplayedAndNeverBecomeMadeFieldGoals() async throws {
        var json = try fixture(); setKicks(&json, fg: "1/4", xp: "2/3")
        var result = try await snapshot(json)
        #expect(result.playerFantasyPoints[chase] == 5)
        #expect(result.playerLiveStats[chase]?.extraStats?["FGA"] == 4)
        setKicks(&json, fg: "0/2", xp: "0/1"); result = try await snapshot(json)
        #expect(result.playerFantasyPoints[chase] == 0)
        #expect(result.playerLiveStats[chase]?.extraStats?["FGM"] == 0)
        #expect(result.playerLiveStats[chase]?.extraStats?["FGA"] == 2)
    }

    @Test func distanceBonusesUseUniqueConfirmedMadeKicksAtTheDKBoundaries() async throws {
        var json = try fixture(); var plays = json["scoringPlays"] as! [[String: Any]]
        let ids = plays.indices.filter { (plays[$0]["text"] as? String)?.hasPrefix("Chase McLaughlin ") == true }
        #expect(ids.count == 3)
        for (i, yards) in zip(ids, [39,40,50]) { plays[i]["text"] = "Chase McLaughlin \(yards) Yd Field Goal" }
        plays.append(plays[ids[2]]) // the drive/scoring lists may repeat a play
        json["scoringPlays"] = plays
        let result = try await snapshot(json)
        #expect(result.playerFantasyPoints[chase] == 13) // 3 + 4 + 5 + XP
        #expect(result.playerLiveStats[chase]?.extraStats?["FGM"] == 3)
    }

    @Test func otherKickersMissesAndPartialDistanceFeedsCannotInflateTheScore() async throws {
        var json = try fixture(); var plays = json["scoringPlays"] as! [[String: Any]]
        let i = plays.firstIndex { ($0["text"] as? String)?.hasPrefix("Cairo Santos ") == true }!
        plays[i]["text"] = "Cairo Santos 55 Yd Field Goal"; json["scoringPlays"] = plays
        var result = try await snapshot(json)
        #expect(result.playerFantasyPoints[chase] == 10)
        #expect(result.playerFantasyPoints[santos] == 8)
        let j = plays.firstIndex { ($0["text"] as? String)?.hasPrefix("Chase McLaughlin ") == true }!
        plays[j]["text"] = "Chase McLaughlin 55 Yd Field Goal"; plays[j]["team"] = ["abbreviation": "CHI"]
        json["scoringPlays"] = plays
        result = try await snapshot(json); #expect(result.playerFantasyPoints[chase] == 10)
        plays[j]["team"] = ["abbreviation": "TB"]; plays[j]["type"] = ["id": "60", "text": "Field Goal Missed"]
        json["scoringPlays"] = plays
        result = try await snapshot(json); #expect(result.playerFantasyPoints[chase] == 10)
    }

    @Test func finalSnapshotsKeepTheSameKickingStatsAndPoints() async throws {
        var json = try fixture(); var header = json["header"] as! [String: Any]
        var competitions = header["competitions"] as! [[String: Any]]
        competitions[0]["status"] = ["type": ["state": "post"], "period": 4, "displayClock": "0:00"]
        header["competitions"] = competitions; json["header"] = header
        let result = try await snapshot(json)
        #expect(result.playerFantasyPoints[chase] == 10)
        #expect(result.playerLiveStats[chase]?.gameFinal == true)
        #expect(result.playerLiveStats[chase]?.extraStats?["FGM"] == 3)
        #expect(result.allGamesFinal)
    }
}

private final class NFLKickerFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
