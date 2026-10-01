import Foundation

// MARK: - MLB Postseason Tiers
//
// The Playoff Tiers mode pointed at the MLB postseason: the 12 playoff
// teams, 6 tiers (2 starting-pitcher tiers + 4 hitter tiers), one pick per
// tier, fantasy points accumulate across every postseason game from the
// Wild Card round through the World Series. Shares PlayoffTiersViewModel,
// the views, the seeded 999-bot field, the playoff_tiers_* tables and
// FantasyRRPayouts with NBA Playoff Tiers — only this file is MLB-specific.
//
// Scoring is the app's MLB DFS scoring (ESPNMLBDFSLiveScoringProvider), so a
// player's postseason total here matches what he'd score in a DFS slate:
//   hitters  1B 3 · 2B 6 · 3B 9 · HR 12 · RBI 3 · R 3 · BB 3 · SB 6 · HBP 3
//   pitchers IP 3 · K 3 · W 6 · ER −3
// Projections use the same weights on regular-season totals, per game
// (hitters) or per start (SP), so tier order matches how points will land.

enum MLBPostseasonTiers {
    static let year = 2026
    static let tournamentID = "mlb-postseason-\(year)"
    static let title = "\(year) MLB Postseason Tiers"
    /// Wild Card Game 1 day (ET) — the scoreboard scan starts here.
    static let firstGameDay = DateComponents(year: year, month: 9, day: 29)
    static let spTierSizes = [8, 12]
    static let hitterTierSizes = [15, 20, 25, 30]
    static let tierLabels = ["SP 1", "SP 2", "Bats 1", "Bats 2", "Bats 3", "Bats 4"]

    /// Entries make sense from late September (field set) through the
    /// World Series; outside that no tournament is minted.
    static func isInWindow(_ date: Date = Date()) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let c = cal.dateComponents([.month, .day], from: date)
        let mmdd = (c.month ?? 1) * 100 + (c.day ?? 1)
        return mmdd >= 920 && mmdd <= 1115
    }

    /// Two SP tiers then four hitter tiers, each ordered by projection.
    static func generateTiers(from players: [PlayoffTiersPlayer]) -> [[PlayoffTiersPlayer]] {
        func slice(_ pool: [PlayoffTiersPlayer], sizes: [Int], firstTier: Int) -> [[PlayoffTiersPlayer]] {
            let sorted = pool.sorted { $0.projectedPoints > $1.projectedPoints }
            var out: [[PlayoffTiersPlayer]] = []
            var offset = 0
            for (i, size) in sizes.enumerated() {
                let end = min(offset + size, sorted.count)
                let tierNumber = firstTier + i
                guard offset < end else { out.append([]); continue }
                out.append(sorted[offset..<end].map { p in
                    PlayoffTiersPlayer(
                        id: p.id, name: p.name, team: p.team, position: p.position,
                        tier: tierNumber, projectedPoints: p.projectedPoints,
                        gamesPlayed: p.gamesPlayed, totalFantasyPoints: p.totalFantasyPoints,
                        perGameAvg: p.perGameAvg, imageURL: p.imageURL, isEliminated: p.isEliminated
                    )
                })
                offset = end
            }
            return out
        }
        let sps = players.filter { $0.position == "SP" }
        let hitters = players.filter { $0.position != "SP" }
        return slice(sps, sizes: spTierSizes, firstTier: 1) + slice(hitters, sizes: hitterTierSizes, firstTier: 3)
    }

    static let config = PlayoffTiersSportConfig(
        sport: "MLB",
        tournamentID: tournamentID,
        title: title,
        season: "\(year)",
        emptyPoolMessage: "No postseason teams found. The MLB playoff field may not be set yet.",
        botCacheKey: "mlb_postseason_tiers_bot_cache",
        resultLeague: "mlb-postseason-tiers",
        tierLabels: tierLabels,
        isInWindow: { isInWindow() },
        generateTiers: { generateTiers(from: $0) },
        provider: ESPNMLBPostseasonTiersDataProvider()
    )
}

extension PlayoffTiersSportConfig {
    static let mlb = MLBPostseasonTiers.config
}

// MARK: - ESPN provider

/// Postseason events, cached briefly so the lobby/live refreshes don't
/// re-scan a month of scoreboard days every call.
private actor MLBPostseasonEventCache {
    private var events: [MLBPostseasonEvent] = []
    private var fetchedAt: Date?
    func get() -> [MLBPostseasonEvent]? {
        guard let fetchedAt, Date().timeIntervalSince(fetchedAt) < 30 else { return nil }
        return events
    }
    func set(_ e: [MLBPostseasonEvent]) { events = e; fetchedAt = Date() }
}

struct MLBPostseasonEvent: Sendable {
    let id: String
    let date: Date
    let state: String                 // pre / in / post
    let awayAbbr: String
    let homeAbbr: String
    let teamAbbrByID: [String: String]
    let seriesCompleted: Bool
    let seriesSummary: String         // "LAD win series 4-3", "Series tied 1-1"
    let seriesWinnerAbbr: String?     // parsed from the summary once completed
    let roundHeadline: String         // "NLWC - Game 1", "World Series - Game 7"
}

nonisolated struct ESPNMLBPostseasonTiersDataProvider: PlayoffTiersDataProviding, Sendable {
    private let session: URLSession
    private let cache = MLBPostseasonEventCache()
    private let scorer = ESPNMLBDFSLiveScoringProvider()

    init(session: URLSession = .shared) {
        self.session = session
    }

    private struct TeamRef: Sendable { let id: String; let abbr: String }

    // MARK: Players

    func fetchPlayoffPlayers() async throws -> [PlayoffTiersPlayer] {
        let teams = try await fetchPostseasonTeams()
        guard !teams.isEmpty else { return [] }
        let perTeam: [[PlayoffTiersPlayer]] = await withTaskGroup(of: [PlayoffTiersPlayer].self) { group in
            for team in teams {
                group.addTask { await fetchTeamPlayers(team) }
            }
            var out: [[PlayoffTiersPlayer]] = []
            for await players in group { out.append(players) }
            return out
        }
        let all = perTeam.flatMap { $0 }
        print("[MLBPostseason] \(teams.count) teams → \(all.count) players (\(all.filter { $0.position == "SP" }.count) SP)")
        return all
    }

    /// The 12-team field: playoff seeds 1–6 in each league from the
    /// standings, falling back to the teams on the postseason scoreboard.
    private func fetchPostseasonTeams() async throws -> [TeamRef] {
        var teams: [TeamRef] = []
        if let url = URL(string: "https://site.api.espn.com/apis/v2/sports/baseball/mlb/standings?season=\(MLBPostseasonTiers.year)"),
           let (data, _) = try? await session.data(from: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var seen = Set<String>()
            func walk(_ node: [String: Any]) {
                for child in (node["children"] as? [[String: Any]]) ?? [] { walk(child) }
                let entries = ((node["standings"] as? [String: Any])?["entries"] as? [[String: Any]]) ?? []
                for entry in entries {
                    guard let team = entry["team"] as? [String: Any],
                          let id = team["id"] as? String, let abbr = team["abbreviation"] as? String else { continue }
                    let stats = (entry["stats"] as? [[String: Any]]) ?? []
                    let seed = stats.first(where: { ($0["name"] as? String) == "playoffSeed" })?["value"] as? Double ?? 99
                    if seed >= 1, seed <= 6, seen.insert(id).inserted {
                        teams.append(TeamRef(id: id, abbr: abbr))
                    }
                }
            }
            walk(json)
        }
        if teams.count >= 8 { return teams }
        // Fallback: whoever is on the postseason scoreboard.
        let events = await postseasonEvents()
        var byID: [String: String] = [:]
        for e in events { for (id, abbr) in e.teamAbbrByID { byID[id] = abbr } }
        return byID.map { TeamRef(id: $0.key, abbr: $0.value) }
    }

    /// Regular-season totals → DFS points per game (hitters) / per start
    /// (SP). Relievers and part-timers are left out of the pool.
    private func fetchTeamPlayers(_ team: TeamRef) async -> [PlayoffTiersPlayer] {
        // Positions + active roster from the roster feed.
        var positionByID: [String: String] = [:]
        if let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/baseball/mlb/teams/\(team.id)/roster"),
           let (data, _) = try? await session.data(from: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for group in (json["athletes"] as? [[String: Any]]) ?? [] {
                for a in (group["items"] as? [[String: Any]]) ?? [] {
                    guard let id = a["id"] as? String else { continue }
                    positionByID[id] = ((a["position"] as? [String: Any])?["abbreviation"] as? String) ?? ""
                }
            }
        }
        // Pin the REGULAR season: once the postseason starts this endpoint
        // defaults to postseason totals (2 games played), the ≥40-game /
        // ≥8-start gates then empty the pool, and every submitted pick for a
        // player who dropped out rendered as "No pick".
        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/baseball/mlb/teams/\(team.id)/athletes/statistics?season=\(MLBPostseasonTiers.year)&seasontype=2"),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }

        var players: [PlayoffTiersPlayer] = []
        var pending: [(id: String, name: String, isPitcher: Bool, stat: [String: Double])] = []
        for group in results {
            let groupName = (group["name"] as? String) ?? ""
            guard groupName == "batting" || groupName == "pitching" else { continue }
            for entry in (group["leaders"] as? [[String: Any]]) ?? [] {
                guard let athlete = entry["athlete"] as? [String: Any],
                      let id = (athlete["id"] as? String) ?? (athlete["id"] as? Int).map({ String($0) }) else { continue }
                let name = (athlete["displayName"] as? String) ?? (athlete["fullName"] as? String) ?? "Player \(id)"
                var stat: [String: Double] = [:]
                for sub in (entry["statistics"] as? [[String: Any]]) ?? [] {
                    for item in (sub["stats"] as? [[String: Any]]) ?? [] {
                        guard let n = item["name"] as? String, let v = item["value"] as? Double else { continue }
                        stat[n] = v
                    }
                }
                pending.append((id, name, groupName == "pitching", stat))
            }
        }
        for p in pending {
            // Not on the postseason roster (traded, released, 60-day IL).
            guard let position = positionByID[p.id] else { continue }
            if p.isPitcher {
                // True starters only: enough starts, and starts make up most
                // of his outings. Dividing season points by STARTS alone let a
                // swingman's relief points ride along (Ian Seymour: 47 games,
                // a handful of starts → "46 per start", above every ace).
                let starts = p.stat["gamesStarted"] ?? 0
                let games = max(p.stat["gamesPlayed"] ?? 0, starts)
                guard starts >= 8, games > 0, starts / games >= 0.6 else { continue }
                let ip = mlbInnings(p.stat["innings"] ?? 0)
                // DK pitching, same as the live scorer.
                let points = ip * 2.25 + (p.stat["strikeouts"] ?? 0) * 2 + (p.stat["wins"] ?? 0) * 4 - (p.stat["earnedRuns"] ?? 0) * 2
                    - (p.stat["hits"] ?? 0) * 0.6 - (p.stat["walks"] ?? 0) * 0.6
                    + (p.stat["completeGames"] ?? 0) * 2.5 + (p.stat["shutouts"] ?? 0) * 2.5
                let perStart = points / games
                guard perStart > 0 else { continue }
                // A two-way player's pitching line scores under "-sp" in the
                // DFS box-score parser (batting stays on the base id).
                let id = isTwoWayHitter(p.id, pending) ? "mlb-\(p.id)-sp" : "mlb-\(p.id)"
                players.append(PlayoffTiersPlayer(
                    id: id, name: p.name, team: team.abbr, position: "SP", tier: 0,
                    projectedPoints: perStart, gamesPlayed: Int(starts), totalFantasyPoints: 0,
                    perGameAvg: perStart, imageURL: nil, isEliminated: false
                ))
            } else {
                guard isTwoWayHitter(p.id, pending) || !["SP", "RP", "P"].contains(position) else { continue }
                let games = p.stat["gamesPlayed"] ?? 0
                guard games >= 40 else { continue }
                let hits = p.stat["hits"] ?? 0, d2 = p.stat["doubles"] ?? 0, d3 = p.stat["triples"] ?? 0, hr = p.stat["homeRuns"] ?? 0
                let singles = max(0, hits - d2 - d3 - hr)
                // DK batting, same as the live scorer.
                let points = singles * 3 + d2 * 5 + d3 * 8 + hr * 10
                    + (p.stat["RBIs"] ?? 0) * 2 + (p.stat["runs"] ?? 0) * 2 + (p.stat["walks"] ?? 0) * 2
                    + (p.stat["stolenBases"] ?? 0) * 5 + (p.stat["hitByPitch"] ?? 0) * 2
                let perGame = points / games
                guard perGame > 0 else { continue }
                players.append(PlayoffTiersPlayer(
                    id: "mlb-\(p.id)", name: p.name, team: team.abbr, position: position, tier: 0,
                    projectedPoints: perGame, gamesPlayed: Int(games), totalFantasyPoints: 0,
                    perGameAvg: perGame, imageURL: nil, isEliminated: false
                ))
            }
        }
        return players
    }

    /// Ohtani-shaped: a real batting line AND a real pitching line.
    private func isTwoWayHitter(_ id: String, _ pending: [(id: String, name: String, isPitcher: Bool, stat: [String: Double])]) -> Bool {
        let bats = pending.contains { $0.id == id && !$0.isPitcher && ($0.stat["atBats"] ?? 0) >= 100 }
        let pitches = pending.contains { $0.id == id && $0.isPitcher && ($0.stat["gamesStarted"] ?? 0) >= 8 }
        return bats && pitches
    }

    /// ESPN innings are "180.2" = 180 innings + 2 outs.
    private func mlbInnings(_ raw: Double) -> Double {
        let whole = raw.rounded(.towardZero)
        let outs = ((raw - whole) * 10).rounded()
        return whole + outs / 3
    }

    // MARK: Scores

    /// Sum every postseason game's DFS points per player (the DFS scorer
    /// returns one game's line per call, so games are scored one at a time).
    func fetchPlayoffScores(playerIDs: Set<String>) async -> [String: Double] {
        let events = await postseasonEvents().filter { $0.state == "in" || $0.state == "post" }
        guard !events.isEmpty else { return [:] }
        var totals: [String: Double] = [:]
        // Batches of 6 summaries at a time.
        var index = 0
        while index < events.count {
            let batch = Array(events[index..<min(index + 6, events.count)])
            index += 6
            let results: [[String: Double]] = await withTaskGroup(of: [String: Double].self) { group in
                for e in batch {
                    group.addTask {
                        let game = DFSSlateGame(id: e.id, awayTeam: e.awayAbbr, homeTeam: e.homeAbbr, startTime: e.date, state: e.state)
                        guard let snap = try? await scorer.fetchScoreSnapshot(for: [game]) else { return [:] }
                        return snap.playerFantasyPoints.filter { playerIDs.contains($0.key) }
                    }
                }
                var out: [[String: Double]] = []
                for await r in group { out.append(r) }
                return out
            }
            for r in results { for (id, pts) in r { totals[id, default: 0] += pts } }
        }
        print("[MLBPostseason] scored \(events.count) games → \(totals.count) players")
        return totals
    }

    func hasPlayoffGamesStarted() async -> Bool {
        await postseasonEvents().contains { $0.state == "in" || $0.state == "post" }
    }

    /// Losers of completed series ("LAD win series 4-3" → the other side).
    func fetchEliminatedTeams() async -> Set<String> {
        var out = Set<String>()
        for e in await postseasonEvents() where e.seriesCompleted {
            guard let winner = e.seriesWinnerAbbr else { continue }
            for abbr in [e.awayAbbr, e.homeAbbr] where abbr != winner { out.insert(abbr) }
        }
        return out
    }

    /// Done once the World Series is decided.
    func checkPlayoffsComplete() async -> Bool {
        let events = await postseasonEvents()
        if events.contains(where: { $0.seriesCompleted && $0.roundHeadline.localizedCaseInsensitiveContains("World Series") }) {
            return true
        }
        return await fetchEliminatedTeams().count >= 11
    }

    /// First pitch of the first postseason game.
    func fetchPlayoffLockTime() async -> Date? {
        await postseasonEvents().map(\.date).min()
    }

    // MARK: Scoreboard scan

    private func postseasonEvents() async -> [MLBPostseasonEvent] {
        if let cached = await cache.get() { return cached }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        guard let start = cal.date(from: MLBPostseasonTiers.firstGameDay) else { return [] }
        let end = min(cal.date(byAdding: .day, value: 2, to: Date()) ?? Date(),
                      cal.date(byAdding: .day, value: 40, to: start) ?? Date())
        var days: [String] = []
        var d = start
        let fmt = DateFormatter()
        fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd"
        while d <= end {
            days.append(fmt.string(from: d))
            d = cal.date(byAdding: .day, value: 1, to: d) ?? end.addingTimeInterval(1)
        }
        let perDay: [[MLBPostseasonEvent]] = await withTaskGroup(of: [MLBPostseasonEvent].self) { group in
            for day in days {
                group.addTask { await fetchDay(day) }
            }
            var out: [[MLBPostseasonEvent]] = []
            for await e in group { out.append(e) }
            return out
        }
        var byID: [String: MLBPostseasonEvent] = [:]
        for e in perDay.flatMap({ $0 }) { byID[e.id] = e }
        let events = byID.values.sorted { $0.date < $1.date }
        if !events.isEmpty { await cache.set(events) }
        return events
    }

    private func fetchDay(_ day: String) async -> [MLBPostseasonEvent] {
        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/baseball/mlb/scoreboard?dates=\(day)"),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return [] }
        var out: [MLBPostseasonEvent] = []
        for ev in events {
            guard ((ev["season"] as? [String: Any])?["type"] as? Int) == 3,
                  let id = ev["id"] as? String,
                  let dateStr = ev["date"] as? String, let date = parseESPNDate(dateStr),
                  let comp = (ev["competitions"] as? [[String: Any]])?.first else { continue }
            let state = (((comp["status"] as? [String: Any])?["type"] as? [String: Any])?["state"] as? String) ?? "pre"
            var away = "", home = ""
            var abbrByID: [String: String] = [:]
            for c in (comp["competitors"] as? [[String: Any]]) ?? [] {
                guard let team = c["team"] as? [String: Any] else { continue }
                let abbr = (team["abbreviation"] as? String) ?? ""
                if let tid = team["id"] as? String { abbrByID[tid] = abbr }
                if (c["homeAway"] as? String) == "home" { home = abbr } else { away = abbr }
            }
            let series = comp["series"] as? [String: Any]
            let completed = (series?["completed"] as? Bool) ?? false
            let summary = (series?["summary"] as? String) ?? ""
            // "LAD win series 4-3" / "LAD wins series 4-3"
            var winner: String?
            if completed, let first = summary.split(separator: " ").first, summary.lowercased().contains("win") {
                winner = String(first)
            }
            let headline = ((comp["notes"] as? [[String: Any]])?.first?["headline"] as? String) ?? ""
            out.append(MLBPostseasonEvent(
                id: id, date: date, state: state, awayAbbr: away, homeAbbr: home,
                teamAbbrByID: abbrByID, seriesCompleted: completed, seriesSummary: summary,
                seriesWinnerAbbr: winner, roundHeadline: headline
            ))
        }
        return out
    }

    private func parseESPNDate(_ raw: String) -> Date? {
        for fmt in ["yyyy-MM-dd'T'HH:mm'Z'", "yyyy-MM-dd'T'HH:mm:ss'Z'"] {
            let df = DateFormatter()
            df.dateFormat = fmt
            df.timeZone = TimeZone(identifier: "UTC")
            df.locale = Locale(identifier: "en_US_POSIX")
            if let d = df.date(from: raw) { return d }
        }
        return ISO8601DateFormatter().date(from: raw)
    }
}
