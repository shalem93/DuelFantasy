import Foundation
import Testing
@testable import DuelFantasy

/// NHL Best Ball lineup shape is commissioner-configurable and persists on
/// the nba_* columns (C→PG, W→SG, D→SF, G→PF, FLEX→FLEX).
struct NHLBestBallLineupTests {
    private func league(sport: String = "NHL", c: Int? = nil, w: Int? = nil, d: Int? = nil, g: Int? = nil, flex: Int? = nil, starters: Int = 9) -> BestBallLeague {
        var l = BestBallLeague(
            id: "nhl-test", title: "Puck League", sport: sport, season: "2026-27",
            status: "open", draftStartTime: nil, draftOrder: [], currentPickNumber: 1,
            pickTimerSeconds: 30, rosterSize: 14, scoringSlots: starters, currentWeek: 1,
            totalWeeks: 26, createdAt: .distantPast, schedule: [], weekStructure: "mon_sun",
            isPrivate: false, createdBy: "user", maxMembers: 12, inviteCode: nil,
            pitcherSlots: 2, batterSlots: starters - 2, scoringMode: .normal
        )
        l.nbaPgStarters = c; l.nbaSgStarters = w; l.nbaSfStarters = d
        l.nbaPfStarters = g; l.nbaCStarters = c == nil ? nil : 0; l.nbaFlexStarters = flex
        return l
    }

    private func player(_ id: String, _ pos: String, proj: Double) -> BestBallPlayer {
        BestBallPlayer(id: id, name: id, team: "T", position: pos, projectedPoints: proj, sport: "NHL", lastSeasonHR: 0)
    }

    private func pick(_ id: String, _ pos: String) -> BestBallPick {
        BestBallPick(id: id, leagueID: "nhl-test", memberID: "bot", pickNumber: 1, round: 1,
                     playerID: id, playerName: id, playerTeam: "T", playerPosition: pos, pickedAt: .distantPast)
    }

    @Test func configuredTwoGoalieLeagueDrivesRequirementsAndMinimums() {
        let l = league(c: 2, w: 3, d: 2, g: 2, flex: 1)
        let (starters, constraints) = BestBallLineupConfig.requirements(for: l)
        #expect(starters == 10)
        let byLabel = Dictionary(uniqueKeysWithValues: constraints.map { ($0.label, $0) })
        #expect(byLabel["G"]?.count == 2)
        #expect(byLabel["W"]?.count == 3)
        #expect(byLabel["FLEX"]?.count == 1)
        #expect(byLabel["FLEX"]?.eligible == ["C", "W", "D"])
        #expect(BestBallLineupConfig.draftMinimums(for: l) == ["C": 2, "W": 3, "D": 2, "G": 2])
    }

    @Test func legacyLeagueKeepsTheOriginalShape() {
        let l = league(starters: 9)
        let (starters, constraints) = BestBallLineupConfig.requirements(for: l)
        #expect(starters == 9)
        #expect(constraints.first { $0.label == "G" }?.count == 1)
        #expect(constraints.first { $0.label == "FLEX" }?.count == 2)
        #expect(BestBallLineupConfig.draftMinimums(for: l) == ["C": 2, "W": 2, "D": 2, "G": 1])
    }

    @Test func zeroSlotPositionsDropOutOfTheLineup() {
        let l = league(c: 3, w: 3, d: 2, g: 0, flex: 2)
        let (starters, constraints) = BestBallLineupConfig.requirements(for: l)
        #expect(starters == 10)
        #expect(!constraints.contains { $0.label == "G" })
        #expect(BestBallLineupConfig.draftMinimums(for: l)["G"] == nil)
    }

    @Test func botsDraftToTheConfiguredGoalieCountAndStopAtOneSpare() {
        let mins = ["C": 2, "W": 2, "D": 2, "G": 2]
        let available = [player("g1", "G", proj: 900), player("c1", "C", proj: 100)]
        // Still needs both goalies late in the draft → forced goalie pick.
        let late = (0..<10).map { pick("s\($0)", ["C", "W", "D"][$0 % 3]) }
        let forced = BestBallBotDrafter.pickForBot(available: available, existingRoster: late, sport: "NHL", rosterSize: 12, positionMinimums: mins)
        #expect(forced?.position == "G")
        // Three goalies already rostered (2 slots + 1 spare) → the 900-point goalie is skipped.
        let stacked = [pick("ga", "G"), pick("gb", "G"), pick("gc", "G")] + late.prefix(6)
        let capped = BestBallBotDrafter.pickForBot(available: available, existingRoster: stacked, sport: "NHL", rosterSize: 14, positionMinimums: mins)
        #expect(capped?.position == "C")
    }
}
