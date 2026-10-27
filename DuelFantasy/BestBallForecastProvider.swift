import Foundation

/// Read-only sources already used by the app's rankings. Forecasts never
/// enter stored scores, standings, payouts, or best-ball settlement.
actor BestBallForecastProvider {
    static let shared = BestBallForecastProvider()
    private var cache: [String: (Date, BBProjectionTable)] = [:]

    func projections(sport: String, season: Int, week: Int, dk: Bool) async -> BBProjectionTable? {
        let key = "\(sport)|\(season)|\(week)|\(dk)"
        if let hit = cache[key], Date().timeIntervalSince(hit.0) < 900 { return hit.1 }
        let table: BBProjectionTable?
        if sport == "NFL" {
            let positions = ["QB", "RB", "WR", "TE"].map { "position%5B%5D=\($0)" }.joined(separator: "&")
            let url = "https://api.sleeper.app/projections/nfl/\(season)/\(week)?season_type=regular&\(positions)"
            table = await Self.data(url).flatMap { Self.parseNFL($0, season: season, week: week, dk: dk) }
        } else if sport == "NBA" {
            let url = "https://lm-api-reads.fantasy.espn.com/apis/v3/games/fba/seasons/\(season)/segments/0/leaguedefaults/1?view=kona_player_info"
            let filter = #"{"players":{"limit":600,"sortPercOwned":{"sortPriority":1,"sortAsc":false},"filterStatsForSourceIds":{"value":[1]},"filterStatsForSplitTypeIds":{"value":[0]},"filterStatsForExternalIds":{"value":[\#(season)]}}}"#
            table = await Self.data(url, filter: filter).flatMap { Self.parseNBA($0, season: season, dk: dk) }
        } else { table = nil }
        if let table, !table.rows.isEmpty {
            cache[key] = (Date(), table)
            return table
        }
        return nil
    }

    private static func data(_ url: String, filter: String? = nil) async -> Data? {
        guard let url = URL(string: url) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let filter { request.setValue(filter, forHTTPHeaderField: "X-Fantasy-Filter") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    nonisolated static func parseNFL(_ data: Data, season: Int, week: Int, dk: Bool) -> BBProjectionTable? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return BBProjectionTable(rows: rows.compactMap { row in
            guard String(describing: row["season"] ?? "") == String(season),
                  (row["week"] as? Int) == week,
                  row["season_type"] as? String == "regular",
                  let player = row["player"] as? [String: Any],
                  let position = player["position"] as? String, ["QB", "RB", "WR", "TE"].contains(position),
                  let raw = row["stats"] as? [String: Double], (raw["gp"] ?? 0) > 0,
                  let team = row["team"] as? String ?? player["team"] as? String else { return nil }
            let name = [player["first_name"] as? String, player["last_name"] as? String].compactMap { $0 }.joined(separator: " ")
            let points = BestBallForecast.nflPoints(raw, dk: dk)
            guard !name.isEmpty, !team.isEmpty, points.isFinite, points >= 0 else { return nil }
            return .init(id: nil, name: name, team: team, position: position, points: points)
        })
    }

    nonisolated static func parseNBA(_ data: Data, season: Int, dk: Bool) -> BBProjectionTable? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["players"] as? [[String: Any]] else { return nil }
        return BBProjectionTable(rows: rows.compactMap { row in
            guard let player = row["player"] as? [String: Any], let id = player["id"] as? Int,
                  let lines = player["stats"] as? [[String: Any]],
                  let line = lines.first(where: { ($0["seasonId"] as? Int) == season && ($0["statSourceId"] as? Int) == 1 && ($0["statSplitTypeId"] as? Int) == 0 }),
                  let averages = line["averageStats"] as? [String: Double], !averages.isEmpty else { return nil }
            let points = BestBallForecast.nbaPoints(averages, dk: dk)
            guard points.isFinite, points >= 0 else { return nil }
            return .init(id: "nba-\(id)", name: player["fullName"] as? String ?? "", team: "", position: "", points: points)
        })
    }

    /// Fetch every day separately: CFB range queries have omitted Monday games.
    static func fixtures(sport: String, start: Date, end: Date) async -> [BBMatchupFixture]? {
        let paths = ["NFL": "football/nfl", "CFB": "football/college-football", "NBA": "basketball/nba",
                     "NCAAB": "basketball/mens-college-basketball", "MLB": "baseball/mlb", "NHL": "hockey/nhl", "EPL": "soccer/eng.1"]
        guard let path = paths[sport] else { return nil }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd"
        var dates: [String] = []; var day = start
        while day <= end {
            dates.append(formatter.string(from: day))
            day = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400)
        }
        let extra = sport == "CFB" ? "&groups=80&limit=400" : sport == "NCAAB" ? "&groups=50&limit=400" : "&limit=100"
        return await withTaskGroup(of: [BBMatchupFixture]?.self) { group in
            for date in dates {
                group.addTask {
                    guard let data = await Self.data("https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard?dates=\(date)\(extra)") else { return nil }
                    return Self.parseFixtures(data)
                }
            }
            var fixtures: [BBMatchupFixture] = []
            var complete = true
            for await result in group { if let result { fixtures += result } else { complete = false } }
            guard complete else { return nil }
            // Events can occur in more than one scoreboard day near midnight.
            return Dictionary(fixtures.map { ("\($0.id)|\($0.team)", $0) }, uniquingKeysWith: { a, _ in a }).values.sorted { $0.start < $1.start }
        }
    }

    nonisolated static func parseFixtures(_ data: Data) -> [BBMatchupFixture]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = root["events"] as? [[String: Any]] else { return nil }
        var result: [BBMatchupFixture] = []
        let iso = ISO8601DateFormatter()
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for event in events {
            // An unparseable game makes the schedule incomplete; it is not a bye.
            guard let id = event["id"] as? String, let date = event["date"] as? String,
                  let start = iso.date(from: date) ?? fractionalISO.date(from: date),
                  let competition = (event["competitions"] as? [[String: Any]])?.first,
                  let sides = competition["competitors"] as? [[String: Any]], sides.count == 2 else { return nil }
            let status = competition["status"] as? [String: Any] ?? event["status"] as? [String: Any] ?? [:]
            let type = status["type"] as? [String: Any] ?? [:]
            guard let state = type["state"] as? String, ["pre", "in", "post"].contains(state) else { return nil }
            for (index, side) in sides.enumerated() {
                let other = sides[1 - index]
                guard let team = (side["team"] as? [String: Any])?["abbreviation"] as? String,
                      let opponent = (other["team"] as? [String: Any])?["abbreviation"] as? String else { return nil }
                func score(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap(Int.init) }
                result.append(BBMatchupFixture(id: id, team: team, opponent: opponent, home: side["homeAway"] as? String == "home",
                    start: start, state: state, period: status["period"] as? Int ?? 0,
                    clock: status["displayClock"] as? String ?? "", detail: type["shortDetail"] as? String ?? "",
                    teamScore: score(side["score"]), opponentScore: score(other["score"])))
            }
        }
        return result
    }
}
