import Testing
import Foundation
@testable import DuelFantasy

struct BestBallNBAComboPositionsTests {
    private let nbaMins = ["PG": 1, "SG": 1, "SF": 1, "PF": 1, "C": 1]

    @Test func espnFantasyListsMobleyAsPFC() async {
        let map = await ESPNNBAFantasyPositions.fetch()
        #expect(map.count > 300)
        #expect(map["nba-4432158"] == "PF/C")   // Evan Mobley
        #expect(map["nba-3112335"] == "C")      // Nikola Jokic
    }

    @Test func comboFitsEitherSlot() {
        #expect(BestBallLineupConfig.fits("PF/C", BestBallLineupConfig.nbaEligible("PF")))
        #expect(BestBallLineupConfig.fits("PF/C", BestBallLineupConfig.nbaEligible("C")))
        #expect(!BestBallLineupConfig.fits("PF/C", BestBallLineupConfig.nbaEligible("SG")))
        #expect(BestBallLineupConfig.fits("G", BestBallLineupConfig.nbaEligible("PG")))
        #expect(BestBallLineupConfig.matchesFilter("PG/SG", "SG", sport: "NBA"))
        #expect(BestBallLineupConfig.matchesFilter("G", "PG", sport: "NBA"))
        #expect(!BestBallLineupConfig.matchesFilter("G", "C", sport: "NHL"))
    }

    @Test func comboCoversOneNeedAtATime() {
        // A lone PF/C covers F or C — never both.
        let unmet = BestBallLineupConfig.unmetMinimums(positions: ["PF/C"], minimums: nbaMins, sport: "NBA")
        #expect(unmet.values.reduce(0, +) == 4)
        // Two PF/Cs cover a forward AND the center.
        let two = BestBallLineupConfig.unmetMinimums(positions: ["PF/C", "PF/C"], minimums: nbaMins, sport: "NBA")
        #expect(two == ["G": 2, "F": 1])
    }

    @Test func scoringUsesComboEligibility() {
        // Two centers who are also PF fill PF + C; plain-C-only would leave
        // PF to the weak forward.
        let positions = ["a": "PG", "b": "SG", "c": "SF", "d": "PF/C", "e": "C", "f": "F", "g": "G"]
        let points = ["a": 30.0, "b": 30, "c": 30, "d": 50, "e": 50, "f": 5, "g": 5]
        let (total, ids) = BestBallScoringEngine.bestBallScore(
            playerPoints: points, playerPositions: positions, sport: "NBA", scoringSlots: 5,
            pitcherSlots: 0, batterSlots: 5
        )
        #expect(total == 190)
        #expect(Set(ids) == ["a", "b", "c", "d", "e"])
    }

    @Test func singlePositionRostersScoreAsBefore() {
        let positions = ["a": "G", "b": "G", "c": "F", "d": "F", "e": "C", "f": "C"]
        let points = ["a": 30.0, "b": 20, "c": 25, "d": 15, "e": 40, "f": 35]
        let (total, _) = BestBallScoringEngine.bestBallScore(
            playerPoints: points, playerPositions: positions, sport: "NBA", scoringSlots: 5,
            pitcherSlots: 0, batterSlots: 5
        )
        // C slot takes one center only: 30 + 20 + 25 + 15 + 40.
        #expect(total == 130)
    }

    @Test func botsDraftLegalRostersFromComboPool() {
        let shapes = ["PG", "SG", "SF", "PF", "C", "PG/SG", "SG/SF", "SF/PF", "PF/C", "C"]
        var pool: [BestBallPlayer] = (0..<160).map { i in
            BestBallPlayer(id: "nba-\(i)", name: "P\(i)", team: "T\(i % 30)", position: shapes[i % shapes.count],
                           projectedPoints: Double(200 - i), sport: "NBA", lastSeasonHR: 0)
        }
        var rosters: [String: [BestBallPick]] = [:]
        let members = (0..<10).map { "m\($0)" }
        var pickNo = 1
        for round in 1...13 {
            let order = round % 2 == 1 ? members : members.reversed()
            for m in order {
                let roster = rosters[m] ?? []
                guard let player = BestBallBotDrafter.pickForBot(
                    available: pool, existingRoster: roster, sport: "NBA", rosterSize: 13,
                    pitcherSlots: 0, batterSlots: 8, positionMinimums: nbaMins
                ) else { Issue.record("no pick"); return }
                pool.removeAll { $0.id == player.id }
                rosters[m, default: []].append(BestBallPick(
                    id: "\(pickNo)", leagueID: "L", memberID: m, pickNumber: pickNo, round: round,
                    playerID: player.id, playerName: player.name, playerTeam: player.team,
                    playerPosition: player.position, pickedAt: Date()))
                pickNo += 1
            }
        }
        for m in members {
            let unmet = BestBallLineupConfig.unmetMinimums(positions: rosters[m]!.map(\.playerPosition), minimums: nbaMins, sport: "NBA")
            #expect(unmet.isEmpty, "\(m) unmet \(unmet)")
        }
    }
}
