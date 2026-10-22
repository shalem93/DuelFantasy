import Foundation

// MARK: - Best Ball Tournaments (NFL, NBA)
//
// Season-long, salary-cap best ball. Every entrant builds a roster under a
// $200 budget where each player is priced at his auction value, then each
// week the optimal lineup scores automatically and season totals rank the
// field. One global tournament per sport per season, 5,000 bots, up to 10
// entries per user. `BBTConfig` carries everything that differs by sport.
//
// Tournament ids: "bbt-nfl-<season>", "bbt-nba-<season>". The "bbt-"
// prefix deliberately avoids every DFS sport prefix so the DFS history
// sync never mistakes a tournament row for a slate contest.

nonisolated struct BBTConfig {
    let sport: String               // "NFL" / "NBA" — Best Ball provider sport key
    let season: Int
    let seasonLabel: String
    let tournamentID: String
    let title: String
    let rosterSize: Int
    let budget = 200
    let botCount = 5000
    let maxEntriesPerUser = 10
    let entryFeeRR = 10
    let totalWeeks: Int
    /// Entries lock (and bots are drafted) at the season opener's tip/kickoff.
    let lockTime: Date
    /// Positional floors/ceilings for a legal roster.
    let minByPosition: [String: Int]
    let maxByPosition: [String: Int]
    let positions: [String]
    let lineupConstraints: [BestBallPositionRequirement]
    /// DraftKings scoring (NBA). The NFL tournament keeps the scorer it
    /// launched with — settled data is never rescored.
    let usesDKScoring: Bool
    /// Bot roster shapes (position → count, summing to rosterSize).
    let botRosterPlans: [[String: Int]]
    let botNames: [String]
    let rosterRule: String
    let lineupRule: String
    let icon: String

    var weekNoun: String { "weeks" }

    /// Week windows (start day … end day + 4 AM rollover, like Best Ball).
    func weekDateRange(week: Int) -> (start: Date, end: Date) {
        guard sport == "NBA" else { return BestBallSeasonHelper.weekDateRange(sport: sport, week: week) }
        // Week 1 is the short opening week (opener Tuesday → Sunday); every
        // later week runs Monday → Sunday. Best Ball leagues start their NBA
        // weeks the following Monday, which would skip the opening week.
        let cal = Calendar(identifier: .gregorian)
        let opener = cal.date(from: DateComponents(year: season - 1, month: 10, day: 20)) ?? Date()
        let firstMonday = cal.date(from: DateComponents(year: season - 1, month: 10, day: 26)) ?? Date()
        let start = week <= 1 ? opener : (cal.date(byAdding: .day, value: (week - 2) * 7, to: firstMonday) ?? firstMonday)
        let endDay = week <= 1 ? (cal.date(byAdding: .day, value: -1, to: firstMonday) ?? firstMonday)
                               : (cal.date(byAdding: .day, value: 6, to: start) ?? start)
        return (start, endDay.addingTimeInterval(BestBallSeasonHelper.dayRolloverHours * 3600))
    }

    /// The latest week whose window has started (1 before the opener).
    var currentWeek: Int {
        if sport == "NFL" { return min(totalWeeks, BestBallSeasonHelper.currentWeekNumber(for: "NFL")) }
        let now = Date()
        var week = 1
        for w in 1...totalWeeks where weekDateRange(week: w).start <= now { week = w }
        return week
    }

    static let nfl: BBTConfig = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return BBTConfig(
            sport: "NFL", season: 2026, seasonLabel: "2026 Season",
            tournamentID: "bbt-nfl-2026", title: "NFL Best Ball Tournament",
            rosterSize: 15, totalWeeks: 18,
            // Week 1 opener — 2026: NE @ SEA, Wednesday Sep 9, 8:20 PM ET.
            lockTime: cal.date(from: DateComponents(year: 2026, month: 9, day: 9, hour: 20, minute: 20)) ?? .distantFuture,
            minByPosition: ["QB": 1, "RB": 2, "WR": 3, "TE": 1],
            maxByPosition: ["QB": 3, "RB": 7, "WR": 8, "TE": 3],
            positions: ["QB", "RB", "WR", "TE"],
            // Weekly best-ball lineup: QB, RB, RB, WR, WR, WR, TE, FLEX.
            lineupConstraints: BestBallLineupConfig.requirements(for: "NFL", nflQB: 1, nflRB: 2, nflWR: 3, nflTE: 1, nflFLEX: 1, nflSFLEX: 0).constraints,
            usesDKScoring: false,
            // Cover QB/TE bye weeks while keeping most roster spots at RB/WR.
            botRosterPlans: [
                ["QB": 2, "RB": 4, "WR": 7, "TE": 2],
                ["QB": 2, "RB": 5, "WR": 6, "TE": 2],
                ["QB": 3, "RB": 4, "WR": 6, "TE": 2],
                ["QB": 2, "RB": 4, "WR": 6, "TE": 3]
            ],
            botNames: [
                "AuctionAce", "CapCrusher", "NominationNate", "DollarDynasty", "BidBoss", "ValueVault",
                "StarsAndScrubs", "BalancedBudget", "ZeroRB", "HeroRB", "LateRoundQB", "TightEndTitan",
                "WaiverWarrior", "BenchMob", "SleeperSam", "ChalkTalk", "FadeTheField", "UpsideOnly",
                "FloorFinder", "BoomBust", "ContrarianCal", "StackAttack", "PPRPirate", "TargetHog"
            ],
            rosterRule: "1 QB · 2 RB · 3 WR · 1 TE minimum. Max 3 QB, 3 TE.",
            lineupRule: "Best ball: your top QB, 2 RB, 3 WR, TE and FLEX score automatically every week.",
            icon: "football.fill"
        )
    }()

    /// 2026-27 NBA season. Opener: BOS @ DET, Tue Oct 20 2026, 3:00 PM ET
    /// (ESPN 2026-10-20T19:00Z). Regular season ends Sun Apr 11 2027 →
    /// opening week + 24 Monday–Sunday weeks.
    static let nba: BBTConfig = {
        let g = BestBallLineupConfig.nbaEligible("PG").union(BestBallLineupConfig.nbaEligible("SG"))
        let f = BestBallLineupConfig.nbaEligible("SF").union(BestBallLineupConfig.nbaEligible("PF"))
        return BBTConfig(
            sport: "NBA", season: 2027, seasonLabel: "2026-27 Season",
            tournamentID: "bbt-nba-2027", title: "NBA Best Ball Tournament",
            rosterSize: 13, totalWeeks: 25,
            lockTime: ISO8601DateFormatter().date(from: "2026-10-20T19:00:00Z") ?? .distantFuture,
            minByPosition: ["G": 3, "F": 3, "C": 2],
            maxByPosition: ["G": 7, "F": 7, "C": 4],
            positions: ["G", "F", "C"],
            // Weekly best-ball lineup: PG, SG, SF, PF, C, G, F, UTIL — each
            // player's points are his week total across every game played.
            lineupConstraints: [
                BestBallPositionRequirement(label: "PG", count: 1, eligible: BestBallLineupConfig.nbaEligible("PG")),
                BestBallPositionRequirement(label: "SG", count: 1, eligible: BestBallLineupConfig.nbaEligible("SG")),
                BestBallPositionRequirement(label: "SF", count: 1, eligible: BestBallLineupConfig.nbaEligible("SF")),
                BestBallPositionRequirement(label: "PF", count: 1, eligible: BestBallLineupConfig.nbaEligible("PF")),
                BestBallPositionRequirement(label: "C", count: 1, eligible: BestBallLineupConfig.nbaEligible("C")),
                BestBallPositionRequirement(label: "G", count: 1, eligible: g),
                BestBallPositionRequirement(label: "F", count: 1, eligible: f),
                BestBallPositionRequirement(label: "UTIL", count: 1, eligible: BestBallLineupConfig.nbaEligible("UTIL"))
            ],
            usesDKScoring: true,
            // Four plans (not five) so plan choice doesn't lock-step with
            // the five alpha personalities.
            botRosterPlans: [
                ["G": 5, "F": 5, "C": 3],
                ["G": 6, "F": 4, "C": 3],
                ["G": 4, "F": 6, "C": 3],
                ["G": 6, "F": 5, "C": 2]
            ],
            botNames: [
                "AuctionAce", "CapCrusher", "BidBoss", "ValueVault", "StarsAndScrubs", "BalancedBudget",
                "PuntAssists", "PuntBoards", "BigManBully", "GuardGuru", "WingspanWill", "PaintPatrol",
                "SplashZone", "DimeDropper", "GlassCleaner", "SwatTeam", "PickPocket", "StockWatch",
                "LoadManager", "TripleDubTom", "HeatCheck", "BenchMob", "SleeperSam", "FadeTheField"
            ],
            rosterRule: "3 G · 3 F · 2 C minimum. Max 7 G, 7 F, 4 C.",
            lineupRule: "Best ball: your top PG, SG, SF, PF, C, G, F and UTIL by weekly points score automatically.",
            icon: "basketball.fill"
        )
    }()
}

// MARK: - Models

struct BBTPlayer: Identifiable, Hashable, Codable {
    let id: String          // "nfl-<espnID>" / "nba-<espnID>"
    let name: String
    let team: String
    let position: String
    let price: Int          // auction dollars
    let adp: Double?        // consensus draft position
    let projectedPoints: Double
}

struct BBTPick: Codable, Hashable {
    let playerID: String
    let name: String
    let team: String
    let position: String
    let price: Int
}

struct BBTEntry: Identifiable, Hashable {
    let id: String
    let userID: String?
    let entryName: String
    let entryNumber: Int
    let picks: [BBTPick]
    let isBot: Bool
    let isCurrentUser: Bool
    var spent: Int { picks.reduce(0) { $0 + $1.price } }
}

struct BBTStanding: Identifiable {
    let entry: BBTEntry
    let totalPoints: Double
    let weeklyPoints: [Int: Double]
    let rank: Int
    var id: String { entry.id }
}

// MARK: - Pricing

nonisolated enum BBTPricing {
    /// Average $200/12-team auction values by consensus draft position —
    /// the standard curve auction calculators converge on. Interpolated
    /// linearly between anchors; anything past the last anchor is $1.
    private static let anchors: [(adp: Double, price: Double)] = [
        (1, 68), (3, 62), (6, 54), (12, 43), (18, 35), (24, 29), (36, 21),
        (48, 15), (60, 11), (72, 8), (96, 5), (120, 3), (150, 2), (180, 1)
    ]

    static func price(forADP adp: Double?) -> Int {
        guard let adp, adp > 0 else { return 1 }
        if adp <= anchors[0].adp { return Int(anchors[0].price) }
        for i in 1..<anchors.count {
            let (a0, p0) = anchors[i - 1]
            let (a1, p1) = anchors[i]
            if adp <= a1 {
                let t = (adp - a0) / (a1 - a0)
                return max(1, Int((p0 + (p1 - p0) * t).rounded()))
            }
        }
        return 1
    }

    /// The full priced pool from the Best Ball NFL player provider (ESPN
    /// rosters + FFC market ADP). Unranked deep-bench players cost $1.
    static func pricedPool(from players: [BestBallPlayer]) -> [BBTPlayer] {
        sorted(players
            .filter { BBTConfig.nfl.positions.contains($0.position) }
            .map { p in
                BBTPlayer(
                    id: p.id, name: p.name, team: p.team, position: p.position,
                    price: price(forADP: p.adpPPR), adp: p.adpPPR,
                    projectedPoints: p.projectedPoints
                )
            })
    }

    /// NBA pool: ESPN rosters (G/F/C) priced at ESPN's projected $200
    /// auction values. Players outside the priced board cost $1.
    static func pricedNBAPool(from players: [BestBallPlayer], values: [String: BBTAuctionValue]) -> [BBTPlayer] {
        var seen = Set<String>()
        return sorted(players.compactMap { p in
            guard seen.insert(p.id).inserted else { return nil }
            let position = BestBallLineupConfig.draftGroup(p.espnPosition ?? p.position, sport: "NBA")
            guard BBTConfig.nba.positions.contains(position) else { return nil }
            let value = values[p.id]
            return BBTPlayer(
                id: p.id, name: p.name, team: p.team, position: position,
                price: max(1, value?.price ?? 1), adp: value?.adp,
                projectedPoints: p.projectedPoints
            )
        })
    }

    private static func sorted(_ pool: [BBTPlayer]) -> [BBTPlayer] {
        pool.sorted { a, b in
            if a.price != b.price { return a.price > b.price }
            return (a.adp ?? 999) < (b.adp ?? 999)
        }
    }
}

nonisolated struct BBTAuctionValue {
    let price: Int
    let adp: Double?
}

/// ESPN fantasy basketball's projected auction values ($200 budget,
/// standard 10-team leagues) — the "projected draft price" for each player.
/// Keys are Best Ball player ids ("nba-<espnID>"; ESPN fantasy uses the
/// same athlete ids as the site API).
nonisolated enum BBTNBAAuctionValueProvider {
    static func fetch(season: Int) async throws -> [String: BBTAuctionValue] {
        guard let url = URL(string: "https://lm-api-reads.fantasy.espn.com/apis/v3/games/fba/seasons/\(season)/segments/0/leaguedefaults/1?view=kona_draft_recap") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue(#"{"players":{"limit":400,"sortDraftRanks":{"sortPriority":100,"sortAsc":true,"value":"STANDARD"}}}"#,
                         forHTTPHeaderField: "X-Fantasy-Filter")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["players"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
        var out: [String: BBTAuctionValue] = [:]
        for row in rows {
            guard let player = row["player"] as? [String: Any],
                  let id = (player["id"] as? Int).map(String.init) ?? player["id"] as? String else { continue }
            let standard = (player["draftRanksByRankType"] as? [String: Any])?["STANDARD"] as? [String: Any]
            let value = (standard?["auctionValue"] as? Int) ?? Int((standard?["auctionValue"] as? Double) ?? 0)
            let adp = (player["ownership"] as? [String: Any])?["averageDraftPosition"] as? Double
            out["nba-\(id)"] = BBTAuctionValue(price: value, adp: (adp ?? 0) > 0 ? adp : nil)
        }
        // A board with no priced players is a broken response, not a pool
        // of $1 players.
        guard out.values.filter({ $0.price >= 2 }).count >= 60 else { throw URLError(.cannotParseResponse) }
        return out
    }
}

// MARK: - Roster Rules

nonisolated enum BBTRosterRules {
    /// nil = legal; otherwise the first violation, phrased for the UI.
    static func violation(for picks: [BBTPlayer], config: BBTConfig = .nfl) -> String? {
        if picks.count != config.rosterSize {
            return "Roster needs \(config.rosterSize) players (\(picks.count)/\(config.rosterSize))"
        }
        let spent = picks.reduce(0) { $0 + $1.price }
        if spent > config.budget {
            return "Over budget by $\(spent - config.budget)"
        }
        let counts = Dictionary(grouping: picks, by: \.position).mapValues(\.count)
        for pos in config.positions {
            let n = counts[pos] ?? 0
            if n < (config.minByPosition[pos] ?? 0) { return "Need at least \(config.minByPosition[pos]!) \(pos)" }
            if n > (config.maxByPosition[pos] ?? 99) { return "Max \(config.maxByPosition[pos]!) \(pos)" }
        }
        if Set(picks.map(\.id)).count != picks.count { return "Duplicate player" }
        return nil
    }

    /// Can this player still be added given the current selection?
    static func canAdd(_ player: BBTPlayer, to picks: [BBTPlayer], config: BBTConfig = .nfl) -> String? {
        if picks.contains(where: { $0.id == player.id }) { return "Already rostered" }
        if picks.count >= config.rosterSize { return "Roster full" }
        let posCount = picks.filter { $0.position == player.position }.count
        if posCount >= (config.maxByPosition[player.position] ?? 99) { return "Max \(config.maxByPosition[player.position]!) \(player.position)" }
        // Must leave $1 for every remaining slot.
        let spent = picks.reduce(0) { $0 + $1.price }
        let slotsAfter = config.rosterSize - picks.count - 1
        if spent + player.price + slotsAfter > config.budget {
            return "Can't afford — need $\(slotsAfter) for remaining slots"
        }
        return nil
    }
}

// MARK: - Bots

nonisolated enum BBTBotDrafter {
    struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static let minimumPrice = 2
    static let fieldVersion = 2

    /// Deterministic field using market-priced players only. No fallback to
    /// $1 depth-chart players, even when the pool cannot support a full field.
    static func generate(pool: [BBTPlayer], config: BBTConfig = .nfl, count: Int? = nil, seedSalt: String) -> [BBTEntry] {
        let count = count ?? config.botCount
        guard count > 0 else { return [] }
        let eligible = pool.filter { $0.price >= minimumPrice && config.positions.contains($0.position) }
            .sorted { a, b in a.price == b.price ? a.id < b.id : a.price < b.price }
        let byPos = Dictionary(grouping: eligible, by: \.position)
        let plans = config.botRosterPlans
        var out: [BBTEntry] = []
        out.reserveCapacity(count)
        let saltHash = seedSalt.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        for i in 0..<count {
            var rng = SeededRNG(seed: saltHash &+ UInt64(i) &* 7919)
            let alpha: Double = [1.9, 1.2, 0.6, 1.5, 0.9][i % 5]
            var picks: [BBTPlayer]?
            for attempt in 0..<plans.count {
                let plan = plans[(i + attempt) % plans.count]
                if let built = build(byPos: byPos, plan: plan, config: config, alpha: alpha, rng: &rng) {
                    picks = built
                    break
                }
            }
            guard let picks else { continue }
            let name = "\(config.botNames[i % config.botNames.count])\(i + 1)"
            out.append(BBTEntry(
                id: "bot-\(i)", userID: nil, entryName: name, entryNumber: 1,
                picks: picks.map { BBTPick(playerID: $0.id, name: $0.name, team: $0.team, position: $0.position, price: $0.price) },
                isBot: true, isCurrentUser: false
            ))
        }
        return out
    }

    private static func build(byPos: [String: [BBTPlayer]], plan: [String: Int], config: BBTConfig, alpha: Double, rng: inout SeededRNG) -> [BBTPlayer]? {
        var slots = config.positions.flatMap { Array(repeating: $0, count: plan[$0] ?? 0) }
        slots.shuffle(using: &rng)
        var needs = plan
        var picks: [BBTPlayer] = []
        var used = Set<String>()
        var remaining = config.budget
        for pos in slots {
            needs[pos, default: 0] -= 1
            // Reserve the actual cheapest available players for EVERY future
            // position. A flat $2 reserve still fails when remaining QBs/TEs
            // cost more, or the cheapest player was just selected.
            var reserve = 0
            var reservedAtPosition: [BBTPlayer] = []
            for futurePosition in config.positions {
                let needed = needs[futurePosition] ?? 0
                let cheapest = Array((byPos[futurePosition] ?? []).lazy
                    .filter { !used.contains($0.id) }.prefix(needed + (futurePosition == pos ? 1 : 0)))
                guard cheapest.count >= needed else { return nil }
                reserve += cheapest.prefix(needed).reduce(0) { $0 + $1.price }
                if futurePosition == pos { reservedAtPosition = cheapest }
            }
            let neededHere = needs[pos] ?? 0
            let candidates = (byPos[pos] ?? []).filter { candidate in
                guard !used.contains(candidate.id) else { return false }
                var costToFinish = reserve
                if reservedAtPosition.prefix(neededHere).contains(where: { $0.id == candidate.id }) {
                    guard reservedAtPosition.count > neededHere else { return false }
                    costToFinish += reservedAtPosition[neededHere].price - candidate.price
                }
                return candidate.price + costToFinish <= remaining
            }
            guard !candidates.isEmpty else { return nil }
            let weights = candidates.map { candidate in
                pow(Double(candidate.price) + 0.5, alpha) * exp(Double.random(in: -0.6...0.6, using: &rng))
            }
            var draw = Double.random(in: 0..<weights.reduce(0, +), using: &rng)
            var chosen = candidates[candidates.count - 1]
            for (candidate, weight) in zip(candidates, weights) {
                draw -= weight
                if draw <= 0 { chosen = candidate; break }
            }
            picks.append(chosen)
            used.insert(chosen.id)
            remaining -= chosen.price
        }
        // Spend usable leftover dollars on stronger market-priced players
        // without changing the roster's position balance or adding duplicates.
        while remaining > 0 {
            var upgrades: [(index: Int, player: BBTPlayer, cost: Int)] = []
            for (index, pick) in picks.enumerated() {
                for candidate in byPos[pick.position] ?? [] where !used.contains(candidate.id) {
                    let cost = candidate.price - pick.price
                    if cost > 0 && cost <= remaining { upgrades.append((index, candidate, cost)) }
                }
            }
            guard let largest = upgrades.map(\.cost).max() else { break }
            let best = upgrades.filter { $0.cost == largest }
            let upgrade = best[Int.random(in: best.indices, using: &rng)]
            used.remove(picks[upgrade.index].id)
            picks[upgrade.index] = upgrade.player
            used.insert(upgrade.player.id)
            remaining -= upgrade.cost
        }
        return BBTRosterRules.violation(for: picks, config: config) == nil ? picks : nil
    }

}

// MARK: - Saved Bot Field

nonisolated enum BBTBotField {
    /// Keep the compact name/IDs shape for older clients. Store the unique
    /// player snapshots once so price changes or roster removals do not alter
    /// the field after kickoff.
    static func encode(_ bots: [BBTEntry]) throws -> [[String: Any]] {
        guard !bots.isEmpty else { return [] }
        var field: [[String: Any]] = bots.map { ["n": $0.entryName, "p": $0.picks.map(\.playerID)] }
        let players = Dictionary(bots.flatMap(\.picks).map { ($0.playerID, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.playerID < $1.playerID }
        field[0]["v"] = BBTBotDrafter.fieldVersion
        field[0]["players"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(players))
        return field
    }

    static func restore(_ field: [[String: Any]], pool: [BBTPlayer], rosterSize: Int = BBTConfig.nfl.rosterSize) -> [BBTEntry] {
        let snapshots: [BBTPick]
        if let saved = field.first?["players"],
           let data = try? JSONSerialization.data(withJSONObject: saved),
           let decoded = try? JSONDecoder().decode([BBTPick].self, from: data) {
            snapshots = decoded
        } else {
            snapshots = pool.map { BBTPick(playerID: $0.id, name: $0.name, team: $0.team, position: $0.position, price: $0.price) }
        }
        let byID = Dictionary(snapshots.map { ($0.playerID, $0) }, uniquingKeysWith: { first, _ in first })
        return field.enumerated().compactMap { i, bot in
            guard let name = bot["n"] as? String, let ids = bot["p"] as? [String],
                  ids.count == rosterSize, Set(ids).count == ids.count else { return nil }
            let picks = ids.compactMap { byID[$0] }
            guard picks.count == rosterSize else { return nil }
            return BBTEntry(id: "bot-\(i)", userID: nil, entryName: name, entryNumber: 1,
                            picks: picks, isBot: true, isCurrentUser: false)
        }
    }
}

// MARK: - Scoring Engine

nonisolated enum BBTScoringEngine {
    /// Optimal best-ball lineup points for one roster in one week.
    static func weekPoints(picks: [BBTPick], playerPoints: [String: Double], constraints: [BestBallPositionRequirement] = BBTConfig.nfl.lineupConstraints) -> Double {
        let ids = picks.map(\.playerID)
        let positions = Dictionary(picks.map { ($0.playerID, $0.position) }, uniquingKeysWith: { first, _ in first })
        let assigned = BestBallLineupConfig.assignStartersToSlots(
            scoringIDs: ids, positions: positions, points: playerPoints,
            constraints: constraints
        )
        return assigned.reduce(0.0) { $0 + (playerPoints[$1.playerID] ?? 0) }
    }

    /// Standings for the whole field from per-week player point maps.
    static func standings(entries: [BBTEntry], weekPointsByWeek: [Int: [String: Double]], constraints: [BestBallPositionRequirement] = BBTConfig.nfl.lineupConstraints) -> [BBTStanding] {
        var rows: [(BBTEntry, Double, [Int: Double])] = []
        rows.reserveCapacity(entries.count)
        for e in entries {
            var weekly: [Int: Double] = [:]
            var total = 0.0
            for (week, pts) in weekPointsByWeek where !pts.isEmpty {
                let w = weekPoints(picks: e.picks, playerPoints: pts, constraints: constraints)
                weekly[week] = w
                total += w
            }
            rows.append((e, (total * 10).rounded() / 10, weekly))
        }
        rows.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0.entryName < b.0.entryName
        }
        var out: [BBTStanding] = []
        out.reserveCapacity(rows.count)
        var rank = 0
        var lastPts = -1.0
        for (i, r) in rows.enumerated() {
            if r.1 != lastPts { rank = i + 1; lastPts = r.1 }
            out.append(BBTStanding(entry: r.0, totalPoints: r.1, weeklyPoints: r.2, rank: rank))
        }
        return out
    }

    @concurrent static func standingsAsync(entries: [BBTEntry], weekPointsByWeek: [Int: [String: Double]], constraints: [BestBallPositionRequirement] = BBTConfig.nfl.lineupConstraints) async -> [BBTStanding] {
        standings(entries: entries, weekPointsByWeek: weekPointsByWeek, constraints: constraints)
    }
}

// MARK: - Supabase Records

struct BBTTournamentRecord: Codable {
    let id: String
    let title: String
    let season: Int
    let status: String          // open | live | settled
    let lockTime: Date?
    enum CodingKeys: String, CodingKey {
        case id, title, season, status
        case lockTime = "lock_time"
    }
}

struct BBTEntryRecord: Codable, Identifiable {
    let id: String
    let tournamentID: String
    let userID: String?
    let entryName: String
    let entryNumber: Int
    let picks: [BBTPick]
    let totalPoints: Double?
    let rank: Int?
    let createdAt: Date?
    enum CodingKeys: String, CodingKey {
        case id, picks, rank
        case tournamentID = "tournament_id"
        case userID = "user_id"
        case entryName = "entry_name"
        case entryNumber = "entry_number"
        case totalPoints = "total_points"
        case createdAt = "created_at"
    }
}

struct BBTWeekPointsRecord: Codable {
    let tournamentID: String
    let week: Int
    let playerPoints: [String: Double]
    let isFinal: Bool
    enum CodingKeys: String, CodingKey {
        case week
        case tournamentID = "tournament_id"
        case playerPoints = "player_points"
        case isFinal = "is_final"
    }
}

// MARK: - Supabase Access
//
// Lives in an extension because SupabaseService's request funnels are
// private; these mirror the manual-URLRequest pattern the tennis entry
// submit already uses.

extension SupabaseService {
    private static let bbtDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: s) { return d }
            throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "bad date \(s)")
        }
        return d
    }()

    private func bbtRequest(path: String, query: [URLQueryItem], method: String, body: Data?, token: String, prefer: String? = nil) async throws -> Data {
        var components = URLComponents(url: SupabaseConfig.url.appending(path: "/rest/v1/\(path)"), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(SupabaseConfig.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        request.httpBody = body
        var (data, response) = try await URLSession.shared.data(for: request)
        // Expired session: the main request funnels refresh + retry on 401;
        // this helper didn't, so "Save Changes" surfaced "JWT expired".
        if let http = response as? HTTPURLResponse, http.statusCode == 401,
           let refreshed = await tokenRefreshProvider?(), !refreshed.isEmpty {
            request.setValue("Bearer \(refreshed)", forHTTPHeaderField: "Authorization")
            (data, response) = try await URLSession.shared.data(for: request)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let text = String(data: data, encoding: .utf8) ?? ""
            let friendly = code == 401 ? "Session expired — please sign in again" : "HTTP \(code) \(text.prefix(200))"
            throw NSError(domain: "SupabaseBBT", code: code, userInfo: [NSLocalizedDescriptionKey: friendly])
        }
        return data
    }

    func fetchBBTTournament(id: String, accessToken: String) async throws -> BBTTournamentRecord? {
        let data = try await bbtRequest(
            path: "bbt_tournaments",
            query: [URLQueryItem(name: "id", value: "eq.\(id)"), URLQueryItem(name: "select", value: "id,title,season,status,lock_time")],
            method: "GET", body: nil, token: accessToken
        )
        return try Self.bbtDecoder.decode([BBTTournamentRecord].self, from: data).first
    }

    /// Creates the season's tournament row if it doesn't exist yet
    /// (ignore-duplicates: any client can mint it, nobody overwrites it).
    func ensureBBTTournament(record: BBTTournamentRecord, accessToken: String) async throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let body = try enc.encode([record])
        _ = try await bbtRequest(
            path: "bbt_tournaments", query: [URLQueryItem(name: "on_conflict", value: "id")],
            method: "POST", body: body, token: accessToken, prefer: "resolution=ignore-duplicates"
        )
    }

    func updateBBTTournamentStatus(id: String, status: String, accessToken: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["status": status])
        _ = try await bbtRequest(
            path: "bbt_tournaments", query: [URLQueryItem(name: "id", value: "eq.\(id)")],
            method: "PATCH", body: body, token: accessToken
        )
    }

    /// Corrects a persisted lock time (the first client to mint the row
    /// wrote whatever BBTConfig said at the time).
    func updateBBTTournamentLockTime(id: String, lockTime: Date, accessToken: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["lock_time": ISO8601DateFormatter().string(from: lockTime)])
        _ = try await bbtRequest(
            path: "bbt_tournaments", query: [URLQueryItem(name: "id", value: "eq.\(id)")],
            method: "PATCH", body: body, token: accessToken
        )
    }

    /// Pre-lock roster edit (RLS: own rows only).
    func updateBBTEntryPicks(entryID: String, picks: [BBTPick], accessToken: String) async throws {
        let picksJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(picks))
        let body = try JSONSerialization.data(withJSONObject: ["picks": picksJSON])
        _ = try await bbtRequest(
            path: "bbt_entries", query: [URLQueryItem(name: "id", value: "eq.\(entryID)")],
            method: "PATCH", body: body, token: accessToken
        )
    }

    func fetchBBTBotField(id: String, accessToken: String) async throws -> [[String: Any]] {
        let data = try await bbtRequest(
            path: "bbt_tournaments",
            query: [URLQueryItem(name: "id", value: "eq.\(id)"), URLQueryItem(name: "select", value: "bot_field")],
            method: "GET", body: nil, token: accessToken
        )
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let bots = rows.first?["bot_field"] as? [[String: Any]] else { return [] }
        return bots
    }

    func saveBBTBotField(id: String, botField: [[String: Any]], accessToken: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["bot_field": botField])
        _ = try await bbtRequest(
            path: "bbt_tournaments", query: [URLQueryItem(name: "id", value: "eq.\(id)")],
            method: "PATCH", body: body, token: accessToken
        )
    }

    func fetchBBTEntries(tournamentID: String, accessToken: String) async throws -> [BBTEntryRecord] {
        var all: [BBTEntryRecord] = []
        var offset = 0
        while true {
            let data = try await bbtRequest(
                path: "bbt_entries",
                query: [
                    URLQueryItem(name: "tournament_id", value: "eq.\(tournamentID)"),
                    URLQueryItem(name: "select", value: "*"),
                    URLQueryItem(name: "order", value: "id.asc"),
                    URLQueryItem(name: "limit", value: "1000"),
                    URLQueryItem(name: "offset", value: "\(offset)")
                ],
                method: "GET", body: nil, token: accessToken
            )
            let batch = try Self.bbtDecoder.decode([BBTEntryRecord].self, from: data)
            all.append(contentsOf: batch)
            if batch.count < 1000 { break }
            offset += batch.count
        }
        return all
    }

    func insertBBTEntry(tournamentID: String, userID: String, entryName: String, entryNumber: Int, picks: [BBTPick], accessToken: String) async throws -> BBTEntryRecord {
        let enc = JSONEncoder()
        let picksData = try enc.encode(picks)
        let picksJSON = try JSONSerialization.jsonObject(with: picksData)
        let payload: [[String: Any]] = [[
            "tournament_id": tournamentID,
            "user_id": userID,
            "entry_name": entryName,
            "entry_number": entryNumber,
            "picks": picksJSON
        ]]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await bbtRequest(
            path: "bbt_entries", query: [URLQueryItem(name: "select", value: "*")],
            method: "POST", body: body, token: accessToken, prefer: "return=representation"
        )
        guard let rec = try Self.bbtDecoder.decode([BBTEntryRecord].self, from: data).first else {
            throw URLError(.badServerResponse)
        }
        return rec
    }

    func updateBBTEntryScore(entryID: String, totalPoints: Double, rank: Int, accessToken: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["total_points": totalPoints, "rank": rank])
        _ = try await bbtRequest(
            path: "bbt_entries", query: [URLQueryItem(name: "id", value: "eq.\(entryID)")],
            method: "PATCH", body: body, token: accessToken
        )
    }

    func fetchBBTWeekPoints(tournamentID: String, accessToken: String) async throws -> [BBTWeekPointsRecord] {
        let data = try await bbtRequest(
            path: "bbt_week_points",
            query: [URLQueryItem(name: "tournament_id", value: "eq.\(tournamentID)"), URLQueryItem(name: "select", value: "*")],
            method: "GET", body: nil, token: accessToken
        )
        return try Self.bbtDecoder.decode([BBTWeekPointsRecord].self, from: data)
    }

    func upsertBBTWeekPoints(record: BBTWeekPointsRecord, accessToken: String) async throws {
        let body = try JSONEncoder().encode([record])
        _ = try await bbtRequest(
            path: "bbt_week_points", query: [URLQueryItem(name: "on_conflict", value: "tournament_id,week")],
            method: "POST", body: body, token: accessToken, prefer: "resolution=merge-duplicates"
        )
    }
}
