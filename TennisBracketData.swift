import Foundation

// MARK: - Enums

enum GrandSlam: String, Codable, CaseIterable, Identifiable {
    case australianOpen = "australian_open"
    case frenchOpen = "french_open"
    case wimbledon = "wimbledon"
    case usOpen = "us_open"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .australianOpen: return "Australian Open"
        case .frenchOpen: return "French Open"
        case .wimbledon: return "Wimbledon"
        case .usOpen: return "US Open"
        }
    }

    var shortName: String {
        switch self {
        case .australianOpen: return "AO"
        case .frenchOpen: return "RG"
        case .wimbledon: return "WIM"
        case .usOpen: return "USO"
        }
    }

    var hostCountry: String {
        switch self {
        case .australianOpen: return "AUS"
        case .frenchOpen: return "FRA"
        case .wimbledon: return "GBR"
        case .usOpen: return "USA"
        }
    }

    var surface: String {
        switch self {
        case .australianOpen: return "Hard"
        case .frenchOpen: return "Clay"
        case .wimbledon: return "Grass"
        case .usOpen: return "Hard"
        }
    }

    /// Approximate start month/day for the Grand Slam (used for display purposes).
    var approximateDateRange: String {
        switch self {
        case .australianOpen: return "January"
        case .frenchOpen: return "Late May – Early June"
        case .wimbledon: return "Late June – Early July"
        case .usOpen: return "Late August – Early September"
        }
    }

    /// Approximate end date (month, day) for finals weekend — used to
    /// pick the "next" slam after the current one wraps.
    private var approxEndMonthDay: (month: Int, day: Int) {
        switch self {
        case .australianOpen: return (1, 31)
        case .frenchOpen:     return (6, 7)
        case .wimbledon:      return (7, 14)
        case .usOpen:         return (9, 8)
        }
    }

    /// Returns the slam the user is most likely interested in right now:
    /// the in-progress slam if one is active, otherwise the next upcoming
    /// one in the calendar. Wraps around year-end so December lands on
    /// the Australian Open.
    /// The season year this slam belongs to as of `date`: once a slam's
    /// final has passed for the calendar year, the next edition is next
    /// year's (after the US Open the app was reloading the January
    /// Australian Open as "current" — a locked, months-old draw).
    func seasonYear(_ date: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let mmdd = (comps.month ?? 1) * 100 + (comps.day ?? 1)
        let end = approxEndMonthDay.month * 100 + approxEndMonthDay.day
        return mmdd > end + 7 ? (comps.year ?? 2026) + 1 : (comps.year ?? 2026)
    }

    static func currentOrUpcoming(_ date: Date = Date()) -> GrandSlam {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let comps = cal.dateComponents([.month, .day], from: date)
        let mmdd = (comps.month ?? 1) * 100 + (comps.day ?? 1)
        // Order by approximate end-of-tournament so a date past one
        // slam's final rolls forward to the next.
        let ordered: [(slam: GrandSlam, endMmdd: Int)] = [
            (.australianOpen, 131),
            (.frenchOpen, 607),
            (.wimbledon, 714),
            (.usOpen, 908)
        ]
        for entry in ordered where mmdd <= entry.endMmdd {
            return entry.slam
        }
        // Past US Open → next is Australian Open (early next year).
        return .australianOpen
    }
}

enum DrawType: String, Codable, CaseIterable, Identifiable {
    case atp, wta

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .atp: return "ATP (Men's)"
        case .wta: return "WTA (Women's)"
        }
    }

    var shortName: String {
        switch self {
        case .atp: return "ATP"
        case .wta: return "WTA"
        }
    }

    var espnLeague: String {
        switch self {
        case .atp: return "atp"
        case .wta: return "wta"
        }
    }
}

// MARK: - Core Models

struct TennisBracketTournament: Equatable {
    let id: String                          // "french_open-atp-2026"
    let title: String
    let grandSlam: GrandSlam
    let drawType: DrawType
    let season: String
    let status: String                      // open, locked, live, settled
    let lockTime: Date?
    let entryCount: Int
    let isSettled: Bool
    let createdAt: Date
}

struct TennisBracketPlayer: Identifiable, Hashable, Codable {
    let seed: Int?                          // 1-32 for seeded, nil for unseeded
    let drawPosition: Int                   // 1-128 position in draw
    let name: String
    let country: String
    let rank: Int                           // ATP/WTA ranking

    var id: String { "\(drawPosition)" }

    func hash(into hasher: inout Hasher) { hasher.combine(drawPosition) }
    static func == (lhs: TennisBracketPlayer, rhs: TennisBracketPlayer) -> Bool {
        lhs.drawPosition == rhs.drawPosition
    }

    enum CodingKeys: String, CodingKey {
        case seed, drawPosition = "draw_position", name, country, rank
    }
}

struct TennisBracketEntry: Identifiable, Equatable {
    let id: UUID
    let tournamentID: String
    let userID: String?
    let entryName: String
    let picks: [String: String]             // "R1-1" → "Sinner", 127 total
    var totalPoints: Double
    var rank: Int
    let isBot: Bool
    let isCurrentUser: Bool

    static func == (lhs: TennisBracketEntry, rhs: TennisBracketEntry) -> Bool {
        lhs.id == rhs.id && lhs.totalPoints == rhs.totalPoints && lhs.rank == rhs.rank
    }
}

struct TennisBracketLeaderboardEntry: Identifiable {
    let id: UUID
    let entryName: String
    let picks: [String: String]
    let totalPoints: Double
    let rank: Int
    let isCurrentUser: Bool
    let roundBreakdown: [String: Int]       // "R1" → points from R1
    /// Theoretical ceiling: current points + every still-possible point.
    /// A pick can still score if it hasn't been eliminated by a played match.
    let maxPossiblePoints: Double
}

// MARK: - Private Groups

struct TennisBracketGroup: Identifiable, Equatable {
    let id: UUID
    let tournamentID: String
    let name: String
    let createdBy: String
    let inviteCode: String
    let maxMembers: Int
    let createdAt: Date
}

struct TennisBracketGroupMember: Identifiable, Equatable {
    let id: UUID
    let groupID: UUID
    let userID: String
    let displayName: String
    let joinedAt: Date
}

// MARK: - Bracket Engine

nonisolated struct TennisBracketEngine {

    static let rounds = ["R1", "R2", "R3", "R4", "QF", "SF", "F"]
    static let matchesPerRound = [64, 32, 16, 8, 4, 2, 1]
    static let pointsPerRound = [1, 2, 4, 8, 16, 32, 64]
    static let totalPicks = 127

    /// Generate Round 1 matchups from the 128-player draw.
    /// Positions are paired sequentially: 1v2, 3v4, 5v6, ... 127v128.
    static func generateR1Matchups(from draw: [TennisBracketPlayer]) -> [(TennisBracketPlayer, TennisBracketPlayer)] {
        guard draw.count == 128 else { return [] }
        let sorted = draw.sorted { $0.drawPosition < $1.drawPosition }
        var matchups: [(TennisBracketPlayer, TennisBracketPlayer)] = []
        for i in stride(from: 0, to: 128, by: 2) {
            matchups.append((sorted[i], sorted[i + 1]))
        }
        return matchups
    }

    /// Build the match slot key for a given round and 1-based match number.
    static func matchSlot(round: String, matchNumber: Int) -> String {
        "\(round)-\(matchNumber)"
    }

    /// Drop structurally impossible results: a round-N winner is only real if
    /// BOTH round-(N-1) feeder slots are decided and the winner actually won
    /// one of them. Phantom gradings (qualifying matches mis-slotted into deep
    /// rounds via draw-position meeting-point inference, or stale pre-reset
    /// data re-merged by a device's in-memory "never shrink" results) showed
    /// QF/SF/F winners on DAY 1 — no legitimate feed can produce a deep-round
    /// result before its feeders, so this prunes them wherever results enter
    /// the pipeline (server restore + ESPN merge). R1 entries always pass.
    static func structurallyValidResults(_ results: [String: String]) -> [String: String] {
        var valid: [String: String] = [:]
        // R1 is axiomatically valid.
        for (slot, winner) in results where slot.hasPrefix("R1-") {
            valid[slot] = winner
        }
        // Walk deeper rounds in order so each round validates against the
        // already-pruned previous one.
        for r in 1..<rounds.count {
            let round = rounds[r]
            let prev = rounds[r - 1]
            for m in 1...matchesPerRound[r] {
                let slot = matchSlot(round: round, matchNumber: m)
                guard let winner = results[slot] else { continue }
                let feeder1 = valid[matchSlot(round: prev, matchNumber: 2 * m - 1)]
                let feeder2 = valid[matchSlot(round: prev, matchNumber: 2 * m)]
                guard let f1 = feeder1, let f2 = feeder2 else { continue }
                let w = normalizedName(winner)
                guard w == normalizedName(f1) || w == normalizedName(f2) else { continue }
                valid[slot] = winner
            }
        }
        return valid
    }

    /// Which slot does the winner of `slot` advance to?
    /// R1-1 → R2-1, R1-2 → R2-1, R1-3 → R2-2, R1-4 → R2-2, ...
    static func advancementSlot(from slot: String) -> String? {
        let parts = slot.split(separator: "-")
        guard parts.count == 2,
              let roundStr = parts.first,
              let matchNum = Int(parts.last ?? "") else { return nil }

        guard let roundIndex = rounds.firstIndex(of: String(roundStr)),
              roundIndex + 1 < rounds.count else { return nil }

        let nextRound = rounds[roundIndex + 1]
        let nextMatch = (matchNum + 1) / 2
        return matchSlot(round: nextRound, matchNumber: nextMatch)
    }

    /// The two source slots that feed into a given slot.
    /// R2-1 is fed by R1-1 and R1-2.
    static func sourceSlots(for slot: String) -> (String, String)? {
        let parts = slot.split(separator: "-")
        guard parts.count == 2,
              let roundStr = parts.first,
              let matchNum = Int(parts.last ?? "") else { return nil }

        guard let roundIndex = rounds.firstIndex(of: String(roundStr)),
              roundIndex > 0 else { return nil }

        let prevRound = rounds[roundIndex - 1]
        let firstSource = matchSlot(round: prevRound, matchNumber: matchNum * 2 - 1)
        let secondSource = matchSlot(round: prevRound, matchNumber: matchNum * 2)
        return (firstSource, secondSource)
    }

    /// Score a bracket by comparing picks to results.
    static func scoreBracket(picks: [String: String], results: [String: String]) -> (total: Double, breakdown: [String: Int]) {
        var total = 0.0
        var breakdown: [String: Int] = [:]

        for (roundIndex, round) in rounds.enumerated() {
            let matchCount = matchesPerRound[roundIndex]
            let ptsPerCorrect = pointsPerRound[roundIndex]
            var roundPoints = 0

            for matchNum in 1...matchCount {
                let slot = matchSlot(round: round, matchNumber: matchNum)
                if let picked = picks[slot],
                   let actual = results[slot],
                   normalizedName(picked) == normalizedName(actual) {
                    roundPoints += ptsPerCorrect
                }
            }

            total += Double(roundPoints)
            breakdown[round] = roundPoints
        }

        return (total, breakdown)
    }

    /// Maximum points a bracket can still finish with — current points plus
    /// every pick that hasn't been eliminated yet. A pick is eliminated if
    /// any played match on their path to a slot was won by someone else.
    /// Pass a precomputed `eliminated` set when scoring many brackets at
    /// once to avoid re-scanning results per pick (cuts leaderboard build
    /// time from seconds to milliseconds on a 999-bot field).
    static func maxPossibleScore(
        picks: [String: String],
        results: [String: String],
        eliminated: Set<String>? = nil
    ) -> Double {
        var eliminatedSet = eliminated ?? eliminatedPlayerNames(results: results)
        // The results map only names winners. A user's resolved wrong pick
        // supplies the missing R1 loser, including withdrawn draw players.
        for (slot, picked) in picks {
            if let actual = results[slot], normalizedName(actual) != normalizedName(picked) {
                eliminatedSet.insert(normalizedName(picked))
            }
        }
        var total = 0.0
        for (roundIndex, round) in rounds.enumerated() {
            let matchCount = matchesPerRound[roundIndex]
            let ptsPerCorrect = pointsPerRound[roundIndex]
            for matchNum in 1...matchCount {
                let slot = matchSlot(round: round, matchNumber: matchNum)
                guard let picked = picks[slot] else { continue }
                if let actual = results[slot] {
                    if normalizedName(picked) == normalizedName(actual) {
                        total += Double(ptsPerCorrect)
                    }
                    continue
                }
                // Match not yet played — count if the pick is still alive.
                // O(1) set lookup instead of an O(results) scan per pick.
                if !eliminatedSet.contains(normalizedName(picked)) {
                    total += Double(ptsPerCorrect)
                }
            }
        }
        return total
    }

    /// A pick is eliminated iff there exists a played match where the pick
    /// was a participant (won one of the source matches) but isn't the
    /// winner of this match. Scanning forward over all results catches the
    /// case where a player lost two or more rounds before the current
    /// (unplayed) slot — the previous backward walk only looked at the
    /// immediate source matches and missed deeper-in-the-bracket exits.
    static func isPickAlive(pick: String, results: [String: String]) -> Bool {
        let normalizedPick = normalizedName(pick)
        for (playedSlot, winner) in results {
            if normalizedName(winner) == normalizedPick { continue }
            guard let (src1, src2) = sourceSlots(for: playedSlot) else { continue }
            let s1 = results[src1].map(normalizedName)
            let s2 = results[src2].map(normalizedName)
            if s1 == normalizedPick || s2 == normalizedPick {
                return false   // pick was in this match and lost
            }
        }
        return true
    }

    /// Pre-compute the set of eliminated player names for a results map.
    /// Cheaper than calling `isPickAlive` per pick when rendering a 127-row
    /// bracket detail sheet — the previous per-pick scan was O(picks ×
    /// results) which visibly froze the UI.
    static func eliminatedPlayerNames(results: [String: String], picks: [String: String] = [:]) -> Set<String> {
        var eliminated = Set<String>()
        for (slot, winner) in results {
            guard let (src1, src2) = sourceSlots(for: slot) else { continue }
            let winNorm = normalizedName(winner)
            if let s1 = results[src1] {
                let s1n = normalizedName(s1)
                if s1n != winNorm { eliminated.insert(s1n) }
            }
            if let s2 = results[src2] {
                let s2n = normalizedName(s2)
                if s2n != winNorm { eliminated.insert(s2n) }
            }
        }
        for (slot, picked) in picks {
            if let actual = results[slot], normalizedName(actual) != normalizedName(picked) {
                eliminated.insert(normalizedName(picked))
            }
        }
        return eliminated
    }

    /// Off-main-actor leaderboard grading. Scoring 1000–2000 bracket entries
    /// against a live results map takes long enough to hitch scrolling when
    /// it lands on the main actor mid-refresh — every async call site should
    /// use this instead of the synchronous version.
    @concurrent static func computeLeaderboardAsync(
        entries: [TennisBracketEntry],
        results: [String: String],
        currentUserID: String?
    ) async -> [TennisBracketLeaderboardEntry] {
        computeLeaderboard(entries: entries, results: results, currentUserID: currentUserID)
    }

    /// Compute leaderboard from entries + results.
    static func computeLeaderboard(
        entries: [TennisBracketEntry],
        results: [String: String],
        currentUserID: String?
    ) -> [TennisBracketLeaderboardEntry] {
        var scored: [(entry: TennisBracketEntry, total: Double, breakdown: [String: Int], maxPossible: Double)] = []

        // Precompute the eliminated set once across the whole field — the
        // alternative (per-entry, per-pick scan) was O(entries × picks ×
        // results) which froze the main actor for ~10s on a full 999-bot
        // field with R3+ underway.
        let eliminated = eliminatedPlayerNames(results: results)
        for entry in entries {
            let (total, breakdown) = scoreBracket(picks: entry.picks, results: results)
            let maxPossible = maxPossibleScore(picks: entry.picks, results: results, eliminated: eliminated)
            scored.append((entry, total, breakdown, maxPossible))
        }

        scored.sort { $0.total > $1.total }

        // Standard competition ranking (1, 2, 2, 2, 2, 6, ...): everyone with the same
        // score gets the same rank, and the next rank skips ahead by the size of the tie.
        var ranks: [Int] = []
        ranks.reserveCapacity(scored.count)
        for index in scored.indices {
            if index > 0, scored[index].total == scored[index - 1].total {
                ranks.append(ranks[index - 1])
            } else {
                ranks.append(index + 1)
            }
        }

        return scored.enumerated().map { index, item in
            TennisBracketLeaderboardEntry(
                id: item.entry.id,
                entryName: item.entry.entryName,
                picks: item.entry.picks,
                totalPoints: item.total,
                rank: ranks[index],
                isCurrentUser: item.entry.userID == currentUserID,
                roundBreakdown: item.breakdown,
                maxPossiblePoints: item.maxPossible
            )
        }
    }

    /// RR delta calculation (same tiers as DFS).
    /// Zero-sum across the field — see FantasyRRPayouts. The old fixed
    /// table paid ~+2,985 more than it collected on a 1,000-entry field.
    static func rrDelta(forRank rank: Int, totalEntries: Int) -> Int {
        FantasyRRPayouts.rrDelta(forRank: rank, entries: totalEntries)
    }

    /// Validate that picks cascade correctly: every later-round pick
    /// must also appear as the pick in a preceding round that feeds it.
    static func validatePickCascade(picks: [String: String]) -> Bool {
        for (roundIndex, round) in rounds.enumerated() where roundIndex > 0 {
            let matchCount = matchesPerRound[roundIndex]
            for matchNum in 1...matchCount {
                let slot = matchSlot(round: round, matchNumber: matchNum)
                guard let picked = picks[slot] else { continue }
                // This player must have been picked as the winner in one of the two source slots
                guard let (src1, src2) = sourceSlots(for: slot) else { return false }
                let srcPick1 = picks[src1]
                let srcPick2 = picks[src2]
                if normalizedName(srcPick1 ?? "") != normalizedName(picked) &&
                   normalizedName(srcPick2 ?? "") != normalizedName(picked) {
                    return false
                }
            }
        }
        return true
    }

    /// Normalize player name for comparison (lowercase, strip diacritics).
    static func normalizedName(_ name: String) -> String {
        // Replace hyphens/en-dashes with spaces so "Auger-Aliassime" and
        // "Auger Aliassime" match. ESPN's tennis feed flips between the
        // two forms across endpoints, so compound surnames stayed pending
        // for the entire tournament under the old strict-equality match.
        // Strip periods so initialized first names ("F. Auger Aliassime")
        // collapse onto the right surname tokens for last-name matching.
        // Collapse runs of whitespace produced by the substitutions.
        var s = name.lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
            .replacingOccurrences(of: "\u{2013}", with: " ")  // en-dash
            .replacingOccurrences(of: "\u{2014}", with: " ")  // em-dash
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s
    }

    /// Clear all downstream picks that depended on a specific player
    /// being picked at a given slot. Called when user changes a pick.
    static func clearDownstreamPicks(from slot: String, playerName: String, picks: inout [String: String]) {
        guard let nextSlot = advancementSlot(from: slot) else { return }
        if let current = picks[nextSlot], normalizedName(current) == normalizedName(playerName) {
            picks.removeValue(forKey: nextSlot)
            // Recurse to clear further downstream
            clearDownstreamPicks(from: nextSlot, playerName: playerName, picks: &picks)
        }
    }
}

// MARK: - ESPN Tennis Results Provider

nonisolated struct ESPNTennisResultsProvider: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    /// ESPN serves dates both with and without seconds ("…T15:05:00Z" /
    /// "…T15:05Z"). Try the strict internet-date form first, then the
    /// seconds-less variant.
    static func parseESPNCompDate(_ s: String) -> Date? {
        if let d = ISO8601DateFormatter().date(from: s) { return d }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return fmt.date(from: s)
    }

    /// Fetch completed match results from ESPN tennis scoreboard.
    /// Maps each completed match to a draw slot using player names.
    /// Fetch and parse off the main actor so refreshing a live slam does not
    /// block scrolling. Inline index results avoid per-match detail requests.
    @concurrent func fetchMatchResults(
        drawType: DrawType,
        drawPlayers: [TennisBracketPlayer],
        grandSlam: GrandSlam = .frenchOpen,
        notBefore: Date? = nil
    ) async -> [String: String] {
        await fetchMatchSnapshot(drawType: drawType, drawPlayers: drawPlayers,
                                 grandSlam: grandSlam, notBefore: notBefore).results
    }

    @concurrent func fetchMatchSnapshot(
        drawType: DrawType,
        drawPlayers: [TennisBracketPlayer],
        grandSlam: GrandSlam = .frenchOpen,
        notBefore: Date? = nil
    ) async -> TennisBracketResultsSnapshot {
        var allCompetitions: [[String: Any]] = []

        // ESPN's tennis scoreboard returns one "event" per tournament — not per match.
        // The competitions array inside a scoreboard event is the tournament-level
        // summary, so all match-level data must come from the per-event summary endpoint.
        let league = drawType.espnLeague

        // Collect tournament event IDs paired with their name so we can filter to the
        // specific Grand Slam. The ATP/WTA scoreboard returns concurrent tour events
        // (Geneva, Hamburg, etc.) alongside the slam — without this filter, results
        // from those tournaments get mapped onto the slam's draw positions.
        var eventIDToName: [String: String] = [:]
        let calendar = Calendar.current
        let today = Date()
        for dayOffset in 0..<16 {
            guard let date = calendar.date(byAdding: .day, value: -dayOffset, to: today) else { continue }
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd"
            let dateKey = fmt.string(from: date)
            guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/tennis/\(league)/scoreboard?dates=\(dateKey)") else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let events = json["events"] as? [[String: Any]] else { continue }
                for event in events {
                    let id: String?
                    if let idStr = event["id"] as? String { id = idStr }
                    else if let idNum = event["id"] as? Int { id = String(idNum) }
                    else { id = nil }
                    guard let eventID = id else { continue }
                    let name = (event["name"] as? String)
                        ?? (event["shortName"] as? String)
                        ?? ""
                    eventIDToName[eventID] = name
                }
            } catch { continue }
        }

        // Pick the slam-specific keywords to look for. Use the broadest unique tokens
        // possible to defend against ESPN naming variations.
        let slamKeywords: [String]
        switch grandSlam {
        case .australianOpen: slamKeywords = ["australian", "aus open"]
        case .frenchOpen:     slamKeywords = ["roland", "garros", "french open"]
        case .wimbledon:      slamKeywords = ["wimbledon"]
        case .usOpen:         slamKeywords = ["us open", "u.s. open", "uso"]
        }
        print("[TennisESPN] \(league) all events found: \(eventIDToName)")
        let slamEventIDs = eventIDToName.filter { (_, name) in
            let lower = name.lowercased()
            return slamKeywords.contains(where: { lower.contains($0) })
        }.map(\.key)
        // Hard requirement: if we can't identify the slam, return no results rather than
        // mixing in matches from concurrent tour events (e.g., Geneva, Hamburg) which
        // would otherwise be mapped onto Roland Garros slot positions by name collision.
        guard !slamEventIDs.isEmpty else {
            return TennisBracketResultsSnapshot(results: [:], drawPlayers: drawPlayers)
        }
        let tournamentEventIDs: [String] = slamEventIDs
        print("[TennisESPN] \(league) filtered to slam-only events: \(slamEventIDs)")

        // For each tournament event, try several known ESPN endpoint variants until one
        // returns a JSON body we can parse. Tennis tournament event IDs are non-numeric
        // (e.g. "942-2026"), which not every endpoint accepts.
        for eventID in tournamentEventIDs {
            // Strip the "-2026" suffix for endpoints that want just the event number.
            let numericID = eventID.components(separatedBy: "-").first ?? eventID
            let candidateURLs = [
                "https://sports.core.api.espn.com/v2/sports/tennis/leagues/\(league)/events/\(eventID)/competitions?limit=200",
                "https://sports.core.api.espn.com/v2/sports/tennis/leagues/\(league)/events/\(numericID)/competitions?limit=200",
                "https://sports.core.api.espn.com/v2/sports/tennis/leagues/\(league)/events/\(eventID)",
                "https://site.api.espn.com/apis/site/v2/sports/tennis/\(league)/summary?event=\(eventID)",
                "https://site.api.espn.com/apis/site/v2/sports/tennis/\(league)/summary?event=\(numericID)"
            ]

            var json: [String: Any]? = nil
            for candidateURL in candidateURLs {
                guard let url = URL(string: candidateURL) else { continue }
                do {
                    let (data, response) = try await session.data(from: url)
                    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                    if !(200..<300).contains(statusCode) {
                        print("[TennisESPN] event=\(eventID) URL=\(candidateURL) status=\(statusCode)")
                        continue
                    }
                    guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        print("[TennisESPN] event=\(eventID) URL=\(candidateURL) status=\(statusCode) not-json")
                        continue
                    }
                    print("[TennisESPN] event=\(eventID) URL=\(candidateURL) status=\(statusCode) topKeys=\(Array(parsed.keys).sorted())")
                    json = parsed
                    break
                } catch {
                    print("[TennisESPN] event=\(eventID) URL=\(candidateURL) error=\(error.localizedDescription)")
                    continue
                }
            }

            guard let json else { continue }

            // Match-level competitions live under several possible keys depending on
            // tour vs slam. Try them in order.
            var matchCompetitions: [[String: Any]] = []
            if let arr = json["competitions"] as? [[String: Any]] {
                matchCompetitions = arr
            }
            if matchCompetitions.isEmpty, let groupings = json["groupings"] as? [[String: Any]] {
                for group in groupings {
                    if let comps = group["competitions"] as? [[String: Any]] {
                        matchCompetitions.append(contentsOf: comps)
                    }
                }
            }
            if matchCompetitions.isEmpty, let drawData = json["drawData"] as? [String: Any],
               let rounds = drawData["rounds"] as? [[String: Any]] {
                for round in rounds {
                    if let comps = round["competitions"] as? [[String: Any]] {
                        matchCompetitions.append(contentsOf: comps)
                    }
                }
            }
            if matchCompetitions.isEmpty, let events = json["events"] as? [[String: Any]] {
                for evt in events {
                    if let comps = evt["competitions"] as? [[String: Any]] {
                        matchCompetitions.append(contentsOf: comps)
                    }
                }
            }
            if matchCompetitions.isEmpty, let header = json["header"] as? [String: Any],
               let comps = header["competitions"] as? [[String: Any]] {
                matchCompetitions = comps
            }

            // The core index normally embeds complete competitions in
            // items[]. Reuse them and paginate; only drill bare $refs.
            if matchCompetitions.isEmpty, let items = json["items"] as? [[String: Any]] {
                matchCompetitions = items
                if let count = json["pageCount"] as? Int, count > 1 {
                    for page in 2...min(count, 10) {
                        let address = "https://sports.core.api.espn.com/v2/sports/tennis/leagues/\(league)/events/\(eventID)/competitions?limit=200&page=\(page)"
                        guard let url = URL(string: address),
                              let (data, response) = try? await session.data(from: url),
                              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let more = parsed["items"] as? [[String: Any]] else { continue }
                        matchCompetitions.append(contentsOf: more)
                    }
                }
            }
            let hydrated = await withTaskGroup(of: [String: Any]?.self) { group in
                for item in matchCompetitions {
                    group.addTask { await self.hydrateCompetition(item) }
                }
                var matches: [[String: Any]] = []
                for await match in group { if let match { matches.append(match) } }
                return matches
            }
            allCompetitions.append(contentsOf: hydrated)
        }
        let snapshot = TennisBracketResultResolver.resolve(competitions: allCompetitions,
                                                          draw: drawPlayers, drawType: drawType,
                                                          notBefore: notBefore)
        print("[TennisESPN] \(league): \(snapshot.results.count) verified main-draw results")
        return snapshot
    }

    private func fetchReference(_ ref: String?) async -> [String: Any]? {
        guard let ref else { return nil }
        let secured = ref.hasPrefix("http://") ? "https://" + ref.dropFirst(7) : ref
        guard let url = URL(string: secured),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func hydrateCompetition(_ item: [String: Any]) async -> [String: Any]? {
        var comp = item
        if comp["competitors"] == nil {
            guard let fetched = await fetchReference(comp["$ref"] as? String) else { return nil }
            comp = fetched
        }
        guard !Self.looksLikeNonSinglesCompetition(comp),
              var sides = comp["competitors"] as? [[String: Any]], sides.count == 2,
              sides.contains(where: { $0["winner"] as? Bool == true }),
              !sides.contains(where: Self.competitorIsMultiPlayer) else { return nil }
        if let round = comp["round"] as? [String: Any], round["roundType"] == nil,
           let fetched = await fetchReference(round["$ref"] as? String) { comp["round"] = fetched }
        for i in sides.indices where sides[i]["name"] == nil {
            if let athlete = sides[i]["athlete"] as? [String: Any], athlete["displayName"] == nil,
               let fetched = await fetchReference(athlete["$ref"] as? String) {
                sides[i]["athlete"] = fetched
            }
        }
        comp["competitors"] = sides
        return comp
    }

    /// Return every plausible position; the match opponent and round can
    /// disambiguate identical abbreviated names (e.g. the two X. Wangs).
    func findDrawPositions(name: String, in draw: [TennisBracketPlayer]) -> [Int] {
        // Alternate given names, truncated names, and a frozen-draw typo.
        // Match known aliases without rewriting names already used by picks.
        let aliases = ["m barrios vera": "t barrios vera",
                       "m sherif ahmed abdelaz": "m sherif",
                       "m chalwinska": "m chwalinska"]
        func matchName(_ value: String) -> String {
            let key = TennisBracketEngine.normalizedName(value)
            return aliases[key] ?? key
        }
        let normalized = matchName(name)
        let exact = draw.filter { matchName($0.name) == normalized }
        if !exact.isEmpty { return exact.map(\.drawPosition) }
        let parts = normalized.split(separator: " ").map(String.init)
        guard !parts.isEmpty else { return [] }
        let orientations = parts.count >= 2 ? [parts, Array(parts.reversed())] : [parts]
        for tokens in orientations {
            let matches = draw.filter { player in
                let candidate = matchName(player.name).split(separator: " ").map(String.init)
                guard candidate.last == tokens.last else { return false }
                return tokens.count == 1 || candidate.first?.first == tokens.first?.first
            }
            if !matches.isEmpty { return matches.map(\.drawPosition) }
        }
        // A single-character surname typo in a frozen draw must not break
        // an entire match path. Require the same first initial and a unique
        // long surname; short names and ambiguous matches remain unresolved.
        let typoMatches = draw.filter { player in
            let candidate = matchName(player.name).split(separator: " ").map(String.init)
            guard let surname = candidate.last, surname.count >= 6 else { return false }
            return orientations.contains { tokens in
                guard tokens.count >= 2, candidate.first?.first == tokens.first?.first,
                      let other = tokens.last, other.count >= 6 else { return false }
                return Self.oneEditApart(surname, other)
            }
        }
        return typoMatches.count == 1 ? typoMatches.map(\.drawPosition) : []
    }

    func findDrawPosition(name: String, in draw: [TennisBracketPlayer]) -> Int? {
        let positions = findDrawPositions(name: name, in: draw)
        return positions.count == 1 ? positions.first : nil
    }

    private static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count, j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count >= y.count { i += 1 }
            if y.count >= x.count { j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) == 1
    }

    /// Returns true if the competition object looks like anything other than a
    /// main-draw singles match (doubles, mixed doubles, wheelchair, juniors,
    /// quad, etc.). We inspect several optional fields because ESPN's exact
    /// shape varies by endpoint.
    static func looksLikeNonSinglesCompetition(_ comp: [String: Any]) -> Bool {
        // type: { id, text, abbreviation }
        if let type = comp["type"] as? [String: Any] {
            for key in ["text", "abbreviation", "name", "description"] {
                if let s = type[key] as? String, isNonSinglesLabel(s) { return true }
            }
        }
        // format hints
        if let format = comp["format"] as? [String: Any] {
            for key in ["name", "text", "description"] {
                if let s = format[key] as? String, isNonSinglesLabel(s) { return true }
            }
        }
        // notes: [{ type, value }]
        if let notes = comp["notes"] as? [[String: Any]] {
            for note in notes {
                if let v = note["value"] as? String, isNonSinglesLabel(v) { return true }
                if let v = note["headline"] as? String, isNonSinglesLabel(v) { return true }
            }
        }
        // headline / name / shortName fallbacks
        for key in ["name", "shortName", "headline", "displayName"] {
            if let s = comp[key] as? String, isNonSinglesLabel(s) { return true }
        }
        // $ref path occasionally contains "/doubles/" or competition path
        if let ref = comp["$ref"] as? String, isNonSinglesLabel(ref) { return true }
        return false
    }

    private static func isNonSinglesLabel(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.contains("doubles")
            || lower.contains("mixed")
            || lower.contains("wheelchair")
            || lower.contains("junior")
            || lower.contains("quad")
            || lower.contains("legends")
    }

    /// Returns true if a competitor object looks like a doubles team (multiple
    /// athletes, a roster array, or an empty/missing singular athlete).
    static func competitorIsMultiPlayer(_ c: [String: Any]) -> Bool {
        if let athletes = c["athletes"] as? [Any], athletes.count > 1 { return true }
        if let roster = c["roster"] as? [Any], roster.count > 1 { return true }
        // ESPN sometimes uses a team object with multiple athlete refs
        if let team = c["team"] as? [String: Any],
           let teamAthletes = team["athletes"] as? [Any], teamAthletes.count > 1 { return true }
        // A slash in the visible name is the classic doubles signature
        if let name = c["name"] as? String, name.contains(" / ") { return true }
        if let display = c["displayName"] as? String, display.contains(" / ") { return true }
        return false
    }


}

// MARK: - Hardcoded Draw Data

/// Pre-loaded draw data for Grand Slams. ESPN bracket pages are client-rendered
/// and unreliable for HTML scraping, so we hardcode draws when available.
struct TennisBracketDrawData {

    /// Returns the hardcoded draw for a given Grand Slam, draw type, and year if available.
    static func hardcodedDraw(grandSlam: GrandSlam, drawType: DrawType, year: Int) -> [TennisBracketPlayer]? {
        switch (grandSlam, drawType, year) {
        case (.frenchOpen, .atp, 2026): return frenchOpen2026ATP()
        case (.frenchOpen, .wta, 2026): return frenchOpen2026WTA()
        case (.wimbledon, .atp, 2026): return wimbledon2026ATP()
        case (.wimbledon, .wta, 2026): return wimbledon2026WTA()
        case (.usOpen, .atp, 2026): return usOpen2026ATP()
        case (.usOpen, .wta, 2026): return usOpen2026WTA()
        default: return nil
        }
    }

    // MARK: - 2026 Roland Garros ATP Men's Singles

    private static func frenchOpen2026ATP() -> [TennisBracketPlayer] {
        // Draw positions 1-128, paired as matchups: 1v2, 3v4, 5v6, ... 127v128
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1: [1] Sinner vs Tabur
            ("Jannik Sinner", 1, "ITA", 1),
            ("Constant Tabur", nil, "FRA", 95),
            // Match 2: Fearnley vs J.M. Cerundolo
            ("Jack Fearnley", nil, "GBR", 58),
            ("Juan Manuel Cerundolo", nil, "ARG", 75),
            // Match 3: Landaluce vs Prado Angelo
            ("Martin Landaluce", nil, "ESP", 80),
            ("Juan Pablo Prado Angelo", nil, "BOL", 130),
            // Match 4: Kopriva vs [30] Moutet
            ("Vit Kopriva", nil, "CZE", 110),
            ("Corentin Moutet", 30, "FRA", 30),
            // Match 5: [22] Rinderknech vs Rodionov
            ("Arthur Rinderknech", 22, "FRA", 22),
            ("Jurij Rodionov", nil, "AUT", 88),
            // Match 6: Fucsovics vs Berrettini
            ("Marton Fucsovics", nil, "HUN", 78),
            ("Matteo Berrettini", nil, "ITA", 42),
            // Match 7: Quinn vs Comesana
            ("Ethan Quinn", nil, "USA", 90),
            ("Federico Comesana", nil, "ARG", 72),
            // Match 8: Ofner vs [14] Darderi
            ("Sebastian Ofner", nil, "AUT", 62),
            ("Luciano Darderi", 14, "ITA", 14),
            // Match 9: [9] Bublik vs Struff
            ("Alexander Bublik", 9, "KAZ", 9),
            ("Jan-Lennard Struff", nil, "GER", 55),
            // Match 10: Faria vs Shapovalov
            ("Joao Faria", nil, "POR", 105),
            ("Denis Shapovalov", nil, "CAN", 65),
            // Match 11: Munar vs Hurkacz
            ("Jaume Munar", nil, "ESP", 68),
            ("Hubert Hurkacz", nil, "POL", 38),
            // Match 12: Spizzirri vs [19] Tiafoe
            ("Ethan Spizzirri", nil, "USA", 115),
            ("Frances Tiafoe", 19, "USA", 19),
            // Match 13: [29] Griekspoor vs Arnaldi
            ("Tallon Griekspoor", 29, "NED", 29),
            ("Matteo Arnaldi", nil, "ITA", 36),
            // Match 14: Muller vs Tsitsipas
            ("Alexandre Muller", nil, "FRA", 53),
            ("Stefanos Tsitsipas", nil, "GRE", 40),
            // Match 15: Collignon vs Vukic
            ("Romain Collignon", nil, "BEL", 120),
            ("Aleksandar Vukic", nil, "AUS", 60),
            // Match 16: Merida vs [5] Shelton
            ("Daniel Merida", nil, "ESP", 125),
            ("Ben Shelton", 5, "USA", 5),
            // Match 17: [4] Auger-Aliassime vs Altmaier
            ("Felix Auger-Aliassime", 4, "CAN", 4),
            ("Daniel Altmaier", nil, "GER", 82),
            // Match 18: Baez vs Burruchaga
            ("Sebastian Baez", nil, "ARG", 44),
            ("Roman Burruchaga", nil, "ARG", 100),
            // Match 19: Van Assche vs Kypson
            ("Luca Van Assche", nil, "FRA", 85),
            ("Peter Kypson", nil, "USA", 128),
            // Match 20: Bautista Agut vs [31] Nakashima
            ("Roberto Bautista Agut", nil, "ESP", 50),
            ("Brandon Nakashima", 31, "USA", 31),
            // Match 21: [20] Norrie vs Vallejo
            ("Cameron Norrie", 20, "GBR", 20),
            ("Andres Vallejo", nil, "PAR", 118),
            // Match 22: Cilic vs Kouame
            ("Marin Cilic", nil, "CRO", 92),
            ("Mathieu Kouame", nil, "FRA", 135),
            // Match 23: Tabilo vs Majchrzak
            ("Alejandro Tabilo", nil, "CHI", 48),
            ("Kamil Majchrzak", nil, "POL", 108),
            // Match 24: Faurel vs [16] Vacherot
            ("Theo Faurel", nil, "FRA", 112),
            ("Valentin Vacherot", 16, "MON", 16),
            // Match 25: [10] Cobolli vs Pellegrino
            ("Flavio Cobolli", 10, "ITA", 10),
            ("Andrea Pellegrino", nil, "ITA", 70),
            // Match 26: Wu vs Giron
            ("Yibing Wu", nil, "CHN", 98),
            ("Marcos Giron", nil, "USA", 64),
            // Match 27: Diaz Acosta vs Zhang
            ("Facundo Diaz Acosta", nil, "ARG", 56),
            ("Zhizhen Zhang", nil, "CHN", 46),
            // Match 28: Garin vs [18] Tien
            ("Cristian Garin", nil, "CHI", 76),
            ("Learner Tien", 18, "USA", 18),
            // Match 29: [25] F. Cerundolo vs Van De Zandschulp
            ("Francisco Cerundolo", 25, "ARG", 25),
            ("Botic Van De Zandschulp", nil, "NED", 52),
            // Match 30: Gaston vs Monfils
            ("Hugo Gaston", nil, "FRA", 88),
            ("Gael Monfils", nil, "FRA", 35),
            // Match 31: Popyrin vs Svajda
            ("Alexei Popyrin", nil, "AUS", 34),
            ("Zachary Svajda", nil, "USA", 122),
            // Match 32: Walton vs [6] Medvedev
            ("Adam Walton", nil, "AUS", 102),
            ("Daniil Medvedev", 6, "RUS", 6),
            // Match 33: [8] de Minaur vs Samuel
            ("Alex de Minaur", 8, "AUS", 8),
            ("Tommy Samuel", nil, "GBR", 132),
            // Match 34: Blockx vs Wong
            ("Alexander Blockx", nil, "BEL", 96),
            ("Coleman Wong", nil, "HKG", 116),
            // Match 35: Navone vs Brooksby
            ("Mariano Navone", nil, "ARG", 47),
            ("Jenson Brooksby", nil, "USA", 84),
            // Match 36: Droguet vs [26] Mensik
            ("Terence Droguet", nil, "FRA", 106),
            ("Jakub Mensik", 26, "CZE", 26),
            // Match 37: [23] Etcheverry vs Borges
            ("Tomas Martin Etcheverry", 23, "ARG", 23),
            ("Nuno Borges", nil, "POR", 33),
            // Match 38: Kecmanovic vs Marozsan
            ("Miomir Kecmanovic", nil, "SRB", 54),
            ("Fabian Marozsan", nil, "HUN", 66),
            // Match 39: Nava vs Ugo Carabelli
            ("Emilio Nava", nil, "USA", 74),
            ("Camilo Ugo Carabelli", nil, "ARG", 86),
            // Match 40: Buse vs [11] Rublev
            ("Ignacio Buse", nil, "PER", 138),
            ("Andrey Rublev", 11, "RUS", 11),
            // Match 41: [15] Ruud vs Safiullin
            ("Casper Ruud", 15, "NOR", 15),
            ("Roman Safiullin", nil, "RUS", 78),
            // Match 42: Medjedovic vs Hanfmann
            ("Hamad Medjedovic", nil, "SRB", 57),
            ("Yannick Hanfmann", nil, "GER", 94),
            // Match 43: Sonego vs Herbert
            ("Lorenzo Sonego", nil, "ITA", 49),
            ("Pierre-Hugues Herbert", nil, "FRA", 140),
            // Match 44: Hijikata vs [24] Paul
            ("Rinky Hijikata", nil, "AUS", 60),
            ("Tommy Paul", 24, "USA", 24),
            // Match 45: [28] Fonseca vs Pavlovic
            ("Joao Fonseca", 28, "BRA", 28),
            ("Luka Pavlovic", nil, "FRA", 104),
            // Match 46: Zheng vs Prizmic
            ("Mackenzie Zheng", nil, "USA", 98),
            ("Dino Prizmic", nil, "CRO", 114),
            // Match 47: Dellien vs Royer
            ("Hugo Dellien", nil, "BOL", 88),
            ("Victor Royer", nil, "FRA", 130),
            // Match 48: Mpetshi Perricard vs [3] Djokovic
            ("Giovanni Mpetshi Perricard", nil, "FRA", 32),
            ("Novak Djokovic", 3, "SRB", 3),
            // Match 49: [7] Fritz vs Basavareddy
            ("Taylor Fritz", 7, "USA", 7),
            ("Nishesh Basavareddy", nil, "USA", 108),
            // Match 50: Shevchenko vs Michelsen
            ("Alexander Shevchenko", nil, "KAZ", 58),
            ("Alex Michelsen", nil, "USA", 39),
            // Match 51: Duckworth vs Diallo
            ("James Duckworth", nil, "AUS", 90),
            ("Gabriel Diallo", nil, "CAN", 72),
            // Match 52: Kovacevic vs [27] Jodar
            ("Aleksandar Kovacevic", nil, "USA", 82),
            ("Roberto Jodar", 27, "ESP", 27),
            // Match 53: [21] Davidovich Fokina vs Dzumhur
            ("Alejandro Davidovich Fokina", 21, "ESP", 21),
            ("Damir Dzumhur", nil, "BIH", 120),
            // Match 54: Llamas Ruiz vs Tirante
            ("Pablo Llamas Ruiz", nil, "ESP", 96),
            ("Thiago Tirante", nil, "ARG", 64),
            // Match 55: Kokkinakis vs Atmane
            ("Thanasi Kokkinakis", nil, "AUS", 70),
            ("Terence Atmane", nil, "FRA", 100),
            // Match 56: Carreno Busta vs [12] Lehecka
            ("Pablo Carreno Busta", nil, "ESP", 50),
            ("Jiri Lehecka", 12, "CZE", 12),
            // Match 57: [13] Khachanov vs Gea
            ("Karen Khachanov", 13, "RUS", 13),
            ("Alexis Gea", nil, "FRA", 134),
            // Match 58: Jacquet vs Trungelliti
            ("Kyrian Jacquet", nil, "FRA", 110),
            ("Marco Trungelliti", nil, "ARG", 92),
            // Match 59: Cina vs Opelka
            ("Francesco Cina", nil, "ITA", 126),
            ("Reilly Opelka", nil, "USA", 42),
            // Match 60: Wawrinka vs [17] Fils
            ("Stan Wawrinka", nil, "SUI", 148),
            ("Arthur Fils", 17, "FRA", 17),
            // Match 61: [32] Humbert vs Mannarino
            ("Ugo Humbert", 32, "FRA", 32),
            ("Adrian Mannarino", nil, "FRA", 45),
            // Match 62: Halys vs Bellucci
            ("Quentin Halys", nil, "FRA", 78),
            ("Mattia Bellucci", nil, "ITA", 56),
            // Match 63: Machac vs Bergs
            ("Tomas Machac", nil, "CZE", 37),
            ("Zizou Bergs", nil, "BEL", 68),
            // Match 64: Bonzi vs [2] Zverev
            ("Benjamin Bonzi", nil, "FRA", 74),
            ("Alexander Zverev", 2, "GER", 2),
        ]

        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(
                seed: entry.seed,
                drawPosition: index + 1,
                name: entry.name,
                country: entry.country,
                rank: entry.rank
            )
        }
    }

    // MARK: - 2026 Roland Garros WTA Women's Singles

    private static func frenchOpen2026WTA() -> [TennisBracketPlayer] {
        // Draw positions 1-128, paired as matchups: 1v2, 3v4, 5v6, ... 127v128
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1: [1] Sabalenka vs Bouzas Maneiro
            ("Aryna Sabalenka", 1, "BLR", 1),
            ("Jessica Bouzas Maneiro", nil, "ESP", 60),
            // Match 2: Fruhvirtova vs Jacquemot
            ("Linda Fruhvirtova", nil, "CZE", 55),
            ("Elsa Jacquemot", nil, "FRA", 85),
            // Match 3: Kasatkina vs Sonmez
            ("Daria Kasatkina", nil, "AUS", 52),
            ("Zeynep Sonmez", nil, "TUR", 95),
            // Match 4: Bandecchi vs [31] Bucsa
            ("Susan Bandecchi", nil, "SUI", 70),
            ("Cristina Bucsa", 31, "ESP", 31),
            // Match 5: [17] Jovic vs Eala
            ("Iva Jovic", 17, "USA", 17),
            ("Alexandra Eala", nil, "PHI", 38),
            // Match 6: Navarro vs Tjen
            ("Emma Navarro", nil, "USA", 39),
            ("Janice Tjen", nil, "INA", 41),
            // Match 7: Vekic vs Tubello
            ("Donna Vekic", nil, "CRO", 56),
            ("Alice Tubello", nil, "FRA", 110),
            // Match 8: Siegemund vs [16] Osaka
            ("Laura Siegemund", nil, "GER", 46),
            ("Naomi Osaka", 16, "JPN", 16),
            // Match 9: [9] Mboko vs Bartunkova
            ("Victoria Mboko", 9, "CAN", 9),
            ("Nikola Bartunkova", nil, "CZE", 75),
            // Match 10: Waltert vs Siniakova
            ("Simona Waltert", nil, "SUI", 80),
            ("Katerina Siniakova", nil, "CZE", 36),
            // Match 11: Ruzic vs Krueger
            ("Antonia Ruzic", nil, "CRO", 90),
            ("Ashlyn Krueger", nil, "USA", 65),
            // Match 12: Vandewinkel vs [19] Keys
            ("Hanne Vandewinkel", nil, "BEL", 100),
            ("Madison Keys", 19, "USA", 19),
            // Match 13: [25] Shnaider vs Zarazua
            ("Diana Shnaider", 25, "RUS", 25),
            ("Renata Zarazua", nil, "MEX", 88),
            // Match 14: Guo vs Kessler
            ("Haiyu Guo", nil, "CHN", 105),
            ("McCartney Kessler", nil, "USA", 47),
            // Match 15: Pridankina vs Oliynykova
            ("Ekaterina Pridankina", nil, "RUS", 115),
            ("Olesya Oliynykova", nil, "UKR", 120),
            // Match 16: Birrell vs [5] Pegula
            ("Kimberly Birrell", nil, "AUS", 68),
            ("Jessica Pegula", 5, "USA", 5),
            // Match 17: [4] Gauff vs Townsend
            ("Coco Gauff", 4, "USA", 4),
            ("Taylor Townsend", nil, "USA", 62),
            // Match 18: Galfi vs Sherif
            ("Dalma Galfi", nil, "HUN", 72),
            ("Mayar Sherif", nil, "EGY", 78),
            // Match 19: Urhobo vs Boulter
            ("Alycia Urhobo", nil, "USA", 125),
            ("Katie Boulter", nil, "GBR", 58),
            // Match 20: Joint vs [28] Potapova
            ("Maya Joint", nil, "AUS", 34),
            ("Anastasia Potapova", 28, "AUT", 28),
            // Match 21: [22] Kalinskaya vs Boisson
            ("Anna Kalinskaya", 22, "RUS", 22),
            ("Lois Boisson", nil, "FRA", 50),
            // Match 22: Korneeva vs Cocciaretto
            ("Alina Korneeva", nil, "RUS", 64),
            ("Elisabetta Cocciaretto", nil, "ITA", 40),
            // Match 23: Gibson vs Putintseva
            ("Tina Gibson", nil, "AUS", 98),
            ("Yulia Putintseva", nil, "KAZ", 54),
            // Match 24: Osorio vs [14] Alexandrova
            ("Camila Osorio", nil, "COL", 82),
            ("Ekaterina Alexandrova", 14, "RUS", 14),
            // Match 25: [12] Noskova vs Sakkari
            ("Linda Noskova", 12, "CZE", 12),
            ("Maria Sakkari", nil, "GRE", 48),
            // Match 26: Liu vs Uchijima
            ("Claire Liu", nil, "USA", 74),
            ("Moyuka Uchijima", nil, "JPN", 66),
            // Match 27: Chwalinska vs Zheng
            ("Maja Chwalinska", nil, "POL", 116),
            ("Qinwen Zheng", nil, "CHN", 53),
            // Match 28: Maria vs [23] Mertens
            ("Tatjana Maria", nil, "GER", 92),
            ("Elise Mertens", 23, "BEL", 23),
            // Match 29: [30] Li vs Zhang
            ("Ann Li", 30, "USA", 30),
            ("Shuai Zhang", nil, "CHN", 108),
            // Match 30: Kalinina vs Parry
            ("Anhelina Kalinina", nil, "UKR", 76),
            ("Diane Parry", nil, "FRA", 63),
            // Match 31: Grabher vs Sramkova
            ("Julia Grabher", nil, "AUT", 84),
            ("Rebecca Sramkova", nil, "SVK", 57),
            // Match 32: Rakotomanga Rajaonah vs [6] Anisimova
            ("Tessah Rakotomanga Rajaonah", nil, "FRA", 130),
            ("Amanda Anisimova", 6, "USA", 6),
            // Match 33: [7] Svitolina vs Bondar
            ("Elina Svitolina", 7, "UKR", 7),
            ("Anna Bondar", nil, "HUN", 71),
            // Match 34: Quevedo vs Jeanjean
            ("Karen Quevedo", nil, "ESP", 112),
            ("Leolia Jeanjean", nil, "FRA", 86),
            // Match 35: Sorribes Tormo vs Korpatsch
            ("Sara Sorribes Tormo", nil, "ESP", 73),
            ("Tamara Korpatsch", nil, "GER", 77),
            // Match 36: Tagger vs [32] Wang Xinyu
            ("Lina Tagger", nil, "AUT", 102),
            ("Wang Xinyu", 32, "CHN", 32),
            // Match 37: [21] Tauson vs Snigur
            ("Clara Tauson", 21, "DEN", 21),
            ("Daria Snigur", nil, "UKR", 96),
            // Match 38: Kenin vs Stearns
            ("Sofia Kenin", nil, "USA", 69),
            ("Peyton Stearns", nil, "USA", 67),
            // Match 39: Tomljanovic vs McNally
            ("Ajla Tomljanovic", nil, "AUS", 79),
            ("Catherine McNally", nil, "USA", 83),
            // Match 40: Kraus vs [11] Bencic
            ("Sinja Kraus", nil, "AUT", 104),
            ("Belinda Bencic", 11, "SUI", 11),
            // Match 41: [15] Kostyuk vs Selekhmeteva
            ("Marta Kostyuk", 15, "UKR", 15),
            ("Oksana Selekhmeteva", nil, "RUS", 87),
            // Match 42: Volynets vs Burel
            ("Katie Volynets", nil, "USA", 61),
            ("Clara Burel", nil, "FRA", 59),
            // Match 43: Udvardy vs Golubic
            ("Panna Udvardy", nil, "HUN", 81),
            ("Viktorija Golubic", nil, "SUI", 93),
            // Match 44: Parks vs [24] Fernandez
            ("Alycia Parks", nil, "USA", 89),
            ("Leylah Fernandez", 24, "CAN", 24),
            // Match 45: [29] Ostapenko vs Seidel
            ("Jelena Ostapenko", 29, "LAT", 29),
            ("Ella Seidel", nil, "GER", 107),
            // Match 46: Valentova vs Linette
            ("Tereza Valentova", nil, "CZE", 43),
            ("Magda Linette", nil, "POL", 94),
            // Match 47: Bejlek vs Stephens
            ("Sara Bejlek", nil, "CZE", 35),
            ("Sloane Stephens", nil, "USA", 99),
            // Match 48: Jones vs [3] Swiatek
            ("Emerson Jones", nil, "AUS", 91),
            ("Iga Swiatek", 3, "POL", 3),
            // Match 49: [8] Andreeva vs Ferro
            ("Mirra Andreeva", 8, "RUS", 8),
            ("Fiona Ferro", nil, "FRA", 118),
            // Match 50: Bassols Ribera vs Arango
            ("Marina Bassols Ribera", nil, "ESP", 97),
            ("Emiliana Arango", nil, "COL", 103),
            // Match 51: F. Jones vs Haddad Maia
            ("Francesca Jones", nil, "GBR", 106),
            ("Beatriz Haddad Maia", nil, "BRA", 51),
            // Match 52: Bronzetti vs [27] Bouzkova
            ("Lucia Bronzetti", nil, "ITA", 74),
            ("Marie Bouzkova", 27, "CZE", 27),
            // Match 53: [20] Samsonova vs Teichmann
            ("Liudmila Samsonova", 20, "RUS", 20),
            ("Jil Teichmann", nil, "SUI", 101),
            // Match 54: Frech vs Ruse
            ("Magdalena Frech", nil, "POL", 49),
            ("Elena-Gabriela Ruse", nil, "ROU", 109),
            // Match 55: Rakhimova vs Cristian
            ("Kamilla Rakhimova", nil, "UZB", 111),
            ("Jaqueline Cristian", nil, "ROU", 33),
            // Match 56: Zakharova vs [10] Muchova
            ("Anastasia Zakharova", nil, "RUS", 114),
            ("Karolina Muchova", 10, "CZE", 10),
            // Match 57: [13] Paolini vs Yastremska
            ("Jasmine Paolini", 13, "ITA", 13),
            ("Dayana Yastremska", nil, "UKR", 45),
            // Match 58: Raducanu vs Sierra
            ("Emma Raducanu", nil, "GBR", 37),
            ("Solana Sierra", nil, "ARG", 113),
            // Match 59: Marcinko vs Lys
            ("Petra Marcinko", nil, "CRO", 117),
            ("Eva Lys", nil, "GER", 70),
            // Match 60: Efremova vs [18] Cirstea
            ("Karina Efremova", nil, "FRA", 122),
            ("Sorana Cirstea", 18, "ROU", 18),
            // Match 61: [26] Baptiste vs Krejcikova
            ("Hailey Baptiste", 26, "USA", 26),
            ("Barbora Krejcikova", nil, "CZE", 42),
            // Match 62: Kovinic vs Wang Xiyu
            ("Danka Kovinic", nil, "MNE", 100),
            ("Wang Xiyu", nil, "CHN", 44),
            // Match 63: Blinkova vs Starodubtseva
            ("Anna Blinkova", nil, "RUS", 82),
            ("Yuliya Starodubtseva", nil, "UKR", 76),
            // Match 64: Erjavec vs [2] Rybakina
            ("Veronika Erjavec", nil, "SLO", 128),
            ("Elena Rybakina", 2, "KAZ", 2),
        ]

        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(
                seed: entry.seed,
                drawPosition: index + 1,
                name: entry.name,
                country: entry.country,
                rank: entry.rank
            )
        }
    }

    // MARK: - 2026 Wimbledon ATP Men's Singles

    private static func wimbledon2026ATP() -> [TennisBracketPlayer] {
        // 2026 Wimbledon ATP Men's Singles — draw order (positions 1-128), paired 1v2, 3v4, ...
        // Source: Nothing Major bracket pool (official draw). Names are
        // first-initial + surname; country unknown (not in source); rank
        // derived from seed (Q=150, WC=120, unseeded=50) for the bot model.
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1
            ("J. Sinner", 1, "", 1),
            ("M. Kecmanovic", nil, "", 50),
            // Match 2
            ("N. Borges", nil, "", 50),
            ("T. Boyer", nil, "", 150),
            // Match 3
            ("A. Vukic", nil, "", 50),
            ("J. Brooksby", nil, "", 150),
            // Match 4
            ("E. Nava", nil, "", 50),
            ("I. Buse", 31, "", 31),
            // Match 5
            ("R. Jodar", 23, "", 23),
            ("F. Gill", nil, "", 120),
            // Match 6
            ("D. Shapovalov", nil, "", 50),
            ("P. Carreno Busta", nil, "", 50),
            // Match 7
            ("S. Mochizuki", nil, "", 150),
            ("M. Basing", nil, "", 150),
            // Match 8
            ("E. Quinn", nil, "", 50),
            ("L. Darderi", 14, "", 14),
            // Match 9
            ("C. Ruud", 11, "", 11),
            ("H. Hurkacz", nil, "", 50),
            // Match 10
            ("H. Medjedovic", nil, "", 50),
            ("S. Ofner", nil, "", 50),
            // Match 11
            ("S. Kwon", nil, "", 150),
            ("M. Landaluce", nil, "", 50),
            // Match 12
            ("A. Muller", nil, "", 50),
            ("T. Paul", 21, "", 21),
            // Match 13
            ("B. Nakashima", 28, "", 28),
            ("J. Pinnington Jones", nil, "", 50),
            // Match 14
            ("J. Struff", nil, "", 50),
            ("S. Baez", nil, "", 50),
            // Match 15
            ("C. Ugo Carabelli", nil, "", 50),
            ("D. Merida", nil, "", 50),
            // Match 16
            ("M. Cilic", nil, "", 50),
            ("D. Medvedev", 8, "", 8),
            // Match 17
            ("F. Auger-Aliassime", 3, "", 3),
            ("A. Shevchenko", nil, "", 50),
            // Match 18
            ("A. Walton", nil, "", 50),
            ("D. Prizmic", nil, "", 50),
            // Match 19
            ("A. Vallejo", nil, "", 50),
            ("N. Mejia", nil, "", 150),
            // Match 20
            ("M. Zheng", nil, "", 150),
            ("C. Norrie", 26, "", 26),
            // Match 21
            ("A. Davidovich Fokina", 22, "", 22),
            ("J. Cerundolo", nil, "", 50),
            // Match 22
            ("T. Tirante", nil, "", 50),
            ("F. Marozsan", nil, "", 50),
            // Match 23
            ("L. Van Assche", nil, "", 50),
            ("M. Fucsovics", nil, "", 50),
            // Match 24
            ("D. Svrcina", nil, "", 50),
            ("L. Tien", 16, "", 16),
            // Match 25
            ("A. Rublev", 12, "", 12),
            ("R. Safiullin", nil, "", 150),
            // Match 26
            ("A. Kovacevic", nil, "", 50),
            ("B. Van de Zanschulp", nil, "", 50),
            // Match 27
            ("J. De Jong", nil, "", 50),
            ("R. Hijikata", nil, "", 50),
            // Match 28
            ("R. Bautista Agut", nil, "", 50),
            ("J. Fonseca", 24, "", 24),
            // Match 29
            ("A. Rinderknech", 25, "", 25),
            ("O. Tarvet", nil, "", 150),
            // Match 30
            ("M. Trungelliti", nil, "", 50),
            ("M. Damm Jr.", nil, "", 50),
            // Match 31
            ("H. Gaston", nil, "", 150),
            ("S. Tsitsipas", nil, "", 50),
            // Match 32
            ("Y. Wu", nil, "", 50),
            ("N. Djokovic", 7, "", 7),
            // Match 33
            ("A. de Minaur", 5, "", 5),
            ("R. Burruchuga", nil, "", 50),
            // Match 34
            ("A. Mannarino", nil, "", 50),
            ("T. Droguet", nil, "", 50),
            // Match 35
            ("M. Belluci", nil, "", 50),
            ("Z. Svajda", nil, "", 50),
            // Match 36
            ("K. Majchrzak", nil, "", 50),
            ("A. Tabilo", 30, "", 30),
            // Match 37
            ("K. Khachanov", 19, "", 19),
            ("B. Harris", nil, "", 150),
            // Match 38
            ("Y. Hanfmann", nil, "", 50),
            ("G. Mpetshi Perricard", nil, "", 50),
            // Match 39
            ("T. Griekspoor", nil, "", 50),
            ("J. Duckworth", nil, "", 50),
            // Match 40
            ("M. Navone", nil, "", 50),
            ("F. Cobolli", 9, "", 9),
            // Match 41
            ("J. Mensik", 15, "", 15),
            ("T. Samuel", nil, "", 120),
            // Match 42
            ("D. Sweeny", nil, "", 150),
            ("G. Dimitrov", nil, "", 120),
            // Match 43
            ("S. Wawrinka", nil, "", 120),
            ("M. Berrettini", nil, "", 50),
            // Match 44
            ("R. Collignon", nil, "", 50),
            ("A. Fils", 20, "", 20),
            // Match 45
            ("U. Humbert", 27, "", 27),
            ("Z. Bergs", nil, "", 50),
            // Match 46
            ("S. Shimabukuro", nil, "", 50),
            ("J. Faria", nil, "", 150),
            // Match 47
            ("D. Dzumhur", nil, "", 50),
            ("A. Fery", nil, "", 120),
            // Match 48
            ("O. Virtanen", nil, "", 150),
            ("B. Shelton", 4, "", 4),
            // Match 49
            ("T. Fritz", 6, "", 6),
            ("J. Draper", nil, "", 50),
            // Match 50
            ("P. Kypson", nil, "", 50),
            ("M. McDonald", nil, "", 150),
            // Match 51
            ("B. Bonzi", nil, "", 50),
            ("G. Diallo", nil, "", 50),
            // Match 52
            ("L. Sonego", nil, "", 50),
            ("T. Etcheverry", 29, "", 29),
            // Match 53
            ("F. Tiafoe", 17, "", 17),
            ("T. Atmane", nil, "", 50),
            // Match 54
            ("V. Kopriva", nil, "", 50),
            ("J. Choinski", nil, "", 50),
            // Match 55
            ("K. Jacquet", nil, "", 150),
            ("V. Gaubas", nil, "", 150),
            // Match 56
            ("T. Kokkinakis", nil, "", 50),
            ("A. Bublik", 10, "", 10),
            // Match 57
            ("J. Lehecka", 13, "", 13),
            ("A. Popyrin", nil, "", 50),
            // Match 58
            ("A. Molcan", nil, "", 50),
            ("D. Altmaier", nil, "", 50),
            // Match 59
            ("A. Michelsen", nil, "", 50),
            ("J. Fearnley", nil, "", 120),
            // Match 60
            ("J. Munar", nil, "", 50),
            ("F. Cerundolo", 18, "", 18),
            // Match 61
            ("M. Arnaldi", 32, "", 32),
            ("Q. Halys", nil, "", 50),
            // Match 62
            ("C. Moutet", nil, "", 50),
            ("M. Giron", nil, "", 50),
            // Match 63
            ("V. Royer", nil, "", 50),
            ("H. Wendelken", nil, "", 120),
            // Match 64
            ("A. Blockx", nil, "", 50),
            ("A. Zverev", 2, "", 2),
        ]
        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(seed: entry.seed, drawPosition: index + 1, name: entry.name, country: entry.country, rank: entry.rank)
        }
    }

    // MARK: - 2026 Wimbledon WTA Women's Singles

    private static func wimbledon2026WTA() -> [TennisBracketPlayer] {
        // 2026 Wimbledon WTA Women's Singles — draw order (positions 1-128), paired 1v2, 3v4, ...
        // Source: Nothing Major bracket pool (official draw). Names are
        // first-initial + surname; country unknown (not in source); rank
        // derived from seed (Q=150, WC=120, unseeded=50) for the bot model.
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1
            ("A. Sabalenka", 1, "", 1),
            ("T. Kostovic", nil, "", 150),
            // Match 2
            ("O. Oliynykova", nil, "", 50),
            ("M. Kessler", nil, "", 50),
            // Match 3
            ("J. Ostapenko", nil, "", 50),
            ("H. Dart", nil, "", 120),
            // Match 4
            ("A. Ruzic", nil, "", 50),
            ("E. Radacanu", 30, "", 30),
            // Match 5
            ("L. Fernandez", 22, "", 22),
            ("J. Tjen", nil, "", 50),
            // Match 6
            ("M. Xu", nil, "", 120),
            ("D. Kasatkina", nil, "", 50),
            // Match 7
            ("A. Gasanova", nil, "", 150),
            ("E. Arango", nil, "", 50),
            // Match 8
            ("E. Jacquemot", nil, "", 50),
            ("N. Osaka", 14, "", 14),
            // Match 9
            ("K. Muchova", 10, "", 10),
            ("A. Zakharova", nil, "", 50),
            // Match 10
            ("B. Andreescu", nil, "", 150),
            ("S. Zhang", nil, "", 50),
            // Match 11
            ("A. Parks", nil, "", 50),
            ("A. Dudeney", nil, "", 120),
            // Match 12
            ("M. Sawangkaew", nil, "", 150),
            ("M. Chwalinska", 20, "", 20),
            // Match 13
            ("K. Siniakova", 32, "", 32),
            ("Q. Zheng", nil, "", 50),
            // Match 14
            ("P. Stearns", nil, "", 50),
            ("N. Bartunkova", nil, "", 50),
            // Match 15
            ("B. Krejcikova", nil, "", 50),
            ("H. Klugman", nil, "", 120),
            // Match 16
            ("M. Linette", nil, "", 50),
            ("M. Andreeva", 5, "", 5),
            // Match 17
            ("J. Pegula", 4, "", 4),
            ("D. Vidmanova", nil, "", 50),
            // Match 18
            ("S. Sorribes Tormo", nil, "", 50),
            ("V. Jimenez Kasintseva", nil, "", 50),
            // Match 19
            ("D. Yastremska", nil, "", 50),
            ("A. Ito", nil, "", 50),
            // Match 20
            ("J. Bouzas Maneiro", nil, "", 50),
            ("A. Potapova", 27, "", 27),
            // Match 21
            ("E. Alexandrova", 18, "", 18),
            ("P. Udvardy", nil, "", 50),
            // Match 22
            ("L. Tararudee", nil, "", 50),
            ("L. Tagger", nil, "", 50),
            // Match 23
            ("Y. Putintseva", nil, "", 50),
            ("T. Maria", nil, "", 50),
            // Match 24
            ("J. Cristan", nil, "", 50),
            ("I. Jovic", 16, "", 16),
            // Match 25
            ("B. Bencic", 11, "", 11),
            ("M. Stojsavljevic", nil, "", 120),
            // Match 26
            ("X. Wang", nil, "", 50),
            ("E. Cocciaretto", nil, "", 50),
            // Match 27
            ("F. Jones", nil, "", 50),
            ("D. Parry", nil, "", 50),
            // Match 28
            ("M. Frech", nil, "", 50),
            ("A. Kalinskaya", 19, "", 19),
            // Match 29
            ("A. Li", 28, "", 28),
            ("Z. Sonmez", nil, "", 50),
            // Match 30
            ("C. Liu", nil, "", 150),
            ("H. Vandewinkel", nil, "", 50),
            // Match 31
            ("S. Sierra", nil, "", 50),
            ("A. Bondar", nil, "", 50),
            // Match 32
            ("T. Korpatsch", nil, "", 50),
            ("C. Gauff", 7, "", 7),
            // Match 33
            ("E. Svitolina", 8, "", 8),
            ("D. Snigur", nil, "", 50),
            // Match 34
            ("V. Erjavic", nil, "", 50),
            ("L. Jeanjean", nil, "", 150),
            // Match 35
            ("A. Tomljanovic", nil, "", 50),
            ("M. Bolkvadze", nil, "", 150),
            // Match 36
            ("A. Krueger", nil, "", 150),
            ("D. Vekic", 31, "", 31),
            // Match 37
            ("E. Navarro", 23, "", 23),
            ("P. Badosa", nil, "", 50),
            // Match 38
            ("O. Selekhmeteva", nil, "", 50),
            ("S. Kraus", nil, "", 50),
            // Match 39
            ("Y. Starodubtseva", nil, "", 50),
            ("A. Blinkova", nil, "", 50),
            // Match 40
            ("N. Podoroska", nil, "", 50),
            ("M. Kostyuk", 12, "", 12),
            // Match 41
            ("J. Paolini", 13, "", 13),
            ("R. Montgomery", nil, "", 150),
            // Match 42
            ("I. Shymanovich", nil, "", 150),
            ("V. Golubic", nil, "", 50),
            // Match 43
            ("A. Kalinina", nil, "", 50),
            ("K. Rakhimova", nil, "", 50),
            // Match 44
            ("M. Sakkari", nil, "", 50),
            ("C. Tauson", 24, "", 24),
            // Match 45
            ("A. Eala", 29, "", 29),
            ("R. Zarazua", nil, "", 50),
            // Match 46
            ("S. Williams", nil, "", 120),
            ("M. Joint", nil, "", 50),
            // Match 47
            ("T. Valentova", nil, "", 50),
            ("K. Pliskova", nil, "", 50),
            // Match 48
            ("T. Townsend", nil, "", 50),
            ("I. Swiatek", 3, "", 3),
            // Match 49
            ("A. Anisimova", 6, "", 6),
            ("L. Gjorcheska", nil, "", 150),
            // Match 50
            ("P. Marcinko", nil, "", 50),
            ("S. Kenin", nil, "", 50),
            // Match 51
            ("I. Begu", nil, "", 50),
            ("K. Swan", nil, "", 120),
            // Match 52
            ("K. Day", nil, "", 150),
            ("M. Keys", 26, "", 26),
            // Match 53
            ("S. Cirstea", 17, "", 17),
            ("S. Bejlek", nil, "", 50),
            // Match 54
            ("K. Birrell", nil, "", 50),
            ("A. Korneeva", nil, "", 150),
            // Match 55
            ("C. Osorio", nil, "", 50),
            ("S. Waltert", nil, "", 50),
            // Match 56
            ("E. Seidel", nil, "", 50),
            ("L. Noskova", 9, "", 9),
            // Match 57
            ("D. Shnaider", 15, "", 15),
            ("E. Lys", nil, "", 50),
            // Match 58
            ("P. Kudermetova", nil, "", 150),
            ("L. Samsonova", nil, "", 50),
            // Match 59
            ("K. Boulter", nil, "", 50),
            ("T. Grant", nil, "", 150),
            // Match 60
            ("T. Gibson", nil, "", 50),
            ("M. Bouzkova", 21, "", 21),
            // Match 61
            ("E. Mertens", 25, "", 25),
            ("L. Siegemund", nil, "", 50),
            // Match 62
            ("B. Haddad Maia", nil, "", 50),
            ("M. Timofeeva", nil, "", 150),
            // Match 63
            ("E. Ruse", nil, "", 50),
            ("C. McNally", nil, "", 50),
            // Match 64
            ("L. Boisson", nil, "", 50),
            ("E. Rybakina", 2, "", 2),
        ]
        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(seed: entry.seed, drawPosition: index + 1, name: entry.name, country: entry.country, rank: entry.rank)
        }
    }

    // MARK: - 2026 US Open ATP Men's Singles

    private static func usOpen2026ATP() -> [TennisBracketPlayer] {
        // Draw positions 1-128 from the Nothing Major bracket pool JSON,
        // paired as matchups: 1v2, 3v4, … 127v128. Country/rank enriched
        // from ESPN rankings at build time; qualifiers outside the top
        // 150 carry rank 0 (rendered without a rank badge).
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1
            ("A. Zverev", 1, "GER", 2),
            ("L. Sonego", nil, "ITA", 91),
            // Match 2
            ("Q. Halys", nil, "FRA", 52),
            ("F. Diaz Acosta", nil, "ARG", 82),
            // Match 3
            ("G. Dimitrov", nil, "BUL", 137),
            ("A. Popyrin", nil, "AUS", 130),
            // Match 4
            ("Y. Hanfmann", nil, "GER", 54),
            ("A. Tabilo", 25, "CHI", 28),
            // Match 5
            ("L. Darderi", 21, "ITA", 22),
            ("H. Wendelken", nil, "", 0),
            // Match 6
            ("D. Svrcina", nil, "CZE", 134),
            ("V. Royer", nil, "FRA", 74),
            // Match 7
            ("D. Sweeny", nil, "AUS", 122),
            ("C. Moutet", nil, "FRA", 62),
            // Match 8
            ("A. Fery", nil, "GBR", 37),
            ("L. Musetti", 13, "ITA", 14),
            // Match 9
            ("R. Jodar", 12, "ESP", 13),
            ("T. Kokkinakis", nil, "", 0),
            // Match 10
            ("F. Marozsan", nil, "HUN", 63),
            ("M. Zheng", nil, "USA", 106),
            // Match 11
            ("Z. Svajda", nil, "USA", 80),
            ("D. Altmaier", nil, "GER", 57),
            // Match 12
            ("J. Cerundolo", nil, "ARG", 51),
            ("C. Ruud", 19, "NOR", 20),
            // Match 13
            ("Z. Bergs", 31, "BEL", 35),
            ("C. Taberner", nil, "", 0),
            // Match 14
            ("J. de Jong", nil, "NED", 99),
            ("F. Passaro", nil, "", 0),
            // Match 15
            ("J. Choinski", nil, "GBR", 75),
            ("B. van de Zandschulp", nil, "NED", 71),
            // Match 16
            ("A. Guerrieri", nil, "", 0),
            ("A. de Minaur", 6, "AUS", 7),
            // Match 17
            ("F. Auger-Aliassime", 3, "CAN", 4),
            ("R. Hijikata", nil, "AUS", 85),
            // Match 18
            ("R. Burruchaga", nil, "ARG", 59),
            ("K. Khachanov", nil, "RUS", 49),
            // Match 19
            ("A. Molcan", nil, "SVK", 84),
            ("B. Bonzi", nil, "FRA", 109),
            // Match 20
            ("M. Giron", nil, "USA", 77),
            ("I. Buse", 32, "PER", 36),
            // Match 21
            ("J. Mensik", 17, "CZE", 18),
            ("S. Mochizuki", nil, "JPN", 117),
            // Match 22
            ("J. Rodionov", nil, "AUT", 143),
            ("G. Mpetshi Perricard", nil, "FRA", 104),
            // Match 23
            ("A. Vallejo", nil, "PAR", 61),
            ("G. Monfils", nil, "", 0),
            // Match 24
            ("N. Borges", nil, "POR", 41),
            ("L. Tien", 14, "USA", 15),
            // Match 25
            ("T. Fritz", 9, "USA", 10),
            ("D. Blanch", nil, "", 0),
            // Match 26
            ("M. Bellucci", nil, "ITA", 96),
            ("Z. Piros", nil, "HUN", 118),
            // Match 27
            ("C. Ugo Carabelli", nil, "ARG", 76),
            ("J. Struff", nil, "GER", 44),
            // Match 28
            ("F. Misolic", nil, "", 0),
            ("F. Cerundolo", 24, "ARG", 25),
            // Match 29
            ("A. Blockx", 28, "BEL", 32),
            ("M. Barrios Vera", nil, "CHI", 144),
            // Match 30
            ("J. Shang", nil, "", 0),
            ("M. Trungelliti", nil, "ARG", 83),
            // Match 31
            ("N. Basavareddy", nil, "", 0),
            ("T. Schoolkate", nil, "", 0),
            // Match 32
            ("F. Comesana", nil, "ARG", 123),
            ("F. Cobolli", 5, "ITA", 6),
            // Match 33
            ("D. Medvedev", 7, "RUS", 8),
            ("H. Gaston", nil, "FRA", 88),
            // Match 34
            ("S. Gorzny", nil, "", 0),
            ("R. Collignon", nil, "BEL", 38),
            // Match 35
            ("J. Munar", nil, "ESP", 55),
            ("T. Atmane", nil, "FRA", 90),
            // Match 36
            ("S. Shimabukuro", nil, "JPN", 87),
            ("A. Rinderknech", 26, "FRA", 29),
            // Match 37
            ("V. Vacherot", 22, "MON", 23),
            ("A. Kovacevic", nil, "USA", 89),
            // Match 38
            ("K. Majchrzak", nil, "POL", 72),
            ("H. Medjedovic", nil, "SER", 78),
            // Match 39
            ("A. Vukic", nil, "AUS", 95),
            ("R. Sakamoto", nil, "", 0),
            // Match 40
            ("M. Damm", nil, "USA", 92),
            ("F. Tiafoe", 11, "USA", 12),
            // Match 41
            ("B. Nakashima", 16, "USA", 17),
            ("S. Baez", nil, "ARG", 50),
            // Match 42
            ("A. Michelsen", nil, "USA", 45),
            ("F. Cina", nil, "", 0),
            // Match 43
            ("D. Merida", nil, "ESP", 39),
            ("M. Fucsovics", nil, "HUN", 121),
            // Match 44
            ("M. Cilic", nil, "CRO", 81),
            ("A. Rublev", 23, "RUS", 24),
            // Match 45
            ("T. Etcheverry", 27, "ARG", 31),
            ("V. Kopriva", nil, "CZE", 69),
            // Match 46
            ("M. Landaluce", nil, "ESP", 65),
            ("J. Fearnley", nil, "GBR", 100),
            // Match 47
            ("M. Berrettini", nil, "ITA", 43),
            ("S. Wawrinka", nil, "SUI", 127),
            // Match 48
            ("M. Navone", nil, "ARG", 48),
            ("N. Djokovic", 4, "SER", 5),
            // Match 49
            ("B. Shelton", 8, "USA", 9),
            ("T. Griekspoor", nil, "NED", 56),
            // Match 50
            ("D. Dzumhur", nil, "BIH", 103),
            ("H. Hurkacz", nil, "POL", 46),
            // Match 51
            ("M. Kecmanovic", nil, "SER", 64),
            ("D. Shapovalov", nil, "CAN", 47),
            // Match 52
            ("L. Van Assche", nil, "FRA", 40),
            ("C. Norrie", 29, "GBR", 33),
            // Match 53
            ("J. Lehecka", 18, "CZE", 19),
            ("P. Cerreno Busta", nil, "ESP", 66),
            // Match 54
            ("T. Samuel", nil, "GBR", 110),
            ("T. Machac", nil, "CZE", 58),
            // Match 55
            ("L. Harris", nil, "RSA", 139),
            ("J. Kennedy", nil, "", 0),
            // Match 56
            ("S. Tsitsipas", nil, "GRE", 53),
            ("A. Fils", 10, "FRA", 11),
            // Match 57
            ("A. Bublik", 15, "KAZ", 16),
            ("J. Wolf", nil, "", 0),
            // Match 58
            ("T. Tirante", nil, "ARG", 42),
            ("A. Mannarino", nil, "FRA", 67),
            // Match 59
            ("D. Prizmic", nil, "CRO", 101),
            ("A. Shevchenko", nil, "KAZ", 97),
            // Match 60
            ("C. Wong", nil, "HKG", 94),
            ("T. Paul", 20, "USA", 21),
            // Match 61
            ("M. Arnaldi", 30, "ITA", 34),
            ("J. Duckworth", nil, "AUS", 79),
            // Match 62
            ("Y. Wu", nil, "", 0),
            ("A. Walton", nil, "AUS", 93),
            // Match 63
            ("J. Faria", nil, "POR", 70),
            ("J. Brooksby", nil, "USA", 73),
            // Match 64
            ("R. Safiullin", nil, "RUS", 98),
            ("C. Alcaraz", 2, "ESP", 3),
        ]
        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(
                seed: entry.seed, drawPosition: index + 1,
                name: entry.name, country: entry.country, rank: entry.rank
            )
        }
    }

    // MARK: - 2026 US Open WTA Women's Singles

    private static func usOpen2026WTA() -> [TennisBracketPlayer] {
        // Draw positions 1-128 from the Nothing Major bracket pool JSON,
        // paired as matchups: 1v2, 3v4, … 127v128. Country/rank enriched
        // from ESPN rankings at build time; qualifiers outside the top
        // 150 carry rank 0 (rendered without a rank badge).
        let drawEntries: [(name: String, seed: Int?, country: String, rank: Int)] = [
            // Match 1
            ("A. Sabalenka", 1, "BLR", 1),
            ("C. Osorio", nil, "COL", 58),
            // Match 2
            ("R. Zarazua", nil, "MEX", 71),
            ("P. Iatcenko", nil, "", 0),
            // Match 3
            ("A. Ito", nil, "", 0),
            ("O. Selekhmeteva", nil, "ESP", 93),
            // Match 4
            ("K. Rakhimova", nil, "UZB", 88),
            ("B. Krejcikova", 27, "CZE", 28),
            // Match 5
            ("M. Chalwinska", 20, "", 0),
            ("T. Townsend", nil, "USA", 95),
            // Match 6
            ("T. Preston", nil, "AUS", 100),
            ("A. Parks", nil, "USA", 89),
            // Match 7
            ("H. Vandewinkel", nil, "BEL", 77),
            ("K. Pliskova", nil, "CZE", 56),
            // Match 8
            ("D. Snigur", nil, "UKR", 44),
            ("D. Shnaider", 15, "RUS", 16),
            // Match 9
            ("M. Kostyuk", 11, "UKR", 11),
            ("S. Hunter", nil, "", 0),
            // Match 10
            ("S. Stephens", nil, "", 0),
            ("C. Tauson", nil, "DEN", 42),
            // Match 11
            ("K. Birrell", nil, "AUS", 69),
            ("P. Marcinko", nil, "CRO", 73),
            // Match 12
            ("M. Kessler", nil, "USA", 65),
            ("E. Alexandrova", 18, "RUS", 19),
            // Match 13
            ("A. Li", 29, "USA", 30),
            ("A. Ruzic", nil, "CRO", 81),
            // Match 14
            ("T. Gibson", nil, "AUS", 61),
            ("D. Vekic", nil, "CRO", 36),
            // Match 15
            ("E. Kalieva", nil, "USA", 115),
            ("L. Tararudee", nil, "THA", 72),
            // Match 16
            ("K. Volynets", nil, "USA", 91),
            ("L. Noskova", 6, "CZE", 6),
            // Match 17
            ("J. Pegula", 3, "USA", 3),
            ("E. Ruse", nil, "ROM", 63),
            // Match 18
            ("V. Williams", nil, "", 0),
            ("S. Kenin", nil, "USA", 110),
            // Match 19
            ("M. Sawangkaew", nil, "THA", 97),
            ("P. Udvardy", nil, "HUN", 76),
            // Match 20
            ("S. Zhang", nil, "", 0),
            ("L. Fernandez", 31, "CAN", 32),
            // Match 21
            ("J. Paolini", 19, "ITA", 20),
            ("V. Erjavec", nil, "SLO", 106),
            // Match 22
            ("L. Stefanini", nil, "ITA", 119),
            ("D. Yastremska", nil, "UKR", 112),
            // Match 23
            ("V. Golubic", nil, "SUI", 55),
            ("D. Parry", nil, "FRA", 50),
            // Match 24
            ("J. Grabher", nil, "AUT", 114),
            ("S. Cirstea", 16, "ROM", 17),
            // Match 25
            ("E. Svitolina", 9, "UKR", 9),
            ("S. Sierra", nil, "ARG", 87),
            // Match 26
            ("M. Joint", nil, "AUS", 75),
            ("L. Samsonova", nil, "RUS", 45),
            // Match 27
            ("E. Arango", nil, "COL", 84),
            ("X. Wang", nil, "", 0),
            // Match 28
            ("A. Blinkova", nil, "RUS", 94),
            ("A. Kalinskaya", 21, "RUS", 22),
            // Match 29
            ("E. Navarro", 26, "USA", 27),
            ("L. Boisson", nil, "", 0),
            // Match 30
            ("A. Koevermans", nil, "", 0),
            ("C. McNally", nil, "USA", 64),
            // Match 31
            ("C. Lee", nil, "USA", 143),
            ("K. Boulter", nil, "GBR", 60),
            // Match 32
            ("S. Kraus", nil, "AUT", 86),
            ("K. Muchova", 7, "CZE", 7),
            // Match 33
            ("M. Andreeva", 5, "RUS", 5),
            ("J. Tjen", nil, "INA", 35),
            // Match 34
            ("G. Knutson", nil, "", 0),
            ("E. Lys", nil, "GER", 98),
            // Match 35
            ("N. Bartunkova", nil, "CZE", 38),
            ("M. Sherif Ahmed Abdelaz", nil, "", 0),
            // Match 36
            ("T. Maria", nil, "GER", 79),
            ("J. Ostapenko", 30, "LAT", 31),
            // Match 37
            ("A. Potapova", 24, "AUT", 25),
            ("T. Valentova", nil, "CZE", 57),
            // Match 38
            ("A. Rus", nil, "", 0),
            ("L. Jeanjean", nil, "FRA", 127),
            // Match 39
            ("L. Tagger", nil, "AUT", 48),
            ("T. Korpatsch", nil, "GER", 47),
            // Match 40
            ("A. Krueger", nil, "USA", 62),
            ("A. Anisimova", 10, "USA", 10),
            // Match 41
            ("I. Jovic", 14, "USA", 14),
            ("M. Frech", nil, "POL", 37),
            // Match 42
            ("M. Linette", nil, "POL", 78),
            ("F. Jones", nil, "GBR", 104),
            // Match 43
            ("O. Oliynykova", nil, "UKR", 46),
            ("R. Brantmeier", nil, "", 0),
            // Match 44
            ("M. Stoiana", nil, "USA", 122),
            ("A. Eala", 17, "PHI", 18),
            // Match 45
            ("S. Bejlek", 28, "CZE", 29),
            ("C. Bucsa", nil, "ESP", 40),
            // Match 46
            ("A. Kalinina", nil, "UKR", 49),
            ("H. Sakatsume", nil, "JPN", 144),
            // Match 47
            ("D. Kasatkina", nil, "AUS", 59),
            ("P. Badosa", nil, "ESP", 83),
            // Match 48
            ("Z. Sonmez", nil, "TUR", 52),
            ("C. Gauff", 4, "USA", 4),
            // Match 49
            ("I. Swiatek", 8, "POL", 8),
            ("X. Wang", nil, "", 0),
            // Match 50
            ("N. Podorska", nil, "", 0),
            ("S. Waltert", nil, "SUI", 85),
            // Match 51
            ("H. Dart", nil, "GBR", 131),
            ("P. Stearns", nil, "USA", 54),
            // Match 52
            ("E. Jacquemot", nil, "FRA", 113),
            ("M. Bouzkova", 25, "CZE", 26),
            // Match 53
            ("M. Keys", 22, "USA", 23),
            ("A. Korneeva", nil, "RUS", 67),
            // Match 54
            ("L. Havlickova", nil, "", 0),
            ("A. Bondar", nil, "HUN", 70),
            // Match 55
            ("Q. Zheng", nil, "", 0),
            ("K. Liutova", nil, "RUS", 125),
            // Match 56
            ("Y. Putintseva", nil, "KAZ", 80),
            ("B. Bencic", 12, "SUI", 12),
            // Match 57
            ("N. Osaka", 13, "JPN", 13),
            ("A. Zakharova", nil, "RUS", 101),
            // Match 58
            ("E. Cocciaretto", nil, "ITA", 66),
            ("K. Siniakova", nil, "CZE", 39),
            // Match 59
            ("T. Zidansek", nil, "SLO", 146),
            ("M. Timofeeva", nil, "UZB", 92),
            // Match 60
            ("K. Quevedo", nil, "ESP", 107),
            ("E. Mertens", 23, "BEL", 24),
            // Match 61
            ("M. Sakkari", 32, "GRE", 33),
            ("R. Montgomery", nil, "", 0),
            // Match 62
            ("Y. Starodubtseva", nil, "UKR", 74),
            ("E. Seidel", nil, "GER", 124),
            // Match 63
            ("D. Vidmanova", nil, "CZE", 90),
            ("J. Bouzas Maneiro", nil, "ESP", 105),
            // Match 64
            ("T. Frodin", nil, "", 0),
            ("E. Rybakina", 2, "KAZ", 2),
        ]
        return drawEntries.enumerated().map { index, entry in
            TennisBracketPlayer(
                seed: entry.seed, drawPosition: index + 1,
                name: entry.name, country: entry.country, rank: entry.rank
            )
        }
    }

}

// MARK: - ESPN Draw Fetcher

struct ESPNTennisDrawFetcher: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    /// Fetch the 128-player main draw from ESPN's bracket page HTML.
    /// Parses player names, seeds, countries, and draw positions from the rendered bracket.
    func fetchDraw(grandSlam: GrandSlam, drawType: DrawType) async -> [TennisBracketPlayer] {
        let bracketPath: String
        switch grandSlam {
        case .australianOpen: bracketPath = "australian-open"
        case .frenchOpen: bracketPath = "french-open"
        case .wimbledon: bracketPath = "wimbledon"
        case .usOpen: bracketPath = "us-open"
        }

        let urlString: String
        switch drawType {
        case .atp:
            urlString = "https://www.espn.com/tennis/\(bracketPath)/bracket"
        case .wta:
            urlString = "https://www.espn.com/tennis/\(bracketPath)/bracket/_/type/wta"
        }

        guard let url = URL(string: urlString) else { return [] }

        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await session.data(for: request)
            guard let html = String(data: data, encoding: .utf8) else { return [] }

            return parseDrawFromHTML(html: html)
        } catch {
            print("[TennisDraw] Error fetching bracket page: \(error)")
            return []
        }
    }

    /// Parse the ESPN bracket HTML to extract draw positions 1-128.
    /// ESPN renders first-round matchups in draw order. We extract player names,
    /// seeds, and country abbreviations from the bracket markup.
    private func parseDrawFromHTML(html: String) -> [TennisBracketPlayer] {
        var players: [TennisBracketPlayer] = []
        var seenNames = Set<String>()

        // ESPN bracket uses "Bracket__Match" containers with two competitors per match.
        // Each competitor has a name, seed badge, and country flag/abbrev.
        // We'll extract using regex patterns on the HTML.

        // Pattern 1: Extract competitor data blocks — look for player name + seed + country
        // ESPN uses patterns like: data-competitor-id, athlete display name, seed, flag

        // Strategy: Find all first-round matchup blocks, extract the two players from each.
        // ESPN renders R1 matchups first in the bracket, with 64 matches (128 competitors).

        // Look for competitor entries in the bracket HTML
        // ESPN format: class="Bracket__Competitor" with nested name and seed info

        // Try multiple extraction patterns
        let extracted = extractPlayersFromBracketHTML(html)
        if extracted.count >= 128 {
            return Array(extracted.prefix(128))
        }

        // Fallback: simpler regex-based extraction
        // ESPN bracket HTML typically has patterns like:
        // <span class="...truncate...">[seed] PlayerName</span>
        // and country info nearby

        // Extract all player name instances with optional seed prefix
        let namePattern = #"class=\"[^\"]*truncate[^\"]*\"[^>]*>(?:\s*<[^>]+>)*\s*(?:\[(\d+)\]\s*)?([A-Z][a-zÀ-ÿ\-']+(?:\s+[A-Za-zÀ-ÿ\-']+)+)"#
        if let regex = try? NSRegularExpression(pattern: namePattern, options: []) {
            let range = NSRange(html.startIndex..., in: html)
            let matches = regex.matches(in: html, options: [], range: range)

            for match in matches {
                var seed: Int? = nil
                if let seedRange = Range(match.range(at: 1), in: html) {
                    seed = Int(html[seedRange])
                }
                if let nameRange = Range(match.range(at: 2), in: html) {
                    let name = String(html[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let normalized = TennisBracketEngine.normalizedName(name)
                    if !seenNames.contains(normalized) {
                        seenNames.insert(normalized)
                        let position = players.count + 1
                        players.append(TennisBracketPlayer(
                            seed: seed,
                            drawPosition: position,
                            name: name,
                            country: "---",
                            rank: seed ?? (position + 32)
                        ))
                    }
                }
                if players.count >= 128 { break }
            }
        }

        if players.count >= 128 {
            return Array(players.prefix(128))
        }

        print("[TennisDraw] Extracted \(players.count) players from HTML (need 128)")
        return players
    }

    /// More structured extraction from ESPN bracket HTML.
    private func extractPlayersFromBracketHTML(_ html: String) -> [TennisBracketPlayer] {
        var players: [TennisBracketPlayer] = []
        var seenNames = Set<String>()

        // ESPN's bracket page embeds data in __espnfitt__ or window.__espnfitt__ JSON
        // Try to extract structured data first
        if let jsonStart = html.range(of: "\"competitors\":[{"),
           let jsonData = extractJSONArray(from: html, startingNear: jsonStart.lowerBound) {
            // Parse competitor objects
            for item in jsonData {
                guard let name = item["displayName"] as? String ?? item["name"] as? String else { continue }
                let normalized = TennisBracketEngine.normalizedName(name)
                guard !seenNames.contains(normalized) else { continue }
                seenNames.insert(normalized)

                let seed = item["seed"] as? Int ?? (item["seed"] as? String).flatMap { Int($0) }
                let country = item["country"] as? String ?? item["flag"] as? String ?? "---"
                let rank = item["rank"] as? Int ?? seed ?? (players.count + 33)

                players.append(TennisBracketPlayer(
                    seed: seed,
                    drawPosition: players.count + 1,
                    name: name,
                    country: country,
                    rank: rank
                ))

                if players.count >= 128 { break }
            }
        }

        return players
    }

    /// Try to extract a JSON array from HTML near a given position.
    private func extractJSONArray(from html: String, startingNear: String.Index) -> [[String: Any]]? {
        // Find the nearest '[' before or after the position
        let searchRange = html.index(startingNear, offsetBy: -100, limitedBy: html.startIndex) ?? html.startIndex
        let substring = html[searchRange...]
        guard let bracketStart = substring.firstIndex(of: "[") else { return nil }

        var depth = 0
        var bracketEnd: String.Index?
        var idx = bracketStart
        while idx < html.endIndex {
            let char = html[idx]
            if char == "[" { depth += 1 }
            if char == "]" { depth -= 1 }
            if depth == 0 { bracketEnd = idx; break }
            idx = html.index(after: idx)
        }

        guard let end = bracketEnd else { return nil }
        let jsonStr = String(html[bracketStart...end])
        guard let data = jsonStr.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return parsed
    }
}

// MARK: - Bot Bracket Generator

nonisolated struct TennisBracketBotDrafter {

    /// Off-main-actor bot generation: 999 brackets × 127 picks each is a
    /// visible main-thread stall when a field regenerates mid-session.
    @concurrent static func generateBotEntriesAsync(
        draw: [TennisBracketPlayer],
        grandSlam: GrandSlam,
        count: Int,
        tournamentID: String
    ) async -> [TennisBracketEntry] {
        generateBotEntries(draw: draw, grandSlam: grandSlam, count: count, tournamentID: tournamentID)
    }

    enum BotPersonality: CaseIterable {
        case chalkPicker
        case upsetHunter
        case darkHorse
        case balanced
        case homeAdvantage

        var noiseMultiplier: Double {
            switch self {
            case .chalkPicker: return 0.10
            case .upsetHunter: return 0.40
            case .darkHorse: return 0.25
            case .balanced: return 0.20
            case .homeAdvantage: return 0.25
            }
        }
    }

    static let botNames = [
        "AceServe", "BreakPoint", "NetRusher", "BaselinePro", "GrandSlamFan",
        "TennisGuru", "VolleyKing", "DropShotPro", "MatchPoint", "SetPoint",
        "TieBreaker", "DoubleFault", "TopSpin", "SliceServe", "ClayKing",
        "GrassCourtPro", "HardCourtHero", "RallyMaster", "ServiceAce", "CourtCraft",
        "Forecaster", "BracketBoss", "SlamPicker", "DeuceDropper", "WildCard",
        "Qualifier", "SeedBuster", "ChampPick", "DrawMaster", "GameSetMatch",
        "LobShot", "PassingShot", "BackhandAce", "ForehandKing", "PointBuilder",
        "ReturnAce", "SmashHit", "BallBasher", "SpinDoctor", "CourtMaster",
        "NetWinner", "LinePainter", "AngleFinder", "PowerServe", "TennisBrain"
    ]

    /// Generate bot entries with varied bracket picks.
    static func generateBotEntries(
        draw: [TennisBracketPlayer],
        grandSlam: GrandSlam,
        count: Int = 999,
        tournamentID: String = ""
    ) -> [TennisBracketEntry] {
        guard draw.count == 128 else { return [] }

        var entries: [TennisBracketEntry] = []
        let personalities = BotPersonality.allCases

        for i in 0..<count {
            let personality = personalities[i % personalities.count]
            // Append the bot index (1-based) to every name so 999 bots all
            // have unique handles. The previous formula reused the same
            // `baseName` for all 5 personality variants of the same name
            // slot, producing 5 identical "AceServe" rows in the leaderboard.
            let baseName = botNames[i % botNames.count]
            let botName = "\(baseName)\(i + 1)"

            // Seeded RNG keyed on (tournamentID, botIndex) makes picks
            // deterministic across regenerations. Without this, every
            // call to `generateBotPicks` used the global random source
            // and produced a fresh set of picks — so any path that
            // re-generated bots (insert failed silently, server fetch
            // returned <500 rows, stale-cache guard tripped, etc.)
            // shuffled the leaderboard between views even when the
            // user's score and the underlying draw hadn't changed.
            var rng = TennisBracketBotDrafter.makeSeededRNG(
                tournamentID: tournamentID, botIndex: i
            )
            guard let picks = generateBotPicks(
                draw: draw, personality: personality,
                grandSlam: grandSlam, rng: &rng
            ) else { continue }

            entries.append(TennisBracketEntry(
                id: UUID(),
                tournamentID: "",  // set by caller
                userID: nil,
                entryName: botName,
                picks: picks,
                totalPoints: 0,
                rank: 0,
                isBot: true,
                isCurrentUser: false
            ))
        }

        return entries
    }

    /// Generate a full 127-pick bracket for one bot.
    /// Splitmix64 — a small, fast, deterministic PRNG suitable for
    /// reproducible bot generation. Keyed off (tournamentID, botIndex)
    /// so any regeneration produces identical picks.
    struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func makeSeededRNG(tournamentID: String, botIndex: Int) -> SeededRNG {
        // FNV-1a hash of "<tournamentID>#<index>" to seed the PRNG.
        var hash: UInt64 = 0xCBF29CE484222325
        let prime: UInt64 = 0x100000001B3
        for byte in tournamentID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        hash ^= UInt64(bitPattern: Int64(botIndex))
        hash = hash &* prime
        return SeededRNG(state: hash == 0 ? 0xDEADBEEF : hash)
    }

    private static func generateBotPicks(
        draw: [TennisBracketPlayer],
        personality: BotPersonality,
        grandSlam: GrandSlam,
        rng: inout SeededRNG
    ) -> [String: String]? {
        guard draw.count == 128 else { return nil }

        let sorted = draw.sorted { $0.drawPosition < $1.drawPosition }
        var picks: [String: String] = [:]

        // R1: simulate each of 64 matches
        var r1Winners: [Int: TennisBracketPlayer] = [:]  // match number → winner
        for matchNum in 1...64 {
            let p1 = sorted[(matchNum - 1) * 2]
            let p2 = sorted[(matchNum - 1) * 2 + 1]
            let prob = winProbability(player1: p1, player2: p2, personality: personality, grandSlam: grandSlam, rng: &rng)
            let winner = Double.random(in: 0...1, using: &rng) < prob ? p1 : p2
            let slot = TennisBracketEngine.matchSlot(round: "R1", matchNumber: matchNum)
            picks[slot] = winner.name
            r1Winners[matchNum] = winner
        }

        // Subsequent rounds
        var prevWinners = r1Winners
        for roundIndex in 1..<TennisBracketEngine.rounds.count {
            let round = TennisBracketEngine.rounds[roundIndex]
            let matchCount = TennisBracketEngine.matchesPerRound[roundIndex]
            var currentWinners: [Int: TennisBracketPlayer] = [:]

            for matchNum in 1...matchCount {
                let src1 = matchNum * 2 - 1
                let src2 = matchNum * 2
                guard let p1 = prevWinners[src1], let p2 = prevWinners[src2] else { continue }

                let prob = winProbability(player1: p1, player2: p2, personality: personality, grandSlam: grandSlam, rng: &rng)
                let winner = Double.random(in: 0...1, using: &rng) < prob ? p1 : p2
                let slot = TennisBracketEngine.matchSlot(round: round, matchNumber: matchNum)
                picks[slot] = winner.name
                currentWinners[matchNum] = winner
            }

            prevWinners = currentWinners
        }

        return picks.count == TennisBracketEngine.totalPicks ? picks : nil
    }

    /// Probability that player1 wins, adjusted for personality.
    private static func winProbability(
        player1: TennisBracketPlayer,
        player2: TennisBracketPlayer,
        personality: BotPersonality,
        grandSlam: GrandSlam,
        rng: inout SeededRNG
    ) -> Double {
        // rank <= 0 is the "no ranking found" sentinel from draw enrichment
        // (qualifiers outside the top ~150). max(1, rank) turned it into
        // rank 1 — tied with the world #1 — so bots crowned random
        // qualifiers champion (J. Kennedy winning the US Open). Unranked
        // players are longshots: use their seed if somehow seeded, else 150.
        func effectiveRank(_ p: TennisBracketPlayer) -> Double {
            if p.rank > 0 { return Double(p.rank) }
            if let seed = p.seed { return Double(seed) }
            return 150
        }
        let rank1 = effectiveRank(player1)
        let rank2 = effectiveRank(player2)
        let rankGap = abs(rank1 - rank2)
        let total = rank1 + rank2
        // Higher rank number = worse player, so rank2/total favors player1 when rank2 > rank1
        var prob = rank2 / total

        // Personality noise
        let noise = Double.random(in: -personality.noiseMultiplier...personality.noiseMultiplier, using: &rng)

        switch personality {
        case .upsetHunter:
            // Mildly flatten — still favor the chalk, just less strongly
            prob = 0.5 + (prob - 0.5) * 0.75 + noise
        case .chalkPicker:
            prob = 0.5 + (prob - 0.5) * 1.5 + noise
        case .homeAdvantage:
            prob += noise
            if player1.country == grandSlam.hostCountry { prob += 0.06 }
            if player2.country == grandSlam.hostCountry { prob -= 0.06 }
        default:
            prob += noise
        }

        // Chalk floor: top seeds against unseeded long-shots almost never lose early rounds.
        // Tennis Grand Slam R1/R2 upsets of #1-4 seeds vs. rank >30 are extremely rare.
        let topSeed1 = (player1.seed ?? 99) <= 4
        let topSeed2 = (player2.seed ?? 99) <= 4
        if topSeed1 && !topSeed2 && rank2 > 30 { prob = max(prob, 0.93) }
        if topSeed2 && !topSeed1 && rank1 > 30 { prob = min(prob, 0.07) }

        // Generic large-rank-gap floor: a 40+ rank delta almost always wins.
        if rankGap > 40 {
            if rank1 < rank2 { prob = max(prob, 0.85) } else { prob = min(prob, 0.15) }
        }

        return max(0.05, min(0.95, prob))
    }
}
