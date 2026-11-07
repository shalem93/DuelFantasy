import Foundation

/// Event-wide statuses absent from ESPN's scoring scoreboard. Failure keeps
/// the last successful snapshot for this event, never another tournament.
actor DFSGolfStatusProvider {
    static let shared = DFSGolfStatusProvider()
    private let session: URLSession
    private let cacheLifetime: TimeInterval
    private var cache: [String: (at: Date, statuses: [String: ESPNPGACompetitorStatus])] = [:]
    init(session: URLSession = .shared, cacheLifetime: TimeInterval = 30) {
        self.session = session; self.cacheLifetime = cacheLifetime
    }

    func statuses(eventID: String) async -> [String: ESPNPGACompetitorStatus] {
        if let hit = cache[eventID], Date().timeIntervalSince(hit.at) < cacheLifetime { return hit.statuses }
        guard let url = URL(string: "https://site.web.api.espn.com/apis/site/v2/sports/golf/leaderboard?league=pga&event=\(eventID)") else { return [:] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        if let (data, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let board = try? JSONDecoder().decode(ESPNPGAScoreboardResponse.self, from: data),
           let event = board.events.first(where: { $0.id == eventID }),
           let competition = event.competitions.first {
            let statuses = Dictionary(competition.competitors.compactMap { golfer in
                golfer.status.map { (golfer.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            if !statuses.isEmpty {
                cache = cache.filter { Date().timeIntervalSince($0.value.at) < 7 * 86400 }
                let combined = (cache[eventID]?.statuses ?? [:]).merging(statuses) { _, new in new }
                cache[eventID] = (Date(), combined)
                return combined
            }
        }
        return cache[eventID]?.statuses ?? [:]
    }
}
