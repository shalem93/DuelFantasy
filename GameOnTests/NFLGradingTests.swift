import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct NFLGradingTests {
    private func summary() throws -> [String: Any] {
        // ESPN's final NE–SEA box score, captured September 10, 2026.
        let url = try #require(Bundle(for: NFLGradingFixtureProtocol.self).url(forResource: "nfl-patriots-seahawks-20260909", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func editGroup(_ json: inout [String: Any], team: Int, name: String, edit: (inout [String: Any]) -> Void) {
        var box = json["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        var groups = teams[team]["statistics"] as! [[String: Any]]
        let index = groups.firstIndex { $0["name"] as? String == name }!
        edit(&groups[index])
        teams[team]["statistics"] = groups
        box["players"] = teams
        json["boxscore"] = box
    }

    @Test func darnoldPlayedButHadNoRushingAttempts() throws {
        let json = try summary()
        #expect(pickemFootballPropVerdict(summary: json, athleteID: "3912547", statKey: "ruyds") == .value(0))
        #expect(pickemPropStat(summary: json, athleteID: "3912547", statKey: "ruyds") == 0)
        #expect(pickemPropStat(summary: json, athleteID: "3912547", statKey: "payds") == 13)
        #expect(pickemPropStat(summary: json, athleteID: "3912547", statKey: "anytd") == 0)
        #expect(pickemPropStat(summary: json, athleteID: "3912547", statKey: "rec") == 0)
    }

    @Test func existingYardsAndReceivingOnlyParticipationArePreserved() throws {
        let json = try summary()
        let teams = (json["boxscore"] as! [String: Any])["players"] as! [[String: Any]]
        let receiving = (teams[0]["statistics"] as! [[String: Any]]).first { $0["name"] as? String == "receiving" }!
        let hollins = (receiving["athletes"] as! [[String: Any]]).first {
            ($0["athlete"] as! [String: Any])["displayName"] as? String == "Mack Hollins"
        }!["athlete"] as! [String: Any]
        let id = hollins["id"] as! String
        #expect(pickemPropStat(summary: json, athleteID: id, statKey: "reyds") == 51)
        #expect(pickemPropStat(summary: json, athleteID: id, statKey: "rec") == 4)
        #expect(pickemPropStat(summary: json, athleteID: id, statKey: "ruyds") == 0)
    }

    @Test func unusedBackupIsNotGivenAnotherQuarterbacksStats() throws {
        #expect(pickemFootballPropVerdict(summary: try summary(), athleteID: "unused-backup", statKey: "ruyds") == .noParticipationRecorded)
    }

    @Test func partialBoxScoresWaitInsteadOfVoidingOrGuessingZero() throws {
        #expect(pickemFootballPropVerdict(summary: [:], athleteID: "3912547", statKey: "ruyds") == .unknown)
        var json = try summary()
        editGroup(&json, team: 1, name: "rushing") { $0["athletes"] = [] }
        #expect(pickemFootballPropVerdict(summary: json, athleteID: "3912547", statKey: "ruyds") == .unknown)
        json = try summary()
        editGroup(&json, team: 1, name: "passing") { group in
            group["athletes"] = (group["athletes"] as! [[String: Any]]).filter {
                ($0["athlete"] as! [String: Any])["id"] as? String != "3912547"
            }
        }
        #expect(pickemFootballPropVerdict(summary: json, athleteID: "3912547", statKey: "ruyds") == .unknown)
    }

    @Test func malformedStatIsNotZeroAndNegativeYardsStayNegative() throws {
        var json = try summary()
        editGroup(&json, team: 1, name: "passing") { group in
            var rows = group["athletes"] as! [[String: Any]]
            let index = rows.firstIndex { ($0["athlete"] as! [String: Any])["id"] as? String == "3912547" }!
            var stats = rows[index]["stats"] as! [String]
            stats[1] = "--"
            rows[index]["stats"] = stats
            group["athletes"] = rows
        }
        #expect(pickemFootballPropVerdict(summary: json, athleteID: "3912547", statKey: "payds") == .unknown)
        json = try summary()
        var rusherID = ""
        editGroup(&json, team: 1, name: "rushing") { group in
            var rows = group["athletes"] as! [[String: Any]]
            rusherID = (rows[0]["athlete"] as! [String: Any])["id"] as! String
            var stats = rows[0]["stats"] as! [String]
            stats[1] = "-1"
            rows[0]["stats"] = stats
            group["athletes"] = rows
        }
        #expect(pickemPropStat(summary: json, athleteID: rusherID, statKey: "ruyds") == -1)
    }

    @Test func liveSummaryCannotSettlePropEvenIfScoreboardFinished() throws {
        var json = try summary()
        json["header"] = ["competitions": [["status": ["type": ["state": "in"]]]]]
        #expect(pickemFootballPropVerdict(summary: json, athleteID: "3912547", statKey: "ruyds") == .unknown)
    }

    @Test func nflClockGetsOneQuarterLabelEverywhere() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NFLGradingFixtureProtocol.self]
        let provider = ESPNNFLDFSLiveScoringProvider(session: URLSession(configuration: config))
        let cases = [(3, "1:02", "in", "Q3 1:02"), (4, "9:29", "in", "Q4 9:29"),
                     (2, "0:00", "in", "Half"), (5, "3:15", "in", "OT 3:15"),
                     (4, "0:00", "post", "Final"), (0, "15:00", "pre", "Pre")]
        for (period, clock, state, expected) in cases {
            var json = try summary()
            json["header"] = ["competitions": [["status": ["type": ["state": state], "period": period, "displayClock": clock]]]]
            NFLGradingFixtureProtocol.payload = try JSONSerialization.data(withJSONObject: json)
            let game = DFSSlateGame(id: "401872656", awayTeam: "NE", homeTeam: "SEA", startTime: .distantPast)
            let snapshot = try await provider.fetchScoreSnapshot(for: [game])
            let info = try #require(snapshot.gameLiveInfo[game.id])
            #expect(info.clock == clock)
            #expect(info.displayStatus == expected)
            if state != "pre" {
                let stats = try #require(snapshot.playerLiveStats["nfl-3912547"])
                #expect(stats.gameStatus == expected)
                #expect(stats.rebounds == 0) // NFL rushing yards.
                #expect(snapshot.playerFantasyPoints["nfl-3912547"] == 0.5) // Existing tenth-point rounding.
            }
        }
    }

    @Test func tampaBoxCountsTheDefensesOwnInterceptionsOnce() async throws {
        let url = try #require(Bundle(for: NFLGradingFixtureProtocol.self).url(forResource: "nfl-lac-tb-defense-20261206", withExtension: "json"))
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NFLGradingFixtureProtocol.self]
        let provider = ESPNNFLDFSLiveScoringProvider(session: URLSession(configuration: config))
        let game = DFSSlateGame(id: "401873101", awayTeam: "LAC", homeTeam: "TB", startTime: .distantPast)

        NFLGradingFixtureProtocol.payload = try JSONSerialization.data(withJSONObject: json)
        let final = try await provider.fetchScoreSnapshot(for: [game])
        let tampa = try #require(final.playerLiveStats["nfl-def-TB"])
        #expect(final.allGamesFinal)
        #expect(tampa.steals == 2 && tampa.blocks == 2 && tampa.fta == 12)
        #expect(DFSStatChipBuilder.football(tampa).contains(DFSStatChip(value: "2", label: "INT")))
        #expect(final.playerFantasyPoints["nfl-def-TB"] == 10)
        #expect(final.playerLiveStats["nfl-def-LAC"]?.blocks == 1)

        var liveBox = json
        var header = liveBox["header"] as! [String: Any]
        var competition = (header["competitions"] as! [[String: Any]])[0]
        competition["status"] = ["type": ["state": "in"], "period": 4, "displayClock": "2:00"]
        header["competitions"] = [competition]
        liveBox["header"] = header
        var box = liveBox["boxscore"] as! [String: Any]
        var teams = box["players"] as! [[String: Any]]
        let index = try #require(teams.firstIndex { ($0["team"] as? [String: Any])?["abbreviation"] as? String == "TB" })
        let categories = teams[index]["statistics"] as! [[String: Any]]
        teams[index]["statistics"] = categories.filter { $0["name"] as? String != "interceptions" }
        box["players"] = teams
        liveBox["boxscore"] = box
        NFLGradingFixtureProtocol.payload = try JSONSerialization.data(withJSONObject: liveBox)
        let live = try await provider.fetchScoreSnapshot(for: [game])
        #expect(!live.allGamesFinal)
        #expect(live.playerLiveStats["nfl-def-TB"]?.blocks == 2)
        #expect(live.playerFantasyPoints["nfl-def-TB"] == 10)
    }

    // Trimmed ESPN summary for BUF at DEN, Dec 25, 2026. Buffalo fumbled
    // three times, lost two and recovered one of its own. Denver lost one.
    private func buffaloDenver() throws -> [String: Any] {
        let url = try #require(Bundle(for: NFLGradingFixtureProtocol.self).url(forResource: "nfl-buf-den-defense-20261225", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func buffaloDenverSnapshot(_ json: [String: Any]) async throws -> DFSScoreSnapshot {
        NFLGradingFixtureProtocol.payload = try JSONSerialization.data(withJSONObject: json)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NFLGradingFixtureProtocol.self]
        let provider = ESPNNFLDFSLiveScoringProvider(session: URLSession(configuration: config))
        let game = DFSSlateGame(id: "401873142", awayTeam: "BUF", homeTeam: "DEN", startTime: .distantPast)
        return try await provider.fetchScoreSnapshot(for: [game])
    }

    @Test func nixRunAddsTwoPointsToHisStatLineAndLeaderboardOnlyOnce() async throws {
        let summary = try buffaloDenver()
        let final = try await buffaloDenverSnapshot(summary)
        #expect(final.allGamesFinal)
        let id = "nfl-4426338"
        let nix = try #require(final.playerLiveStats[id])
        #expect(nix.extraStats?["2PT"] == 1)
        #expect(DFSStatChipBuilder.football(nix).contains(DFSStatChip(value: "1", label: "2PT")))
        #expect(nix.extraStats?["CAR"] == 1 && nix.rebounds == 0 && nix.blocks == 0)
        #expect(nix.points == 311 && nix.steals == 1)
        #expect(nix.fantasyPoints == 21.4)
        #expect(final.playerFantasyPoints[id] == 21.4)
        // Bryant caught the touchdown, not the conversion.
        #expect(final.playerFantasyPoints["nfl-4600981"] == 31.1)
        let entry = DFSFieldEntry(id: UUID(), name: "Denver", playerIDs: [id, "nfl-4600981"], isCurrentUser: true)
        let board = DFSEngine.computeLeaderboard(fieldEntries: [entry], playersByID: [:], scoreSnapshot: final)
        #expect(board.first?.points == 52.5)
    }

    @Test func liveConversionsCreditOnlySuccessfulTriesOncePerPlayAndParticipant() async throws {
        var json = try liveBoxWithoutTeamStats()
        func play(_ id: String, _ text: String, team: String = "DEN") -> [String: Any] {
            ["id": id, "team": ["abbreviation": team], "text": "Pat Bryant 2 Yd pass from Bo Nix (\(text))"]
        }
        let pass = play("1", "Bo Nix Pass to Pat Bryant for Two-Point Conversion")
        json["scoringPlays"] = [
            pass, pass,
            play("2", "Bo Nix Run for Two-Point Conversion"),
            play("3", "Two-Point Pass Conversion Failed"),
            play("4", "Bo Nix Run for Two-Point Conversion Failed"),
            play("5", "Bo Nix Run for Two-Point Conversion", team: "BUF"),
            play("6", "Nix Run for Two-Point Conversion"),
            play("7", "Bo Nix Pass to Pat Bryant for Two-Point Conversion"),
            play("7", "Two-Point Pass Conversion Failed"),
            play("8", "Wil Lutz Kick")
        ]
        let live = try await buffaloDenverSnapshot(json)
        #expect(!live.allGamesFinal)
        #expect(live.playerLiveStats["nfl-4426338"]?.extraStats?["2PT"] == 2)
        #expect(live.playerFantasyPoints["nfl-4426338"] == 23.4)
        #expect(live.playerLiveStats["nfl-4600981"]?.extraStats?["2PT"] == 1)
        #expect(live.playerFantasyPoints["nfl-4600981"] == 33.1)
    }

    @Test func conversionCannotGuessBetweenSameTeamNames() async throws {
        var json = try buffaloDenver()
        editGroup(&json, team: 1, name: "rushing") { group in
            var rows = group["athletes"] as! [[String: Any]]
            rows.append(["athlete": ["id": "different", "displayName": "Bo Nix"], "stats": ["0", "0"]])
            group["athletes"] = rows
        }
        #expect(DFSFootballConversions.counts(in: json).isEmpty)
    }

    @Test func denverScoresTwoTakeawaysAndBuffaloOne() async throws {
        let final = try await buffaloDenverSnapshot(buffaloDenver())
        #expect(final.allGamesFinal)
        let denver = try #require(final.playerLiveStats["nfl-def-DEN"])
        #expect(denver.steals == 4 && denver.blocks == 0 && denver.fta == 24)
        #expect(denver.turnovers == 2)
        #expect(DFSStatChipBuilder.football(denver).contains(DFSStatChip(value: "2", label: "FUM REC")))
        #expect(denver.fantasyPoints == 8)
        #expect(final.playerFantasyPoints["nfl-def-DEN"] == 8)
        #expect(final.playerLiveStats["nfl-def-BUF"]?.turnovers == 1)
        #expect(final.playerFantasyPoints["nfl-def-BUF"] == 3)

        // Shakir recovered his own fumble. Bryant lost his, once.
        #expect(final.playerLiveStats["nfl-4373678"]?.turnovers == 0)
        #expect(final.playerFantasyPoints["nfl-4373678"] == 26.3)
        #expect(final.playerLiveStats["nfl-4600981"]?.extraStats?["FUML"] == 1)
        #expect(final.playerFantasyPoints["nfl-4600981"] == 31.1)

        let entry = DFSFieldEntry(id: UUID(), name: "BUF at DEN",
                                  playerIDs: ["nfl-def-DEN", "nfl-4373678", "nfl-4600981"], isCurrentUser: true)
        let board = DFSEngine.computeLeaderboard(fieldEntries: [entry], playersByID: [:], scoreSnapshot: final)
        let points = try #require(board.first?.points)
        #expect(abs(points - 65.4) < 0.001)
    }

    private func liveBoxWithoutTeamStats() throws -> [String: Any] {
        var json = try buffaloDenver()
        json["header"] = ["competitions": [["status": ["type": ["state": "in"], "period": 4, "displayClock": "2:00"]]]]
        var box = json["boxscore"] as! [String: Any]
        box.removeValue(forKey: "teams")
        json["boxscore"] = box
        return json
    }

    @Test func liveRecoveriesFollowLostTotalsThenPlayerLosses() async throws {
        var json = try liveBoxWithoutTeamStats()
        // Leave only Buffalo's LOST total, then just player rows with semantic keys.
        editGroup(&json, team: 1, name: "fumbles") { $0["totals"] = [] }
        editGroup(&json, team: 0, name: "fumbles") { $0["athletes"] = [] }
        let totals = try await buffaloDenverSnapshot(json)
        #expect(!totals.allGamesFinal)
        #expect(totals.playerLiveStats["nfl-def-DEN"]?.turnovers == 2)

        json = try liveBoxWithoutTeamStats()
        for team in 0...1 {
            editGroup(&json, team: team, name: "fumbles") {
                $0["totals"] = []
                $0.removeValue(forKey: "labels")
            }
        }
        let rows = try await buffaloDenverSnapshot(json)
        #expect(rows.playerLiveStats["nfl-def-DEN"]?.turnovers == 2)
        #expect(rows.playerLiveStats["nfl-def-BUF"]?.turnovers == 1)
        #expect(rows.playerLiveStats["nfl-4600981"]?.turnovers == 1)
    }

    @Test func teamLossesOverrideStaleRecoveryTotalsEvenAtZero() async throws {
        var json = try buffaloDenver()
        var box = json["boxscore"] as! [String: Any]
        var teams = box["teams"] as! [[String: Any]]
        teams[0]["statistics"] = [["name": "fumblesLost", "displayValue": "0"]]
        teams[1]["statistics"] = [["name": "fumblesLost", "value": 1]]
        box["teams"] = Array(teams.reversed())
        json["boxscore"] = box
        let corrected = try await buffaloDenverSnapshot(json)
        #expect(corrected.playerLiveStats["nfl-def-DEN"]?.turnovers == 0)
        #expect(corrected.playerFantasyPoints["nfl-def-DEN"] == 4)
        #expect(corrected.playerLiveStats["nfl-def-BUF"]?.turnovers == 1)
    }

    @Test func missingLossesUseRecoveryTotalOrExplicitDefenseButNeverIndividualREC() async throws {
        var json = try liveBoxWithoutTeamStats()
        editGroup(&json, team: 1, name: "fumbles") {
            $0["totals"] = []
            $0["athletes"] = []
        }
        // The team's REC total excludes Shakir recovering his own fumble.
        let total = try await buffaloDenverSnapshot(json)
        #expect(total.playerLiveStats["nfl-def-BUF"]?.turnovers == 1)
        editGroup(&json, team: 0, name: "fumbles") { $0["totals"] = [] }
        let missing = try await buffaloDenverSnapshot(json)
        #expect(missing.playerLiveStats["nfl-def-BUF"]?.turnovers == 0)
        editGroup(&json, team: 0, name: "defensive") {
            $0["labels"] = ["FR"]
            $0["totals"] = []
            $0["athletes"] = [["stats": ["1"]]]
        }
        let defense = try await buffaloDenverSnapshot(json)
        #expect(defense.playerLiveStats["nfl-def-BUF"]?.turnovers == 1)
    }
}

private final class NFLGradingFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var payload = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
