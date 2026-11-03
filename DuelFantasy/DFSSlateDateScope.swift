import Foundation

/// A request-local date, inherited by the provider's structured child tasks.
/// Only slate discovery/pricing reads it; live scoring and settlement keep real time.
/// Explicit requests bypass the providers' single "nearest slate" caches.
nonisolated enum DFSSlateDateScope {
    @TaskLocal static var selectedDate: Date?

    static var isExplicit: Bool { selectedDate != nil }
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    static func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
    static func slateDay(_ instant: Date) -> Date {
        let midnight = day(instant)
        return calendar.component(.hour, from: instant) < 4
            ? calendar.date(byAdding: .day, value: -1, to: midnight)! : midnight
    }
    static func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    }
    static func parseInstant(_ value: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: value) { return date }
        let minute = DateFormatter()
        minute.locale = Locale(identifier: "en_US_POSIX")
        minute.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return minute.date(from: value)
    }
    static func label(_ date: Date, template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
    static func tournamentKey(_ fallback: String) -> String { selectedDate.map(key) ?? fallback }
    static var pricingDate: Date? {
        selectedDate.map { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0)! }
    }
    static var scoreboardKeys: [String] {
        guard let date = selectedDate else { return [] }
        // Include post-midnight starts until the 4 AM ET fantasy-day rollover.
        return [key(date), key(calendar.date(byAdding: .day, value: 1, to: date)!)]
    }
    static func contains(_ instant: Date) -> Bool {
        guard let date = selectedDate else { return true }
        return slateDay(instant) == day(date)
    }
    static func events<T>(_ values: [T], id: (T) -> String, date: (T) -> Date?) -> [T] {
        var seen = Set<String>()
        return values.filter { value in
            guard let instant = date(value), contains(instant) else { return false }
            return seen.insert(id(value)).inserted
        }
    }
    static func containsEvent(start: Date, end: Date?) -> Bool {
        guard let date = selectedDate else { return true }
        let selected = day(date)
        return day(start) <= selected && selected <= day(end ?? start)
    }

    static func matchesListing(start: String?, gameStarts: [String]) -> Bool {
        guard isExplicit else { return true }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = calendar.timeZone
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let start, let instant = local.date(from: start) { return contains(instant) }
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(secondsFromGMT: 0)
        utc.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return gameStarts.compactMap { utc.date(from: $0) }.contains { contains($0) }
    }

    static func scoreboards(path: String, session: URLSession) async throws -> [Data] {
        try await withThrowingTaskGroup(of: Data.self) { group in
            for key in scoreboardKeys {
                group.addTask {
                    let separator = path.contains("?") ? "&" : "?"
                    let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)\(separator)dates=\(key)")!
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 20
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }
                    return data
                }
            }
            var values: [Data] = []
            for try await value in group { values.append(value) }
            return values
        }
    }
}

nonisolated struct DFSDateScopedSlateProvider: DFSSlateProvider {
    let provider: DFSSlateProvider
    let date: Date

    @concurrent func fetchSlate() async throws -> DFSSlate {
        try await DFSSlateDateScope.$selectedDate.withValue(date) {
            let slate = try await provider.fetchSlate()
            let isGolf = slate.tournaments.first?.league == "PGA"
            guard isGolf || slate.includedGames.allSatisfy({ DFSSlateDateScope.contains($0.startTime) }) else {
                throw NSError(domain: "DFS", code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "No slates are available for this date."])
            }
            return slate
        }
    }
}
