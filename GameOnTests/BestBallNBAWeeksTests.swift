import Foundation
import Testing
@testable import DuelFantasy

struct BestBallNBAWeeksTests {
    private let cal = Calendar(identifier: .gregorian)

    private func ymd(_ d: Date) -> [Int] {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return [c.year!, c.month!, c.day!]
    }

    /// Week 1 is opening night (Tue Oct 20, 2026) through Sunday; the
    /// Mon–Sun weeks start Oct 26, and week 25 ends Apr 11 with the
    /// regular season.
    @Test func openingWeekStartsOnOpeningNight() {
        let w1 = BestBallSeasonHelper.weekDateRange(sport: "NBA", week: 1)
        #expect(ymd(w1.start) == [2026, 10, 20])
        #expect(cal.component(.weekday, from: w1.start) == 3)
        #expect(ymd(w1.end.addingTimeInterval(-BestBallSeasonHelper.dayRolloverHours * 3600)) == [2026, 10, 25])

        let w2 = BestBallSeasonHelper.weekDateRange(sport: "NBA", week: 2)
        #expect(ymd(w2.start) == [2026, 10, 26])

        let last = BestBallSeasonHelper.weekDateRange(sport: "NBA", week: BestBallSeasonHelper.totalWeeks(for: "NBA"))
        #expect(ymd(last.start) == [2027, 4, 5])
        #expect(ymd(last.end.addingTimeInterval(-BestBallSeasonHelper.dayRolloverHours * 3600)) == [2027, 4, 11])
    }

    @Test func joinsStayOpenThroughTheOpeningWeek() {
        #expect(ymd(BestBallSeasonHelper.joinDeadline(for: "NBA")) == [2026, 10, 26])
    }
}
