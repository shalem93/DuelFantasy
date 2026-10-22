import Foundation
import Testing
@testable import DuelFantasy

struct BestBallMidSeasonTests {
    private func day(_ key: String) -> Date { BestBallSeasonHelper.day(fromKey: key)! }
    private func utc(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    @Test func startWeekTrimsTheFirstWeekAndSkipsEarlierOnes() {
        // NBA week 2 is Mon Oct 26 – Sun Nov 1; a league starting Wed Oct 28.
        let start = day("2026-10-28")
        #expect(BestBallSeasonHelper.startWeek(sport: "NBA", startDay: start) == 2)
        #expect(BestBallSeasonHelper.leagueWeekRange(sport: "NBA", week: 1, startDay: start) == nil)
        let wk2 = BestBallSeasonHelper.leagueWeekRange(sport: "NBA", week: 2, startDay: start)
        #expect(wk2?.start == start)
        #expect(wk2?.end == BestBallSeasonHelper.weekDateRange(sport: "NBA", week: 2).end)
        let wk3 = BestBallSeasonHelper.leagueWeekRange(sport: "NBA", week: 3, startDay: start)
        #expect(wk3?.start == BestBallSeasonHelper.weekDateRange(sport: "NBA", week: 3).start)
        // No start day = the whole season, as before.
        #expect(BestBallSeasonHelper.leagueWeekRange(sport: "NBA", week: 1, startDay: nil)?.start
                == BestBallSeasonHelper.weekDateRange(sport: "NBA", week: 1).start)
    }

    @Test func fallbackIsTheDayAfterTheDraftForNewLeaguesOnly() {
        let created = utc("2026-10-21T18:00:00Z")
        let lastPick = utc("2026-10-22T01:00:00Z")   // Oct 21, 9 PM ET
        #expect(BestBallSeasonHelper.fallbackStartDay(sport: "NBA", createdAt: created, lastPickAt: lastPick) == day("2026-10-22"))
        // A league from before mid-season entry keeps its week 1.
        #expect(BestBallSeasonHelper.fallbackStartDay(sport: "NBA", createdAt: utc("2026-10-05T12:00:00Z"), lastPickAt: lastPick) == nil)
        // Drafted before opening night = full season.
        #expect(BestBallSeasonHelper.fallbackStartDay(sport: "NBA", createdAt: created, lastPickAt: utc("2026-10-15T01:00:00Z")) == nil)
        #expect(BestBallSeasonHelper.fallbackStartDay(sport: "MLB", createdAt: created, lastPickAt: lastPick) == nil)
    }

    /// Oct 21 2026's first NBA tip is 7:00 PM ET (23:00Z).
    @Test func draftBeforeTipStartsTodayAfterTipStartsTomorrow() async {
        let early = await BestBallSeasonHelper.leagueStartDay(sport: "NBA", draftCompletedAt: utc("2026-10-21T20:00:00Z"))
        #expect(early == day("2026-10-21"))
        let late = await BestBallSeasonHelper.leagueStartDay(sport: "NBA", draftCompletedAt: utc("2026-10-22T00:30:00Z"))
        #expect(late == day("2026-10-22"))
        let preseason = await BestBallSeasonHelper.leagueStartDay(sport: "NBA", draftCompletedAt: utc("2026-10-10T20:00:00Z"))
        #expect(preseason == nil)
    }

    @Test func midSeasonScheduleHasEmptyWeeksBeforeTheStart() {
        let ids = (1...10).map { "m\($0)" }
        let played = BestBallScheduleGenerator.generateSchedule(memberIDs: ids, totalWeeks: 25 - 3 + 1)
        let schedule = Array(repeating: [[String]](), count: 2) + played
        #expect(schedule.count == 25)
        #expect(schedule[0].isEmpty && schedule[1].isEmpty)
        #expect(schedule[2].count == 5)
    }
}
