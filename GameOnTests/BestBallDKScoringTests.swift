import Foundation
import Testing
@testable import DuelFantasy

/// Best Ball leagues created after the switch score NBA/NFL/CFB/MLB with
/// DraftKings rules; older leagues keep the formulas they drafted under.
struct BestBallDKScoringTests {
    @Test func cutoffGatesOnlyTheSwitchedSports() {
        let before = BestBallScoringEngine.dkScoringCutoff.addingTimeInterval(-60)
        let after = BestBallScoringEngine.dkScoringCutoff.addingTimeInterval(60)
        for sport in ["NFL", "CFB", "MLB"] {
            #expect(!BestBallScoringEngine.usesDKScoring(sport: sport, createdAt: before))
            #expect(BestBallScoringEngine.usesDKScoring(sport: sport, createdAt: after))
        }
        // NBA switched for the whole 2026-27 season (no week scored yet);
        // last season's leagues keep the old weights.
        let wootton = ISO8601DateFormatter().date(from: "2026-10-05T08:02:15Z")!
        let lastSeason = ISO8601DateFormatter().date(from: "2025-11-01T00:00:00Z")!
        #expect(BestBallScoringEngine.usesDKScoring(sport: "NBA", createdAt: wootton))
        #expect(!BestBallScoringEngine.usesDKScoring(sport: "NBA", createdAt: lastSeason))
        // NHL and EPL were already DK.
        #expect(BestBallScoringEngine.usesDKScoring(sport: "NHL", createdAt: before))
        #expect(BestBallScoringEngine.usesDKScoring(sport: "EPL", createdAt: before))
    }

    @Test func nbaDoubleAndTripleDouble() {
        // 25 pts, 3 3PM, 11 reb, 5 ast, 1 stl, 0 blk, 2 TO → 48.75 + DD 1.5
        let dd = BestBallScoringEngine.nbaDKFantasyPoints(pts: 25, threes: 3, reb: 11, ast: 5, stl: 1, blk: 0, tov: 2)
        #expect(abs(dd - 50.25) < 0.001)
        // Triple-double pays +3 instead of (not on top of) the +1.5.
        let td = BestBallScoringEngine.nbaDKFantasyPoints(pts: 10, threes: 0, reb: 10, ast: 10, stl: 0, blk: 0, tov: 0)
        #expect(abs(td - (10 + 12.5 + 15 + 3)) < 0.001)
    }

    @Test func footballBonusesAndFumbleOnlyUnderDK() {
        // 310 pass yds, 2 TD, 1 INT, 1 fumble lost.
        let old = BestBallScoringEngine.nflFantasyPoints(passYds: 310, passTD: 2, interceptions: 1, rushYds: 0, rushTD: 0,
                                                         recYds: 0, receptions: 0, recTD: 0, fumblesLost: 1)
        let dk = BestBallScoringEngine.nflFantasyPoints(passYds: 310, passTD: 2, interceptions: 1, rushYds: 0, rushTD: 0,
                                                        recYds: 0, receptions: 0, recTD: 0, fumblesLost: 1, dk: true)
        #expect(abs(old - (12.4 + 8 - 1 - 2)) < 0.001)
        #expect(abs(dk - (12.4 + 8 - 1 - 1 + 3)) < 0.001)
    }

    @Test func mlbPitcherMatchesDFSLiveScorer() {
        // Schlittler: 6.1 IP (6⅓), 10 K, W, 0 ER, 2 H, 1 BB = 36.45 under DK (same as DFS).
        let ip = ESPNMLBDFSLiveScoringProvider.mlbInningsPitched("6.1")
        let pts = BestBallScoringEngine.mlbDKPitcherPoints(ip: ip, k: 10, w: 1, er: 0, hits: 2, bb: 1,
                                                           completeGame: false, runs: 0)
        #expect(abs(pts - 36.45) < 0.01)
        // Complete-game shutout no-hitter: +2.5 +2.5 +5.
        let cg = BestBallScoringEngine.mlbDKPitcherPoints(ip: 9, k: 0, w: 0, er: 0, hits: 0, bb: 0,
                                                          completeGame: true, runs: 0)
        #expect(abs(cg - (20.25 + 10)) < 0.001)
    }

    @Test func mlbHitterHasNoStrikeoutPenalty() {
        let pts = BestBallScoringEngine.mlbDKHitterPoints(singles: 1, doubles: 0, triples: 0, hr: 1, rbi: 2, runs: 1, bb: 0, sb: 0)
        #expect(abs(pts - (3 + 10 + 4 + 2)) < 0.001)
    }
}
