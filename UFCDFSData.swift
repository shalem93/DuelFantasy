import Foundation

// MARK: - UFC DFS Slate Provider

/// Simple in-memory cache for UFC slates (mirrors SoccerSlateCache pattern)
private final class UFCSlateCache {
    static let shared = UFCSlateCache()
    private var cached: DFSSlate?
    private var cachedAt: Date?

    func get() -> DFSSlate? {
        guard let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < 300 else { return nil }
        return cached
    }

    func set(_ slate: DFSSlate) {
        cached = slate
        cachedAt = Date()
    }
}

nonisolated struct ESPNUFCDFSSlateProvider: DFSSlateProvider {
    private let session: URLSession

    private static let ufcDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let value = try container.singleValueContainer().decode(String.self)
            // Try ISO 8601 variants
            let formatters: [DateFormatter] = [
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"; return f }(),
            ]
            for formatter in formatters {
                if let date = formatter.date(from: value) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported UFC date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    @concurrent func fetchSlate() async throws -> DFSSlate {
        if !DFSSlateDateScope.isExplicit, let cached = UFCSlateCache.shared.get() {
            return cached
        }

        // 1. Fetch the upcoming UFC card (event) with all fights (competitions).
        //    Sequencing this BEFORE the salary fetch lets us hit
        //    LineupHQ for the actual FIGHT DATE rather than today's —
        //    critical for special events (UFC 250 at the White House,
        //    PPVs, etc.) that often sit 3-7 days out from when the user
        //    first opens the tab.
        let (_, fights) = try await fetchUFCCard()
        guard !fights.isEmpty else {
            throw NSError(domain: "UFCDFS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No UFC fights found"])
        }

        // No `maxClassicSalary` for MMA — DK MMA isn't structured as
        // main-vs-showdown; the entire fight card is a single classic-style
        // contest with a naturally tight $7K–$10K range. Passing a max
        // tripped LineupHQ's showdown-detection (median $8.5K > $6K = 12K/2)
        // and rejected legitimate UFC pricing as "showdown data", leaving
        // every fighter at the $12K estimate.
        //
        // For PPV / special events that ship as Captain-Mode showdowns
        // (e.g. UFC 250 at the White House), the LineupHQ aggregate
        // 404s and the per-slate showdown master is the only source.
        // `fetchSalaries` falls through to `fetchAllShowdownSalaries`
        // automatically when the aggregate is empty.
        // DK publishes contest slates under the date a contest OPENS for
        // signups, not the fight date — so for a UFC 250 card on June 14,
        // LineupHQ has the slate filed under today (June 9). Try the
        // fight date first (correct most of the time for non-PPV cards),
        // then today, then a sweep of the days in between. First non-
        // empty response wins.
        let fightDate = fights.first?.startTime ?? Date()
        let calendar = Calendar(identifier: .gregorian)
        var dateCandidates: [Date] = DFSSlateDateScope.isExplicit ? [DFSSlateDateScope.pricingDate!] : [fightDate, Date()]
        // Days between today and fight date — covers slates published
        // anywhere in that window.
        let daysOut = calendar.dateComponents([.day], from: Date(), to: fightDate).day ?? 0
        if daysOut > 0 && !DFSSlateDateScope.isExplicit {
            for offset in 1..<min(daysOut, 14) {
                if let d = calendar.date(byAdding: .day, value: offset, to: Date()) {
                    dateCandidates.append(d)
                }
            }
        }
        // Dedupe by YYYYMMDD.
        var seenDates = Set<String>()
        let uniqueCandidates = dateCandidates.filter {
            let key = RotoGrindersSalaryProvider.dateKeyStatic(for: $0)
            return seenDates.insert(key).inserted
        }
        var resolvedSalaries: [String: Int] = [:]
        var resolvedDate: Date = fightDate
        for candidate in uniqueCandidates {
            let salaries = await RotoGrindersSalaryProvider.shared.fetchSalaries(sport: "mma", maxClassicSalary: nil, date: candidate)
            if !salaries.isEmpty {
                resolvedSalaries = salaries
                resolvedDate = candidate
                print("[UFC-DFS] Resolved \(salaries.count) DK salaries from date \(RotoGrindersSalaryProvider.dateKeyStatic(for: candidate))")
                break
            }
        }
        let rgSalaries = resolvedSalaries

        // 2. Build included games — each fight is a "game"
        let includedGames: [DFSSlateGame] = fights.map { fight in
            DFSSlateGame(
                id: fight.id,
                awayTeam: fight.fighter1Abbrev,
                homeTeam: fight.fighter2Abbrev,
                startTime: fight.startTime,
                state: fight.state
            )
        }

        // 3. Build player pool — each fighter is a "player" (with estimated salaries as baseline)
        var players: [DFSPlayer] = []
        for fight in fights {
            let f1Salary = estimateUFCSalary(record: fight.fighter1Record, isFavorite: fight.fighter1Order == 1, fightIndex: fight.cardPosition, totalFights: fights.count, athleteID: fight.fighter1ID)
            let f2Salary = estimateUFCSalary(record: fight.fighter2Record, isFavorite: fight.fighter2Order == 1, fightIndex: fight.cardPosition, totalFights: fights.count, athleteID: fight.fighter2ID)
            let f1Proj = projectUFCPoints(salary: f1Salary, athleteID: fight.fighter1ID)
            let f2Proj = projectUFCPoints(salary: f2Salary, athleteID: fight.fighter2ID)

            players.append(DFSPlayer(
                id: "ufc-\(fight.fighter1ID)",
                name: fight.fighter1Name,
                team: fight.weightClass,
                position: "F",
                salary: f1Salary,
                projectedPoints: f1Proj,
                gameID: fight.id
            ))
            players.append(DFSPlayer(
                id: "ufc-\(fight.fighter2ID)",
                name: fight.fighter2Name,
                team: fight.weightClass,
                position: "F",
                salary: f2Salary,
                projectedPoints: f2Proj,
                gameID: fight.id
            ))
        }

        guard !players.isEmpty else {
            throw NSError(domain: "UFCDFS", code: 2, userInfo: [NSLocalizedDescriptionKey: "No UFC fighters available"])
        }

        // 4. Apply real DraftKings prices. The card itself comes from ESPN;
        // prices must come from a salary slate that MATCHES this card —
        // classic first, then the per-fight showdown feed. If neither
        // matches (early fight week LineupHQ often still serves the
        // PREVIOUS weekend's card, which used to slip past a weaker
        // non-empty check and ship estimated prices), don't offer the
        // slate at all — same policy as golf.
        let ufcShowdownSalaries = await RotoGrindersSalaryProvider.shared.fetchAllShowdownSalaries(sport: "ufc", date: resolvedDate)

        func cardMatchRate(of salaries: [String: Int]) -> Double {
            guard !salaries.isEmpty else { return 0 }
            let matched = players.filter { RotoGrindersSalaryProvider.lookupSalary(espnName: $0.name, in: salaries) != nil }.count
            return Double(matched) / Double(max(1, players.count))
        }
        let classicRate = cardMatchRate(of: rgSalaries)
        let showdownRate = cardMatchRate(of: ufcShowdownSalaries)

        // 60%, not a bare plurality: DK prices whole cards at once, so the
        // REAL slate matches ~90% of the ESPN card (name quirks only). A
        // lower bar let a partial early feed (main card only) or an
        // adjacent event's slate through, and the unmatched majority got
        // calibrated into that skewed price range — the "12 fighters all
        // $10-12K" early-week look. Below 60% we show nothing and wait
        // for the final card.
        let offerThreshold = 0.60
        let finalPlayers: [DFSPlayer]
        if classicRate >= offerThreshold {
            finalPlayers = applyRealSalaries(rgSalaries, to: players, label: "classic \(Int(classicRate * 100))%")
        } else if showdownRate >= offerThreshold {
            // No classic slate for this card yet, but DK's per-fight
            // showdown prices cover it — real numbers, same scale.
            finalPlayers = applyRealSalaries(ufcShowdownSalaries, to: players, label: "showdown \(Int(showdownRate * 100))%")
        } else {
            print("[UFC-DFS] No DK salary slate matches this card (classic \(Int(classicRate * 100))%, showdown \(Int(showdownRate * 100))%) — not offering it")
            throw NSError(domain: "UFCDFS", code: 3, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for this UFC slate"])
        }

        let sortedPlayers = finalPlayers.sorted(by: { $0.salary > $1.salary })

        // 5. Build tournaments using shared builder
        let slateDate = fights.first?.startTime ?? Date()
        let tournamentID = "ufc-\(DFSSlateDateScope.tournamentKey(dateKey(for: slateDate)))"
        let isSingleGame = includedGames.count == 1

        // Slate format comes straight from what DraftKings/LineupHQ actually
        // offers for this card — captain (showdown) ONLY when there's a
        // showdown slate and NO classic one. The old fight-count heuristic was
        // wrong in BOTH directions: DK runs big Fight Night cards (12+ fights)
        // as CLASSIC (6 fighters) and numbered PPVs as showdown. Detecting from
        // the real slate keeps drafting AND grading congruent with what was
        // played (the captain flag is also persisted on the tournament so
        // settlement grades it the same way).
        let isCaptainMode = await RotoGrindersSalaryProvider.shared.detectCaptainMode(sport: "mma", date: resolvedDate)
        print("[UFC-DFS] Slate format from LineupHQ: \(isCaptainMode ? "captain (MVP + 5 FLEX)" : "classic (6 fighters)")")
        let rosterSlots: [String]? = isCaptainMode
            ? ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"]
            : nil

        let (tournaments, sgPlayers) = buildMultiTournamentSlate(
            baseID: tournamentID,
            league: "UFC",
            mainSalaryCap: 50000,
            mainLineupSize: 6,
            mainRosterSlots: rosterSlots,
            isSingleGameSlate: isSingleGame,
            includedGames: includedGames,
            mainPlayers: sortedPlayers,
            showdownSalaries: ufcShowdownSalaries.isEmpty ? nil : ufcShowdownSalaries
        )

        let slate = DFSSlate(
            tournaments: tournaments,
            includedGames: includedGames,
            players: sortedPlayers,
            singleGamePlayers: sgPlayers
        )
        if !DFSSlateDateScope.isExplicit { UFCSlateCache.shared.set(slate) }
        return slate
    }

    // MARK: - Fetch UFC Card

    /// Represents a single fight on the card
    struct UFCFight {
        let id: String              // competition ID
        let fighter1ID: String
        let fighter1Name: String
        let fighter1Abbrev: String  // short name for display
        let fighter1Record: String  // "21-4-0"
        let fighter1Order: Int
        let fighter2ID: String
        let fighter2Name: String
        let fighter2Abbrev: String
        let fighter2Record: String
        let fighter2Order: Int
        let weightClass: String     // "Bantamweight", "Featherweight", etc.
        let startTime: Date
        let state: String           // "pre", "in", "post"
        let cardPosition: Int       // position on card (0 = main event)
        let rounds: Int             // 3 or 5
    }

    /// Fetch the next UFC card. Returns the event name and array of fights.
    private func fetchUFCCard() async throws -> (eventName: String, fights: [UFCFight]) {
        // Fetch scoreboard for today, tomorrow, and next 7 days to find the next card
        let calendar = Calendar.current
        let datesToCheck = (0...7).compactMap { calendar.date(byAdding: .day, value: $0, to: Date()) }
        let dateStrings = datesToCheck.map { dateKey(for: $0) }

        // Also check recent past days for live/post events
        let pastDates = (-2...(-1)).compactMap { calendar.date(byAdding: .day, value: $0, to: Date()) }
        let pastDateStrings = pastDates.map { dateKey(for: $0) }
        let allDateStrings = DFSSlateDateScope.isExplicit ? DFSSlateDateScope.scoreboardKeys : pastDateStrings + dateStrings

        // Fetch all scoreboards in parallel
        let scoreboards: [UFCScoreboardResponse] = await withTaskGroup(of: UFCScoreboardResponse?.self) { group in
            for dk in allDateStrings {
                group.addTask {
                    guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/mma/ufc/scoreboard?dates=\(dk)") else { return nil }
                    guard let (data, response) = try? await self.session.data(from: url),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
                    return try? Self.ufcDecoder.decode(UFCScoreboardResponse.self, from: data)
                }
            }
            var results: [UFCScoreboardResponse] = []
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }

        // Find the best event: prefer live, then upcoming, then most recent completed
        var allEvents: [UFCScoreboardEvent] = []
        for sb in scoreboards {
            allEvents.append(contentsOf: sb.events)
        }

        // Deduplicate events by ID
        var seenIDs = Set<String>()
        allEvents = allEvents.filter { seenIDs.insert($0.id).inserted && DFSSlateDateScope.contains($0.date) }

        // Categorize events
        var liveEvents: [UFCScoreboardEvent] = []
        var preEvents: [UFCScoreboardEvent] = []
        var postEvents: [UFCScoreboardEvent] = []

        for event in allEvents {
            // Check if any competition is live
            let hasLive = event.competitions.contains { $0.status.type.state == "in" }
            let hasPre = event.competitions.contains { $0.status.type.state == "pre" }
            let allPost = event.competitions.allSatisfy { $0.status.type.state == "post" }

            if hasLive {
                liveEvents.append(event)
            } else if hasPre {
                preEvents.append(event)
            } else if allPost {
                postEvents.append(event)
            }
        }

        // Pick the best event
        let selectedEvent: UFCScoreboardEvent
        if let live = liveEvents.first {
            selectedEvent = live
        } else if let pre = preEvents.sorted(by: { $0.date < $1.date }).first {
            selectedEvent = pre
        } else if let post = postEvents.sorted(by: { $0.date > $1.date }).first {
            // Most recent completed event
            selectedEvent = post
        } else {
            throw NSError(domain: "UFCDFS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No UFC events found"])
        }

        let eventName = selectedEvent.name ?? "UFC"

        // Parse competitions (fights) — reverse so main event is last (highest card position)
        let sortedComps = selectedEvent.competitions.sorted { comp1, comp2 in
            comp1.date > comp2.date  // later fights = higher on card
        }

        var fights: [UFCFight] = []
        for (index, comp) in sortedComps.enumerated() {
            guard comp.competitors.count == 2 else { continue }
            let c1 = comp.competitors[0]
            let c2 = comp.competitors[1]

            let weightClass = comp.type?.abbreviation ?? "Unknown"
            let compDate = comp.date
            let state = comp.status.type.state
            let rounds = comp.format?.regulation?.periods ?? 3

            fights.append(UFCFight(
                id: comp.id,
                fighter1ID: c1.id,
                fighter1Name: c1.athlete.displayName ?? c1.athlete.fullName ?? "Fighter 1",
                fighter1Abbrev: c1.athlete.shortName ?? String((c1.athlete.displayName ?? "F1").prefix(12)),
                fighter1Record: c1.records?.first?.summary ?? "0-0-0",
                fighter1Order: c1.order ?? 1,
                fighter2ID: c2.id,
                fighter2Name: c2.athlete.displayName ?? c2.athlete.fullName ?? "Fighter 2",
                fighter2Abbrev: c2.athlete.shortName ?? String((c2.athlete.displayName ?? "F2").prefix(12)),
                fighter2Record: c2.records?.first?.summary ?? "0-0-0",
                fighter2Order: c2.order ?? 2,
                weightClass: weightClass,
                startTime: compDate,
                state: state,
                cardPosition: index,
                rounds: rounds
            ))
        }

        print("[UFC-DFS] Found \(fights.count) fights on card: \(eventName)")
        return (eventName: eventName, fights: fights)
    }

    // MARK: - Salary Estimation

    /// Estimate UFC DFS salary based on record, card position, and fight favoritism.
    /// Main event fighters get the highest salaries, prelim fighters get lower.
    /// Better records (more wins) push salary up.
    private func estimateUFCSalary(record: String, isFavorite: Bool, fightIndex: Int, totalFights: Int, athleteID: String) -> Int {
        // Parse record "W-L-D"
        let parts = record.split(separator: "-").compactMap { Int($0) }
        let wins = parts.count > 0 ? parts[0] : 0
        let losses = parts.count > 1 ? parts[1] : 0
        let totalFightsRecord = wins + losses

        // Win percentage (0.0 - 1.0)
        let winPct = totalFightsRecord > 0 ? Double(wins) / Double(totalFightsRecord) : 0.5

        // Card position factor, RELATIVE to card size: main event 1.25 down
        // to 0.75 for the last prelim. The old absolute index ladder (0-1 →
        // 1.3, 2-4 → 1.1, …) assumed a 12-fight card — on a 5-fight card
        // every fighter landed in the 1.1-1.3 premium tiers and six of them
        // couldn't fit under the $50K cap.
        let posFraction = totalFights > 1
            ? Double(fightIndex) / Double(totalFights - 1)   // 0 = main event, 1 = last fight
            : 0.5
        let positionFactor = 1.25 - posFraction * 0.5

        // Experience factor: more experienced fighters get slight premium
        let expFactor = min(1.2, 0.7 + Double(min(totalFightsRecord, 30)) * 0.017)

        // Base salary: $7000-$10000 for average, adjusted by factors
        let baseSalary = 8000.0
        let rawSalary = baseSalary * positionFactor * expFactor * (0.7 + winPct * 0.6)

        // Favorite gets a slight bump
        let favoriteBump = isFavorite ? 1.08 : 0.92

        // Add deterministic per-player variance so fighters in the same fight
        // don't end up at identical salaries
        let stableHash = athleteID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let hashVariance = Double(abs(stableHash % 500)) - 250.0  // -250 to +250

        let finalSalary = Int(rawSalary * favoriteBump) + Int(hashVariance)
        let rounded = (finalSalary / 100) * 100
        // Floor $4,000 (not $5,000): the per-slot budget is $8,333, so a
        // floor at 60% of budget left no room for the pool to admit a
        // legal 6-man roster on winning-record-heavy cards.
        return max(4000, min(12000, rounded))
    }

    /// Overlay real DK prices onto the ESPN-built pool: matched fighters
    /// get their exact price (and count as confirmed on the slate);
    /// unmatched ones are calibrated into the real slate's price range by
    /// projection percentile.
    private func applyRealSalaries(_ realSalaries: [String: Int], to players: [DFSPlayer], label: String) -> [DFSPlayer] {
        let rgMin = realSalaries.values.min() ?? 5000
        let rgMax = realSalaries.values.max() ?? 12000
        let allProjs = players.map { $0.projectedPoints }
        let projMin = allProjs.min() ?? 0
        let projMax = max(projMin + 1, allProjs.max() ?? 50)

        var applied = 0
        var calibrated = 0
        let result = players.map { player -> DFSPlayer in
            if let realSalary = RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: realSalaries) {
                applied += 1
                var matched = DFSPlayer(
                    id: player.id, name: player.name, team: player.team,
                    position: player.position, salary: realSalary,
                    projectedPoints: player.projectedPoints,
                    gameID: player.gameID, injuryStatus: player.injuryStatus
                )
                matched.isConfirmedActive = true
                return matched
            }
            // Unmatched fighter — calibrate salary to the real range using projection
            calibrated += 1
            let projFraction = min(1.0, max(0, (player.projectedPoints - projMin) / (projMax - projMin)))
            let curved = pow(projFraction, 0.85)
            let salary = rgMin + Int(curved * Double(rgMax - rgMin))
            let roundedSalary = (salary / 100) * 100
            var unmatched = DFSPlayer(
                id: player.id, name: player.name, team: player.team,
                position: player.position, salary: max(rgMin, roundedSalary),
                projectedPoints: player.projectedPoints,
                gameID: player.gameID, injuryStatus: player.injuryStatus
            )
            unmatched.isConfirmedActive = false
            return unmatched
        }
        print("[UFC-DFS] Applied DK salaries (\(label)): matched=\(applied), calibrated=\(calibrated), range=$\(rgMin)-$\(rgMax)")
        return result
    }

    // MARK: - Projection

    /// Project fantasy points based on salary tier.
    /// UFC DK scoring: sig strikes landed (0.6), takedowns (5), knockdowns (10),
    /// submission attempts (3), win bonus (varies by method).
    private func projectUFCPoints(salary: Int, athleteID: String) -> Double {
        let salaryK = Double(salary) / 1000.0

        // Base projection scales with salary
        // $12K fighter: ~55-65 pts, $8K: ~35-45 pts, $5K: ~20-30 pts
        let baseProj: Double
        if salaryK >= 11.0 {
            baseProj = 58.0 + (salaryK - 11.0) * 5.0
        } else if salaryK >= 9.0 {
            baseProj = 42.0 + (salaryK - 9.0) * 8.0
        } else if salaryK >= 7.0 {
            baseProj = 30.0 + (salaryK - 7.0) * 6.0
        } else {
            baseProj = 18.0 + (salaryK - 5.0) * 6.0
        }

        // Deterministic per-fighter variance
        let stableHash = athleteID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let hashFraction = Double(abs(stableHash % 1000)) / 1000.0
        let variance = (hashFraction - 0.5) * baseProj * 0.15  // +/- 7.5%

        return max(8.0, (baseProj + variance * 10).rounded() / 10)
    }

    // MARK: - Helpers

    private func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

// MARK: - UFC Live Scoring Provider

nonisolated struct ESPNUFCDFSLiveScoringProvider: DFSLiveScoringProvider, Sendable {
    private let session: URLSession

    private static let ufcDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let value = try container.singleValueContainer().decode(String.self)
            let formatters: [DateFormatter] = [
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"; return f }(),
            ]
            for formatter in formatters {
                if let date = formatter.date(from: value) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported UFC date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// DraftKings MMA scoring — see `DKMMAScoring`.
    @concurrent func fetchScoreSnapshot(for games: [DFSSlateGame]) async throws -> DFSScoreSnapshot {
        var pointsByPlayerID: [String: Double] = [:]
        var statsByPlayerID: [String: DFSPlayerLiveStats] = [:]
        var gameLiveInfo: [String: DFSGameLiveInfo] = [:]
        var allGamesFinal = true

        // Fetch the UFC event scoreboard to get current state and results
        // We need the event ID — extract from the first game
        guard !games.isEmpty else {
            return DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: true)
        }

        // Fetch the current scoreboard to get competition statuses
        let today = Self.dateKey(for: Date())
        let yesterday = Self.dateKey(for: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
        let tomorrow = Self.dateKey(for: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())

        var allComps: [String: UFCScoreboardCompetition] = [:]  // compID → competition
        var eventIDForComp: [String: String] = [:]  // compID → eventID

        // CRITICAL: always include the DATES of the games we were asked to score.
        // The fixed yesterday/today/tomorrow window can't reach a PAST card (e.g.
        // settling a UFC event from 2+ days ago), so its competitions are never
        // found and every fighter scores 0 — which silently aborted settlement
        // and stranded those contests in "Upcoming" forever.
        var queryDates = Set([yesterday, today, tomorrow])
        for g in games { queryDates.insert(Self.dateKey(for: g.startTime)) }

        for dk in queryDates {
            guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/mma/ufc/scoreboard?dates=\(dk)") else { continue }
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let sb = try? Self.ufcDecoder.decode(UFCScoreboardResponse.self, from: data) else { continue }
            for event in sb.events {
                for comp in event.competitions {
                    allComps[comp.id] = comp
                    eventIDForComp[comp.id] = event.id
                }
            }
        }

        // Process each fight (game)
        for game in games {
            guard let comp = allComps[game.id] else {
                // Fight not found on scoreboard — assume still scheduled
                gameLiveInfo[game.id] = DFSGameLiveInfo(
                    id: game.id, awayTeam: game.awayTeam, homeTeam: game.homeTeam,
                    awayScore: 0, homeScore: 0, clock: "",
                    period: 0, state: "pre", sportType: "ufc"
                )
                allGamesFinal = false
                continue
            }

            let state = comp.status.type.state
            let period = comp.status.period ?? 0
            let clock = comp.status.displayClock ?? ""

            if state != "post" {
                allGamesFinal = false
            }

            // Build display string. For finished fights we want the method
            // (e.g. "U Dec", "TKO R1 4:30", "Sub R3 2:32") instead of just
            // "Final" — the scoreboard endpoint's result field is empty for
            // UFC, so fetch the dedicated status endpoint from the core API.
            // The same core-API status drives DK's win bonus (finish round,
            // decision, quick win) — the scoreboard's `result` is always
            // empty for UFC, so live scoring never saw a KO or submission.
            let finish: UFCFightFinish? = await {
                guard state == "post", let eventID = eventIDForComp[game.id] else { return nil }
                return await UFCFightFinish.fetch(eventID: eventID, competitionID: game.id, session: session)
            }()
            let finishLabel = Self.finishLabel(finish, period: period, clock: clock)

            // Encode the winner via awayScore/homeScore. UFC has no team
            // score, so we repurpose these unused ints as "1 = this side
            // won". The live view reads them to draw a checkmark next to
            // the winning fighter — avoids widening DFSGameLiveInfo just
            // for one sport.
            var awayWon = 0
            var homeWon = 0
            if state == "post" {
                for c in comp.competitors {
                    let isWin = c.winner ?? false
                    guard isWin else { continue }
                    let short = c.athlete.shortName ?? c.athlete.displayName ?? ""
                    if short == game.awayTeam { awayWon = 1 }
                    else if short == game.homeTeam { homeWon = 1 }
                }
            }

            // Build game info
            gameLiveInfo[game.id] = DFSGameLiveInfo(
                id: game.id, awayTeam: game.awayTeam, homeTeam: game.homeTeam,
                awayScore: awayWon, homeScore: homeWon,
                clock: finishLabel,
                period: period, state: state, sportType: "ufc"
            )

            // For completed or in-progress fights, fetch detailed stats
            if state == "post" || state == "in" {
                guard let eventID = eventIDForComp[game.id] else { continue }

                for competitor in comp.competitors {
                    let playerID = "ufc-\(competitor.id)"
                    let isWinner = competitor.winner ?? false
                    let fighterName = competitor.athlete.shortName ?? competitor.athlete.displayName ?? "Fighter"

                    // Fetch detailed statistics from the core API
                    let stats = await fetchFighterStats(eventID: eventID, competitionID: game.id, athleteID: competitor.id)

                    var statLine = ""
                    let sigStrikes = stats["sigStrikesLanded"] ?? 0
                    let takedowns = stats["takedownsLanded"] ?? 0
                    let knockdowns = stats["knockDowns"] ?? 0
                    // Submission attempts / advances aren't DK categories any
                    // more; still shown in the live stats panel.
                    let subAttempts = stats["submissions"] ?? 0
                    let reversals = stats["reversals"] ?? 0
                    let advMount = stats["advanceToMount"] ?? 0
                    let advBack = stats["advanceToBack"] ?? 0
                    let controlTimeSec = stats["timeInControl"] ?? 0
                    let pts = DKMMAScoring.points(
                        totalStrikes: stats["totalStrikesLanded"] ?? sigStrikes, sigStrikes: sigStrikes,
                        takedowns: takedowns, reversals: reversals, knockdowns: knockdowns,
                        controlSeconds: controlTimeSec,
                        won: state == "post" && isWinner, finish: finish
                    )

                    if state == "post" && isWinner {
                        let method = finish?.method ?? ""
                        if method.contains("kotko") {
                            statLine = "W (KO/TKO)"
                        } else if method.contains("submission") {
                            statLine = "W (Sub)"
                        } else {
                            statLine = "W (Dec)"
                        }
                    } else if state == "post" && !isWinner {
                        statLine = "L"
                    } else {
                        statLine = "R\(period)"
                    }

                    // Build detailed stat line
                    let detailStats = "\(Int(sigStrikes))SS \(Int(takedowns))TD \(Int(knockdowns))KD"
                    if !statLine.isEmpty {
                        statLine = "\(statLine) | \(detailStats)"
                    } else {
                        statLine = detailStats
                    }

                    let roundedPts = (pts * 10).rounded() / 10
                    pointsByPlayerID[playerID] = roundedPts
                    statsByPlayerID[playerID] = DFSPlayerLiveStats(
                        name: fighterName,
                        points: Int(sigStrikes),
                        rebounds: Int(takedowns),
                        assists: Int(knockdowns),
                        steals: Int(subAttempts),
                        // Live view's CTRL column reads `blocks` and converts
                        // it as seconds — store control time here.
                        blocks: Int(controlTimeSec),
                        turnovers: Int(advMount + advBack),
                        minutes: statLine,
                        fgm: 0, fga: 0,
                        threePM: 0, threePA: 0,
                        ftm: 0, fta: 0,
                        fantasyPoints: roundedPts,
                        gameStatus: state == "post" ? "Final" : "R\(period)",
                        gameFinal: state == "post"
                    )
                }
            }
        }

        return DFSScoreSnapshot(
            playerFantasyPoints: pointsByPlayerID,
            playerLiveStats: statsByPlayerID,
            gameLiveInfo: gameLiveInfo,
            allGamesFinal: allGamesFinal
        )
    }

    /// "U Dec" for decisions, "KO/TKO R1 4:30" / "Sub R3 2:32" for
    /// stoppages, the live round/clock otherwise.
    private static func finishLabel(_ finish: UFCFightFinish?, period: Int, clock: String) -> String {
        guard let finish, !finish.shortName.isEmpty else {
            return clock.isEmpty ? "" : "R\(period) \(clock)"
        }
        if finish.isDecision { return finish.shortName }
        if period > 0, !clock.isEmpty {
            return "\(finish.shortName) R\(period) \(clock)"
        }
        return finish.shortName
    }

    /// Fetch detailed fight statistics for a specific fighter from the ESPN core API
    private func fetchFighterStats(eventID: String, competitionID: String, athleteID: String) async -> [String: Double] {
        let urlString = "https://sports.core.api.espn.com/v2/sports/mma/leagues/ufc/events/\(eventID)/competitions/\(competitionID)/competitors/\(athleteID)/statistics"
        guard let url = URL(string: urlString) else { return [:] }

        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let splits = json["splits"] as? [String: Any],
              let categories = splits["categories"] as? [[String: Any]] else {
            return [:]
        }

        var stats: [String: Double] = [:]
        for category in categories {
            guard let statArr = category["stats"] as? [[String: Any]] else { continue }
            for stat in statArr {
                if let name = stat["name"] as? String,
                   let value = stat["value"] as? Double {
                    stats[name] = value
                }
            }
        }
        return stats
    }

    private static func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

// MARK: - UFC ESPN Codable Models

struct UFCScoreboardResponse: Codable, Sendable {
    let events: [UFCScoreboardEvent]
}

struct UFCScoreboardEvent: Codable, Sendable {
    let id: String
    let name: String?
    let date: Date
    let competitions: [UFCScoreboardCompetition]
}

struct UFCScoreboardCompetition: Codable, Sendable {
    let id: String
    let date: Date
    let competitors: [UFCScoreboardCompetitor]
    let status: UFCCompetitionStatus
    let type: UFCCompetitionType?
    let format: UFCCompetitionFormat?
}

struct UFCScoreboardCompetitor: Codable, Sendable {
    let id: String
    let order: Int?
    let winner: Bool?
    let athlete: UFCAthleteInfo
    let records: [UFCRecord]?
}

struct UFCAthleteInfo: Codable, Sendable {
    let fullName: String?
    let displayName: String?
    let shortName: String?
}

struct UFCRecord: Codable, Sendable {
    let summary: String?
    let type: String?
}

/// How a finished fight ended, from ESPN's core-API status endpoint (the
/// site scoreboard's `result` is always empty for UFC).
nonisolated struct UFCFightFinish: Sendable {
    /// Lowercased result name: "kotko", "submission", "decision---unanimous"…
    let method: String
    let shortName: String
    let round: Int
    /// Elapsed seconds in the final round (DK's quick-win bonus).
    let seconds: Int?
    var isDecision: Bool { method.contains("decision") }

    static func fetch(eventID: String, competitionID: String, session: URLSession) async -> UFCFightFinish? {
        guard let url = URL(string: "https://sports.core.api.espn.com/v2/sports/mma/leagues/ufc/events/\(eventID)/competitions/\(competitionID)/status"),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let result = json["result"] as? [String: Any]
        return UFCFightFinish(
            method: (result?["name"] as? String)?.lowercased() ?? "",
            shortName: (result?["shortDisplayName"] as? String) ?? "",
            round: json["period"] as? Int ?? 0,
            seconds: (json["clock"] as? Double).map { Int($0) }
        )
    }
}

/// DraftKings MMA classic scoring (current rules): every strike landed
/// +0.2 and significant strikes another +0.2, control time +0.03/sec,
/// takedown +5, reversal/sweep +5, knockdown +10. Win bonus by finish:
/// R1 +90, R2 +70, R3 +45, R4/R5 +40, decision +30; quick win (R1 in
/// 60s or less) +25 more. Replaced the old table (sig strike 0.6, sub
/// attempt 3, KO +60 / sub +50 / decision +30) in Oct 2026.
nonisolated enum DKMMAScoring {
    static func points(
        totalStrikes: Double, sigStrikes: Double, takedowns: Double, reversals: Double,
        knockdowns: Double, controlSeconds: Double, won: Bool, finish: UFCFightFinish?
    ) -> Double {
        var pts = totalStrikes * 0.2 + sigStrikes * 0.2 + controlSeconds * 0.03
            + takedowns * 5 + reversals * 5 + knockdowns * 10
        guard won else { return pts }
        // No finish data yet (status fetch failed): the decision floor until
        // the next refresh fills it in.
        guard let finish, !finish.isDecision, finish.round > 0 else { return pts + 30 }
        switch finish.round {
        case 1: pts += 90
        case 2: pts += 70
        case 3: pts += 45
        default: pts += 40
        }
        if finish.round == 1, let s = finish.seconds, s <= 60 { pts += 25 }
        return pts
    }
}

struct UFCCompetitionStatus: Codable, Sendable {
    let clock: Double?
    let displayClock: String?
    let period: Int?
    let type: UFCStatusType
    let result: UFCStatusResult?
}

struct UFCStatusType: Codable, Sendable {
    let id: String?
    let name: String?
    let state: String        // "pre", "in", "post"
    let completed: Bool?
}

struct UFCStatusResult: Codable, Sendable {
    let id: Int?
    let name: String?        // "decision---unanimous", "kotko", "submission"
    let displayName: String?
    let shortDisplayName: String?
    let description: String?
}

struct UFCCompetitionType: Codable, Sendable {
    let id: String?
    let abbreviation: String?  // "Bantamweight", "Featherweight", etc.
}

struct UFCCompetitionFormat: Codable, Sendable {
    let regulation: UFCFormatRegulation?
}

struct UFCFormatRegulation: Codable, Sendable {
    let periods: Int?  // 3 or 5 rounds
}
