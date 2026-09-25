import Foundation
import Testing
@testable import DuelFantasy

/// ESPN lists NBA players as G / F / C only, while leagues start
/// PG / SG / SF / PF / C (+ FLEX). Guards must fill PG/SG and forwards
/// SF/PF, or the draft demands picks nobody in the pool can satisfy.
@MainActor
struct NBABestBallPositionTests {
    private func pick(_ id: String, _ pos: String) -> BestBallPick {
        BestBallPick(id: id, leagueID: "nba-test", memberID: "bot", pickNumber: 1, round: 1,
                     playerID: id, playerName: id, playerTeam: "T", playerPosition: pos, pickedAt: .distantPast)
    }

    private func player(_ id: String, _ pos: String, proj: Double) -> BestBallPlayer {
        BestBallPlayer(id: id, name: id, team: "T", position: pos, projectedPoints: proj, sport: "NBA", lastSeasonHR: 0)
    }

    @Test func guardsAndForwardsFillPositionalSlots() {
        let constraints = BestBallLineupConfig.requirements(for: "NBA", pitcherSlots: 2, batterSlots: 6).constraints
        let positions = ["g1": "G", "g2": "G", "f1": "F", "f2": "F", "c1": "C", "c2": "C", "g3": "G", "f3": "F"]
        let points = positions.mapValues { _ in 1.0 }
        let assigned = BestBallLineupConfig.assignStartersToSlots(
            scoringIDs: Array(positions.keys), positions: positions, points: points, constraints: constraints
        )
        #expect(assigned.count == 8)
        let labels = Set(assigned.map(\.label))
        #expect(labels == ["PG", "SG", "SF", "PF", "C", "FLEX"])
    }

    @Test func draftNeedsCountInGuardForwardCenterGroups() {
        let mins = BestBallLineupConfig.groupedMinimums(
            BestBallLineupConfig.draftMinimums(for: "NBA"), sport: "NBA")
        #expect(mins == ["G": 2, "F": 2, "C": 1])
        // Wembanyama (C) + SGA (G): one more guard and two forwards needed —
        // never a second center.
        #expect(BestBallLineupConfig.draftGroup("G", sport: "NBA") == "G")
        #expect(BestBallLineupConfig.draftGroup("PF", sport: "NBA") == "F")
        #expect(BestBallLineupConfig.draftGroup("G", sport: "NHL") == "G")
        #expect(BestBallLineupConfig.draftGroup("SF", sport: "NHL") == "SF")
    }

    @Test func botForcedFillTakesAGuardNotAnotherCenter() {
        let roster = [pick("c1", "C"), pick("f1", "F"), pick("f2", "F"), pick("g1", "G")]
        let available = [player("c2", "C", proj: 60), player("g2", "G", proj: 30)]
        // 1 pick left, 1 guard still needed → the bot must take the guard.
        let choice = BestBallBotDrafter.pickForBot(
            available: available, existingRoster: roster, sport: "NBA", rosterSize: 5
        )
        #expect(choice?.id == "g2")
    }
}
