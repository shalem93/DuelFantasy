import Foundation

/// ESPN labels NBA/college seasons by the year they end; WNBA uses one year.
nonisolated enum DFSBasketballSeason {
    static let sports: Set<String> = ["NBA", "NCAAM", "WNBA"]
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    static func year(sport: String, at date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return parts.year! + (sport != "WNBA" && parts.month! >= 8 ? 1 : 0)
    }
    static func start(sport: String, season: Int) -> Date {
        calendar.date(from: DateComponents(year: sport == "WNBA" ? season : season - 1,
                                          month: sport == "WNBA" ? 1 : 8, day: 1))!
    }
}
