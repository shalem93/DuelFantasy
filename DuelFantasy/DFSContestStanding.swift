import Foundation

/// Rank is the horizontal axis: last place is left, first place is right.
/// Score spacing is misleading in a tightly clustered field (1,940th can
/// still have two thirds of the leader's points).
struct DFSContestRankPosition: Equatable {
    let rank: Int?
    let entryCount: Int
    let cutoffRank: Int?

    init(rank: Int?, entryCount: Int) {
        self.entryCount = entryCount
        self.rank = rank.flatMap { entryCount >= 2 && (1...entryCount).contains($0) ? $0 : nil }
        cutoffRank = entryCount >= 2 ? (1...entryCount).last {
            DFSEngine.rrDelta(forRank: $0, entryCount: entryCount) > 0
        } : nil
    }

    var rankFraction: Double? { rank.map(fraction) }
    var cutoffFraction: Double? { cutoffRank.map(fraction) }

    /// A valid saved rank can show its RR tier while score comparisons load.
    /// Prefer the pooled tie amount only when it matches this rank and field.
    func rrDelta(comparison: DFSContestPayoutPosition?) -> Int? {
        guard let rank else { return nil }
        if let comparison, comparison.rank == rank, comparison.entryCount == entryCount {
            return comparison.rrDelta
        }
        return DFSEngine.rrDelta(forRank: rank, entryCount: entryCount)
    }

    private func fraction(_ rank: Int) -> Double {
        Double(entryCount - rank) / Double(entryCount - 1)
    }
}

/// A point-in-time comparison to the actual RR table, not a projection.
struct DFSContestPayoutPosition: Equatable {
    let score: Double
    let rank: Int
    let cutoffRank: Int
    let cutoffScore: Double
    let rrDelta: Int
    let tieCount: Int
    let entryCount: Int

    var isPlacing: Bool { rrDelta > 0 }
    var margin: Double { score - cutoffScore }
    var isTiedAtLine: Bool { tieCount > 1 && abs(margin) < 0.000_001 }

    init?(score: Double, fieldScores: [Double], entryCount: Int) {
        // Partial fields, unscored fields, and an entry from a different
        // snapshot must not advertise a payout or a misleading #1 rank.
        guard entryCount >= 2, fieldScores.count == entryCount, score.isFinite,
              fieldScores.allSatisfy(\.isFinite), fieldScores.contains(where: { $0 != 0 }),
              fieldScores.contains(score),
              let lastPaid = (1...entryCount).last(where: { DFSEngine.rrDelta(forRank: $0, entryCount: entryCount) > 0 }) else { return nil }
        let sorted = fieldScores.sorted(by: >)
        self.score = score
        rank = fieldScores.filter { $0 > score }.count + 1
        tieCount = fieldScores.filter { $0 == score }.count
        cutoffRank = lastPaid
        cutoffScore = sorted[lastPaid - 1]
        rrDelta = DFSEngine.pooledRRDelta(tiedRank: rank, tieCount: tieCount, entryCount: entryCount)
        self.entryCount = entryCount
    }
}

/// DraftKings' live time-remaining stat: player minutes remaining (PMR) in
/// timed sports, player innings remaining (PIR) in MLB. Every rostered player
/// counts their own game's regulation time, whether or not they're on the
/// floor: a game yet to start counts in full, a final counts zero, and
/// overtime counts only its clock.
nonisolated enum DFSTimeRemaining {
    struct Rules: Equatable {
        let unit: String
        let periods: Int
        /// Minutes per period (one inning per MLB "period").
        let periodLength: Double
        let overtimeLength: Double
        var fullGame: Double { Double(periods) * periodLength }
    }

    struct Total: Equatable {
        let value: Double
        let unit: String
        var capacity: Double? = nil
        var fractionRemaining: Double? {
            guard let capacity, capacity.isFinite, capacity > 0, value.isFinite else { return nil }
            return min(1, max(0, value / capacity))
        }
        var label: String { "\(Int(value.rounded())) \(unit)" }
        var accessibilityLabel: String {
            "\(Int(value.rounded())) player \(unit == "PIR" ? "innings" : unit == "holes" ? "holes" : "minutes") remaining"
        }
    }

    /// Golf, UFC and NASCAR have no per-player clock to count down.
    static func rules(sport: String) -> Rules? {
        switch sport.uppercased() {
        case "NBA": return Rules(unit: "PMR", periods: 4, periodLength: 12, overtimeLength: 5)
        case "WNBA": return Rules(unit: "PMR", periods: 4, periodLength: 10, overtimeLength: 5)
        case "NCAAM": return Rules(unit: "PMR", periods: 2, periodLength: 20, overtimeLength: 5)
        case "NFL": return Rules(unit: "PMR", periods: 4, periodLength: 15, overtimeLength: 10)
        // College overtime is untimed possessions.
        case "CFB": return Rules(unit: "PMR", periods: 4, periodLength: 15, overtimeLength: 0)
        case "NHL": return Rules(unit: "PMR", periods: 3, periodLength: 20, overtimeLength: 5)
        case "EPL", "UCL", "WC": return Rules(unit: "PMR", periods: 2, periodLength: 45, overtimeLength: 0)
        case "MLB": return Rules(unit: "PIR", periods: 9, periodLength: 1, overtimeLength: 0)
        default: return nil
        }
    }

    /// One player's remaining time; nil when their game's state is unknown.
    static func remaining(rules: Rules, state: String?, info: DFSGameLiveInfo?) -> Double? {
        if info?.isPostponed == true { return 0 }
        switch state {
        case "pre": return rules.fullGame
        case "post": return 0
        case "in": break
        default: return nil
        }
        guard let info else { return nil }
        let period = max(1, info.period)
        if rules.unit == "PIR" {
            // Top of the 3rd leaves 7 innings; the bottom half leaves 6.5.
            let half = info.inningHalf ?? "Top"
            let played = Double(period - 1) + (half == "Top" ? 0 : half == "End" ? 1 : 0.5)
            return max(0, rules.fullGame - played)
        }
        if info.sportType == "soccer" {
            // Soccer clocks count up ("67'", "45'+2'"); extra time is past regulation.
            guard period <= rules.periods else { return 0 }
            guard let elapsed = leadingNumber(info.clock) else { return nil }
            return max(0, rules.fullGame - elapsed)
        }
        if period > rules.periods, rules.overtimeLength == 0 { return 0 }
        guard let parsedClock = clockMinutes(info.clock) else { return nil }
        let clock = min(parsedClock, period > rules.periods ? rules.overtimeLength : rules.periodLength)
        guard period <= rules.periods else { return clock }
        return Double(rules.periods - period) * rules.periodLength + clock
    }

    /// Lineup total; nil unless every player's game state is known, so a
    /// player we can't place never quietly drops out of the count.
    static func total(sport: String, games: [(state: String?, info: DFSGameLiveInfo?)]) -> Total? {
        guard let rules = rules(sport: sport), !games.isEmpty else { return nil }
        var sum = 0.0
        for game in games {
            guard let value = remaining(rules: rules, state: game.state, info: game.info) else { return nil }
            sum += value
        }
        return Total(value: sum, unit: rules.unit, capacity: Double(games.count) * rules.fullGame)
    }

    /// "4:22" → 4.37 minutes; ESPN's final minute reads "34.5" (seconds).
    static func clockMinutes(_ clock: String) -> Double? {
        let parts = clock.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]),
           m.isFinite, s.isFinite, m >= 0, s >= 0, s < 60 { return m + s / 60 }
        if parts.count == 1, let s = Double(parts[0]), s.isFinite, s >= 0 { return s / 60 }
        return nil
    }

    private static func leadingNumber(_ text: String) -> Double? {
        Double(text.prefix { $0.isNumber })
    }
}

struct DFSEntryTimeLabel: Equatable {
    let text: String
    let isLive: Bool
    var remaining: DFSTimeRemaining.Total? = nil
}

struct DFSContestPlayerPreview: Identifiable {
    enum State { case live, upcoming, final, unknown }
    let id: String
    let name: String
    let team: String
    let position: String
    let points: Double?
    let isMVP: Bool
    let state: State
}

struct DFSActiveContestSnapshot {
    let title: String
    let format: String
    let lineupNumber: Int
    let entryCount: Int
    let score: Double?
    let rank: Int?
    let players: [DFSContestPlayerPreview]
    let payout: DFSContestPayoutPosition?
    var identity: String = ""
    var game: DFSGameSummary? = nil
    var timeRemaining: DFSTimeRemaining.Total? = nil
    /// Every game in this contest, including games absent from this entry.
    /// A missing state prevents us from claiming the slate has finished.
    var slateGameStates: [String?] = []

    var liveCount: Int { players.filter { $0.state == .live }.count }
    var upcomingCount: Int { players.filter { $0.state == .upcoming }.count }
    var finalCount: Int { players.filter { $0.state == .final }.count }
    var isUpcoming: Bool = false
    var isLive: Bool { !isUpcoming && (slateGameStates.contains("in") || liveCount > 0) }
    var status: String {
        if isUpcoming { return "UPCOMING" }
        if isLive { return "LIVE" }
        return !slateGameStates.isEmpty && slateGameStates.allSatisfy { $0 == "post" } ? "FINALIZING" : "IN PROGRESS"
    }
    var progress: String {
        if let timeRemaining { return timeRemaining.label }
        return [(liveCount, "live"), (upcomingCount, "to start"), (finalCount, "final")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }
    var progressAccessibilityLabel: String { timeRemaining?.accessibilityLabel ?? progress }
}

extension DFSViewModel {
    /// The lobby needs one row per submitted entry, including every lineup
    /// belonging to this account. Omitting lineup 2+ leaves their graphs blank.
    static func preCachedFieldEntries(_ entries: [DFSEntryRecord], userID: String, profileNames: [String: String]) -> [DFSFieldEntry] {
        let names = Dictionary(profileNames.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        return entries.map { entry in
            let isMe = entry.userID.lowercased() == userID.lowercased()
            let name = names[entry.userID.lowercased()] ?? "User \(entry.userID.prefix(6))"
            return DFSFieldEntry(id: UUID(uuidString: entry.id) ?? UUID(), name: name,
                playerIDs: entry.lineupPlayerIDs, isCurrentUser: isMe, isRealUser: true, realUserID: entry.userID)
        }
    }

    private func contestGameStates(for tournament: DFSTournament) -> [String?] {
        func state(_ id: String) -> String? {
            liveGameInfo[id]?.state ?? slateGames.first { $0.id == id }?.state ?? upcomingContestGames[id]?.state
        }
        if tournament.isSingleGame {
            return singleGameID(for: tournament).map { [state($0)] } ?? []
        }
        if let ids = tournament.windowGameIDs {
            // Do not drop an expected game just because its feed is missing.
            return ids.map(state)
        }
        // An entered contest may outlive the loaded fantasy day. Tomorrow's
        // completed games are never evidence that this contest has finished.
        let games = Self.embeddedSlateDay(from: tournament.id) == nil
            ? slateGames : SoccerContestScope.slateGames(for: tournament, in: slateGames)
        if tournament.tournamentType == .evening {
            let ids = Set(eveningPlayers.compactMap(\.gameID))
            return games.filter { ids.contains($0.id) }.map { state($0.id) }
        }
        return games.map { state($0.id) }
    }

    func activeContestSnapshot(tournament: DFSTournament, lineupNumber: Int, savedEntry: DFSEntryRecord? = nil) -> DFSActiveContestSnapshot {
        let entry = savedEntry ?? entryRecord(for: tournament.id, lineupNumber: lineupNumber)
        let singleGame = singleGameID(for: tournament)
        let scope: Set<String>?
        if let singleGame { scope = [singleGame] }
        else if let window = tournament.windowGameIDs { scope = Set(window) }
        else if !slateGames.isEmpty, let day = Self.embeddedSlateDay(from: tournament.id) {
            scope = Set(slateGames.filter { DFSSlateDateScope.slateDay($0.startTime) == day }.map(\.id))
        } else { scope = nil } // Unknown schedule/event-based sports retain known metadata.
        let current = ((singleGame.flatMap { singleGamePlayers[$0] } ?? []) + players)
            .filter { scope?.contains($0.gameID ?? "") ?? true }
        let saved = userID.flatMap { submittedPlayerStore.players(userID: $0, tournamentID: tournament.id) } ?? [:]
        let pool = Dictionary((current + saved.values.map(\.player))
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let upcoming = !isTournamentLocked(tournament)
        let hasCurrentScores = !upcoming && livePointsBelongToSlate(ofParentTournamentID: tournament.id)
        var games: [(state: String?, info: DFSGameLiveInfo?)] = []
        let previews: [DFSContestPlayerPreview] = (entry?.lineupPlayerIDs ?? []).enumerated().map { index, id in
            let player = pool[id]
            let gameID = singleGame ?? player?.gameID
            let gameState = gameID.flatMap { gid in liveGameInfo[gid]?.state ?? slateGames.first(where: { $0.id == gid })?.state ?? upcomingContestGames[gid]?.state }
            games.append((gameState, gameID.flatMap { liveGameInfo[$0] }))
            let golf = sport == "PGA" ? livePlayerStats[id]?.golfProgress : nil
            let terminalGolfer = golf?.eventID == gameID && golf?.isTerminal == true
            let status: DFSContestPlayerPreview.State = terminalGolfer ? .final : gameState == "in" ? .live : gameState == "post" ? .final : gameState == "pre" ? .upcoming : .unknown
            let mvp = tournament.isSingleGame && index == 0
            let rawPoints = hasCurrentScores ? livePlayerPoints[id] : nil
            let points = rawPoints ?? (status == .upcoming ? 0 : nil)
            let savedName = entry?.lineupPlayerNames.flatMap { index < $0.count ? $0[index] : nil }
            return DFSContestPlayerPreview(id: id, name: player?.name ?? savedName ?? decodedStubName(for: id) ?? "Player",
                team: player?.team ?? "", position: player?.position ?? "", points: points.map { $0 * (mvp ? 1.5 : 1) },
                isMVP: mvp, state: status)
        }
        let rows = entry.map { standingRows(for: tournament.id, entry: $0) }
        let liveTotal = !previews.isEmpty && previews.allSatisfy { $0.points != nil }
            ? previews.reduce(0) { $0 + ($1.points ?? 0) } : nil
        let score = liveTotal ?? rows?.own?.points ?? entry?.lineupTotalPoints
        // Compare scores from the same complete field snapshot. Player updates
        // can arrive first; that must not erase the last valid payout position.
        let payout = rows.flatMap { rows -> DFSContestPayoutPosition? in
            guard let own = rows.own,
                  Self.rankIsMeaningful(rows.field, userTotal: own.points, entryCount: tournament.entryCount) else { return nil }
            if own.points == 0, liveTotal == nil, rows.field.contains(where: { $0.points > 0 }) { return nil }
            return DFSContestPayoutPosition(score: own.points, fieldScores: rows.field.map(\.points), entryCount: tournament.entryCount)
        }
        let fieldUnscored = rows?.field.isEmpty == false && rows?.field.allSatisfy { $0.points == 0 } == true
        let rank = fieldUnscored ? nil : payout?.rank ?? cachedLiveRanks["\(tournament.id)-\(lineupNumber)"]
        let size: String = tournament.entryCount == 2 ? "H2H" : tournament.entryCount == 2000 ? "2K" : "\(tournament.entryCount)-Man"
        let slate = tournament.isSingleGame ? "Single game" : tournament.tournamentType == .evening
            ? (DFSTournamentType.windowLabel(for: tournament.id) ?? "Main slate") : "Main slate"
        return DFSActiveContestSnapshot(title: tournament.title, format: "\(size) · \(slate)", lineupNumber: lineupNumber,
            entryCount: tournament.entryCount, score: score, rank: rank, players: previews, payout: payout,
            identity: "\(entry?.userID ?? userID ?? ""):\(tournament.id):\(entry?.id ?? String(lineupNumber))",
            game: gameSummary(for: tournament), timeRemaining: sport == "PGA" && hasCurrentScores
                ? pgaHolesRemaining(playerIDs: entry?.lineupPlayerIDs ?? [], tournamentID: tournament.id)
                : DFSTimeRemaining.total(sport: sport, games: games),
            slateGameStates: contestGameStates(for: tournament), isUpcoming: upcoming)
    }
}

/// Retain a complete field comparison through partial refreshes, scoped to one
/// account, contest, and entry. Never borrow another lineup's payout position.
struct DFSContestPayoutCache {
    private var identity: String?
    private var position: DFSContestPayoutPosition?

    func value(for identity: String) -> DFSContestPayoutPosition? {
        self.identity == identity ? position : nil
    }

    mutating func update(identity: String, position: DFSContestPayoutPosition?) {
        if self.identity != identity { self.position = nil }
        self.identity = identity
        if let position { self.position = position }
    }
}
