import Testing
@testable import DuelFantasy

@MainActor
struct BestBallHistoryTests {
    @Test func netRRIncludesFeesAndEveryAwardForTheSameLeague() {
        let ledger = [
            row("wootton", "bestball_entry", -10),
            row("family", "bestball_entry", -100),
            row("podium", "bestball_entry", -10),
            row("podium", "bestball_season_bonus", 30),
            row("podium", "bestball_season_split_adjustment", -15),
            row("podium", "bestball_points_bonus", 15),
            row("podium", "bestball_payout", 45),
            row("break-even", "bestball_entry", -10),
            row("break-even", "bestball_points_bonus", 10),
            row("family", "survivor_payout", 200)
        ]

        #expect(FantasyLedgerRecord.bestBallNetByLeague(ledger) == [
            "wootton": -10,
            "family": -100,
            "podium": 65,
            "break-even": 0
        ])
    }

    private func row(_ leagueID: String, _ kind: String, _ delta: Int) -> FantasyLedgerRecord {
        FantasyLedgerRecord(userID: "player", refID: leagueID, kind: kind, rrDelta: delta)
    }
}
