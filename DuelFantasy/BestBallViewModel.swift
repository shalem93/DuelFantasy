import Foundation
import SwiftUI
import UserNotifications

/// Local notifications for scheduled Best Ball drafts. There is no push
/// server — each member's own device schedules reminders whenever their
/// league list loads, so anyone who has opened the app since the draft
/// was scheduled gets "5 minutes" and "starting now" alerts even with
/// the app closed.
enum BestBallDraftNotifier {
    private static let idPrefix = "bestball-draft-"

    static func syncScheduledDraftNotifications(leagues: [BestBallLeague]) {
        let center = UNUserNotificationCenter.current()
        let upcoming = leagues.filter {
            $0.status == "open" && ($0.draftStartTime ?? .distantPast) > Date()
        }
        center.getPendingNotificationRequests { pending in
            // Drop reminders for drafts that started, were unscheduled,
            // or whose league the user left.
            let wantedIDs = Set(upcoming.flatMap {
                ["\(idPrefix)\($0.id)-5m", "\(idPrefix)\($0.id)-now"]
            })
            let stale = pending.map(\.identifier)
                .filter { $0.hasPrefix(idPrefix) && !wantedIDs.contains($0) }
            if !stale.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: stale)
            }
            guard !upcoming.isEmpty else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return }
                for league in upcoming {
                    guard let start = league.draftStartTime else { continue }
                    schedule(
                        id: "\(idPrefix)\(league.id)-5m",
                        title: "Draft starts in 5 minutes",
                        body: "\"\(league.title)\" — get in the lobby!",
                        at: start.addingTimeInterval(-300)
                    )
                    schedule(
                        id: "\(idPrefix)\(league.id)-now",
                        title: "Your draft is starting!",
                        body: "\"\(league.title)\" is drafting now.",
                        at: start
                    )
                }
            }
        }
    }

    private static func schedule(id: String, title: String, body: String, at date: Date) {
        guard date > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, date.timeIntervalSinceNow), repeats: false
        )
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        )
    }
}

/// Lightweight matchup summary for the league list cards.
struct LeagueMatchupPreview {
    let myName: String
    let opponentName: String
    var myScore: Double
    var opponentScore: Double
    var myGamesPlayed: Int
    var opponentGamesPlayed: Int
    let week: Int
    /// "3-2" style H2H records from standings (nil pre-season).
    var myRecord: String? = nil
    var opponentRecord: String? = nil
    /// "4th/16" style standings (nil pre-season).
    var myStanding: String? = nil
    var opponentStanding: String? = nil
    var opponentMemberID: String? = nil
    var scoringWeeks: ClosedRange<Int>? = nil
}

/// "1st", "2nd", "3rd", "4th"… for standings display.
func bestBallOrdinal(_ n: Int) -> String {
    let suffix: String
    switch n % 100 {
    case 11, 12, 13: suffix = "th"
    default:
        switch n % 10 {
        case 1: suffix = "st"
        case 2: suffix = "nd"
        case 3: suffix = "rd"
        default: suffix = "th"
        }
    }
    return "\(n)\(suffix)"
}

@MainActor
@Observable
final class BestBallViewModel {
    // MARK: - State
    var openLeagues: [BestBallLeague] = []
    var myLeagues: [BestBallLeague] = []
    var myMemberships: [BestBallMemberRecord] = []
    var leagueMemberCounts: [String: Int] = [:]
    var wonLeagueIDs: Set<String> = []
    var leagueMatchupPreviews: [String: LeagueMatchupPreview] = [:]
    /// Sum of the user's fantasy RR ledger (entry fees + payouts).
    var fantasyLedgerDelta: Int = 0
    /// Settled Tiers/Bracket results (rank, points, RR) for the Profile
    /// tab's Fantasy Results list. Built during reconcileFantasyLedger.
    var fantasyPastRows: [DFSResult] = []
    var isLoading: Bool = false
    var isStartingDraft: Bool = false
    var error: String?

    // League Detail
    var currentLeague: BestBallLeague?
    var currentMembers: [BestBallMember] = []
    var draftState: BestBallDraftState?
    var availablePlayers: [BestBallPlayer] = []
    var isDraftPolling: Bool = false
    /// NFL team abbreviation -> bye week for the current season.
    var nflByeWeeks: [String: Int] = [:]
    var cfbByeWeeks: [String: [Int]] = [:]

    // Standings & Scoring
    var weeklyScores: [BestBallWeeklyScore] = []
    var standings: [BestBallStanding] = []
    var playoffRecords: [String: BestBallPlayoffRecord] = [:]
    var playoffSnapshot: BestBallPlayoffSnapshot? {
        guard let league = currentLeague, league.hasPlayoffs else { return nil }
        return BestBallPlayoffs.snapshot(league: league, members: currentMembers, scores: weeklyScores,
                                        saved: playoffRecords[league.id])
    }

    @ObservationIgnored private var playoffRefreshInFlight: Set<String> = []
    @ObservationIgnored private var playoffRefreshedAt: [String: Date] = [:]

    /// The bracket has its own live refresh: a previously selected regular-season
    /// week must not stop playoff cards from following the actual calendar week.
    /// These are provisional presentation totals; only the existing final-week
    /// scorer and server can advance a round or award RR.
    func refreshPlayoffPresentation(now: Date = Date(), force: Bool = false) async {
        guard let league = currentLeague, league.hasPlayoffs, league.status == "active",
              let draft = draftState, draft.league.id == league.id, currentMembers.count >= 4 else { return }
        let week = BestBallSeasonHelper.weekNumber(for: league.sport, on: now)
        let end = BestBallPlayoffFormat(teams: currentMembers.count).regularSeasonEnd(totalWeeks: league.totalWeeks)
        guard week > end, week <= league.totalWeeks,
              let range = leagueWeekRange(league, week: week), now >= range.start else { return }
        let key = "\(league.id)|\(week)|\(league.scorerVersion)"
        guard !playoffRefreshInFlight.contains(key) else { return }
        if !force, let last = playoffRefreshedAt[key], now.timeIntervalSince(last) < 25 { return }
        let existing = weeklyScores.filter { $0.leagueID == league.id && $0.week == week }
        if Set(existing.map(\.memberID)) == Set(currentMembers.map(\.id)), existing.allSatisfy(\.isFinal) { return }
        playoffRefreshInFlight.insert(key)
        defer { playoffRefreshInFlight.remove(key) }
        guard let result = try? await scoringProvider.scoring(for: league).fetchWeeklyAllPlayerStats(
            sport: league.sport, weekStartDate: range.start, weekEndDate: range.end,
            restrictToPlayerIDs: Set(draft.picks.map(\.playerID))),
              result.isComplete, !result.playerPoints.isEmpty, !Task.isCancelled,
              currentLeague?.id == league.id, currentLeague?.status == "active",
              currentLeague?.scorerVersion == league.scorerVersion else { return }
        playoffRefreshedAt[key] = now
        for member in currentMembers {
            let roster = draft.roster(for: member.id)
            let ids = Set(roster.map(\.playerID))
            let old = weeklyScores.first { $0.leagueID == league.id && $0.memberID == member.id && $0.week == week }
            guard old?.isFinal != true else { continue }
            let fresh = result.playerPoints.filter { ids.contains($0.key) }
            guard !fresh.isEmpty else { continue }
            // An omitted athlete is not a confirmed zero. Retain known points.
            let points = (old?.playerPoints ?? [:]).merging(fresh) { _, new in new }
            let stats = (old?.playerStats ?? [:]).merging(result.playerStats.filter { ids.contains($0.key) }) { _, new in new }
            let effective = league.isDingersOnly ? stats.mapValues { $0["HR"] ?? 0 } : points
            let (total, starters) = bestBallPresentationTotal(effective, roster: roster, league: league)
            // Legacy totals without player detail cannot be safely reconstructed
            // from a subset of the roster. Preserve them until all rows arrive.
            if let old, old.playerPoints.isEmpty, fresh.count < ids.count, total < old.totalPoints { continue }
            let row = BestBallWeeklyScore(id: old?.id ?? "playoff-live-\(member.id)-\(week)",
                leagueID: league.id, memberID: member.id, week: week, totalPoints: total,
                scoringPlayerIDs: starters, playerPoints: effective, playerStats: stats,
                opponentMemberID: old?.opponentMemberID, matchupResult: "pending", isFinal: false)
            weeklyScores.removeAll { $0.leagueID == league.id && $0.memberID == member.id && $0.week == week }
            weeklyScores.append(row)
        }
        if selectedWeek == week { loadMatchupsForWeek(week: week, league: league) }
    }

    // Week navigation & Matchups
    var selectedWeek: Int = 1
    var currentWeekMatchups: [BestBallMatchup] = []
    var myMatchup: BestBallMatchup?
    var dailyScores: [BestBallDailyScore] = []

    // Read-only matchup presentation, scoped to this league/week.
    var matchupFixtures: [BBMatchupFixture] = []
    var matchupProjections: [String: Double] = [:]
    var matchupPresentationKey: String?
    @ObservationIgnored private var matchupBaselineFetchedAt: Date?
    @ObservationIgnored private var matchupRefreshKey: String?
    @ObservationIgnored private var matchupRefreshedAt: Date?

    var matchupContextKey: String {
        "\(currentLeague?.id ?? "")|\(selectedWeek)|\(currentLeague?.scorerVersion ?? 0)"
    }

    func fixtures(for pick: BestBallPick, week: Int, day: Date? = nil) -> [BBMatchupFixture] {
        guard week == selectedWeek, matchupPresentationKey == matchupContextKey else { return [] }
        return matchupFixtures.filter {
            BestBallForecast.teamKey($0.team) == BestBallForecast.teamKey(pick.playerTeam)
                && (day == nil || Calendar.current.isDate(BestBallSeasonHelper.fantasyDay(for: $0.start), inSameDayAs: day!))
        }
    }

    func matchupFixture(for pick: BestBallPick, week: Int) -> BBMatchupFixture? {
        let games = fixtures(for: pick, week: week)
        return games.first { $0.state == "in" } ?? games.first { $0.state == "pre" } ?? games.last
    }

    func playerForecast(_ pick: BestBallPick, memberID: String, week: Int, day: Date? = nil) -> BBPlayerForecast? {
        guard let league = currentLeague, !league.isDingersOnly,
              matchupPresentationKey == matchupContextKey, week == selectedWeek else { return nil }
        let actual: Double?
        if let day {
            actual = dailyScores.first { $0.leagueID == league.id && $0.memberID == memberID && $0.week == week && Calendar.current.isDate($0.gameDate, inSameDayAs: day) }?.playerPoints[pick.playerID]
        } else {
            actual = weeklyScores.first { $0.leagueID == league.id && $0.memberID == memberID && $0.week == week }?.playerPoints[pick.playerID]
        }
        return BestBallForecast.player(baseline: matchupProjections[pick.playerID], actual: actual,
                                       games: fixtures(for: pick, week: week, day: day), sport: league.sport)
    }

    /// Optimize estimated end-of-week points with the league's real slot rules.
    /// Never sum the bench into a team projection or replace earned points.
    func teamForecast(memberID: String, week: Int) -> (points: Double, live: Bool)? {
        guard let league = currentLeague, !league.isDingersOnly,
              ["NFL", "NBA"].contains(league.sport), week == selectedWeek,
              matchupPresentationKey == matchupContextKey,
              let roster = draftState?.roster(for: memberID), !roster.isEmpty else { return nil }
        let score = weeklyScores.first { $0.leagueID == league.id && $0.memberID == memberID && $0.week == week }
        var points: [String: Double] = [:]
        var hasRemaining = false
        var live = false
        for pick in roster {
            let games = fixtures(for: pick, week: week)
            if games.isEmpty { points[pick.playerID] = score?.playerPoints[pick.playerID] ?? 0; continue }
            if games.allSatisfy({ $0.state == "post" }) {
                guard let actual = score?.playerPoints[pick.playerID] else { return nil }
                points[pick.playerID] = actual
                live = true
            } else {
                guard let forecast = playerForecast(pick, memberID: memberID, week: week) else { return nil }
                points[pick.playerID] = forecast.expectedTotal
                hasRemaining = true
                live = live || forecast.isLive
            }
        }
        guard hasRemaining else { return nil }
        return (bestBallPresentationTotal(points, roster: roster, league: league).0, live)
    }

    private func bestBallPresentationTotal(_ points: [String: Double], roster: [BestBallPick], league: BestBallLeague) -> (Double, [String]) {
        BestBallScoringEngine.bestBallScore(
            playerPoints: points, playerPositions: Dictionary(roster.map { ($0.playerID, $0.playerPosition) }, uniquingKeysWith: { a, _ in a }),
            sport: league.sport, scoringSlots: league.scoringSlots, pitcherSlots: league.pitcherSlots,
            batterSlots: league.batterSlots, scoringMode: league.scoringMode,
            nflQB: league.nflQbStarters, nflRB: league.nflRbStarters, nflWR: league.nflWrStarters,
            nflTE: league.nflTeStarters, nflFLEX: league.nflFlexStarters, nflSFLEX: league.nflSflexStarters,
            eplGK: league.eplGkStarters ?? 1, eplDEF: league.eplDefStarters ?? 3, eplMID: league.eplMidStarters ?? 4,
            eplFWD: league.eplFwdStarters ?? 2, eplFLEX: league.eplFlexStarters ?? 1, league: league)
    }

    /// Called while Matchup/My Team is visible. One bulk box-score fetch for
    /// the whole roster pool; no server writes or settlement side effects.
    func refreshMatchupPresentation() async {
        guard let league = currentLeague, let draft = draftState, !league.isDingersOnly,
              let range = leagueWeekRange(league, week: selectedWeek) else { return }
        let key = matchupContextKey
        let week = selectedWeek
        if matchupPresentationKey != key {
            matchupFixtures = []; matchupProjections = [:]
            matchupPresentationKey = nil; matchupBaselineFetchedAt = nil
        }
        if matchupPresentationKey == key, matchupRefreshKey == key, let date = matchupRefreshedAt, Date().timeIntervalSince(date) < 45 { return }
        matchupRefreshKey = key; matchupRefreshedAt = Date()
        let year = league.sport == "NBA"
            ? Calendar.current.component(.year, from: range.start) + (Calendar.current.component(.month, from: range.start) >= 7 ? 1 : 0)
            : (Int(league.season.prefix(4)) ?? Calendar.current.component(.year, from: range.start))
        let needsBaseline = matchupBaselineFetchedAt.map { Date().timeIntervalSince($0) >= 900 } ?? true
        async let schedule = BestBallForecastProvider.fixtures(sport: league.sport, start: range.start, end: range.end)
        let table = needsBaseline ? await BestBallForecastProvider.shared.projections(sport: league.sport, season: year, week: week, dk: league.usesDKScoring) : nil
        let games = await schedule
        guard !Task.isCancelled, matchupContextKey == key else { return }
        if let games {
            matchupFixtures = games
            matchupPresentationKey = key
        }
        if let table {
            matchupProjections = Dictionary(draft.picks.compactMap { pick in table.points(for: pick).map { (pick.playerID, $0) } }, uniquingKeysWith: { a, _ in a })
            matchupBaselineFetchedAt = Date()
        }
        guard league.status == "active", week == BestBallSeasonHelper.currentWeekNumber(for: league.sport) else { return }
        guard let result = try? await scoringProvider.scoring(for: league).fetchWeeklyAllPlayerStats(
            sport: league.sport, weekStartDate: range.start, weekEndDate: range.end,
            restrictToPlayerIDs: Set(draft.picks.map(\.playerID))),
              result.isComplete, !result.playerPoints.isEmpty,
              !Task.isCancelled, matchupContextKey == key else { return }
        for member in currentMembers {
            let roster = draft.roster(for: member.id)
            let ids = Set(roster.map(\.playerID))
            let old = weeklyScores.first { $0.leagueID == league.id && $0.memberID == member.id && $0.week == week }
            // A missing player row is not proof of zero. Retain known scores
            // if an upstream response temporarily omits a game or athlete.
            let points = (old?.playerPoints ?? [:]).merging(result.playerPoints.filter { ids.contains($0.key) }) { _, fresh in fresh }
            let stats = (old?.playerStats ?? [:]).merging(result.playerStats.filter { ids.contains($0.key) }) { _, fresh in fresh }
            let (total, starters) = bestBallPresentationTotal(points, roster: roster, league: league)
            let row = BestBallWeeklyScore(id: old?.id ?? "live-\(member.id)-\(week)", leagueID: league.id, memberID: member.id,
                week: week, totalPoints: total, scoringPlayerIDs: starters, playerPoints: points,
                playerStats: stats, opponentMemberID: old?.opponentMemberID,
                matchupResult: old?.matchupResult)
            weeklyScores.removeAll { $0.leagueID == league.id && $0.memberID == member.id && $0.week == week }
            weeklyScores.append(row)
            for (dateKey, dailyPoints) in result.dailyBreakdown {
                let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd"
                guard let date = formatter.date(from: dateKey) else { continue }
                dailyScores.removeAll { $0.leagueID == league.id && $0.memberID == member.id && $0.week == week && Calendar.current.isDate($0.gameDate, inSameDayAs: date) }
                dailyScores.append(BestBallDailyScore(id: "live-\(member.id)-\(dateKey)", leagueID: league.id, memberID: member.id,
                    week: week, gameDate: date, playerPoints: dailyPoints.filter { ids.contains($0.key) },
                    playerStats: (result.dailyStats[dateKey] ?? [:]).filter { ids.contains($0.key) }))
            }
        }
        loadMatchupsForWeek(week: week, league: league)
    }

    // Date navigation for Team view
    var selectedDate: Date = BestBallSeasonHelper.fantasyDay()

    /// Today (by the 4 AM rollover) when it falls in the selected week,
    /// otherwise the week's first day. Comparing the raw clock against the
    /// week's end put Sunday evening, and 12:30 AM Monday, past week 1, so
    /// the team view opened on Tuesday.
    func resetSelectedDate() {
        guard let league = currentLeague else { return }
        let (weekStart, weekEnd) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: selectedWeek)
        let today = BestBallSeasonHelper.fantasyDay()
        selectedDate = today >= weekStart && today <= weekEnd ? today : weekStart
    }

    /// All dates in the current selected week (Mon-Sun or Thu-Mon)
    var weekDates: [Date] {
        guard let league = currentLeague else { return [] }
        let (start, end) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: selectedWeek)
        let calendar = Calendar.current
        var dates: [Date] = []
        var current = start
        while current <= end {
            dates.append(current)
            current = calendar.date(byAdding: .day, value: 1, to: current) ?? current
        }
        return dates
    }

    /// Player points for the selected date for a given member
    func dailyPlayerPoints(for memberID: String) -> [String: Double] {
        let dateKey = formattedDate(selectedDate)
        return dailyScores
            .first(where: { $0.leagueID == currentLeague?.id && $0.memberID == memberID && $0.week == selectedWeek && formattedDate($0.gameDate) == dateKey })?
            .playerPoints ?? [:]
    }

    /// Player stats for the selected date for a given member
    func dailyPlayerStats(for memberID: String) -> [String: [String: Double]] {
        let dateKey = formattedDate(selectedDate)
        return dailyScores
            .first(where: { $0.leagueID == currentLeague?.id && $0.memberID == memberID && $0.week == selectedWeek && formattedDate($0.gameDate) == dateKey })?
            .playerStats ?? [:]
    }

    func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    // Catch-up progress
    var catchUpProgress: String = ""

    // Live scoring
    var isLivePolling: Bool = false
    private var livePollTask: Task<Void, Never>?

    // Filters
    var sportFilter: String? = nil

    // Auth (synced from ContentView)
    var userID: String?
    var accessToken: String?
    var profileName: String = ""

    // MARK: - Providers
    private let playerProvider: BestBallPlayerProvider
    private let scoringProvider: BestBallWeeklyScoringProvider

    // Draft queue: player ids the user has starred to draft next, in
    // priority order. Lives on the VM (not the view) so backing out of
    // the draft screen doesn't lose it; auto-pick drafts from it first.
    var draftQueue: [String] = []

    /// "sport|cfbPool" of the currently loaded availablePlayers, so
    /// switching leagues with different pools refetches.
    private var availablePlayersKey: String?

    // MARK: - League leaders

    /// One row of the Leaders tab: season fantasy points for every player
    /// in the league's pool, owned or not.
    struct LeagueLeader: Identifiable, Equatable {
        let id: String            // player ID
        let name: String
        let team: String
        let position: String
        let points: Double
        let ownerMemberID: String?
        let ownerName: String?    // nil = free agent
    }
    var leagueLeaders: [LeagueLeader] = []
    var isLoadingLeaders = false
    var leadersThroughWeek: Int = 0
    private var leadersLoadedAt: Date? = nil
    private var leadersLoadedKey: String? = nil
    /// Per-week all-player points, cached for the session once a week is
    /// over (a CFB week is ~70 box scores — never refetch a finished one).
    private var leadersWeekPointsCache: [String: [String: Double]] = [:]

    /// Season totals for every scored player in the league's sport, with
    /// the owning team overlaid from the draft picks. Same per-player
    /// scoring the weekly rows use (one provider), so an owned player's
    /// number here matches their roster line.
    func loadLeagueLeaders(leagueID: String, force: Bool = false) async {
        guard let league = currentLeague, let state = draftState, !isLoadingLeaders else { return }
        let realWeek = max(1, min(BestBallSeasonHelper.currentWeekNumber(for: league.sport), league.totalWeeks))
        let key = "\(leagueID)|\(realWeek)"
        if !force, leadersLoadedKey == key, let at = leadersLoadedAt,
           Date().timeIntervalSince(at) < 120, !leagueLeaders.isEmpty { return }
        isLoadingLeaders = true
        defer { isLoadingLeaders = false }

        // Names/teams/positions come from the sport's player pool (free
        // agents aren't in any pick). Load it if the draft screen never did.
        let poolKey = "\(league.sport)|\(league.cfbPool ?? "all")"
        if availablePlayers.isEmpty || availablePlayersKey != poolKey {
            let players = (try? await playerProvider.fetchPlayers(sport: league.sport, cfbPool: league.cfbPool)) ?? []
            if !players.isEmpty {
                availablePlayers = players
                availablePlayersKey = poolKey
            }
        }

        // Finished weeks are persisted on disk (a CFB week is ~70 box
        // scores, ~30MB): every cold open used to refetch the whole season
        // one week at a time, so a week-5 Leaders tab sat loading for
        // minutes. Only weeks not cached yet are fetched (one at a time —
        // a CFB week of summaries is heavy and the tab has hit jetsam before).
        let dingers = league.isDingersOnly
        let scorer = scoringProvider.scoring(for: league)
        func diskKey(_ cacheKey: String) -> String {
            "bb_leaders_week_v2_" + cacheKey.replacingOccurrences(of: "|", with: "_") + (dingers ? "_hr" : "")
        }
        var perWeek: [Int: [String: Double]] = [:]
        var toFetch: [(week: Int, start: Date, end: Date, over: Bool)] = []
        for week in 1...realWeek {
            let cacheKey = "\(poolKey)|\(week)\(league.usesDKScoring ? "|dk" : "")"
            let (start, end) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: week)
            let weekIsOver = Date() > end.addingTimeInterval(24 * 3600)
            if weekIsOver {
                if let mem = leadersWeekPointsCache[cacheKey] { perWeek[week] = mem; continue }
                let blob = FileBlobStore.shared.load(key: diskKey(cacheKey))
                if !blob.isEmpty, let disk = try? JSONDecoder().decode([String: Double].self, from: blob), !disk.isEmpty {
                    leadersWeekPointsCache[cacheKey] = disk
                    perWeek[week] = disk
                    continue
                }
            }
            toFetch.append((week, start, end, weekIsOver))
        }
        var index = 0
        while index < toFetch.count {
            let batch = Array(toFetch[index..<min(index + 1, toFetch.count)])
            index += 1
            let fetched: [(Int, [String: Double])] = await withTaskGroup(of: (Int, [String: Double]).self) { group in
                for item in batch {
                    group.addTask {
                        let result = try? await scorer.fetchWeeklyAllPlayerStats(
                            sport: league.sport, weekStartDate: item.start, weekEndDate: item.end, restrictToPlayerIDs: nil
                        )
                        let pts: [String: Double] = dingers
                            ? (result?.playerStats.mapValues { $0["HR"] ?? 0 } ?? [:])
                            : (result?.playerPoints ?? [:])
                        return (item.week, pts)
                    }
                }
                var out: [(Int, [String: Double])] = []
                for await r in group { out.append(r) }
                return out
            }
            if Task.isCancelled { return }
            for (week, pts) in fetched {
                let cacheKey = "\(poolKey)|\(week)\(league.usesDKScoring ? "|dk" : "")"
                if !pts.isEmpty {
                    perWeek[week] = pts
                    leadersWeekPointsCache[cacheKey] = pts
                    if toFetch.first(where: { $0.week == week })?.over == true,
                       let data = try? JSONEncoder().encode(pts) {
                        FileBlobStore.shared.save(key: diskKey(cacheKey), data: data)
                    }
                } else if let last = leadersWeekPointsCache[cacheKey] {
                    // ESPN hiccup (or a cancelled pull-to-refresh): keep the
                    // last good week rather than wiping the board.
                    perWeek[week] = last
                }
            }
        }
        var totals: [String: Double] = [:]
        for (_, pts) in perWeek { for (pid, p) in pts { totals[pid, default: 0] += p } }
        if Task.isCancelled { return }

        let memberName = Dictionary(currentMembers.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        var pickByPlayer: [String: BestBallPick] = [:]
        for pick in state.picks { pickByPlayer[pick.playerID] = pick }
        let poolByID = Dictionary(availablePlayers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var rows: [LeagueLeader] = []
        rows.reserveCapacity(totals.count)
        for (pid, pts) in totals where pts > 0 {
            let pool = poolByID[pid]
            let pick = pickByPlayer[pid]
            guard let name = pool?.name ?? pick?.playerName else { continue }
            rows.append(LeagueLeader(
                id: pid,
                name: name,
                team: pool?.team ?? pick?.playerTeam ?? "",
                position: pool?.position ?? pick?.playerPosition ?? "",
                points: (pts * 10).rounded() / 10,
                ownerMemberID: pick?.memberID,
                ownerName: pick.flatMap { memberName[$0.memberID] }
            ))
        }
        rows.sort { $0.points != $1.points ? $0.points > $1.points : $0.name < $1.name }
        // Never replace a populated board with an empty one — a failed
        // refresh should leave the previous leaders on screen.
        if rows.isEmpty, !leagueLeaders.isEmpty { return }
        leagueLeaders = Array(rows.prefix(500))
        leadersThroughWeek = realWeek
        leadersLoadedAt = Date()
        leadersLoadedKey = key
    }

    // Draft polling
    private var draftPollTask: Task<Void, Never>?
    /// Wall-clock of the last observed pick landing (or the drafting state
    /// first appearing). Drives the multi-device failover ladder that keeps
    /// a draft moving when the host's app is backgrounded, and the pick
    /// countdown in the draft view — deriving the clock from this instead
    /// of view-local state means backing out and re-entering the draft
    /// doesn't restart the timer.
    private(set) var lastPickActivityAt = Date()
    private var lastObservedPickCount = -1

    var isSubmittingPick = false
    var isSavingDraftPreferences = false
    private var isPreparingDraft = false
    private var draftBoardLeagueID: String?
    private var preferenceTask: Task<Void, Never>?

    var isDraftAutoPick: Bool {
        currentMembers.first(where: { $0.userID == userID })?.autoPick ?? false
    }

    var pickClockStart: Date {
        let start = draftState?.picks.map(\.pickedAt).max() ?? currentLeague?.draftStartTime ?? lastPickActivityAt
        return max(start, currentLeague?.draftStartTime ?? start)
    }

    func draftSecondsRemaining(at now: Date = Date()) -> Int {
        let deadline = currentLeague?.draftPickDeadline ?? pickClockStart.addingTimeInterval(30)
        return max(0, min(30, Int(ceil(deadline.timeIntervalSince(now)))))
    }

    func saveDraftPreferences(autoPick: Bool? = nil) async {
        guard let league = currentLeague, league.status == "drafting", league.draftAutomationEnabled,
              let token = accessToken, currentMembers.contains(where: { $0.userID == userID }) else { return }
        let desiredAuto = autoPick
        let queue = draftQueue
        // Serialize requests so a queue update cannot undo a later Auto-pick toggle.
        let previous = preferenceTask
        let task = Task { @MainActor in
            await previous?.value
            isSavingDraftPreferences = true
            defer { isSavingDraftPreferences = false }
            do {
                try await SupabaseService.shared.setBestBallDraftPreferences(leagueID: league.id,
                    autoPick: desiredAuto, queue: queue, accessToken: token)
                if let desiredAuto, currentLeague?.id == league.id,
                   let index = currentMembers.firstIndex(where: { $0.userID == userID }) {
                    currentMembers[index].autoPick = desiredAuto
                }
            } catch {
                self.error = "Couldn't save draft preferences. Your 30-second clock still runs. \(error.localizedDescription)"
            }
        }
        preferenceTask = task
        await task.value
    }

    /// False while the in-draft pre-pick countdown is still running.
    var draftHasOpened: Bool {
        guard let opens = currentLeague?.draftStartTime else { return true }
        return Date() >= opens
    }

    init(
        playerProvider: BestBallPlayerProvider? = nil,
        scoringProvider: BestBallWeeklyScoringProvider? = nil
    ) {
        self.playerProvider = playerProvider ?? ESPNBestBallPlayerProvider()
        self.scoringProvider = scoringProvider ?? ESPNBestBallWeeklyScoringProvider()
    }

    // MARK: - Browse Leagues

    func loadOpenLeagues() async {
        guard let token = accessToken else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let records = try await SupabaseService.shared.fetchOpenLeagues(sport: sportFilter, accessToken: token)
            openLeagues = records.map { $0.toModel() }.filter { Self.isLeagueOpenForJoining($0) }
            // Fetch actual member counts from the members table
            let leagueIDs = openLeagues.map { $0.id }
            if !leagueIDs.isEmpty {
                let counts = try await SupabaseService.shared.fetchMemberCounts(leagueIDs: leagueIDs, accessToken: token)
                leagueMemberCounts.merge(counts) { _, new in new }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var myLeaguesLoadedAt: Date?

    /// Reload My Leagues when the list is empty OR stale — the old
    /// empty-only guard meant a partial/failed load could freeze a wrong
    /// list for the whole session.
    private var livePreviewRefreshedAt: [String: Date] = [:]

    /// Live scores for the hub's matchup cards. The previews are built from
    /// the persisted weekly scores, which only update when someone opens
    /// the league (refreshLiveScores) — so a card read 88.5 vs 100.3 while
    /// the league view, opened a moment later, showed 121.7 vs 95.4. During
    /// a live week, score my matchup's two rosters directly, update the
    /// card, and persist the totals so every device's card agrees.
    /// `force` skips the 2-minute per-league throttle (pull to refresh).
    func refreshLivePreviews(force: Bool = false) async {
        guard let token = accessToken else { return }
        // In parallel: one league's slow week (a CFB Saturday's box scores)
        // held every card after it in the list on its old score.
        let leagueIDs = myLeagues.filter { $0.status == "active" }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in leagueIDs {
                group.addTask { await self.refreshLivePreview(leagueID: id, force: force, token: token) }
            }
        }
    }

    private func playoffPreview(league: BestBallLeague, memberID: String, week: Int, token: String) async -> LeagueMatchupPreview? {
        guard let members = try? await SupabaseService.shared.fetchLeagueMembers(leagueID: league.id, accessToken: token),
              let records = try? await SupabaseService.shared.fetchWeeklyScores(leagueID: league.id, accessToken: token) else { return nil }
        let saved = (try? await SupabaseService.shared.fetchBestBallPlayoffs(leagueIDs: [league.id], accessToken: token))?.first
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members.map { $0.toModel() },
                                               scores: records.map { $0.toModel() }, saved: saved)
        guard let round = bracket.rounds.first(where: {
            ($0.firstWeek...$0.lastWeek).contains(week) && ($0.member1ID == memberID || $0.member2ID == memberID)
        }), let a = round.member1ID, let b = round.member2ID else { return nil }
        let opponent = a == memberID ? b : a
        var preview = LeagueMatchupPreview(myName: members.first { $0.id == memberID }?.displayName ?? "You",
            opponentName: members.first { $0.id == opponent }?.displayName ?? "Opponent",
            myScore: a == memberID ? round.member1Score : round.member2Score,
            opponentScore: a == memberID ? round.member2Score : round.member1Score,
            myGamesPlayed: 0, opponentGamesPlayed: 0, week: week)
        preview.myRecord = round.title
        preview.opponentMemberID = opponent; preview.scoringWeeks = round.firstWeek...round.lastWeek
        return preview
    }

    private func refreshLivePreview(leagueID: String, force: Bool, token: String) async {
        guard let league = myLeagues.first(where: { $0.id == leagueID }),
              let myMembership = myMemberships.first(where: { $0.leagueId == league.id }) else { return }
        let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
        let week = min(realWeek, league.hasPlayoffs ? league.totalWeeks : league.schedule.count)
        guard week > 0, let preview = leagueMatchupPreviews[league.id], preview.week == week,
              let (start, end) = BestBallSeasonHelper.leagueWeekRange(sport: league.sport, week: week, startDay: league.startDay) else { return }
        let endPlusDay = Calendar.current.date(byAdding: .day, value: 1, to: end) ?? end
        guard Date() >= start, Date() <= endPlusDay else { return }
        if !force, let last = livePreviewRefreshedAt[league.id], Date().timeIntervalSince(last) < 120 { return }
        livePreviewRefreshedAt[league.id] = Date()

        var opponentID = preview.opponentMemberID
        if opponentID == nil, week <= league.schedule.count {
            for pair in league.schedule[week - 1] where pair.count == 2 {
                if pair[0] == myMembership.id { opponentID = pair[1]; break }
                if pair[1] == myMembership.id { opponentID = pair[0]; break }
            }
        }
        if preview.scoringWeeks != nil, opponentID == nil { return }
        var prior: [String: Double] = [:]
        if let series = preview.scoringWeeks, series.lowerBound != series.upperBound,
           let rows = try? await SupabaseService.shared.fetchWeeklyScores(leagueID: league.id, accessToken: token) {
            for row in rows where series.contains(row.week) && row.week != week {
                prior[row.memberId, default: 0] += row.totalPoints
            }
        }
        guard let oppID = opponentID,
              let pickRecords = try? await SupabaseService.shared.fetchDraftPicks(leagueID: league.id, accessToken: token) else { return }
        let picks = pickRecords.map { $0.toModel() }
        var playerPositions: [String: String] = [:]
        for pick in picks { playerPositions[pick.playerID] = pick.playerPosition }

        var totals: [String: (total: Double, games: Int)] = [:]
        for memberID in [myMembership.id, oppID] {
            let ids = picks.filter { $0.memberID == memberID }.map(\.playerID)
            guard !ids.isEmpty,
                  let result = try? await scoringProvider.scoring(for: league).fetchWeeklyPointsWithStats(
                    sport: league.sport, playerIDs: ids, weekStartDate: start, weekEndDate: end
                  ),
                  !result.playerPoints.isEmpty else { continue }
            let effective: [String: Double] = league.isDingersOnly
                ? result.playerStats.mapValues { $0["HR"] ?? 0 }
                : result.playerPoints
            let (total, scoringIDs) = BestBallScoringEngine.bestBallScore(
                playerPoints: effective,
                playerPositions: playerPositions,
                sport: league.sport,
                scoringSlots: league.scoringSlots,
                pitcherSlots: league.pitcherSlots,
                batterSlots: league.batterSlots,
                scoringMode: league.scoringMode,
                nflQB: league.nflQbStarters,
                nflRB: league.nflRbStarters,
                nflWR: league.nflWrStarters,
                nflTE: league.nflTeStarters,
                nflFLEX: league.nflFlexStarters,
                nflSFLEX: league.nflSflexStarters,
                eplGK: league.eplGkStarters ?? 1,
                eplDEF: league.eplDefStarters ?? 3,
                eplMID: league.eplMidStarters ?? 4,
                eplFWD: league.eplFwdStarters ?? 2,
                eplFLEX: league.eplFlexStarters ?? 1,
                league: league
            )
            // A partial pass (a scoreboard day or summary failed) that
            // scores BELOW what's already shown is a subset, not a
            // correction — keep the stored number and don't write it.
            let shown = memberID == myMembership.id
                ? (leagueMatchupPreviews[league.id]?.myScore ?? 0)
                : (leagueMatchupPreviews[league.id]?.opponentScore ?? 0)
            if !result.isComplete, total + (prior[memberID] ?? 0) < shown {
                print("[BestBall] \(league.title) wk\(week): partial fetch scored \(total) < stored \(shown) — keeping stored")
                continue
            }
            totals[memberID] = (total, result.playerPoints.count)
            try? await SupabaseService.shared.upsertWeeklyScore(
                leagueID: league.id, memberID: memberID, week: week,
                totalPoints: total, scoringPlayerIDs: scoringIDs,
                playerPoints: result.playerPoints, playerStats: result.playerStats,
                opponentMemberID: memberID == myMembership.id ? oppID : myMembership.id,
                scorerVersion: league.scorerVersion,
                accessToken: token
            )
        }
        guard var updated = leagueMatchupPreviews[league.id], updated.week == week else { return }
        // Zero-clobber: a fetch that came back empty never wipes a score.
        if let mine = totals[myMembership.id], mine.total > 0 || updated.myScore == 0 {
            updated.myScore = mine.total + (prior[myMembership.id] ?? 0); updated.myGamesPlayed = mine.games
        }
        if let theirs = totals[oppID], theirs.total > 0 || updated.opponentScore == 0 {
            updated.opponentScore = theirs.total + (prior[oppID] ?? 0); updated.opponentGamesPlayed = theirs.games
        }
        leagueMatchupPreviews[league.id] = updated
    }

    func refreshMyLeaguesIfStale(maxAge: TimeInterval = 60) async {
        if myLeagues.isEmpty
            || myLeaguesLoadedAt == nil
            || Date().timeIntervalSince(myLeaguesLoadedAt ?? .distantPast) > maxAge {
            await loadMyLeagues()
        }
    }

    func loadMyLeagues() async {
        guard let uid = userID, let token = accessToken else { return }
        // Keep the EPL matchweek table warm — week windows and "Week N of
        // 38" all read from it (24h-TTL no-op when fresh).
        // AWAITED, not fire-and-forget: every week computation below (matchup
        // previews, current-week resolution) falls back to legacy Mon-Sun
        // weeks when the FPL table isn't cached yet — which scored Chelsea's
        // Monday Aug 24 (GW1) game into "week 2" (legacy week 2 = Aug 24-30).
        await EPLMatchweekProvider.refreshIfStale()
        do {
            let memberships = try await SupabaseService.shared.fetchUserMemberships(userID: uid, accessToken: token)
            myMemberships = memberships
            let leagueIDs = Set(memberships.map { $0.leagueId })
            var fetched: [String: BestBallLeague] = [:]
            await withTaskGroup(of: BestBallLeague?.self) { group in
                for id in leagueIDs {
                    group.addTask {
                        (try? await SupabaseService.shared.fetchLeague(id: id, accessToken: token))?.toModel()
                    }
                }
                for await league in group {
                    if let league { fetched[league.id] = league }
                }
            }
            // A transient per-league fetch failure must NOT drop a league
            // from the list — replacing wholesale with the survivors once
            // left a single league in My Leagues (and the hub only
            // auto-reloads when the list is EMPTY, so it stuck). Keep the
            // previously loaded copy for any membership whose fetch failed.
            let previousByID = Dictionary(myLeagues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var leagues: [BestBallLeague] = []
            for id in leagueIDs {
                if let league = fetched[id] {
                    leagues.append(league)
                } else if let previous = previousByID[id] {
                    leagues.append(previous)
                }
            }
            if leagues.count < leagueIDs.count {
                print("[BestBall] loadMyLeagues resolved \(leagues.count)/\(leagueIDs.count) leagues (\(fetched.count) fresh)")
            }
            myLeagues = leagues.sorted { $0.createdAt > $1.createdAt }
            myLeaguesLoadedAt = Date()
            BestBallDraftNotifier.syncScheduledDraftNotifications(leagues: myLeagues)

            // Check which completed leagues the user won (rank 1)
            let completedIDs = leagues.filter { $0.status == "completed" }.map(\.id)
            var wins: Set<String> = []
            for leagueID in completedIDs {
                guard let myMembership = memberships.first(where: { $0.leagueId == leagueID }) else { continue }
                if let standingRecords = try? await SupabaseService.shared.fetchStandings(leagueID: leagueID, accessToken: token) {
                    let rank1 = standingRecords.first(where: { $0.rank == 1 })
                    if rank1?.memberId == myMembership.id {
                        wins.insert(leagueID)
                    }
                }
            }
            wonLeagueIDs = wins

            // Fetch matchup previews for active H2H leagues
            let activeH2H = leagues.filter { $0.status == "active" && ($0.hasPlayoffs || (!$0.isDingersOnly && !$0.schedule.isEmpty)) }
            var previews: [String: LeagueMatchupPreview] = [:]
            for league in activeH2H {
                guard let myMembership = memberships.first(where: { $0.leagueId == league.id }) else { continue }
                let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
                // Show the CALENDAR week's matchup, not the stored one.
                // `league.currentWeek` only advances when last week's scoring
                // runs (someone opening the league), so the hub card sat on
                // "Wk 1" with week-1 scores after GW2 had already kicked off.
                // The calendar week is what "this week's matchup" means —
                // clamped to the schedule so late-season off-by-ones can't
                // walk past the last week.
                let week = min(realWeek, league.hasPlayoffs ? league.totalWeeks : league.schedule.count)
                guard week > 0 else { continue }
                if league.hasPlayoffs, week > BestBallPlayoffFormat(teams: league.maxMembers).regularSeasonEnd(totalWeeks: league.totalWeeks) {
                    previews[league.id] = await playoffPreview(league: league, memberID: myMembership.id, week: week, token: token)
                    continue
                }

                // Find my matchup pair from the schedule
                guard week <= league.schedule.count else { continue }
                let weekPairs = league.schedule[week - 1]
                var opponentID: String?
                for pair in weekPairs where pair.count == 2 {
                    if pair[0] == myMembership.id {
                        opponentID = pair[1]; break
                    } else if pair[1] == myMembership.id {
                        opponentID = pair[0]; break
                    }
                }
                guard let oppID = opponentID else { continue }

                // Fetch weekly scores for this league+week
                if let scoreRecords = try? await SupabaseService.shared.fetchWeeklyScores(leagueID: league.id, accessToken: token) {
                    // Same trust rule as the league screen: a football row
                    // from a pre-stamp build is double-counted — leave the
                    // card at 0 until refreshLivePreviews rescores it.
                    let isFootball = league.sport == "NFL" || league.sport == "CFB"
                    let scores = scoreRecords.map { $0.toModel() }
                        .filter { !isFootball || $0.isFromCurrentScorer || ($0.playerStats.isEmpty && $0.playerPoints.isEmpty) }
                    let myScore = scores.first(where: { $0.memberID == myMembership.id && $0.week == week })
                    let oppScore = scores.first(where: { $0.memberID == oppID && $0.week == week })

                    // Fetch members for display names
                    let memberRecords = (try? await SupabaseService.shared.fetchLeagueMembers(leagueID: league.id, accessToken: token)) ?? []
                    // A failed/empty members fetch used to render the card as
                    // "You vs Opponent". Fall back to the last pass's names,
                    // then the user's own profile name, before the generic.
                    let previous = leagueMatchupPreviews[league.id]
                    let myName = memberRecords.first(where: { $0.id == myMembership.id })?.displayName
                        ?? previous?.myName
                        ?? (profileName.isEmpty ? "You" : profileName)
                    let oppName = memberRecords.first(where: { $0.id == oppID })?.displayName
                        ?? previous?.opponentName
                        ?? "Opponent"

                    // Records + standing from the standings table ("3-2 · 4th/16").
                    let standingsFetch = try? await SupabaseService.shared.fetchStandings(leagueID: league.id, accessToken: token)
                    let standings = (standingsFetch ?? []).map { $0.toModel() }
                    let myStandingRow = standings.first(where: { $0.memberID == myMembership.id })
                    let oppStandingRow = standings.first(where: { $0.memberID == oppID })
                    let memberCount = max(memberRecords.count, standings.count)

                    var preview = LeagueMatchupPreview(
                        myName: myName,
                        opponentName: oppName,
                        myScore: myScore?.totalPoints ?? 0,
                        opponentScore: oppScore?.totalPoints ?? 0,
                        myGamesPlayed: myScore?.playerPoints.count ?? 0,
                        opponentGamesPlayed: oppScore?.playerPoints.count ?? 0,
                        week: week
                    )
                    if let mine = myStandingRow {
                        preview.myRecord = "\(mine.wins)-\(mine.losses)"
                        if mine.rank > 0, memberCount > 0 {
                            preview.myStanding = "\(bestBallOrdinal(mine.rank))/\(memberCount)"
                        }
                    }
                    if let theirs = oppStandingRow {
                        preview.opponentRecord = "\(theirs.wins)-\(theirs.losses)"
                        if theirs.rank > 0, memberCount > 0 {
                            preview.opponentStanding = "\(bestBallOrdinal(theirs.rank))/\(memberCount)"
                        }
                    }
                    // Failed standings fetch (nil, not genuinely empty):
                    // carry the previous pass's records forward instead of
                    // rendering a record-less card.
                    if standingsFetch == nil, let prev = leagueMatchupPreviews[league.id] {
                        preview.myRecord = preview.myRecord ?? prev.myRecord
                        preview.myStanding = preview.myStanding ?? prev.myStanding
                        preview.opponentRecord = preview.opponentRecord ?? prev.opponentRecord
                        preview.opponentStanding = preview.opponentStanding ?? prev.opponentStanding
                    }
                    // Fresh league (drafted, nothing scored yet — no
                    // standings rows): synthesize 0-0 records and
                    // slot-order ranks from the member list so the card
                    // never renders rank-less.
                    if preview.myRecord == nil || preview.opponentRecord == nil {
                        let ordered = memberRecords.sorted { $0.slotIndex < $1.slotIndex }
                        if preview.myRecord == nil,
                           let idx = ordered.firstIndex(where: { $0.id == myMembership.id }) {
                            preview.myRecord = "0-0"
                            preview.myStanding = "\(bestBallOrdinal(idx + 1))/\(ordered.count)"
                        }
                        if preview.opponentRecord == nil,
                           let idx = ordered.firstIndex(where: { $0.id == oppID }) {
                            preview.opponentRecord = "0-0"
                            preview.opponentStanding = "\(bestBallOrdinal(idx + 1))/\(ordered.count)"
                        }
                    }
                    previews[league.id] = preview
                }
            }
            // MERGE, don't replace: a league whose weekly-scores fetch failed
            // this pass keeps its previous preview — replacing the dict made
            // that league's matchup card vanish until a later pass succeeded.
            for (id, preview) in previews {
                leagueMatchupPreviews[id] = preview
            }

            // Entry fees + payouts (idempotent; see reconcileFantasyLedger)
            await reconcileFantasyLedger(token: token)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Create & Join

    func createLeague(title: String, sport: String, isPrivate: Bool = false, maxMembers: Int = 12, rosterSize: Int = 12, pitcherSlots: Int = 2, batterSlots: Int = 6, scoringMode: BestBallScoringMode = .normal, nflQB: Int = 1, nflRB: Int = 2, nflWR: Int = 2, nflTE: Int = 1, nflFLEX: Int = 2, nflSFLEX: Int = 0, entryFee: Int = 10, nbaPG: Int? = nil, nbaSG: Int? = nil, nbaSF: Int? = nil, nbaPF: Int? = nil, nbaC: Int? = nil, nbaFLEX: Int? = nil, eplGK: Int? = nil, eplDEF: Int? = nil, eplMID: Int? = nil, eplFWD: Int? = nil, eplFLEX: Int? = nil, cfbPool: String? = nil, pickTimerSeconds: Int = 30) async -> BestBallLeague? {
        guard let uid = userID, let token = accessToken else { return nil }
        guard Self.isSportOpenForNewLeagues(sport, teams: maxMembers) else {
            self.error = Self.signupUnavailableReason(sport: sport, teams: maxMembers)
            return nil
        }
        if let reason = entryDenialReason(fee: entryFee, sport: sport) {
            self.error = reason
            return nil
        }
        do {
            let season = BestBallSeasonHelper.currentSeason(sport: sport)
            let record = try await SupabaseService.shared.createLeague(
                title: title, sport: sport, season: season,
                isPrivate: isPrivate, maxMembers: maxMembers, rosterSize: rosterSize,
                pitcherSlots: pitcherSlots, batterSlots: batterSlots,
                scoringMode: scoringMode.rawValue,
                nflQB: nflQB, nflRB: nflRB, nflWR: nflWR, nflTE: nflTE, nflFLEX: nflFLEX, nflSFLEX: nflSFLEX,
                entryFee: entryFee,
                nbaPG: nbaPG, nbaSG: nbaSG, nbaSF: nbaSF, nbaPF: nbaPF, nbaC: nbaC, nbaFLEX: nbaFLEX,
                eplGK: eplGK, eplDEF: eplDEF, eplMID: eplMID, eplFWD: eplFWD, eplFLEX: eplFLEX,
                cfbPool: cfbPool,
                pickTimerSeconds: pickTimerSeconds,
                createdBy: uid, accessToken: token
            )
            var league = record.toModel()

            // Supabase may not have the newer columns yet — ensure the model
            // reflects what the user actually requested so the detail view
            // shows the correct values immediately after creation.
            league.maxMembers = maxMembers
            league.rosterSize = rosterSize
            league.pitcherSlots = pitcherSlots
            league.batterSlots = batterSlots
            league.scoringMode = scoringMode
            league.nflQbStarters = nflQB
            league.nflRbStarters = nflRB
            league.nflWrStarters = nflWR
            league.nflTeStarters = nflTE
            league.nflFlexStarters = nflFLEX
            league.nflSflexStarters = nflSFLEX
            league.entryFee = entryFee
            league.nbaPgStarters = nbaPG
            league.nbaSgStarters = nbaSG
            league.nbaSfStarters = nbaSF
            league.nbaPfStarters = nbaPF
            league.nbaCStarters = nbaC
            league.nbaFlexStarters = nbaFLEX
            league.eplGkStarters = eplGK
            league.eplDefStarters = eplDEF
            league.eplMidStarters = eplMID
            league.eplFwdStarters = eplFWD
            league.eplFlexStarters = eplFLEX
            league.cfbPool = cfbPool
            league.pickTimerSeconds = pickTimerSeconds

            // Cache so the detail view has the correct values right away
            currentLeague = league

            // Auto-join as first member
            _ = try await SupabaseService.shared.joinLeague(
                leagueID: league.id, userID: uid,
                displayName: profileName.isEmpty ? "Player" : profileName,
                slotIndex: 0, accessToken: token
            )

            // Optimistically surface the new league immediately — if the
            // loadMyLeagues refresh below hiccups (it swallows errors),
            // the league otherwise stays invisible until the next full
            // screen load, which reads as "my league vanished" (private
            // leagues especially, since Browse only lists public ones).
            if !myLeagues.contains(where: { $0.id == league.id }) {
                myLeagues.insert(league, at: 0)
            }

            AppAnalytics.track(.bestBallLeagueCreated, [
                "sport": league.sport.lowercased(),
                "entry_fee": league.entryFee,
                "max_members": league.maxMembers,
                "is_private": league.isPrivate
            ])
            await loadOpenLeagues()
            await loadMyLeagues()
            return league
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    // MARK: - Fantasy RR (entry fees)

    static let entryFeeTiers = [10, 20, 50, 100, 250, 500]

    /// How many non-completed leagues a user may hold PER SPORT at each
    /// fee level. Fantasy is a season-long commitment, so the caps step
    /// down as the stakes go up — 500 RR is a one-per-sport flagship.
    static func joinCap(forFee fee: Int) -> Int {
        switch fee {
        case ..<20: return 30
        case ..<50: return 15
        case ..<100: return 10
        case ..<250: return 5
        case ..<500: return 3
        default: return 1
        }
    }

    /// Non-completed leagues the user is in at this fee tier for a sport.
    func activeLeagueCount(atFee fee: Int, sport: String) -> Int {
        myLeagues.filter { $0.entryFee == fee && $0.sport == sport && $0.status != "completed" }.count
    }

    /// Preserve each sport's entry window, with a shared four-week buffer
    /// before playoffs for both public lobbies and invite codes.
    static func isSportJoinable(_ sport: String, teams: Int = 12, totalWeeks: Int? = nil, now: Date = Date()) -> Bool {
        let timing = BestBallPlayoffTiming(sport: sport, teams: teams, totalWeeks: totalWeeks ?? BestBallSeasonHelper.totalWeeks(for: sport))
        guard now < timing.signupClosesOn else { return false }
        return now < BestBallSeasonHelper.joinDeadline(for: sport)
            || BestBallSeasonHelper.midSeasonEntryOpen(for: sport, teams: teams, totalWeeks: totalWeeks, now: now)
    }

    static func isLeagueOpenForJoining(_ league: BestBallLeague, now: Date = Date()) -> Bool {
        league.status == "open" && isSportJoinable(league.sport, teams: league.maxMembers, totalWeeks: league.totalWeeks, now: now)
    }

    static func signupUnavailableReason(sport: String, teams: Int, totalWeeks: Int? = nil, now: Date = Date()) -> String {
        let timing = BestBallPlayoffTiming(sport: sport, teams: teams, totalWeeks: totalWeeks ?? BestBallSeasonHelper.totalWeeks(for: sport))
        if now >= timing.signupClosesOn {
            return "\(sport) signups for \(teams)-team leagues are closed for this season. Signups close four weeks before playoffs."
        }
        if isSportJoinable(sport, teams: teams, totalWeeks: totalWeeks, now: now) {
            return "\(sport) leagues open September 15 — check back closer to the season."
        }
        return "The \(sport) season has already started — this league can no longer be joined."
    }

    /// Whether the sport should be offered for NEW leagues right now.
    /// Joinable is necessary but not sufficient: basketball and hockey
    /// stay hidden until September 15, closer to rosters settling.
    static func isSportOpenForNewLeagues(_ sport: String, teams: Int = 12, now: Date = Date()) -> Bool {
        guard isSportJoinable(sport, teams: teams, now: now) else { return false }
        // NBA/NHL open for drafting from Sep 15 — rosters are set, camps
        // are on, and the user asked to draft ahead of tip-off / puck drop.
        if bbIsBasketball(sport) || sport == "NHL" {
            let calendar = Calendar(identifier: .gregorian)
            let year = calendar.component(.year, from: now)
            let opens = calendar.date(from: DateComponents(year: year, month: 9, day: 15)) ?? now
            // January–June is the back half of a season that opened last fall.
            return now >= opens || calendar.component(.month, from: now) < 7
        }
        return true
    }

    static func joinDeadlineNote(for sport: String) -> String {
        let deadline = BestBallSeasonHelper.joinDeadline(for: sport)
        if Date() >= deadline, BestBallSeasonHelper.allowsMidSeasonLeagues(sport) {
            return "Starts after the draft"
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d"
        return "Join by \(fmt.string(from: deadline.addingTimeInterval(-24 * 3600)))"
    }

    func entryDenialReason(fee: Int, sport: String) -> String? {
        guard fee > 0 else { return nil }
        // Persisted profile RR (kept at the derived total by the
        // leaderboard sync) — this VM doesn't carry its own rrScore.
        let balance = UserDefaults.standard.integer(forKey: "rr_score")
        if balance < fee {
            return "Not enough RR — this league costs \(fee) RR to enter."
        }
        let cap = Self.joinCap(forFee: fee)
        if activeLeagueCount(atFee: fee, sport: sport) >= cap {
            if cap == 1 {
                return "You already have a \(fee) RR \(sport) league — it's limited to one per sport."
            }
            return "You're already in \(cap) \(sport) leagues at the \(fee) RR level — finish one first."
        }
        return nil
    }

    /// RR payout multiples by final standing. Season-long investment, so
    /// the top of the table pays meaningfully better than a daily contest.
    /// Season prizes as shares of the pot (entry fee × members): 50/30/20%
    /// to the top three in any league of six or more; 75/25% in smaller
    /// leagues. Bots count as members — the pot is the league's size, not
    /// its human count. Rounded down so the payouts never exceed the pot.
    static func legacyBestBallPrizes(fee: Int, members: Int) -> [Int] {
        guard fee > 0, members >= 2 else { return [] }
        let pot = Double(fee * members)
        let shares: [Double] = members >= 6 ? [0.5, 0.3, 0.2] : [0.75, 0.25]
        return shares.map { Int((pot * $0).rounded(.down)) }
    }

    static func bestBallPrizes(fee: Int, members: Int) -> [Int] {
        guard fee > 0, members >= 4 else { return [] }
        return BestBallPrizePlan(fee: fee, teams: members).playoffPrizes
    }

    static func bestBallPayout(fee: Int, rank: Int, members: Int) -> Int {
        let prizes = legacyBestBallPrizes(fee: fee, members: members)
        guard rank >= 1, rank <= prizes.count else { return 0 }
        return prizes[rank - 1]
    }

    /// "1st 1,250 · 2nd 750 · 3rd 500 RR" for a league card/header.
    static func prizeSummary(fee: Int, members: Int) -> String? {
        let prizes = bestBallPrizes(fee: fee, members: members)
        guard !prizes.isEmpty else { return nil }
        let labels = ["1st", "2nd", "3rd"]
        let f = NumberFormatter(); f.numberStyle = .decimal
        let parts = prizes.enumerated().map { "\(labels[$0.offset]) \(f.string(from: NSNumber(value: $0.element)) ?? String($0.element))" }
        let plan = BestBallPrizePlan(fee: fee, teams: members)
        return "Regular #1 \(plan.regularSeasonWinner.formatted()) · Most points \(plan.regularSeasonPoints.formatted()) · Playoffs "
            + parts.joined(separator: " · ") + " RR"
    }

    /// Lazy self-charging + payouts. Fees are charged when a paid league
    /// has actually STARTED (drafting/active/completed) — nobody pays for
    /// an open league that might get deleted — and RLS only lets a user
    /// write their own ledger rows, so each member's own device charges
    /// them, exactly once (DB unique key makes retries idempotent).
    /// Completed leagues pay the top of the standings in fee multiples.
    private func reconcileFantasyLedger(token: String) async {
        guard let uid = userID else { return }
        // A FAILED fetch (nil) must never masquerade as an EMPTY one: with
        // `?? []` a single network hiccup computed total=0 and clobbered
        // the persisted fantasy_rr_delta — the home-pill Fantasy bucket
        // vanished until a later pass happened to succeed.
        guard let fetchedLedger = try? await SupabaseService.shared.fetchFantasyLedger(userID: uid, accessToken: token) else { return }
        var ledger = fetchedLedger
        func hasRow(_ ref: String, _ kind: String) -> Bool {
            ledger.contains { $0.refID == ref && $0.kind == kind }
        }
        var didInsert = false
        for league in myLeagues where league.entryFee > 0 && league.status != "open" {
            if !hasRow(league.id, "bestball_entry") {
                try? await SupabaseService.shared.insertFantasyLedgerRow(
                    userID: uid, refID: league.id, kind: "bestball_entry",
                    rrDelta: -league.entryFee, accessToken: token
                )
                didInsert = true
            }
            if league.hasPlayoffs {
                if let saved = try? await SupabaseService.shared.refreshBestBallPlayoffs(leagueID: league.id, accessToken: token) {
                    playoffRecords[league.id] = saved
                    if saved.completedAt != nil, let index = myLeagues.firstIndex(where: { $0.id == league.id }) {
                        myLeagues[index].status = "completed"
                        if saved.finalOrder?.first == myMemberships.first(where: { $0.leagueId == league.id })?.id {
                            wonLeagueIDs.insert(league.id)
                        }
                    }
                    didInsert = true
                }
                continue
            }
            if league.status == "completed", !hasRow(league.id, "bestball_payout"),
               let membership = myMemberships.first(where: { $0.leagueId == league.id }) {
                let standingRecords = (try? await SupabaseService.shared.fetchStandings(leagueID: league.id, accessToken: token)) ?? []
                let standings = standingRecords.map { $0.toModel() }
                if let mine = standings.first(where: { $0.memberID == membership.id }) {
                    let payout = Self.bestBallPayout(
                        fee: league.entryFee, rank: mine.rank,
                        members: standings.count > 0 ? standings.count : league.maxMembers
                    )
                    if payout > 0 {
                        try? await SupabaseService.shared.insertFantasyLedgerRow(
                            userID: uid, refID: league.id, kind: "bestball_payout",
                            rrDelta: payout, accessToken: token
                        )
                        didInsert = true
                    }
                }
            }
        }
        if didInsert {
            ledger = (try? await SupabaseService.shared.fetchFantasyLedger(userID: uid, accessToken: token)) ?? ledger
        }

        // Tiers/Bracket winnings & losses: those modes write rr_delta rows
        // into dfs_tournament_results under fantasy tids, which the DFS
        // bucket deliberately filters out — fold the newest row per contest
        // into the fantasy bucket and publish display rows for Profile.
        // limit 1000: the query is newest-first, and heavy daily DFS play can
        // push month-old tiers rows past a 500-row window — silently
        // shrinking the tiers component of the bucket.
        guard let serverRows = try? await SupabaseService.shared.fetchUserDFSHistory(userID: uid, limit: 1000, accessToken: token) else { return }
        var newestByTid: [String: DFSTournamentResultRecord] = [:]
        for row in serverRows {
            let tid = row.tournamentID
            guard DFSViewModel.isFantasyModeTid(tid), !tid.contains("#group-"),
                  !DFSViewModel.excludedTournamentIDs.contains(tid) else { continue }
            if let existing = newestByTid[tid] {
                if (row.createdAt ?? .distantPast) > (existing.createdAt ?? .distantPast) {
                    newestByTid[tid] = row
                }
            } else {
                newestByTid[tid] = row
            }
        }
        let tiersDelta = newestByTid.values.reduce(0) { $0 + $1.rrDelta }
        fantasyPastRows = newestByTid.map { (tid, row) in
            DFSResult(
                id: UUID(), tournamentTitle: Self.fantasyTitle(for: tid),
                rank: row.rank, totalEntries: max(1000, row.rank),
                lineupPoints: row.totalPoints, rrDelta: row.rrDelta,
                loggedAt: row.createdAt ?? Date(), tournamentId: tid, lineupNumber: nil
            )
        }.sorted { $0.loggedAt > $1.loggedAt }

        if UserDefaults.standard.integer(forKey: "fantasy_tiers_delta") != tiersDelta {
            UserDefaults.standard.set(tiersDelta, forKey: "fantasy_tiers_delta")
        }

        // Best Ball entry fees are committed when the league starts (the
        // row locks the fee) but only COUNT against RR once the league
        // completes — a 250 RR season-long entry shouldn't ding the pill
        // in week 1. Payouts and everything else count immediately.
        let completedLeagueIDs = Set(myLeagues.filter { $0.status == "completed" }.map(\.id))
        let bestballNet = ledger.reduce(0) { sum, row in
            guard row.kind.hasPrefix("bestball") else { return sum }
            if row.kind == "bestball_entry", !completedLeagueIDs.contains(row.refID) {
                return sum   // league still running — fee not realized yet
            }
            return sum + row.rrDelta
        }
        let survivorNet = ledger.filter { $0.kind.hasPrefix("survivor") }.reduce(0) { $0 + $1.rrDelta }
        // Persist the component so SurvivorViewModel (which can't see
        // league statuses) recomposes the same total.
        if UserDefaults.standard.integer(forKey: "fantasy_bestball_delta") != bestballNet {
            UserDefaults.standard.set(bestballNet, forKey: "fantasy_bestball_delta")
        }
        let total = bestballNet + survivorNet + tiersDelta
        fantasyLedgerDelta = total
        // Mirror into UserDefaults so ContentView's @AppStorage pill bucket
        // updates reactively; equality-guarded to avoid churn.
        if UserDefaults.standard.integer(forKey: "fantasy_rr_delta") != total {
            UserDefaults.standard.set(total, forKey: "fantasy_rr_delta")
        }
    }

    /// Display title for a fantasy-mode tid.
    private static func fantasyTitle(for tid: String) -> String {
        let base = tid.components(separatedBy: "#group-").first ?? tid
        if base.hasPrefix("world-cup-") { return "World Cup Tiers" }
        if base.hasPrefix(CFBPlayoffTiers.tournamentPrefix) { return CFBPlayoffTiers.title }
        if base.hasPrefix("nba-playoffs-") { return "NBA Playoff Tiers" }
        if base.hasPrefix("mlb-postseason-") { return "MLB Postseason Tiers" }
        if base.hasPrefix("masters-") { return "The Masters — Golf Tiers" }
        if base.hasPrefix("pga-championship-") { return "PGA Championship — Golf Tiers" }
        if base.hasPrefix("us-open-") { return "U.S. Open — Golf Tiers" }
        if base.hasPrefix("the-open-") { return "The Open — Golf Tiers" }
        if base.contains("-atp-") || base.contains("-wta-") {
            let tour = base.contains("-atp-") ? "ATP" : "WTA"
            if base.hasPrefix("wimbledon-") { return "Wimbledon — \(tour)" }
            if base.hasPrefix("us_open-") { return "US Open — \(tour)" }
            if base.hasPrefix("french_open-") { return "French Open — \(tour)" }
            if base.hasPrefix("australian_open-") { return "Australian Open — \(tour)" }
        }
        return "Fantasy Contest"
    }

    func joinLeague(_ league: BestBallLeague) async -> Bool {
        guard let uid = userID, let token = accessToken else { return false }
        guard Self.isLeagueOpenForJoining(league) else {
            self.error = league.status == "open"
                ? Self.signupUnavailableReason(sport: league.sport, teams: league.maxMembers, totalWeeks: league.totalWeeks)
                : "League is no longer open"
            return false
        }
        if let reason = entryDenialReason(fee: league.entryFee, sport: league.sport) {
            self.error = reason
            return false
        }
        do {
            let members = try await SupabaseService.shared.fetchLeagueMembers(leagueID: league.id, accessToken: token)
            let occupiedSlots = Set(members.map { $0.slotIndex })
            guard let nextSlot = (0..<league.maxMembers).first(where: { !occupiedSlots.contains($0) }) else {
                self.error = "League is full"
                return false
            }
            // Check not already a member
            if members.contains(where: { $0.userId == uid }) {
                self.error = "Already in this league"
                return false
            }
            _ = try await SupabaseService.shared.joinLeague(
                leagueID: league.id, userID: uid,
                displayName: profileName.isEmpty ? "Player" : profileName,
                slotIndex: nextSlot, accessToken: token
            )
            AppAnalytics.track(.bestBallLeagueJoined, [
                "sport": league.sport.lowercased(),
                "entry_fee": league.entryFee,
                "max_members": league.maxMembers,
                "is_private": league.isPrivate
            ])
            await loadOpenLeagues()
            await loadMyLeagues()
            // Refresh the detail view if it's currently showing this league —
            // otherwise the Members list and Joined count stay stale until
            // the user manually navigates away and back.
            if currentLeague?.id == league.id {
                await loadLeagueDetail(leagueID: league.id)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Leave a Best Ball league. Only allowed when the league hasn't started
    /// drafting yet (status == "open"). Refreshes the detail view inline so
    /// the user's row disappears immediately.
    func leaveLeague(_ league: BestBallLeague) async -> Bool {
        guard let uid = userID, let token = accessToken else { return false }
        guard league.status == "open" else {
            self.error = "Can't leave a league that has already started drafting."
            return false
        }
        do {
            try await SupabaseService.shared.leaveLeague(
                leagueID: league.id, userID: uid, accessToken: token
            )
            await loadOpenLeagues()
            await loadMyLeagues()
            if currentLeague?.id == league.id {
                await loadLeagueDetail(leagueID: league.id)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// ADMIN: force-remove a league from the account — no status/membership
    /// guards. Deletes the league outright when this user created it (RLS is
    /// creator-scoped, so the DELETE is a no-op otherwise), and always drops
    /// this user's own membership row so joined test leagues disappear too.
    /// Gated to admin emails in the UI (hub long-press).
    func adminDeleteLeague(_ league: BestBallLeague) async -> Bool {
        guard let uid = userID, let token = accessToken else { return false }
        do {
            if league.createdBy == uid {
                try await SupabaseService.shared.deleteLeague(leagueID: league.id, accessToken: token)
            } else {
                try await SupabaseService.shared.leaveLeague(leagueID: league.id, userID: uid, accessToken: token)
            }
            myLeagues.removeAll { $0.id == league.id }
            openLeagues.removeAll { $0.id == league.id }
            if currentLeague?.id == league.id {
                currentLeague = nil
                currentMembers = []
                draftState = nil
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Delete a Best Ball league. Restricted to the commissioner
    /// (`createdBy == userID`) AND only while the league is solo —
    /// before anyone else has joined — so we don't ever yank an active
    /// contest out from under the rest of the members. Once another
    /// human has signed up the only escape hatch is to leave (or wait
    /// for the season to finish).
    func deleteLeague(_ league: BestBallLeague) async -> Bool {
        guard let uid = userID, let token = accessToken else { return false }
        guard league.createdBy == uid else {
            self.error = "Only the league commissioner can delete this league."
            return false
        }
        let humanMembers = currentMembers.filter { !$0.isBot }
        let onlyMember = humanMembers.count <= 1 && humanMembers.allSatisfy { $0.userID == uid }
        guard onlyMember else {
            self.error = "Can't delete: other players have already joined this league."
            return false
        }
        guard league.status == "open" || league.status == "drafting" else {
            self.error = "Can't delete a league that has already started."
            return false
        }
        do {
            try await SupabaseService.shared.deleteLeague(
                leagueID: league.id, accessToken: token
            )
            // Clear local state for this league and refresh listings.
            if currentLeague?.id == league.id {
                currentLeague = nil
                currentMembers = []
                draftState = nil
                weeklyScores = []
                standings = []
            }
            await loadOpenLeagues()
            await loadMyLeagues()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    // MARK: - League Detail

    func loadLeagueDetail(leagueID: String) async {
        guard let token = accessToken else { return }
        isLoading = true
        error = nil
        // Only clear stale data when switching to a different league
        // Preserve currentLeague during reloads (e.g. after startDraft) to avoid
        // a brief nil state that causes "League not found" in the UI
        let isSameLeague = currentLeague?.id == leagueID
        if !isSameLeague {
            currentLeague = nil
            currentMembers = []
            standings = []
            weeklyScores = []
            draftState = nil
        }
        // Clear dingers HR cache only if switching to a different league
        if dingersHRCacheLeagueID != leagueID {
            liveHRByMember = [:]
        }
        defer { isLoading = false }
        do {
            if let record = try await SupabaseService.shared.fetchLeague(id: leagueID, accessToken: token) {
                var fetched = record.toModel()
                // If the DB didn't return newer columns (nil in the record),
                // preserve any user-specified values from the cached league
                // (e.g. right after createLeague before ALTER TABLE migrations run).
                if isSameLeague, let cached = currentLeague {
                    if record.maxMembers == nil { fetched.maxMembers = cached.maxMembers }
                    if record.pitcherSlots == nil { fetched.pitcherSlots = cached.pitcherSlots }
                    if record.batterSlots == nil { fetched.batterSlots = cached.batterSlots }
                    if record.scoringMode == nil { fetched.scoringMode = cached.scoringMode }
                }
                currentLeague = fetched
            }
            let memberRecords = try await SupabaseService.shared.fetchLeagueMembers(leagueID: leagueID, accessToken: token)
            currentMembers = memberRecords.map { $0.toModel() }


            if currentLeague?.status == "drafting" || currentLeague?.status == "active" || currentLeague?.status == "completed" {
                let pickRecords = try await SupabaseService.shared.fetchDraftPicks(leagueID: leagueID, accessToken: token)
                let picks = pickRecords.map { $0.toModel() }

                if currentLeague?.status == "drafting" {
                    if let league = currentLeague, league.draftAutomationEnabled, draftBoardLeagueID != leagueID {
                        let snapshot = try await SupabaseService.shared.fetchBestBallDraftSnapshot(leagueID: leagueID, accessToken: token)
                        guard currentLeague?.id == leagueID else { return }
                        availablePlayers = snapshot.players.map { $0.value.model(id: $0.key, sport: league.sport) }
                        availablePlayersKey = "\(league.sport)|\(league.cfbPool ?? "all")"
                        draftQueue = snapshot.queue
                        draftBoardLeagueID = leagueID
                    }
                    if let sport = currentLeague?.sport {
                        // Key the cached pool by sport + CFB scope so
                        // switching between leagues with different pools
                        // (or sports) refetches instead of reusing.
                        let poolKey = "\(sport)|\(currentLeague?.cfbPool ?? "all")"
                        if availablePlayers.isEmpty || availablePlayersKey != poolKey {
                            var players = (try? await playerProvider.fetchPlayers(sport: sport, cfbPool: currentLeague?.cfbPool)) ?? []
                            if currentLeague?.isDingersOnly == true {
                                players = players.filter { !BestBallLineupConfig.isPitcher($0.position) }
                            }
                            availablePlayers = players
                            availablePlayersKey = poolKey
                        }
                    }
                    if let league = currentLeague, !league.draftAutomationEnabled,
                       !isPreparingDraft, !availablePlayers.isEmpty {
                        isPreparingDraft = true
                        defer { isPreparingDraft = false }
                        try await SupabaseService.shared.prepareBestBallDraft(leagueID: leagueID,
                            board: BestBallDraftBoard(league: league, players: availablePlayers),
                            order: league.draftOrder, accessToken: token)
                        if let record = try await SupabaseService.shared.fetchLeague(id: leagueID, accessToken: token) {
                            currentLeague = record.toModel()
                        }
                    }
                    let state = BestBallDraftState(
                        league: currentLeague!,
                        members: currentMembers,
                        picks: picks,
                        availablePlayers: availablePlayers
                    )
                    draftState = state
                    await loadNFLByeWeeksIfNeeded()
                    await loadCFBByeWeeksIfNeeded()

                    if picks.count != lastObservedPickCount {
                        lastObservedPickCount = picks.count
                        lastPickActivityAt = Date()
                    }

                    // Auto-recover: if all picks are in but status is still "drafting", transition to active
                    if state.isDraftComplete {
                        try await SupabaseService.shared.updateLeagueStatus(
                            leagueID: leagueID, status: "active",
                            accessToken: token
                        )
                        currentLeague?.status = "active"
                        stopDraftPolling()
                        // Refresh the hub list so the league card stops
                        // reading DRAFTING after the draft wraps.
                        await loadMyLeagues()
                    }
                } else {
                    draftState = BestBallDraftState(
                        league: currentLeague!,
                        members: currentMembers,
                        picks: picks,
                        availablePlayers: []
                    )
                }
            }

            if currentLeague?.status == "active" || currentLeague?.status == "completed" {
                await loadNFLByeWeeksIfNeeded()
                await loadCFBByeWeeksIfNeeded()
                // Auto-generate schedule if missing (pre-V2 leagues)
                if let league = currentLeague, league.schedule.isEmpty, !currentMembers.isEmpty {
                    await generateScheduleAfterDraft(leagueID: leagueID)
                    // Re-fetch league to get the schedule
                    if let record = try await SupabaseService.shared.fetchLeague(id: leagueID, accessToken: token) {
                        currentLeague = record.toModel()
                    }
                }

                let scoreRecords = try await SupabaseService.shared.fetchWeeklyScores(leagueID: leagueID, accessToken: token)
                weeklyScores = trustedForDisplay(scoreRecords.map { $0.toModel() })
                if currentLeague?.hasPlayoffs == true {
                    let isParticipant = currentMembers.contains { $0.userID == userID } || currentLeague?.createdBy == userID
                    if isParticipant, let saved = try? await SupabaseService.shared.refreshBestBallPlayoffs(leagueID: leagueID, accessToken: token) {
                        playoffRecords[leagueID] = saved
                        if saved.completedAt != nil { currentLeague?.status = "completed" }
                    } else {
                        playoffRecords[leagueID] = (try? await SupabaseService.shared.fetchBestBallPlayoffs(leagueIDs: [leagueID], accessToken: token))?.first
                    }
                }
                await purgeFutureWeekScores(leagueID: leagueID, token: token)
                let standingRecords = try await SupabaseService.shared.fetchStandings(leagueID: leagueID, accessToken: token)
                standings = standingRecords.map { $0.toModel() }
                // One source of truth: the Standings tab and the matchup cards
                // must agree, so standings are derived from the weekly rows on
                // this device (the standings table is written by whichever
                // member's phone last rebuilt it — with ITS week totals — and
                // read 159.3 while the matchup row said 134.8).
                if let league = currentLeague, !weeklyScores.isEmpty, !currentMembers.isEmpty {
                    standings = BestBallPlayoffs.standings(league: league, members: currentMembers, scores: weeklyScores, saved: playoffRecords[league.id])
                }

                // Set selected week to current (capped to real calendar week to avoid showing future weeks)
                if let league = currentLeague {
                    if league.sport == "EPL" { await EPLMatchweekProvider.refreshIfStale() }
                    let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
                    // Land on the CALENDAR week, like the hub card. The
                    // stored currentWeek is a scoring cursor that lags until
                    // last week gets graded — clamping to it opened the
                    // league on "Week 1" after gameweek 2 had kicked off.
                    selectedWeek = min(realWeek, league.totalWeeks)
                    loadMatchupsForWeek(week: selectedWeek, league: league)

                    // Also load daily scores for the current week
                    await loadDailyScores(leagueID: leagueID, week: selectedWeek)

                    resetSelectedDate()
                }
            }
        } catch is CancellationError {
            // Navigated away — ignore
        } catch let error as NSError where error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
            // URL request cancelled — ignore
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Matchup Loading

    /// Football weekly rows written by pre-stamp builds are hidden until this
    /// device rescores the week. Those rows double-counted yards, so showing
    /// them first made Standings flash 256 and then settle on 187 once the
    /// catch-up scorer ran — and members on different builds saw different
    /// numbers. Dropping them also makes `catchUpScoring` treat the week as
    /// unscored, so it re-scores (and re-stamps) it immediately. Other sports'
    /// scoring never changed, so their unstamped rows stay trusted.
    private func trustedForDisplay(_ rows: [BestBallWeeklyScore]) -> [BestBallWeeklyScore] {
        guard let sport = currentLeague?.sport, sport == "NFL" || sport == "CFB" else { return rows }
        let hidden = rows.filter { !$0.isFromCurrentScorer && !($0.playerStats.isEmpty && $0.playerPoints.isEmpty) }
        if !hidden.isEmpty {
            print("[BestBall] Hiding \(hidden.count) pre-stamp \(sport) weekly row(s) (weeks \(Set(hidden.map(\.week)).sorted())) until rescored")
        }
        let hiddenIDs = Set(hidden.map(\.id))
        return rows.filter { !hiddenIDs.contains($0.id) }
    }

    /// Read a week's pairings without changing the week open behind All Matchups.
    /// Resolve scores from the latest rows, so open cards update after scoring.
    func matchupsForWeek(_ week: Int, league: BestBallLeague) -> [BestBallMatchup] {
        guard week > 0, week <= league.totalWeeks else { return [] }
        if league.hasPlayoffs {
            let bracket = BestBallPlayoffs.snapshot(league: league, members: currentMembers, scores: weeklyScores,
                                                   saved: playoffRecords[league.id])
            if week > bracket.regularEndWeek {
                return bracket.rounds.filter { ($0.firstWeek...$0.lastWeek).contains(week) }.compactMap { round in
                    guard let a = round.member1ID, let b = round.member2ID else { return nil }
                    return BestBallMatchup(week: week, member1ID: a, member2ID: b,
                        member1Score: round.member1Score, member2Score: round.member2Score, winnerID: round.winnerID,
                        roundTitle: round.title, scoringWeeks: round.firstWeek...round.lastWeek)
                }
            }
        }
        guard !league.isDingersOnly, week <= league.schedule.count else { return [] }

        let weekPairs = league.schedule[week - 1]  // 0-indexed
        let scores = weeklyScores.filter { $0.leagueID == league.id && $0.week == week }
        var matchups: [BestBallMatchup] = []

        for pair in weekPairs {
            guard pair.count == 2 else { continue }
            let m1 = pair[0]
            let m2 = pair[1]

            // Find scores for this week
            let m1Score = scores.first(where: { $0.memberID == m1 })?.totalPoints ?? 0
            let m2Score = scores.first(where: { $0.memberID == m2 })?.totalPoints ?? 0

            var winnerID: String?
            if !scores.isEmpty {
                if m1Score > m2Score {
                    winnerID = m1
                } else if m2Score > m1Score {
                    winnerID = m2
                }
                // nil means tie or not yet scored
            }

            matchups.append(BestBallMatchup(
                week: week,
                member1ID: m1, member2ID: m2,
                member1Score: m1Score, member2Score: m2Score,
                winnerID: winnerID
            ))
        }

        return matchups
    }

    /// Follow one team across weeks; never substitute its previous opponent's
    /// new matchup or an old week's scores when this team has a bye.
    func matchupForMember(_ memberID: String, week: Int) -> BestBallMatchup? {
        guard let league = currentLeague else { return nil }
        return matchupsForWeek(week, league: league).first {
            $0.member1ID == memberID || $0.member2ID == memberID
        }
    }

    func loadMatchupsForWeek(week: Int, league: BestBallLeague) {
        let matchups = matchupsForWeek(week, league: league)
        currentWeekMatchups = matchups

        // Find my matchup
        if let myID = myMemberID {
            myMatchup = matchups.first(where: { $0.member1ID == myID || $0.member2ID == myID })
        } else {
            myMatchup = nil
        }
    }

    /// Pull the latest saved scores without moving the user's selected week.
    func refreshMatchupScores(leagueID: String) async throws {
        guard currentLeague?.id == leagueID, let token = accessToken else { return }
        let records = try await SupabaseService.shared.fetchWeeklyScores(leagueID: leagueID, accessToken: token)
        try Task.checkCancellation()
        guard let league = currentLeague, league.id == leagueID else { return }
        weeklyScores = trustedForDisplay(records.map { $0.toModel() })
        standings = BestBallPlayoffs.standings(league: league, members: currentMembers, scores: weeklyScores, saved: playoffRecords[league.id])
        loadMatchupsForWeek(week: selectedWeek, league: league)
    }

    // MARK: - Draft

    func startDraft(leagueID: String) async {
        guard let token = accessToken else { return }
        isStartingDraft = true
        defer { isStartingDraft = false }
        do {
            guard let league = currentLeague, league.id == leagueID else { return }
            var players = try await playerProvider.fetchPlayers(sport: league.sport, cfbPool: league.cfbPool)
            if league.isDingersOnly { players.removeAll { BestBallLineupConfig.isPitcher($0.position) } }
            let board = BestBallDraftBoard(league: league, players: players)
            guard board.players.count >= league.maxMembers * league.rosterSize else {
                self.error = "The player pool isn't ready yet. Please try again before starting the draft."
                return
            }
            availablePlayers = players
            availablePlayersKey = "\(league.sport)|\(league.cfbPool ?? "all")"
            let records = try await SupabaseService.shared.fetchLeagueMembers(leagueID: leagueID, accessToken: token)
            var members = records.map { $0.toModel() }
            let occupiedSlots = Set(members.map(\.slotIndex))
            for slot in 0..<league.maxMembers where !occupiedSlots.contains(slot) {
                let bot = try await SupabaseService.shared.addBot(leagueID: leagueID, slotIndex: slot,
                    displayName: BestBallBotDrafter.botName(at: slot), accessToken: token)
                members.append(bot.toModel())
            }
            try await SupabaseService.shared.prepareBestBallDraft(leagueID: leagueID, board: board,
                order: members.map(\.id).shuffled(), accessToken: token)

            await loadLeagueDetail(leagueID: leagueID)
            startDraftPolling(leagueID: leagueID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Commissioner sets (or clears) the scheduled auto-start time.
    func setDraftStartTime(leagueID: String, date: Date?) async {
        guard let token = accessToken else { return }
        do {
            try await SupabaseService.shared.updateLeagueDraftStartTime(
                leagueID: leagueID, date: date, accessToken: token
            )
            await loadLeagueDetail(leagueID: leagueID)
            // Refresh the hub list AND re-sync local draft reminders.
            await loadMyLeagues()
        } catch {
            self.error = error.localizedDescription
        }
    }


    /// Fires a scheduled draft once its start time passes while members
    /// sit in the lobby. The host's device starts it right on time; other
    /// members act as staggered backups (20s apart) so the draft still
    /// starts when the host isn't in the app. A device race is guarded by
    /// the unique (league_id, slot_index) constraint on members — the
    /// loser's bot inserts fail and it just reloads the drafting league.
    func autoStartScheduledDraftIfDue() async {
        guard let league = currentLeague, league.status == "open",
              let scheduled = league.draftStartTime,
              let uid = userID, !isStartingDraft else { return }
        let humans = currentMembers.filter { !$0.isBot }.sorted { $0.slotIndex < $1.slotIndex }
        var ladder = [league.createdBy].compactMap { $0 }
        ladder.append(contentsOf: humans.compactMap(\.userID).filter { !ladder.contains($0) })
        guard let myIndex = ladder.firstIndex(of: uid) else { return }
        let myTriggerTime = scheduled.addingTimeInterval(Double(myIndex) * 20.0)
        guard Date() >= myTriggerTime else { return }
        await startDraft(leagueID: league.id)
    }

    /// Whether drafting `player` still leaves enough roster spots to fill
    /// every starting slot. Blocks e.g. a 3rd QB in a 1-QB league when
    /// the remaining picks are needed for open RB/WR/TE/FLEX slots —
    /// works off the league's actual slot constraints, so FLEX/SFLEX and
    /// the EPL shapes are handled without per-sport hardcoding.
    func pickKeepsLineupFillable(_ player: BestBallPlayer) -> Bool {
        guard let league = currentLeague, let state = draftState,
              let myID = myMemberID else { return true }
        let constraints = BestBallLineupConfig.requirements(for: league).constraints
        guard !constraints.isEmpty else { return true }
        let roster = state.roster(for: myID)
        var positions: [String: String] = [:]
        var points: [String: Double] = [:]
        for pick in roster {
            positions[pick.playerID] = pick.playerPosition
            points[pick.playerID] = 1
        }
        positions[player.id] = player.position
        points[player.id] = 0
        let ids = roster.map(\.playerID) + [player.id]
        let assigned = BestBallLineupConfig.assignStartersToSlots(
            scoringIDs: ids, positions: positions, points: points, constraints: constraints
        )
        let starters = constraints.reduce(0) { $0 + $1.count }
        let unfilledSlots = starters - assigned.count
        let remainingPicksAfter = league.rosterSize - ids.count
        return unfilledSlots <= remainingPicksAfter
    }

    func makePick(player: BestBallPlayer) async {
        guard !isSubmittingPick, let state = draftState, !state.isDraftComplete,
              let token = accessToken, let uid = userID else { return }
        guard pickKeepsLineupFillable(player) else {
            self.error = "Can't draft another \(player.position) — your remaining picks are needed to fill your open starting slots."
            return
        }
        guard draftHasOpened else {
            self.error = "Draft starts in a few seconds…"
            return
        }

        // Verify it's the user's turn
        let myMemberID = currentMembers.first(where: { $0.userID == uid })?.id
        guard let myID = myMemberID, state.onTheClockMemberID == myID else {
            self.error = "Not your turn"
            return
        }

        isSubmittingPick = true
        defer { isSubmittingPick = false }
        do {
            let pickNumber = state.currentPickNumber
            let round = state.currentRound

            _ = try await SupabaseService.shared.submitDraftPick(
                leagueID: state.league.id, memberID: myID,
                pickNumber: pickNumber, round: round,
                playerID: player.id, playerName: player.name,
                playerTeam: player.team, playerPosition: player.position,
                accessToken: token
            )

            if !state.league.draftAutomationEnabled {
                try await SupabaseService.shared.updateLeaguePickNumber(
                    leagueID: state.league.id, pickNumber: pickNumber + 1, accessToken: token)
            }
            draftQueue.removeAll { $0 == player.id }
            await loadLeagueDetail(leagueID: state.league.id)
            await executeBotPicksIfNeeded()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func executeBotPicksIfNeeded() async {
        guard currentLeague?.draftAutomationEnabled != true, let state = draftState,
              let token = accessToken, let uid = userID else { return }

        // Any human's device can advance the draft, on a staggered failover
        // ladder: the first human acts immediately, later humans only step
        // in after picks stop advancing (host backgrounded the app
        // mid-draft — without failover the whole draft froze at 0 seconds
        // for everyone else). A race between two devices is harmless:
        // bestball_picks has a unique (league_id, pick_number) constraint,
        // so the loser's insert fails and the next 2s poll resyncs.
        let humans = currentMembers.filter { !$0.isBot }.sorted(by: { $0.slotIndex < $1.slotIndex })
        guard let myHumanIndex = humans.firstIndex(where: { $0.userID == uid }) else { return }

        // Nobody (bots included) picks during the in-draft countdown.
        guard draftHasOpened else { return }

        // If draft is already complete (e.g. last pick was human), transition immediately
        if state.isDraftComplete {
            do {
                try await SupabaseService.shared.updateLeagueStatus(
                    leagueID: state.league.id, status: "active",
                    accessToken: token
                )
                stopDraftPolling()

                // Generate round-robin schedule
                await generateScheduleAfterDraft(leagueID: state.league.id)

                await loadLeagueDetail(leagueID: state.league.id)
                await loadMyLeagues()
            } catch {
                self.error = error.localizedDescription
            }
            return
        }

        let sport = state.league.sport
        let rosterSize = state.league.rosterSize
        var currentState = state
        var actedThisRun = false
        while !currentState.isDraftComplete {
            guard let onClockID = currentState.onTheClockMemberID,
                  let onClockMember = currentMembers.first(where: { $0.id == onClockID }) else {
                break
            }

            let stalledFor = Date().timeIntervalSince(pickClockStart)
            if onClockMember.isBot {
                // Ladder index 0 picks for bots right away; other devices
                // wait out their failover delay before taking over. Once a
                // device has started acting this run it keeps going — the
                // activity clock resets on every pick it lands.
                if !actedThisRun, stalledFor < Double(myHumanIndex) * 12.0 { break }
            } else {
                // Human on the clock — their own device drives the pick
                // (a tap, or its local auto-pick when the timer hits 0).
                // Another device only picks for them once they've clearly
                // gone away: full pick timer plus grace, staggered per
                // device so two failover devices don't collide.
                if onClockMember.userID == uid { break }
                let timerSeconds = Double(currentLeague?.pickTimerSeconds ?? 30)
                if stalledFor < timerSeconds + 10.0 + Double(myHumanIndex) * 12.0 { break }
            }

            let pickedIDs = currentState.pickedPlayerIDs()
            let available = availablePlayers.filter { !pickedIDs.contains($0.id) }
            let botRoster = currentState.roster(for: onClockID)

            guard let pick = BestBallBotDrafter.pickForBot(
                available: available, existingRoster: botRoster,
                sport: sport, rosterSize: rosterSize,
                scoringMode: currentLeague?.scoringMode ?? .normal,
                pitcherSlots: currentLeague?.pitcherSlots ?? 2,
                batterSlots: currentLeague?.batterSlots ?? 6,
                nflQB: currentLeague?.nflQbStarters ?? 1,
                nflRB: currentLeague?.nflRbStarters ?? 2,
                nflWR: currentLeague?.nflWrStarters ?? 2,
                nflTE: currentLeague?.nflTeStarters ?? 1,
                nflFLEX: currentLeague?.nflFlexStarters ?? 2,
                nflSFLEX: currentLeague?.nflSflexStarters ?? 0,
                eplGK: currentLeague?.eplGkStarters ?? 1,
                eplDEF: currentLeague?.eplDefStarters ?? 3,
                eplMID: currentLeague?.eplMidStarters ?? 4,
                eplFWD: currentLeague?.eplFwdStarters ?? 2,
                eplFLEX: currentLeague?.eplFlexStarters ?? 1,
                positionMinimums: currentLeague.map { BestBallLineupConfig.draftMinimums(for: $0) }
            ) else { break }

            let pickNumber = currentState.currentPickNumber
            let round = currentState.currentRound

            do {
                _ = try await SupabaseService.shared.submitDraftPick(
                    leagueID: currentState.league.id, memberID: onClockID,
                    pickNumber: pickNumber, round: round,
                    playerID: pick.id, playerName: pick.name,
                    playerTeam: pick.team, playerPosition: pick.position,
                    accessToken: token
                )

                let newPickNumber = pickNumber + 1
                try await SupabaseService.shared.updateLeaguePickNumber(
                    leagueID: currentState.league.id, pickNumber: newPickNumber,
                    accessToken: token
                )

                actedThisRun = true
                await loadLeagueDetail(leagueID: currentState.league.id)
                guard let updated = draftState else { break }
                currentState = updated

                // Pace bot picks so the user can follow the ticker
                // instead of the draft blurring past in milliseconds.
                // Humans still get the full 30s timer; bots intentionally
                // move quickly but not instantly.
                if !currentState.isDraftComplete,
                   let nextID = currentState.onTheClockMemberID,
                   let nextMember = currentMembers.first(where: { $0.id == nextID }),
                   nextMember.isBot {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)   // 3s between bot picks
                }
            } catch {
                break
            }
        }

        // Check if draft is complete
        if currentState.isDraftComplete {
            do {
                try await SupabaseService.shared.updateLeagueStatus(
                    leagueID: currentState.league.id, status: "active",
                    accessToken: token
                )
                stopDraftPolling()

                // Generate round-robin schedule
                await generateScheduleAfterDraft(leagueID: currentState.league.id)

                await loadLeagueDetail(leagueID: currentState.league.id)
                await loadMyLeagues()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Schedule Generation

    /// Seed 0-0 standings rows the moment a draft completes so the hub
    /// card and standings tab show rank/record before any scoring runs.
    /// No-op once standings exist (safe across racing devices — upsert
    /// on (league_id, member_id)).
    private func seedInitialStandings(leagueID: String) async {
        guard let token = accessToken, !currentMembers.isEmpty else { return }
        let existing = (try? await SupabaseService.shared.fetchStandings(leagueID: leagueID, accessToken: token)) ?? []
        guard existing.isEmpty else { return }
        let ordered = currentMembers.sorted { $0.slotIndex < $1.slotIndex }
        let rows = ordered.enumerated().map { idx, member in
            (leagueID: leagueID, memberID: member.id, totalPoints: 0.0,
             weeksScored: 0, rank: idx + 1, wins: 0, losses: 0)
        }
        try? await SupabaseService.shared.batchUpsertStandings(standings: rows, accessToken: token)
    }

    /// A league drafted mid-season (NBA/NFL) records its first fantasy day
    /// and jumps to that week. Returns the league's first week.
    private func establishLeagueStart(leagueID: String) async -> Int {
        guard let token = accessToken, let league = currentLeague, league.id == leagueID else { return 1 }
        if let day = league.startDay {
            return BestBallSeasonHelper.startWeek(sport: league.sport, startDay: day)
        }
        guard BestBallSeasonHelper.allowsMidSeasonLeagues(league.sport) else { return 1 }
        let lastPick = draftState?.league.id == leagueID ? draftState?.picks.map(\.pickedAt).max() : nil
        // Only a draft that just wrapped (or a league from the mid-season
        // era) — an old league healing a missing schedule keeps week 1.
        let justDrafted = (lastPick ?? Date()) > Date().addingTimeInterval(-2 * 86400)
        guard league.createdAt >= BestBallSeasonHelper.midSeasonLeaguesSince || justDrafted else { return 1 }
        guard let day = await BestBallSeasonHelper.leagueStartDay(sport: league.sport, draftCompletedAt: lastPick ?? Date()) else { return 1 }
        let key = BestBallSeasonHelper.dayKey(day)
        let week = min(BestBallSeasonHelper.startWeek(sport: league.sport, startDay: day), league.totalWeeks)
        do {
            try await SupabaseService.shared.updateLeagueStart(leagueID: leagueID, startsOn: key, startWeek: week, accessToken: token)
        } catch {
            print("[BestBall] Couldn't save starts_on for \(leagueID) (run the starts_on SQL) — using the day after the draft: \(error)")
        }
        currentLeague?.startsOn = key
        currentLeague?.scoringStartWeek = week
        if week > league.currentWeek {
            try? await SupabaseService.shared.updateLeagueWeek(leagueID: leagueID, week: week, accessToken: token)
            currentLeague?.currentWeek = week
        }
        print("[BestBall] \(league.title) drafted mid-season — starts \(key) (week \(week))")
        return week
    }

    /// First fantasy day: the stored start, else the day after the draft
    /// for a mid-season league (see fallbackStartDay).
    func startDay(for league: BestBallLeague) -> Date? {
        if let day = league.startDay { return day }
        let lastPick = draftState?.league.id == league.id ? draftState?.picks.map(\.pickedAt).max() : nil
        return BestBallSeasonHelper.fallbackStartDay(sport: league.sport, createdAt: league.createdAt, lastPickAt: lastPick)
    }

    /// Scoring window for a league's week; nil before the league started.
    func leagueWeekRange(_ league: BestBallLeague, week: Int) -> (start: Date, end: Date)? {
        BestBallSeasonHelper.leagueWeekRange(sport: league.sport, week: week, startDay: startDay(for: league))
    }

    private func generateScheduleAfterDraft(leagueID: String) async {
        let startWeek = await establishLeagueStart(leagueID: leagueID)
        guard let token = accessToken, let league = currentLeague else { return }
        // Skip schedule for dingers-only leagues (no H2H matchups)
        guard !league.isDingersOnly else { return }
        await seedInitialStandings(leagueID: leagueID)
        let memberIDs = currentMembers.map { $0.id }
        // Weeks before a mid-season league's start have no matchups.
        let played = BestBallScheduleGenerator.generateSchedule(
            memberIDs: memberIDs, totalWeeks: max(1, league.totalWeeks - startWeek + 1)
        )
        let schedule = played.isEmpty ? [] : Array(repeating: [[String]](), count: max(0, startWeek - 1)) + played
        // NEVER persist an empty schedule — an empty write poisons the
        // league (the Matchup tab reads [] forever and the auto-heal keeps
        // regenerating the same emptiness). With bye support in the
        // generator, empty here means inputs were genuinely broken.
        guard !schedule.isEmpty else {
            print("[BestBall] Schedule generation produced 0 weeks for \(leagueID) (members=\(memberIDs.count), totalWeeks=\(league.totalWeeks)) — not persisting")
            return
        }
        let weekStructure = league.sport == "NFL" ? "thu_mon" : "mon_sun"
        // Retry the write: a cancelled/failed PATCH here used to strand the
        // league schedule-less until the next full league open.
        for attempt in 1...3 {
            do {
                try await SupabaseService.shared.updateLeagueSchedule(
                    leagueID: leagueID, schedule: schedule,
                    weekStructure: weekStructure, accessToken: token
                )
                // Reflect locally so the Matchup tab works immediately.
                currentLeague?.schedule = schedule
                return
            } catch {
                if attempt == 3 {
                    self.error = error.localizedDescription
                } else {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                }
            }
        }
    }

    // MARK: - Draft Polling

    func startDraftPolling(leagueID: String) {
        stopDraftPolling()
        isDraftPolling = true
        draftPollTask = Task {
            while !Task.isCancelled && isDraftPolling {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { break }
                await loadLeagueDetail(leagueID: leagueID)
                if currentLeague?.status != "drafting" {
                    isDraftPolling = false
                    break
                }
                await executeBotPicksIfNeeded()
            }
        }
    }

    func stopDraftPolling() {
        isDraftPolling = false
        draftPollTask?.cancel()
        draftPollTask = nil
    }

    // MARK: - Weekly Scoring (Enhanced with H2H)

    func computeWeeklyScores(leagueID: String) async {
        guard let league = currentLeague, let state = draftState,
              let token = accessToken else { return }
        if league.hasPlayoffs {
            await catchUpScoring(leagueID: leagueID)
            return
        }
        // A COMPLETED league's standings are final. Re-scoring months later
        // (stat feeds gone stale/dead) would batch-upsert garbage over the
        // real season result — the exact failure that destroyed the World
        // Cup Tiers final standings.
        guard league.status == "active" else { return }

        // EPL weeks are official matchweeks — never score against the legacy
        // Mon-Sun fallback (it mis-filed Monday games into the next week).
        if league.sport == "EPL" { await EPLMatchweekProvider.refreshIfStale() }
        let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
        // Score the calendar week (not the stored week) to avoid scoring a future week
        let week = min(league.currentWeek, realWeek)
        // Only advance the week if its end date has passed (+ 1 day buffer for late game results)
        let (_, weekEnd) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: week)
        let weekHasEnded = Date() > (Calendar.current.date(byAdding: .day, value: 1, to: weekEnd) ?? weekEnd)
        await computeWeeklyScoresForWeek(leagueID: leagueID, week: week, league: league, state: state, token: token, advanceWeek: weekHasEnded)
        await loadLeagueDetail(leagueID: leagueID)
    }

    /// Score a specific week. If advanceWeek is true, advances the league to the next week after scoring.
    private func computeWeeklyScoresForWeek(
        leagueID: String, week: Int,
        league: BestBallLeague, state: BestBallDraftState,
        token: String, advanceWeek: Bool
    ) async {
        // A mid-season league has nothing to score before its first day.
        guard leagueID == league.id, currentLeague?.id == leagueID,
              currentLeague?.status == "active", state.league.id == leagueID,
              let (start, end) = leagueWeekRange(league, week: week), Date() >= start else { return }
        let members = currentMembers
        let key = "\(leagueID)|\(week)"
        guard scoringWeeksInFlight.insert(key).inserted else { return }
        defer { scoringWeeksInFlight.remove(key) }
        let saved = weeklyScores.filter { $0.leagueID == leagueID && $0.week == week }
        if league.hasPlayoffs, Set(saved.filter(\.isFinal).map(\.memberID)) == Set(members.map(\.id)) { return }

        do {
            // Build player positions map from draft picks
            var playerPositions: [String: String] = [:]
            for pick in state.picks {
                playerPositions[pick.playerID] = pick.playerPosition
            }

            // Phase 1: Fetch all ESPN data for this week ONCE (all players, all games)
            let allPlayerResult = try await scoringProvider.scoring(for: league).fetchWeeklyAllPlayerStats(
                sport: league.sport, weekStartDate: start, weekEndDate: end,
                // Bounds the EPL per-player detail-stat fan-out (DK crosses/
                // passes/tackles) to players someone actually drafted.
                restrictToPlayerIDs: Set(state.picks.map(\.playerID))
            )
            guard !Task.isCancelled, currentLeague?.id == leagueID,
                  currentLeague?.status == "active" else { return }
            if league.hasPlayoffs && !allPlayerResult.isComplete { return }
            let finalCFBWeek = !allPlayerResult.playerPoints.isEmpty
                && allPlayerResult.playerPoints.keys.allSatisfy { allPlayerResult.playerStats[$0]?["_CFB_FINAL"] == 1 }
            let canFinalize = league.sport != "CFB" || finalCFBWeek
            let checkTime = BestBallSeasonHelper.finalScoringCheckTime(sport: league.sport, weekEnd: end)
            let roundReady: Bool
            if league.hasPlayoffs, let bracket = playoffSnapshot, week > bracket.regularEndWeek {
                roundReady = bracket.isSeeded && bracket.rounds
                    .filter { ($0.firstWeek...$0.lastWeek).contains(week) }
                    .allSatisfy { $0.member1ID != nil && $0.member2ID != nil }
            } else {
                roundReady = true
            }
            let finalized = roundReady && canFinalize && allPlayerResult.isComplete
                && !allPlayerResult.playerPoints.isEmpty && allPlayerResult.allGamesFinal && Date() >= checkTime

            // Phase 1b: Extract per-member scores from the bulk result
            struct MemberScoringData {
                let total: Double
                let scoringIDs: [String]
                let playerPoints: [String: Double]
                let playerStats: [String: [String: Double]]
                let dailyBreakdown: [String: [String: Double]]
                let dailyStats: [String: [String: [String: Double]]]
            }
            var memberData: [String: MemberScoringData] = [:]

            for member in members {
                let roster = state.roster(for: member.id)
                let playerIDSet = Set(roster.map { $0.playerID })

                // Filter the bulk result to just this member's players
                let memberPoints = allPlayerResult.playerPoints.filter { playerIDSet.contains($0.key) }
                // With verified full coverage, a roster with no appearances earned zero.
                guard !memberPoints.isEmpty || (league.hasPlayoffs && finalized && !roster.isEmpty) else { continue }

                let memberStats = allPlayerResult.playerStats.filter { playerIDSet.contains($0.key) }
                var memberDailyBreakdown: [String: [String: Double]] = [:]
                var memberDailyStats: [String: [String: [String: Double]]] = [:]
                for (dateKey, dayPlayers) in allPlayerResult.dailyBreakdown {
                    let filtered = dayPlayers.filter { playerIDSet.contains($0.key) }
                    if !filtered.isEmpty { memberDailyBreakdown[dateKey] = filtered }
                }
                for (dateKey, dayPlayers) in allPlayerResult.dailyStats {
                    let filtered = dayPlayers.filter { playerIDSet.contains($0.key) }
                    if !filtered.isEmpty { memberDailyStats[dateKey] = filtered }
                }

                // For dingers-only mode, override playerPoints with raw HR counts
                let effectivePlayerPoints: [String: Double]
                if league.isDingersOnly {
                    effectivePlayerPoints = memberStats.mapValues { $0["HR"] ?? 0 }
                } else {
                    effectivePlayerPoints = memberPoints
                }

                let (total, scoringIDs) = BestBallScoringEngine.bestBallScore(
                    playerPoints: effectivePlayerPoints,
                    playerPositions: playerPositions,
                    sport: league.sport,
                    scoringSlots: league.scoringSlots,
                    pitcherSlots: league.pitcherSlots,
                    batterSlots: league.batterSlots,
                    scoringMode: league.scoringMode,
                    nflQB: league.nflQbStarters,
                    nflRB: league.nflRbStarters,
                    nflWR: league.nflWrStarters,
                    nflTE: league.nflTeStarters,
                    nflFLEX: league.nflFlexStarters,
                    nflSFLEX: league.nflSflexStarters,
                    eplGK: league.eplGkStarters ?? 1,
                    eplDEF: league.eplDefStarters ?? 3,
                    eplMID: league.eplMidStarters ?? 4,
                    eplFWD: league.eplFwdStarters ?? 2,
                    eplFLEX: league.eplFlexStarters ?? 1,
                    league: league
                )

                memberData[member.id] = MemberScoringData(
                    total: total, scoringIDs: scoringIDs,
                    playerPoints: effectivePlayerPoints, playerStats: memberStats,
                    dailyBreakdown: memberDailyBreakdown, dailyStats: memberDailyStats
                )
            }

            // Phase 2: Resolve H2H matchup results (skip for dingers-only)
            var memberMatchupResult: [String: String] = [:]  // memberID -> "win"/"loss"
            var memberOpponent: [String: String] = [:]        // memberID -> opponentMemberID
            let weekPairs = matchupsForWeek(week, league: league).map { [$0.member1ID, $0.member2ID] }
            if !weekPairs.isEmpty {
                for pair in weekPairs {
                    guard pair.count == 2 else { continue }
                    let m1 = pair[0], m2 = pair[1]
                    let s1 = memberData[m1]?.total ?? 0
                    let s2 = memberData[m2]?.total ?? 0

                    memberOpponent[m1] = m2
                    memberOpponent[m2] = m1
                    if s1 > s2 {
                        memberMatchupResult[m1] = "win"
                        memberMatchupResult[m2] = "loss"
                    } else if s2 > s1 {
                        memberMatchupResult[m1] = "loss"
                        memberMatchupResult[m2] = "win"
                    } else {
                        // Tie — both get a "tie" (count as neither win nor loss)
                        memberMatchupResult[m1] = "tie"
                        memberMatchupResult[m2] = "tie"
                    }
                }
            }

            // Phase 3: Batch write all weekly scores in a single POST
            // Check before either weekly or daily writes, so a failed feed
            // cannot erase previously scored players.
            let computedAllZero = memberData.values.allSatisfy { $0.total == 0 }
            let storedHasScores = weeklyScores.contains { $0.week == week && $0.totalPoints > 0 }
            if computedAllZero && storedHasScores {
                print("[BestBall] Week \(week) recompute came back all-zero over existing real scores — refusing to overwrite")
                return
            }
            if !canFinalize || (league.hasPlayoffs && !finalized) {
                for memberID in memberMatchupResult.keys { memberMatchupResult[memberID] = "pending" }
            }
            if finalized {
                for member in members where memberOpponent[member.id] == nil {
                    memberMatchupResult[member.id] = "tie" // bye / eliminated / points-only regular season
                }
            }
            let weeklyScoreEntries = members.compactMap { member -> (memberID: String, totalPoints: Double, scoringPlayerIDs: [String], playerPoints: [String: Double], playerStats: [String: [String: Double]], opponentMemberID: String?, matchupResult: String?)? in
                guard let data = memberData[member.id] else { return nil }
                return (member.id, data.total, data.scoringIDs, data.playerPoints, data.playerStats, memberOpponent[member.id], memberMatchupResult[member.id])
            }
            // Batch write all daily scores in a single POST
            var dailyEntries: [(leagueID: String, memberID: String, week: Int, gameDate: String, playerPoints: [String: Double], playerStats: [String: [String: Double]])] = []
            for member in members {
                guard let data = memberData[member.id] else { continue }
                for (dateKey, dayPoints) in data.dailyBreakdown {
                    let dayStats = data.dailyStats[dateKey] ?? [:]
                    dailyEntries.append((leagueID, member.id, week, dateKey, dayPoints, dayStats))
                }
            }
            try await SupabaseService.shared.batchUpsertDailyScores(entries: dailyEntries, accessToken: token)

            try await SupabaseService.shared.batchUpsertWeeklyScores(
                leagueID: leagueID, week: week,
                memberScores: weeklyScoreEntries,
                scorerVersion: league.scorerVersion,
                finalized: league.hasPlayoffs && finalized,
                weekEndsAt: finalized ? checkTime : nil,
                accessToken: token
            )

            guard !Task.isCancelled, currentLeague?.id == leagueID else { return }

            // Recompute standings locally from what we just computed + existing scores
            // Build updated weeklyScores from DB + this week's new data
            var updatedScores = weeklyScores.filter { $0.week != week }
            for member in members {
                guard let data = memberData[member.id] else { continue }
                updatedScores.append(BestBallWeeklyScore(
                    id: "\(leagueID)-\(member.id)-\(week)",
                    leagueID: leagueID, memberID: member.id, week: week,
                    totalPoints: data.total, scoringPlayerIDs: data.scoringIDs,
                    playerPoints: data.playerPoints, playerStats: data.playerStats,
                    opponentMemberID: memberOpponent[member.id],
                    matchupResult: memberMatchupResult[member.id], isFinal: league.hasPlayoffs && finalized
                ))
            }
            weeklyScores = updatedScores

            let newStandings = BestBallPlayoffs.standings(league: league, members: currentMembers, scores: updatedScores, saved: playoffRecords[league.id])

            // Batch write standings in a single POST
            let standingEntries = newStandings.map { s in
                (leagueID: leagueID, memberID: s.memberID, totalPoints: s.totalPoints, weeksScored: s.weeksScored, rank: s.rank, wins: s.wins, losses: s.losses)
            }
            try await SupabaseService.shared.batchUpsertStandings(standings: standingEntries, accessToken: token)

            if league.hasPlayoffs {
                if finalized, let saved = try await SupabaseService.shared.refreshBestBallPlayoffs(leagueID: leagueID, accessToken: token) {
                    playoffRecords[leagueID] = saved
                    if saved.completedAt != nil { currentLeague?.status = "completed" }
                }
            }

            // Advance week if applicable
            if !league.hasPlayoffs && advanceWeek && canFinalize {
                if week < league.totalWeeks {
                    try await SupabaseService.shared.updateLeagueWeek(
                        leagueID: leagueID, week: week + 1, accessToken: token
                    )
                } else {
                    try await SupabaseService.shared.updateLeagueStatus(
                        leagueID: leagueID, status: "completed", accessToken: token
                    )
                }
            }
        } catch is CancellationError {
            // Task was cancelled (e.g. user navigated away) — don't show error
        } catch let error as NSError where error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
            // URLSession request was cancelled — don't show error
        } catch {
            self.error = "Week \(week) scoring error: \(error.localizedDescription)"
            print("[BestBall] Scoring error for week \(week): \(error)")
        }
    }

    /// Catches up scoring for all past weeks that haven't been scored yet, up to the real current week.
    /// Also re-scores weeks that have incomplete data (0 points or missing matchup results).
    /// Pull-to-refresh on My Team / Matchup: re-score the week on screen now
    /// instead of waiting for the 30s poll (which stops once a week reads
    /// final) — then reload so rows, totals and matchups pick it up.
    func refreshSelectedWeekScores() async {
        guard let league = currentLeague, let state = draftState,
              let token = accessToken, league.status == "active" else { return }
        await computeWeeklyScoresForWeek(leagueID: league.id, week: selectedWeek, league: league,
                                         state: state, token: token, advanceWeek: false)
        await loadLeagueDetail(leagueID: league.id)
    }

    @ObservationIgnored private var scoringWeeksInFlight: Set<String> = []
    @ObservationIgnored private var catchUpInFlight: Set<String> = []

    func catchUpScoring(leagueID: String, finishedWeeksOnly: Bool = false) async {
        guard let league = currentLeague, league.id == leagueID, let state = draftState,
              let token = accessToken, league.status == "active" else {
            return
        }

        guard catchUpInFlight.insert(leagueID).inserted else { return }
        defer { catchUpInFlight.remove(leagueID) }

        if league.sport == "EPL" { await EPLMatchweekProvider.refreshIfStale() }
        let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
        let targetWeek = min(realWeek, league.totalWeeks)

        // Figure out which weeks actually need scoring BEFORE starting any work
        var weeksToScore: [Int] = []
        let firstWeek = league.hasPlayoffs ? league.scoringStartWeek
            : BestBallSeasonHelper.startWeek(sport: league.sport, startDay: startDay(for: league))
        for week in firstWeek...max(firstWeek, targetWeek) where week <= targetWeek {
            let weekScores = weeklyScores.filter { $0.week == week }
            let (_, catchUpWeekEnd) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: week)
            let weekEndedLongEnough = Date() > (Calendar.current.date(byAdding: .day, value: 1, to: catchUpWeekEnd) ?? catchUpWeekEnd)
            if finishedWeeksOnly && Date() < BestBallSeasonHelper.finalScoringCheckTime(sport: league.sport, weekEnd: catchUpWeekEnd) { continue }
            let hasEveryMember = !weekScores.isEmpty && Set(weekScores.map(\.memberID)) == Set(currentMembers.map(\.id))
            let isFullyScored = hasEveryMember && (league.hasPlayoffs ? weekScores.allSatisfy(\.isFinal)
                : weekEndedLongEnough && weekScores.allSatisfy { $0.isFinalized(for: league.sport) }
                    && weekScores.contains(where: { $0.totalPoints > 0 }))

            if !isFullyScored {
                weeksToScore.append(week)
            }
        }

        guard !weeksToScore.isEmpty else {
            catchUpProgress = ""
            return
        }

        // Score only the weeks that need it
        for (idx, week) in weeksToScore.enumerated() {
            guard !Task.isCancelled, currentLeague?.id == leagueID, currentLeague?.status == "active" else { break }

            catchUpProgress = "Scoring week \(week) of \(targetWeek) (\(idx + 1)/\(weeksToScore.count))..."

            let (_, catchUpWeekEnd) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: week)
            let weekEndedLongEnough = Date() > (Calendar.current.date(byAdding: .day, value: 1, to: catchUpWeekEnd) ?? catchUpWeekEnd)
            let shouldAdvance = week >= league.currentWeek && weekEndedLongEnough

            await computeWeeklyScoresForWeek(
                leagueID: leagueID, week: week,
                league: league, state: state,
                token: token, advanceWeek: shouldAdvance
            )
        }

        catchUpProgress = ""
        // Single reload at the end to pick up all new data
        guard !Task.isCancelled, currentLeague?.id == leagueID else { return }
        let priorWeek = selectedWeek
        await loadLeagueDetail(leagueID: leagueID)
        if finishedWeeksOnly, currentLeague?.id == leagueID, selectedWeek != priorWeek {
            selectedWeek = priorWeek
            if let league = currentLeague { loadMatchupsForWeek(week: priorWeek, league: league) }
            await loadDailyScores(leagueID: leagueID, week: priorWeek)
            resetSelectedDate()
        }
    }

    // MARK: - Live Scoring

    func startLiveScoring(leagueID: String) {
        stopLiveScoring()
        isLivePolling = true
        livePollTask = Task {
            while !Task.isCancelled && isLivePolling {
                await refreshLiveScores(leagueID: leagueID)
                try? await Task.sleep(nanoseconds: 30_000_000_000) // 30s
            }
        }
    }

    func stopLiveScoring() {
        isLivePolling = false
        livePollTask?.cancel()
        livePollTask = nil
    }

    private func refreshLiveScores(leagueID: String) async {
        guard let league = currentLeague, let state = draftState,
              let token = accessToken else { return }
        // Never live-rescore a completed league (see computeWeeklyScores).
        guard league.status == "active" else { return }

        let week = selectedWeek
        guard let (start, end) = leagueWeekRange(league, week: week) else { return }

        if league.sport == "CFB" {
            let saved = weeklyScores.filter { $0.leagueID == leagueID && $0.week == week }
            if !saved.isEmpty,
               Set(saved.map(\.memberID)) == Set(currentMembers.map(\.id)),
               saved.allSatisfy({ $0.isFinalized(for: "CFB") }) { return }
            // One shared snapshot per league, with final matchup results.
            // Per-member polling fetched the same week ten times and could
            // clear a finished matchup's win/loss while viewing its roster.
            await computeWeeklyScoresForWeek(leagueID: leagueID, week: week, league: league,
                                             state: state, token: token, advanceWeek: false)
            loadMatchupsForWeek(week: selectedWeek, league: league)
            return
        }

        var playerPositions: [String: String] = [:]
        for pick in state.picks {
            playerPositions[pick.playerID] = pick.playerPosition
        }

        do {
            for member in currentMembers {
                let roster = state.roster(for: member.id)
                let playerIDs = roster.map { $0.playerID }

                let result = try await scoringProvider.scoring(for: league).fetchWeeklyPointsWithStats(
                    sport: league.sport, playerIDs: playerIDs,
                    weekStartDate: start, weekEndDate: end
                )

                guard !result.playerPoints.isEmpty else { continue }

                // For dingers-only mode, override playerPoints with raw HR counts
                let effectivePlayerPoints: [String: Double]
                if league.isDingersOnly {
                    effectivePlayerPoints = result.playerStats.mapValues { $0["HR"] ?? 0 }
                } else {
                    effectivePlayerPoints = result.playerPoints
                }

                let (total, scoringIDs) = BestBallScoringEngine.bestBallScore(
                    playerPoints: effectivePlayerPoints,
                    playerPositions: playerPositions,
                    sport: league.sport,
                    scoringSlots: league.scoringSlots,
                    pitcherSlots: league.pitcherSlots,
                    batterSlots: league.batterSlots,
                    scoringMode: league.scoringMode,
                    nflQB: league.nflQbStarters,
                    nflRB: league.nflRbStarters,
                    nflWR: league.nflWrStarters,
                    nflTE: league.nflTeStarters,
                    nflFLEX: league.nflFlexStarters,
                    nflSFLEX: league.nflSflexStarters,
                    eplGK: league.eplGkStarters ?? 1,
                    eplDEF: league.eplDefStarters ?? 3,
                    eplMID: league.eplMidStarters ?? 4,
                    eplFWD: league.eplFwdStarters ?? 2,
                    eplFLEX: league.eplFlexStarters ?? 1,
                    league: league
                )

                // Find opponent (skip for dingers-only)
                var opponentID: String?
                let weekPairs = matchupsForWeek(week, league: league).map { [$0.member1ID, $0.member2ID] }
                if !weekPairs.isEmpty {
                    for pair in weekPairs {
                        if pair.contains(member.id), let other = pair.first(where: { $0 != member.id }) {
                            opponentID = other
                            break
                        }
                    }
                }

                // Partial fetch below the stored total: subset, not a
                // correction — leave the stored row alone.
                let stored = weeklyScores.first { $0.memberID == member.id && $0.week == week }?.totalPoints ?? 0
                if !result.isComplete, total < stored {
                    print("[BestBall] wk\(week) \(member.displayName): partial fetch scored \(total) < stored \(stored) — keeping stored")
                    continue
                }
                try await SupabaseService.shared.upsertWeeklyScore(
                    leagueID: leagueID, memberID: member.id, week: week,
                    totalPoints: total, scoringPlayerIDs: scoringIDs,
                    playerPoints: result.playerPoints,
                    playerStats: result.playerStats,
                    opponentMemberID: opponentID,
                    scorerVersion: league.scorerVersion,
                    accessToken: token
                )
            }

            // Reload scores
            let scoreRecords = try await SupabaseService.shared.fetchWeeklyScores(leagueID: leagueID, accessToken: token)
            weeklyScores = trustedForDisplay(scoreRecords.map { $0.toModel() })

            if let league = currentLeague {
                loadMatchupsForWeek(week: selectedWeek, league: league)
                // Keep Standings on the same rows the matchup cards use.
                if !currentMembers.isEmpty {
                    standings = BestBallPlayoffs.standings(league: league, members: currentMembers, scores: weeklyScores, saved: playoffRecords[league.id])
                }
            }
        } catch {
            // Silently continue on live poll errors
        }
    }

    // MARK: - Daily Scores

    /// Delete stored scores for any week whose window hasn't STARTED yet.
    /// Such a row is impossible by definition and only exists because it was
    /// computed against different week boundaries — EPL's legacy Mon-Sun math
    /// filed Chelsea's Monday matchweek-1 game under week 2, leaving Palmer's
    /// GW1 line (and a phantom matchup WIN) sitting in an unplayed week.
    /// Re-scoring then rewrites the correct week on the next pass.
    private func purgeFutureWeekScores(leagueID: String, token: String) async {
        guard let league = currentLeague, !weeklyScores.isEmpty else { return }
        if league.sport == "EPL" { await EPLMatchweekProvider.refreshIfStale() }
        let now = Date()
        let futureWeeks = Set(weeklyScores.map(\.week)).filter { week in
            guard week >= 1, week <= league.totalWeeks else { return false }
            let (start, _) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: week)
            return start > now
        }
        guard !futureWeeks.isEmpty else { return }
        for week in futureWeeks.sorted() {
            print("[BestBall] Purging stored scores for \(league.sport) week \(week) — that week hasn't started yet")
            try? await SupabaseService.shared.deleteWeeklyScores(leagueID: leagueID, week: week, accessToken: token)
        }
        weeklyScores.removeAll { futureWeeks.contains($0.week) }

        // Standings were computed WITH those points (and their phantom
        // matchup W/L) — rebuild from what's left.
        if !currentMembers.isEmpty {
            let rebuilt = BestBallPlayoffs.standings(league: league, members: currentMembers, scores: weeklyScores, saved: playoffRecords[league.id])
            let rows = rebuilt.map { s in
                (leagueID: leagueID, memberID: s.memberID, totalPoints: s.totalPoints,
                 weeksScored: s.weeksScored, rank: s.rank, wins: s.wins, losses: s.losses)
            }
            try? await SupabaseService.shared.batchUpsertStandings(standings: rows, accessToken: token)
            standings = rebuilt
        }

        // The league's stored currentWeek advanced off those bogus scores;
        // pull it back so scoring resumes at the real matchweek.
        let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
        if league.currentWeek > realWeek {
            try? await SupabaseService.shared.updateLeagueWeek(
                leagueID: leagueID, week: realWeek, accessToken: token
            )
            if let record = try? await SupabaseService.shared.fetchLeague(id: leagueID, accessToken: token) {
                currentLeague = record.toModel()
            }
        }
    }

    /// Load the draft player pool for the RANKINGS PREVIEW shown in the
    /// pre-draft lobby — same provider, same ordering as the draft board
    /// (ADP-aware for NFL), so what people study while waiting is exactly
    /// what they'll draft from. No-op once loaded for this league's pool.
    func loadPlayerRankingsIfNeeded() async {
        guard let league = currentLeague else { return }
        let poolKey = "\(league.sport)|\(league.cfbPool ?? "all")"
        if !availablePlayers.isEmpty && availablePlayersKey == poolKey { return }
        var players = (try? await playerProvider.fetchPlayers(sport: league.sport, cfbPool: league.cfbPool)) ?? []
        if league.isDingersOnly {
            players = players.filter { !BestBallLineupConfig.isPitcher($0.position) }
        }
        availablePlayers = players
        availablePlayersKey = poolKey
    }

    /// Team → that day's opponent for the roster view's selected date, so
    /// each row can show "@MNC" / "vs ARS" and a plays-today marker.
    /// A team's game in the selected day/week: opponent, venue side, kickoff,
    /// and ESPN's live state so the roster rows can say "Sat 10:00 AM",
    /// "1st 36'" / "Q4 3:56", or "Final" without another fetch.
    struct BBDayFixture {
        let opp: String
        let home: Bool
        var kickoff: Date? = nil
        var state: String = "pre"      // pre / in / post
        var period: Int = 0
        var clock: String = ""         // ESPN displayClock ("36'", "3:56")
        var teamScore: Int? = nil      // this team's score (nil pre-game)
        var oppScore: Int? = nil
    }
    var dayFixtures: [String: BBDayFixture] = [:]
    @ObservationIgnored private var dayFixturesKey: String?
    @ObservationIgnored private var dayFixturesFetchedAt: Date?

    func loadDayFixtures() async {
        guard let league = currentLeague else { return }
        let sportPath: String?
        switch league.sport {
        case "EPL": sportPath = "soccer/eng.1"
        case "NFL": sportPath = "football/nfl"
        case "CFB": sportPath = "football/college-football"
        case "MLB": sportPath = "baseball/mlb"
        case "NHL": sportPath = "hockey/nhl"
        case "NBA": sportPath = "basketball/nba"
        case "NCAAB": sportPath = "basketball/mens-college-basketball"
        default: sportPath = nil
        }
        // The map is keyed by team abbreviation and shared across leagues:
        // opening an NHL league after a CFB one showed Reinhart "FLA vs FAU
        // Final W 66-21" (the Gators' game). Never keep another sport's map.
        if let k = dayFixturesKey, !k.hasPrefix(league.sport + "|") {
            dayFixtures = [:]
            dayFixturesKey = nil
        }
        guard let sportPath else { return }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        // Football is one slate a week and has no day strip, so scope the
        // fixtures to the WHOLE WEEK — keying off selectedDate alone only
        // ever fetched the week's first day (a Tuesday for CFB, the Thursday
        // opener for NFL), leaving everyone but the Thursday game blank.
        // Weekly sports: one game per team per week — fixtures for the whole
        // week (EPL matchweeks included; one match a week, no day split).
        let isWeekly = league.sport == "NFL" || league.sport == "CFB" || league.sport == "EPL"
        // One scoreboard call per DAY of the window, merged. The single
        // range call ("dates=20260901-20260907") left the Labor Day Monday
        // FSU–SMU game out for CFB — SMU/FSU players sat with no kickoff and
        // no score line on week 1 — while the per-day loop the scorer uses
        // sees it fine. Seven small calls a minute at most.
        var dateKeys: [String] = []
        if isWeekly {
            let (start, end) = BestBallSeasonHelper.weekDateRange(sport: league.sport, week: selectedWeek)
            var day = start
            while day <= end {
                dateKeys.append(df.string(from: day))
                day = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400)
            }
        } else {
            dateKeys = [df.string(from: selectedDate)]
        }
        let key = "\(league.sport)|\(dateKeys.joined(separator: ","))"
        // Same window: re-fetch at most once a minute so live state/clock
        // stay current; a different window always fetches.
        if dayFixturesKey == key, let at = dayFixturesFetchedAt, Date().timeIntervalSince(at) < 60 { return }
        // CFB scoreboard defaults to Top 25 — groups=80 covers all of FBS.
        let extra = league.sport == "CFB" ? "&groups=80&limit=400" : league.sport == "NCAAB" ? "&groups=50&limit=400" : "&limit=100"
        let path = sportPath
        let events: [[String: Any]] = await withTaskGroup(of: [[String: Any]].self) { group in
            for dateKey in dateKeys {
                group.addTask {
                    guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard?dates=\(dateKey)\(extra)") else { return [] }
                    var req = URLRequest(url: url)
                    req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                    guard let (data, _) = try? await URLSession.shared.data(for: req),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let dayEvents = json["events"] as? [[String: Any]] else { return [] }
                    return dayEvents
                }
            }
            var all: [[String: Any]] = []
            for await batch in group { all.append(contentsOf: batch) }
            return all
        }
        guard !events.isEmpty else { return }
        var map: [String: BBDayFixture] = [:]
        for event in events {
            guard let comp = (event["competitions"] as? [[String: Any]])?.first,
                  let competitors = comp["competitors"] as? [[String: Any]] else { continue }
            var homeAb: String?
            var awayAb: String?
            var homeScore: Int?
            var awayScore: Int?
            for c in competitors {
                let ab = (c["team"] as? [String: Any])?["abbreviation"] as? String
                let sc = (c["score"] as? String).flatMap(Int.init) ?? (c["score"] as? Int)
                if (c["homeAway"] as? String) == "home" { homeAb = ab; homeScore = sc } else { awayAb = ab; awayScore = sc }
            }
            if let h = homeAb, let a = awayAb {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime]
                let kickoff = (event["date"] as? String).flatMap { iso.date(from: $0) }
                let status = comp["status"] as? [String: Any] ?? event["status"] as? [String: Any] ?? [:]
                let state = ((status["type"] as? [String: Any])?["state"] as? String) ?? "pre"
                let period = (status["period"] as? Int) ?? 0
                let clock = (status["displayClock"] as? String) ?? ""
                let started = state != "pre"
                map[h] = BBDayFixture(opp: a, home: true, kickoff: kickoff, state: state, period: period, clock: clock,
                                      teamScore: started ? homeScore : nil, oppScore: started ? awayScore : nil)
                map[a] = BBDayFixture(opp: h, home: false, kickoff: kickoff, state: state, period: period, clock: clock,
                                      teamScore: started ? awayScore : nil, oppScore: started ? homeScore : nil)
            }
        }
        dayFixturesKey = key
        dayFixturesFetchedAt = Date()
        dayFixtures = map
    }

    func loadDailyScores(leagueID: String, week: Int) async {
        guard let token = accessToken else { return }
        do {
            let records = try await SupabaseService.shared.fetchDailyScores(
                leagueID: leagueID, week: week, accessToken: token
            )
            dailyScores = records.map { $0.toModel() }
        } catch {
            // Silently handle
        }
    }

    // MARK: - Dingers-Only Live HR

    /// Live HR counts per member per player, fetched directly from ESPN for today.
    /// Key: memberID -> [playerID: hrCount]
    var liveHRByMember: [String: [String: Double]] = [:]

    /// Whether HR counts are currently being fetched.
    var isLoadingDingersHR: Bool = false

    /// Timestamp of last successful HR fetch, keyed by leagueID.
    private var dingersHRCacheTime: [String: Date] = [:]

    /// Cached league ID for which liveHRByMember was fetched.
    private var dingersHRCacheLeagueID: String?

    /// Fetches season HR counts for all members using lightweight per-player stats endpoint.
    /// Uses a 5-minute cache to avoid redundant refetches when switching between tabs/teams.
    func refreshDingersLive(leagueID: String, forceRefresh: Bool = false) async {
        guard let league = currentLeague, league.isDingersOnly,
              let state = draftState else { return }

        // Skip if we have a recent cache for this league (within 5 minutes)
        if !forceRefresh,
           dingersHRCacheLeagueID == leagueID,
           let lastFetch = dingersHRCacheTime[leagueID],
           Date().timeIntervalSince(lastFetch) < 300,
           !liveHRByMember.isEmpty {
            return
        }

        isLoadingDingersHR = true

        // Collect all unique player IDs across all members
        var allPlayerIDs: Set<String> = []
        var memberRosters: [String: [String]] = [:]
        for member in currentMembers {
            let roster = state.roster(for: member.id)
            let playerIDs = roster.map { $0.playerID }
            memberRosters[member.id] = playerIDs
            allPlayerIDs.formUnion(playerIDs)
        }

        // Single batch fetch of HR counts for all unique players
        let hrCounts = await scoringProvider.fetchSeasonHRCounts(playerIDs: Array(allPlayerIDs))

        // Distribute HR counts back to each member
        var result: [String: [String: Double]] = [:]
        for member in currentMembers {
            guard let playerIDs = memberRosters[member.id] else { continue }
            var memberHR: [String: Double] = [:]
            for pid in playerIDs {
                if let hr = hrCounts[pid], hr > 0 {
                    memberHR[pid] = Double(hr)
                }
            }
            result[member.id] = memberHR
        }

        liveHRByMember = result
        dingersHRCacheTime[leagueID] = Date()
        dingersHRCacheLeagueID = leagueID
        isLoadingDingersHR = false
    }

    // MARK: - Join by Invite Code

    func joinLeagueByCode(_ code: String) async -> BestBallLeague? {
        guard let token = accessToken else {
            self.error = "Not signed in"
            return nil
        }
        do {
            guard let record = try await SupabaseService.shared.fetchLeagueByInviteCode(code: code, accessToken: token) else {
                self.error = "No league found with that code"
                return nil
            }
            let league = record.toModel()
            guard league.status == "open" else {
                self.error = "League is no longer open"
                return nil
            }
            let joined = await joinLeague(league)
            return joined ? league : nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    // MARK: - Commissioner Settings

    func updateLeagueSettings(leagueID: String, title: String, maxMembers: Int, rosterSize: Int, isPrivate: Bool, pitcherSlots: Int = 2, batterSlots: Int = 6, nflQB: Int = 1, nflRB: Int = 2, nflWR: Int = 2, nflTE: Int = 1, nflFLEX: Int = 2, nflSFLEX: Int = 0, nbaPG: Int? = nil, nbaSG: Int? = nil, nbaSF: Int? = nil, nbaPF: Int? = nil, nbaC: Int? = nil, nbaFLEX: Int? = nil, eplGK: Int? = nil, eplDEF: Int? = nil, eplMID: Int? = nil, eplFWD: Int? = nil, eplFLEX: Int? = nil, entryFee: Int? = nil, pickTimerSeconds: Int? = nil, cfbPool: String? = nil) async {
        guard let token = accessToken else { return }
        do {
            try await SupabaseService.shared.updateLeagueSettings(
                leagueID: leagueID, title: title, maxMembers: maxMembers,
                rosterSize: rosterSize, isPrivate: isPrivate,
                pitcherSlots: pitcherSlots, batterSlots: batterSlots,
                nflQB: nflQB, nflRB: nflRB, nflWR: nflWR, nflTE: nflTE, nflFLEX: nflFLEX, nflSFLEX: nflSFLEX,
                nbaPG: nbaPG, nbaSG: nbaSG, nbaSF: nbaSF, nbaPF: nbaPF, nbaC: nbaC, nbaFLEX: nbaFLEX,
                eplGK: eplGK, eplDEF: eplDEF, eplMID: eplMID, eplFWD: eplFWD, eplFLEX: eplFLEX,
                entryFee: entryFee,
                pickTimerSeconds: pickTimerSeconds,
                cfbPool: cfbPool,
                accessToken: token
            )
            await loadLeagueDetail(leagueID: leagueID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Helpers

    var myMemberID: String? {
        guard let uid = userID else { return nil }
        return currentMembers.first(where: { $0.userID == uid })?.id
    }

    var isHost: Bool { isCommish }

    var isCommish: Bool {
        guard let uid = userID else { return false }
        // V3: check created_by field
        if let createdBy = currentLeague?.createdBy {
            return createdBy == uid
        }
        // Backward compat: first non-bot member is host
        let nonBots = currentMembers.filter { !$0.isBot }.sorted(by: { $0.slotIndex < $1.slotIndex })
        return nonBots.first?.userID == uid
    }

    var isMyTurn: Bool {
        guard let state = draftState, let myID = myMemberID else { return false }
        return state.onTheClockMemberID == myID
    }

    func memberName(for id: String) -> String {
        currentMembers.first(where: { $0.id == id })?.displayName ?? "Unknown"
    }

    /// Bye week for an NFL team abbreviation; nil for other sports or
    /// before the bye table has loaded.
    func byeWeek(forTeam team: String) -> Int? {
        nflByeWeeks[team.uppercased()]
    }

    /// Display string for a team's bye week(s): NFL has exactly one
    /// ("10"); CFB can have several open weeks in the Best Ball grid
    /// ("6,12"). nil when unknown or the table hasn't loaded.
    /// SPORT-GATED: one VM serves every league, and CFB/NFL team
    /// abbreviations collide ("MIA" = Hurricanes AND Dolphins) — an
    /// ungated lookup showed Dolphins byes on Hurricanes players after
    /// visiting an NFL league.
    func byeLabel(forTeam team: String) -> String? {
        switch currentLeague?.sport {
        case "NFL":
            return nflByeWeeks[team.uppercased()].map(String.init)
        case "CFB":
            if let byes = cfbByeWeeks[team.uppercased()], !byes.isEmpty {
                return byes.map(String.init).joined(separator: ",")
            }
            return nil
        default:
            return nil
        }
    }

    private var byeWeeksFetchAttempted = false
    func loadNFLByeWeeksIfNeeded() async {
        guard currentLeague?.sport == "NFL", nflByeWeeks.isEmpty,
              !byeWeeksFetchAttempted else { return }
        byeWeeksFetchAttempted = true
        nflByeWeeks = await NFLByeWeekProvider.fetchByeWeeks()
    }

    private var cfbByeWeeksFetchAttempted = false
    func loadCFBByeWeeksIfNeeded() async {
        guard currentLeague?.sport == "CFB", cfbByeWeeks.isEmpty,
              !cfbByeWeeksFetchAttempted else { return }
        cfbByeWeeksFetchAttempted = true
        cfbByeWeeks = await CFBByeWeekProvider.fetchByeWeeks()
        // A partial result (network flake mid-draft) shouldn't stick for
        // the whole session — let the next league load retry.
        if cfbByeWeeks.count < 100 {
            cfbByeWeeksFetchAttempted = false
        }
    }

    /// Positions still needed to meet draft minimums for a member
    func positionsNeeded(for memberID: String, sport: String) -> [String: Int] {
        guard let state = draftState else { return [:] }
        let roster = state.roster(for: memberID)
        let league = currentLeague
        let minimums = league.map { BestBallLineupConfig.draftMinimums(for: $0) } ?? BestBallLineupConfig.draftMinimums(
            for: sport,
            pitcherSlots: league?.pitcherSlots ?? 2,
            batterSlots: league?.batterSlots ?? 6,
            nflQB: league?.nflQbStarters ?? 1,
            nflRB: league?.nflRbStarters ?? 2,
            nflWR: league?.nflWrStarters ?? 2,
            nflTE: league?.nflTeStarters ?? 1,
            eplGK: league?.eplGkStarters ?? 1,
            eplDEF: league?.eplDefStarters ?? 3,
            eplMID: league?.eplMidStarters ?? 4,
            eplFWD: league?.eplFwdStarters ?? 2
        )
        // Matching, so a combo player (NBA "PF/C") covers one open group.
        return BestBallLineupConfig.unmetMinimums(positions: roster.map(\.playerPosition), minimums: minimums, sport: sport)
    }
}
