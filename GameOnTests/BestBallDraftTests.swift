import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct BestBallDraftTests {
    private func player(_ id: String, position: String = "QB", injury: String? = nil, adp: Double = 1) -> BestBallPlayer {
        BestBallPlayer(id: id, name: id, team: "TEST", position: position, projectedPoints: 25,
            sport: "NFL", lastSeasonHR: 0, adpPPR: adp, injuryStatus: injury)
    }

    @Test func clockUsesPersistedDeadlineAndNeverRestartsOnReturn() {
        let vm = BestBallMatchupTests.viewModel()
        let now = Date()
        vm.currentLeague?.draftPickDeadline = now.addingTimeInterval(12)
        #expect(vm.draftSecondsRemaining(at: now) == 12)
        #expect(vm.draftSecondsRemaining(at: now.addingTimeInterval(12)) == 0)
        #expect(vm.draftSecondsRemaining(at: now.addingTimeInterval(60)) == 0)
        vm.currentLeague?.draftPickDeadline = now.addingTimeInterval(100)
        #expect(vm.draftSecondsRemaining(at: now) == 30)
    }

    @Test func injuryParsingPrioritizesMostSevereCurrentStatus() {
        let raw: [String: Any] = ["injuries": [["status": "Questionable"], ["status": "Out"]], "status": ["type": "active"]]
        #expect(BestBallDraftAvailability.status(athlete: raw) == "OUT")
        #expect(BestBallDraftAvailability.status(athlete: ["status": ["type": "injured-reserve"]]) == "IR")
        #expect(BestBallDraftAvailability.risk("IR") > BestBallDraftAvailability.risk("Questionable"))
        #expect(BestBallDraftAvailability.status(athlete: ["injuries": [], "status": ["type": "active"]]) == nil)
    }

    @Test func botsPreferHealthyPlayersEvenWhenInjuredPlayerHasBetterADP() {
        let best = player("injured", injury: "Out", adp: 1)
        let healthy = player("healthy", adp: 40)
        let pick = BestBallBotDrafter.pickForBot(available: [best, healthy], existingRoster: [], sport: "NFL", rosterSize: 15)
        #expect(pick?.id == healthy.id)
    }

    @Test func savedBoardKeepsInjuriesRankingAndEligiblePositions() throws {
        let league = BestBallMatchupTests.league()
        let board = BestBallDraftBoard(league: league, players: [player("qb", injury: "IR"), player("rb", position: "RB", adp: 2), player("k", position: "K")])
        #expect(board.slotCount == league.nflTotalStarters)
        #expect(board.players["qb"]?.risk == 5)
        #expect(board.players["qb"]?.rank == 1)
        #expect(board.players["qb"]?.slots.count == 1)
        #expect(board.players["rb"]?.slots.count == 4) // 2 RB + 2 FLEX
        #expect(board.players["k"] == nil)
        #expect(try JSONEncoder().encode(board).count > 0)
        let encoded = try JSONEncoder().encode(board.players)
        let decoded = try JSONDecoder().decode([String: BestBallDraftBoard.Player].self, from: encoded)
        let restored = try #require(decoded["qb"]).model(id: "qb", sport: "NFL")
        #expect(restored.injuryStatus == "IR")
        #expect(restored.projectedPoints == 25)
        #expect(restored.adpPPR == 1)
    }

    @Test func emptyRoomDoesNotDivideByZero() {
        let state = BestBallDraftState(league: BestBallMatchupTests.league(), members: [], picks: [], availablePlayers: [])
        #expect(state.currentRound == 1)
        #expect(state.onTheClockMemberID == nil)
    }
}
