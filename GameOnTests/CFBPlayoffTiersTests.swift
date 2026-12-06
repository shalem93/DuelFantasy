import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct CFBPlayoffTiersTests {
    @Test func selectionDayBoardHasSixDisjointTiersAndCompleteBotLineups() async throws {
        let config = PlayoffTiersSportConfig.cfb
        let players = try await config.provider.fetchPlayoffPlayers()
        let tiers = config.generateTiers(players)
        #expect(tiers.map(\.count) == [8, 12, 15, 20, 25, 30])
        #expect(Set(players.map(\.id)).count == 110)
        #expect(Set(players.map(\.team)) == Set(CFBPlayoffTiers.teams.values))
        #expect(Set(players.map(\.position)) == ["QB", "RB", "WR", "TE"])
        let bots = PlayoffTiersBotDrafter.generateBotEntries(tiers: tiers, tournamentID: config.tournamentID)
        #expect(bots.count == 999)
        #expect(bots.allSatisfy { $0.picks.map(\.tier) == Array(1...6) && Set($0.picks.map(\.playerID)).count == 6 })
        #expect(DFSViewModel.isFantasyModeTid(config.tournamentID))
    }

    @Test func entriesLockAtTheFirstOfElevenCFPGames() async {
        let lockTime = await PlayoffTiersSportConfig.cfb.provider.fetchPlayoffLockTime()
        #expect(lockTime == ISO8601DateFormatter().date(from: "2026-12-19T01:00:00Z"))
        #expect(CFBPlayoffTiers.isInWindow(CFBPlayoffTiers.lockTime.addingTimeInterval(-1)))
        #expect(!CFBPlayoffTiers.isInWindow(CFBPlayoffTiers.lockTime))
        #expect(Set(CFBPlayoffTiers.games.map(\.id)).count == 11)
        #expect(CFBPlayoffTiers.games.last?.id == "401874322")
    }

    @Test func wrongOrIncompleteBoxScoresCannotSettleAPlayoffGame() throws {
        let teams: [String] = ["61", "254"]
        let gameID = CFBPlayoffTiers.games[0].id
        func payload(id: String, state: String, incomplete: Bool = false) -> [String: Any] {
            let competitors = teams.enumerated().map { index, id in ["team": ["id": id], "winner": index == 0] as [String: Any] }
            let status: [String: Any] = ["state": state, "name": state == "post" ? "STATUS_FINAL" : "STATUS_IN_PROGRESS", "completed": state == "post"]
            let competition: [String: Any] = ["id": id, "competitors": competitors, "status": ["type": status]]
            let groups: [[String: Any]] = teams.enumerated().map { index, id in
                let athlete: [String: Any] = ["athlete": ["id": "\(index+1)"], "stats": ["25/35", "305", "2", "1"]]
                let passing: [String: Any] = ["name": "passing", "labels": ["C/ATT", "YDS", "TD", "INT"], "totals": ["25/35", "305", "2", "1"], "athletes": incomplete ? [] : [athlete]]
                let rushing: [String: Any] = ["name": "rushing", "labels": ["CAR"], "totals": [], "athletes": []]
                let receiving: [String: Any] = ["name": "receiving", "labels": ["REC"], "totals": [], "athletes": []]
                return ["team": ["id": id], "statistics": [passing, rushing, receiving]]
            }
            return ["header": ["competitions": [competition]], "boxscore": ["players": groups]]
        }
        let live = try #require(CFBPlayoffBoxScore(gameID: gameID, summary: payload(id: gameID, state: "in")))
        #expect(!live.isFinal)
        #expect(CFBPlayoffBoxScore(gameID: gameID, summary: payload(id: "wrong", state: "post")) == nil)
        #expect(CFBPlayoffBoxScore(gameID: gameID, summary: payload(id: gameID, state: "post", incomplete: true)) == nil)
        let final = try #require(CFBPlayoffBoxScore(gameID: gameID, summary: payload(id: gameID, state: "post")))
        #expect(final.eliminatedTeam == "UTAH")
        #expect(abs((final.points["cfb-1"] ?? 0) - 22.2) < 0.0001)
    }
}
