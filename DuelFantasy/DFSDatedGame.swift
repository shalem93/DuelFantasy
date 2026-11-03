import Foundation

/// Schedule discovery is read-only: no roster reconstruction, bot generation,
/// canonical salary writes or settlement.
nonisolated struct DFSDatedGame: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let startTime: Date
    let state: String
    var awayTeam: String = ""
    var homeTeam: String = ""
    var awayTeamName: String = ""
    var homeTeamName: String = ""

    private struct Scoreboard: Decodable { let events: [Event] }
    private struct Event: Decodable {
        let id: String
        let name: String
        let date: String
        let endDate: String?
        let status: Status?
        let competitions: [Competition]?
    }
    private struct Status: Decodable { let type: State }
    private struct State: Decodable { let state: String? }
    private struct Competition: Decodable { let status: Status?; let competitors: [Competitor]? }
    private struct Competitor: Decodable { let homeAway: String?; let team: Team? }
    private struct Team: Decodable { let abbreviation: String?; let name: String? }

    static func decode(_ data: [Data], isGolf: Bool) throws -> [Self] {
        let events = try data.flatMap { try JSONDecoder().decode(Scoreboard.self, from: $0).events }
        var seen = Set<String>()
        return events.compactMap { event in
            guard let start = DFSSlateDateScope.parseInstant(event.date), seen.insert(event.id).inserted else { return nil }
            let end = event.endDate.flatMap { DFSSlateDateScope.parseInstant($0) }
            guard isGolf ? DFSSlateDateScope.containsEvent(start: start, end: end) : DFSSlateDateScope.contains(start) else { return nil }
            let states = event.competitions?.compactMap { $0.status?.type.state } ?? []
            let state = event.status?.type.state ?? (states.contains("in") ? "in" : states.first ?? "post")
            let teams = event.competitions?.first?.competitors ?? []
            return Self(id: event.id, title: event.name, startTime: start, state: state,
                awayTeam: teams.first { $0.homeAway == "away" }?.team?.abbreviation ?? "",
                homeTeam: teams.first { $0.homeAway == "home" }?.team?.abbreviation ?? "",
                awayTeamName: teams.first { $0.homeAway == "away" }?.team?.name ?? "",
                homeTeamName: teams.first { $0.homeAway == "home" }?.team?.name ?? "")
        }.sorted { $0.startTime < $1.startTime }
    }

    static func fetch(sport: DFSSport, date: Date, session: URLSession = .shared) async throws -> [Self] {
        let path: String
        switch sport {
        case .nba: path = "basketball/nba/scoreboard"
        case .wnba: path = "basketball/wnba/scoreboard"
        case .ncaam: path = "basketball/mens-college-basketball/scoreboard?groups=50&limit=500"
        case .nfl: path = "football/nfl/scoreboard"
        case .cfb: path = "football/college-football/scoreboard?groups=80&limit=500"
        case .nhl: path = "hockey/nhl/scoreboard"
        case .mlb: path = "baseball/mlb/scoreboard"
        case .epl: path = "soccer/eng.1/scoreboard"
        case .ucl: path = "soccer/uefa.champions/scoreboard"
        case .wc: path = "soccer/fifa.world/scoreboard"
        case .ufc: path = "mma/ufc/scoreboard"
        case .nascar: path = "racing/nascar-premier/scoreboard"
        case .pga: path = "golf/pga/scoreboard"
        }
        return try await DFSSlateDateScope.$selectedDate.withValue(date) {
            let data = try await DFSSlateDateScope.scoreboards(path: path, session: session)
            return try decode(data, isGolf: sport == .pga)
        }
    }
}
