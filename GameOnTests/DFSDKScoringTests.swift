import Foundation
import Testing
@testable import DuelFantasy

/// DFS scores every sport with DraftKings rules.
struct DFSDKScoringTests {
    @Test func basketballBonuses() {
        // 25 pts, 3 3PM, 11 reb, 5 ast, 1 stl, 0 blk, 2 TO → 48.75 + DD 1.5
        #expect(abs(DKBasketballScoring.points(pts: 25, threes: 3, reb: 11, ast: 5, stl: 1, blk: 0, tov: 2) - 50.25) < 0.001)
        // Triple-double +3 replaces the +1.5.
        #expect(abs(DKBasketballScoring.points(pts: 10, threes: 0, reb: 10, ast: 10, stl: 0, blk: 0, tov: 0) - 40.5) < 0.001)
    }

    @Test func mmaFinishBonuses() {
        // Buckley vs Malott (Oct 17 2026): 38 strikes / 37 significant, 85s
        // control, 1 KD, KO/TKO in R2 at 2:32 → 7.6 + 7.4 + 2.55 + 10 + 70.
        let ko = UFCFightFinish(method: "kotko", shortName: "KO/TKO", round: 2, seconds: 152)
        let pts = DKMMAScoring.points(totalStrikes: 38, sigStrikes: 37, takedowns: 0, reversals: 0,
                                      knockdowns: 1, controlSeconds: 85, won: true, finish: ko)
        #expect(abs(pts - 97.55) < 0.001)
        // Quick win: R1 inside 60 seconds adds +25 on top of +90.
        let quick = UFCFightFinish(method: "kotko", shortName: "KO/TKO", round: 1, seconds: 27)
        #expect(DKMMAScoring.points(totalStrikes: 0, sigStrikes: 0, takedowns: 0, reversals: 0,
                                    knockdowns: 0, controlSeconds: 0, won: true, finish: quick) == 115)
        // Decisions pay +30 whatever the round; losers get no bonus.
        let dec = UFCFightFinish(method: "decision---unanimous", shortName: "U Dec", round: 3, seconds: 300)
        #expect(DKMMAScoring.points(totalStrikes: 0, sigStrikes: 0, takedowns: 0, reversals: 0,
                                    knockdowns: 0, controlSeconds: 0, won: true, finish: dec) == 30)
        #expect(DKMMAScoring.points(totalStrikes: 0, sigStrikes: 0, takedowns: 0, reversals: 0,
                                    knockdowns: 0, controlSeconds: 0, won: false, finish: ko) == 0)
    }

    @Test func nascarFinishTable() {
        let expected: [Int: Double] = [1: 45, 2: 42, 3: 41, 10: 34, 11: 32, 20: 23, 21: 21, 30: 12, 31: 10, 40: 1]
        for (place, pts) in expected {
            #expect(nascarFinishPoints(place: place) == pts, "place \(place)")
        }
    }
}
