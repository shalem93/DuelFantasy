import Foundation
import SwiftUI

/// Standing row for a survivor pool: the server entry plus the
/// elimination week computed client-side from final scores.
/// My graded finish in one pool, for Fantasy Past Results.
struct SurvivorFinalResult {
    let poolID: String
    let fee: Int
    let rank: Int
    let totalEntries: Int
    let weeksSurvived: Int
    let rrDelta: Int
}

struct SurvivorStanding: Identifiable {
    let entry: SurvivorEntryRecord
    let eliminatedWeek: Int?
    var id: String { entry.id }
    var isAlive: Bool { eliminatedWeek == nil }
}

@MainActor
@Observable
final class SurvivorViewModel {
    // Auth (synced from ContentView)
    var userID: String?
    var accessToken: String?
    var profileName: String = ""

    var entriesByPool: [String: [SurvivorEntryRecord]] = [:]
    var picksByPool: [String: [SurvivorPickRecord]] = [:]
    var gamesByWeek: [Int: [SurvivorGame]] = [:]
    var currentWeek: Int = 1
    var hasLoadedLobby = false
    var isLoading = false
    var isJoining = false
    var isSavingPick = false
    var error: String?

    private let provider = NFLSurvivorScheduleProvider()
    private let now: () -> Date
    /// Last graded week once the season is closed early; see SurvivorSeason.
    let concludedAfterWeek: Int?

    init(now: @escaping () -> Date = { Date() },
         concludedAfterWeek: Int? = SurvivorSeason.concludedAfterWeek) {
        self.now = now
        self.concludedAfterWeek = concludedAfterWeek
    }

    var isConcluded: Bool { concludedAfterWeek != nil }
    /// Final week that counts — 18 normally, earlier once concluded.
    var finalWeek: Int { concludedAfterWeek ?? SurvivorSeason.totalWeeks }

    // MARK: - Derived

    var seasonStarted: Bool {
        gamesByWeek[1]?.contains(where: isGameLocked) ?? false
    }

    /// Entry stays open while Week 1 has a game that can still be picked.
    /// Missing schedule data never opens registration or triggers refunds.
    var registrationOpen: Bool {
        if isConcluded { return false }
        return gamesByWeek[1]?.contains { !isGameLocked($0) } ?? false
    }

    var registrationClosed: Bool {
        if isConcluded { return true }
        guard let games = gamesByWeek[1], !games.isEmpty else { return false }
        return games.allSatisfy(isGameLocked)
    }

    /// Last opportunity to make a pick; individual games lock earlier.
    func weekLockDate(_ week: Int) -> Date? {
        gamesByWeek[week]?.map(\.date).max()
    }

    func isGameLocked(_ game: SurvivorGame) -> Bool {
        game.state != "pre" || now() >= game.date
    }

    func isWeekLocked(_ week: Int) -> Bool {
        guard let games = gamesByWeek[week], !games.isEmpty else { return true }
        return games.allSatisfy(isGameLocked)
    }

    func isPickLocked(_ pick: SurvivorPickRecord) -> Bool {
        guard let game = gamesByWeek[pick.week]?.first(where: { $0.involves(pick.teamAbbr) }) else { return true }
        return isGameLocked(game)
    }

    func canPickTeam(poolID: String, week: Int, teamAbbr: String) -> Bool {
        guard !isConcluded, week == currentWeek, let mine = myEntry(poolID: poolID), mine.status == "alive",
              displayedElimination(poolID: poolID, entry: mine) == nil,
              let game = gamesByWeek[week]?.first(where: { $0.involves(teamAbbr) }),
              !isGameLocked(game),
              !usedTeams(poolID: poolID, excludingWeek: week).contains(teamAbbr) else { return false }
        // Once the selected team's game starts, that week's choice is final,
        // even while other games remain available to users without a pick.
        if let existing = myPick(poolID: poolID, week: week), isPickLocked(existing) { return false }
        // A lone survivor (or a split) has already won — the pool is over,
        // nobody keeps picking.
        if poolWinners(poolID: poolID) != nil { return false }
        return true
    }

    func isWeekComplete(_ week: Int) -> Bool {
        guard let games = gamesByWeek[week], !games.isEmpty else { return false }
        return games.allSatisfy { $0.state == "post" }
    }

    func myEntry(poolID: String) -> SurvivorEntryRecord? {
        guard let uid = userID else { return nil }
        return entriesByPool[poolID]?.first { $0.userID == uid }
    }

    func pick(poolID: String, userID uid: String, week: Int) -> SurvivorPickRecord? {
        picksByPool[poolID]?.first { $0.userID == uid && $0.week == week }
    }

    func myPick(poolID: String, week: Int) -> SurvivorPickRecord? {
        guard let uid = userID else { return nil }
        return pick(poolID: poolID, userID: uid, week: week)
    }

    /// A switch releases the current week's unstarted team, but never a team
    /// selected in another week. The selected game's lock is checked separately.
    func usedTeams(poolID: String, excludingWeek week: Int? = nil) -> Set<String> {
        guard let uid = userID else { return [] }
        let picks = (picksByPool[poolID] ?? []).filter { $0.userID == uid && $0.week != week }
        return Set(picks.map(\.teamAbbr))
    }

    func joinDenialReason(fee: Int) -> String? {
        let poolID = SurvivorSeason.poolID(fee: fee)
        if myEntry(poolID: poolID) != nil { return nil }   // joined = no denial, just no re-join
        if isConcluded { return "This season's pools are final" }
        if registrationClosed { return "Entries closed — the final Week 1 game has started" }
        if !registrationOpen { return "Loading the Week 1 schedule…" }
        let balance = UserDefaults.standard.integer(forKey: "rr_score")
        if balance < fee { return "Not enough RR (balance: \(balance))" }
        return nil
    }

    // MARK: - Grading (client-side, from final scores)

    /// First week the user busted: a completed week with a losing/tied
    /// pick, or a locked-and-completed week with no pick at all. Only
    /// fully-final weeks grade — a week in progress never eliminates.
    func computedEliminationWeek(poolID: String, userID uid: String) -> Int? {
        let picks = (picksByPool[poolID] ?? []).filter { $0.userID == uid }
        let picksByWeek = Dictionary(picks.map { ($0.week, $0) }, uniquingKeysWith: { a, _ in a })
        guard seasonStarted else { return nil }
        for week in 1...finalWeek {
            guard isWeekComplete(week) else { break }
            guard let pick = picksByWeek[week] else { return week }
            guard let game = gamesByWeek[week]?.first(where: { $0.involves(pick.teamAbbr) }) else { continue }
            if game.winnerAbbr != pick.teamAbbr { return week }
        }
        return nil
    }

    func standings(poolID: String) -> [SurvivorStanding] {
        let rows = (entriesByPool[poolID] ?? []).map { entry in
            SurvivorStanding(entry: entry, eliminatedWeek: computedEliminationWeek(poolID: poolID, userID: entry.userID))
        }
        return rows.sorted { a, b in
            switch (a.eliminatedWeek, b.eliminatedWeek) {
            case (nil, nil): return a.entry.entryName < b.entry.entryName
            case (nil, _): return true
            case (_, nil): return false
            case let (x?, y?): return x != y ? x > y : a.entry.entryName < b.entry.entryName
            }
        }
    }

    func aliveCount(poolID: String) -> Int {
        // Before this pool's picks are loaded (lobby), computed grading
        // would read every entry as a missed-pick elimination — fall back
        // to the server-persisted status.
        guard picksByPool[poolID] != nil else {
            return (entriesByPool[poolID] ?? []).filter { $0.status == "alive" }.count
        }
        return standings(poolID: poolID).filter(\.isAlive).count
    }

    /// Elimination week for display: computed from final scores once this
    /// pool's picks are in memory, otherwise the server-persisted status.
    func displayedElimination(poolID: String, entry: SurvivorEntryRecord) -> Int? {
        guard picksByPool[poolID] != nil else {
            return entry.status == "eliminated" ? (entry.eliminatedWeek ?? 1) : nil
        }
        return computedEliminationWeek(poolID: poolID, userID: entry.userID)
    }

    func poolPot(poolID: String) -> Int {
        SurvivorSeason.fee(fromPoolID: poolID) * (entriesByPool[poolID]?.count ?? 0)
    }

    /// Winners once the pool is decided; nil while it's still running.
    /// One survivor left → they win. Everyone busted the same week → the
    /// last-out group splits. Multiple alive after week 18 → they split.
    func poolWinners(poolID: String) -> [SurvivorStanding]? {
        let entries = entriesByPool[poolID] ?? []
        // Never judge a pool before its picks are loaded — with an empty
        // pick set every entry grades as a week-1 missed-pick elimination.
        guard picksByPool[poolID] != nil, seasonStarted, entries.count >= 2 else { return nil }
        let rows = standings(poolID: poolID)
        let lastCompleteWeek = (1...finalWeek).last(where: { isWeekComplete($0) }) ?? 0
        guard lastCompleteWeek >= 1 else { return nil }
        let alive = rows.filter(\.isAlive)
        if alive.count == 1 { return alive }
        if alive.isEmpty {
            guard let maxWeek = rows.compactMap(\.eliminatedWeek).max() else { return nil }
            return rows.filter { $0.eliminatedWeek == maxWeek }
        }
        if lastCompleteWeek >= finalWeek { return alive }
        return nil
    }

    /// Pool is over: decided by poolWinners, or the season was concluded.
    func isPoolFinal(poolID: String) -> Bool {
        isConcluded || poolWinners(poolID: poolID) != nil
    }

    /// My finish in every pool I entered, once that pool is over. Rank is
    /// by weeks survived (co-champions of a same-week bust all rank 1);
    /// RR is the realized net — pot share minus fee for winners, −fee for
    /// everyone else, 0 for a single-entrant pool (refunded).
    func myFinalResults() -> [SurvivorFinalResult] {
        guard let uid = userID else { return [] }
        return SurvivorSeason.entryFees.compactMap { fee in
            let poolID = SurvivorSeason.poolID(fee: fee)
            guard picksByPool[poolID] != nil, seasonStarted, isPoolFinal(poolID: poolID) else { return nil }
            let rows = standings(poolID: poolID)
            guard let me = rows.first(where: { $0.entry.userID == uid }) else { return nil }
            if rows.count == 1 {
                return SurvivorFinalResult(poolID: poolID, fee: fee, rank: 1, totalEntries: 1,
                                           weeksSurvived: finalWeek, rrDelta: 0)
            }
            let winnerIDs = Set((poolWinners(poolID: poolID) ?? []).map(\.entry.userID))
            let lastWeek = finalWeek
            func survived(_ r: SurvivorStanding) -> Int {
                if winnerIDs.contains(r.entry.userID) { return Int.max }
                return r.eliminatedWeek.map { $0 - 1 } ?? lastWeek
            }
            let mine = survived(me)
            let rank = 1 + rows.filter { survived($0) > mine }.count
            let isWinner = winnerIDs.contains(uid)
            let delta = isWinner ? poolShare(poolID: poolID) - fee : -fee
            let weeks = me.eliminatedWeek.map { $0 - 1 } ?? lastWeek
            return SurvivorFinalResult(poolID: poolID, fee: fee, rank: rank, totalEntries: rows.count,
                                       weeksSurvived: weeks, rrDelta: delta)
        }
    }

    func poolShare(poolID: String) -> Int {
        guard let winners = poolWinners(poolID: poolID), !winners.isEmpty else { return 0 }
        return max(1, poolPot(poolID: poolID) / winners.count)
    }

    // MARK: - Loading

    /// ESPN's scoreboard keeps reporting a week until its window closes
    /// early Wednesday, so on Tuesday it still said "Week 1" while every
    /// game was final and nobody could make a Week 2 pick. Once the
    /// reported week is fully played, the pool moves on.
    private func advancePastCompletedWeek() async {
        guard currentWeek < finalWeek else { return }
        await ensureGames(forWeek: currentWeek, forceRefresh: true)
        if isWeekComplete(currentWeek) {
            currentWeek += 1
            await ensureGames(forWeek: currentWeek, forceRefresh: true)
        }
    }

    func loadLobby() async {
        guard accessToken != nil else { return }
        if entriesByPool.isEmpty { isLoading = true }
        defer { isLoading = false }
        currentWeek = min(await provider.fetchCurrentWeek(), finalWeek)
        await ensureGames(forWeek: 1, forceRefresh: currentWeek == 1)
        if registrationOpen { currentWeek = 1 }
        if currentWeek != 1 { await ensureGames(forWeek: currentWeek) }
        await advancePastCompletedWeek()
        await reloadEntries()
        // Load picks for every pool I'm in, so the lobby's alive count and
        // ALIVE / OUT badge use the same computed grading the pool view
        // does. Before this, the lobby read the server-persisted status,
        // which only updates when someone opens that pool — every pool said
        // "alive" until you tapped in. Also powers the "Wk N: TEAM" badge.
        if let token = accessToken, let uid = userID {
            let myPools = entriesByPool.filter { $0.value.contains { $0.userID == uid } }.map(\.key)
            await withTaskGroup(of: (String, [SurvivorPickRecord]?).self) { group in
                for poolID in myPools where picksByPool[poolID] == nil {
                    group.addTask { (poolID, try? await SupabaseService.shared.fetchSurvivorPicks(poolID: poolID, accessToken: token)) }
                }
                for await (poolID, picks) in group { if let picks { picksByPool[poolID] = picks } }
            }
        }
        hasLoadedLobby = true
    }

    private func reloadEntries() async {
        guard let token = accessToken else { return }
        let poolIDs = SurvivorSeason.entryFees.map { SurvivorSeason.poolID(fee: $0) }
        if let recs = try? await SupabaseService.shared.fetchSurvivorEntries(poolIDs: poolIDs, accessToken: token) {
            entriesByPool = Dictionary(grouping: recs, by: \.poolID)
        }
    }

    func loadPool(_ poolID: String) async {
        guard let token = accessToken else { return }
        currentWeek = min(await provider.fetchCurrentWeek(), finalWeek)
        await ensureGames(forWeek: 1, forceRefresh: currentWeek == 1)
        if registrationOpen { currentWeek = 1 }
        if currentWeek > 1 {
            for week in 2..<currentWeek { await ensureGames(forWeek: week) }
            await ensureGames(forWeek: currentWeek, forceRefresh: true)
        }
        await advancePastCompletedWeek()
        await reloadEntries()
        if let picks = try? await SupabaseService.shared.fetchSurvivorPicks(poolID: poolID, accessToken: token) {
            picksByPool[poolID] = picks
        }
        await persistMyGrading(poolID: poolID)
        await reconcilePoolLedger(poolID: poolID)
    }

    /// With the mode hidden from the hub nobody opens a pool, so the lazy
    /// per-pool settlement in loadPool would never run. Grade and settle
    /// every pool I'm in (weeks 1...finalWeek only) in the background.
    func settleConcludedPools() async {
        if let settleTask { return await settleTask.value }
        let task = Task { await runConcludedSettlement() }
        settleTask = task
        await task.value
        if !hasSettledConcluded { settleTask = nil }   // retry on the next call
    }

    private var settleTask: Task<Void, Never>?
    private(set) var hasSettledConcluded = false

    private func runConcludedSettlement() async {
        guard isConcluded, let token = accessToken, let uid = userID else { return }
        for week in 1...finalWeek {
            guard await ensureGames(forWeek: week) else { return }
        }
        currentWeek = finalWeek
        await reloadEntries()
        guard !entriesByPool.isEmpty else { return }   // failed fetch — retry later
        let myPools = entriesByPool.filter { $0.value.contains { $0.userID == uid } }.map(\.key)
        var complete = true
        for poolID in myPools {
            guard let picks = try? await SupabaseService.shared.fetchSurvivorPicks(poolID: poolID, accessToken: token) else {
                complete = false
                continue
            }
            picksByPool[poolID] = picks
            await persistMyGrading(poolID: poolID)
            await reloadEntries()
            await reconcilePoolLedger(poolID: poolID)
        }
        hasSettledConcluded = complete
    }

    /// Fetch a week's games, memoized in memory and — once every game is
    /// final — persisted to UserDefaults so past weeks never refetch.
    @discardableResult
    private func ensureGames(forWeek week: Int, forceRefresh: Bool = false) async -> Bool {
        guard week >= 1, week <= SurvivorSeason.totalWeeks else { return false }
        if !forceRefresh, let games = gamesByWeek[week], !games.isEmpty {
            if games.allSatisfy({ $0.state == "post" }) { return true }
        }
        let cacheKey = "survivor_games_\(SurvivorSeason.year)_w\(week)"
        if !forceRefresh, gamesByWeek[week] == nil,
           let data = UserDefaults.standard.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode([SurvivorGame].self, from: data),
           !cached.isEmpty, cached.allSatisfy({ $0.state == "post" }) {
            gamesByWeek[week] = cached
            return true
        }
        let fetched = await provider.fetchGames(week: week)
        guard !fetched.isEmpty else { return false }
        gamesByWeek[week] = fetched
        if fetched.allSatisfy({ $0.state == "post" }) {
            UserDefaults.standard.set(try? JSONEncoder().encode(fetched), forKey: cacheKey)
        }
        return true
    }

    // MARK: - Actions

    func join(fee: Int) async -> Bool {
        let poolID = SurvivorSeason.poolID(fee: fee)
        guard !isJoining, myEntry(poolID: poolID) == nil,
              let uid = userID, let token = accessToken else { return false }
        isJoining = true
        defer { isJoining = false }
        // Recheck after confirmation, in case the final kickoff passed while
        // the join dialog was open or the schedule changed on another device.
        guard await ensureGames(forWeek: 1, forceRefresh: true) else {
            error = "Couldn't refresh the Week 1 schedule. Please try again."
            return false
        }
        if let denial = joinDenialReason(fee: fee) {
            error = denial
            return false
        }
        do {
            let name = profileName.isEmpty ? "Player" : profileName
            try await SupabaseService.shared.insertSurvivorEntry(
                poolID: poolID, userID: uid, entryName: name, accessToken: token
            )
            // The entry fee is NOT charged here. Like Best Ball, it only
            // hits the fantasy score once the pool result is known for this
            // user — elimination, or the pool being decided — see
            // reconcilePoolLedger. (Sep 2026: "my fantasy score should not
            // be subtracted until I officially am eliminated".)
            await reloadEntries()
            return true
        } catch {
            self.error = "Couldn't join: \(error.localizedDescription)"
            return false
        }
    }

    func makePick(poolID: String, week: Int, teamAbbr: String, teamName: String) async {
        guard !isSavingPick, let uid = userID, let token = accessToken else { return }
        guard canPickTeam(poolID: poolID, week: week, teamAbbr: teamAbbr) else { return }
        isSavingPick = true
        defer { isSavingPick = false }
        guard await ensureGames(forWeek: week, forceRefresh: true) else {
            error = "Couldn't refresh this week's games. Please try again."
            return
        }
        do {
            // A pick made on another device may already be locked. Read it
            // before allowing a switch, then validate again at submission time.
            picksByPool[poolID] = try await SupabaseService.shared.fetchSurvivorPicks(poolID: poolID, accessToken: token)
            guard canPickTeam(poolID: poolID, week: week, teamAbbr: teamAbbr) else {
                error = "That pick is no longer available. Games lock at kickoff."
                return
            }
            try await SupabaseService.shared.upsertSurvivorPick(
                poolID: poolID, userID: uid, week: week,
                teamAbbr: teamAbbr, teamName: teamName, accessToken: token
            )
            if let picks = try? await SupabaseService.shared.fetchSurvivorPicks(poolID: poolID, accessToken: token) {
                picksByPool[poolID] = picks
            }
        } catch {
            self.error = "Couldn't save pick: \(error.localizedDescription)"
        }
    }

    // MARK: - Persistence of my own grading

    /// Writes my pick results and entry status back to the server (RLS
    /// only lets a user update their own rows; everyone else's standings
    /// are computed client-side from final scores regardless).
    private func persistMyGrading(poolID: String) async {
        guard let uid = userID, let token = accessToken else { return }
        let myPicks = (picksByPool[poolID] ?? []).filter { $0.userID == uid }
        for pick in myPicks where pick.result == "pending" && isWeekComplete(pick.week) {
            guard let game = gamesByWeek[pick.week]?.first(where: { $0.involves(pick.teamAbbr) }) else { continue }
            let result = game.winnerAbbr == pick.teamAbbr ? "win" : "loss"
            try? await SupabaseService.shared.updateSurvivorPickResult(
                poolID: poolID, userID: uid, week: pick.week, result: result, accessToken: token
            )
        }
        guard let mine = myEntry(poolID: poolID) else { return }
        let elimWeek = computedEliminationWeek(poolID: poolID, userID: uid)
        if let elimWeek, mine.status == "alive" {
            try? await SupabaseService.shared.updateSurvivorEntry(
                entryID: mine.id, status: "eliminated", eliminatedWeek: elimWeek, accessToken: token
            )
        } else if elimWeek == nil, mine.status == "eliminated" {
            // Un-eliminating is only legitimate when we can PROVE the stored
            // elimination was wrong — i.e. we actually have that week's game
            // data and it shows a surviving pick. A failed/empty games fetch
            // also produces elimWeek == nil, and flipping the entry back to
            // alive on missing data would flap eliminations every bad fetch.
            let storedWeek = mine.eliminatedWeek ?? 0
            let haveGameData = storedWeek > 0 && !(gamesByWeek[storedWeek] ?? []).isEmpty && isWeekComplete(storedWeek)
            guard haveGameData else { return }
            try? await SupabaseService.shared.updateSurvivorEntry(
                entryID: mine.id, status: "alive", eliminatedWeek: nil, accessToken: token
            )
        }
    }

    // MARK: - RR ledger

    /// Lazy self-settlement, mirroring Best Ball. The ledger is written
    /// only when this user's outcome is known (every row is idempotent on
    /// (user_id, ref_id, kind), so re-running is free):
    ///   • eliminated  → "survivor_entry" −fee lands now, not at join
    ///   • pool decided and I'm a winner → −fee plus "survivor_payout" for
    ///     the WHOLE pot (split only when several entries are still alive
    ///     after Week 18, or everyone busted in the same week)
    ///   • single-entrant pool after registration closes → nothing to
    ///     settle; an old build's up-front charge is refunded.
    func singleEntryRefundDue(poolID: String) -> Bool {
        registrationClosed && entriesByPool[poolID]?.count == 1
    }

    private func reconcilePoolLedger(poolID: String) async {
        guard let uid = userID, let token = accessToken, let mine = myEntry(poolID: poolID) else { return }
        let fee = SurvivorSeason.fee(fromPoolID: poolID)
        let ledger = (try? await SupabaseService.shared.fetchFantasyLedger(userID: uid, accessToken: token)) ?? []
        let charged = ledger.contains { $0.refID == poolID && $0.kind == "survivor_entry" }
        let paid = ledger.contains { $0.refID == poolID && $0.kind == "survivor_payout" }
        var changed = false

        if singleEntryRefundDue(poolID: poolID) {
            if charged, !paid {
                try? await SupabaseService.shared.insertFantasyLedgerRow(
                    userID: uid, refID: poolID, kind: "survivor_payout", rrDelta: fee, accessToken: token
                )
                changed = true
            }
            if changed { await refreshFantasyDelta() }
            return
        }

        let winners = poolWinners(poolID: poolID)
        let isWinner = winners?.contains(where: { $0.entry.userID == uid }) ?? false
        let eliminated = mine.status == "eliminated" || computedEliminationWeek(poolID: poolID, userID: uid) != nil
        // Outcome known → the fee is realized. Winners are charged at the
        // same moment they're paid so the net is pot − fee, never both
        // sides of the entry drifting apart across devices.
        if (eliminated || isWinner), !charged {
            try? await SupabaseService.shared.insertFantasyLedgerRow(
                userID: uid, refID: poolID, kind: "survivor_entry", rrDelta: -fee, accessToken: token
            )
            changed = true
        }
        if isWinner, !paid {
            let share = poolShare(poolID: poolID)
            try? await SupabaseService.shared.insertFantasyLedgerRow(
                userID: uid, refID: poolID, kind: "survivor_payout", rrDelta: share, accessToken: token
            )
            changed = true
        }
        if changed { await refreshFantasyDelta() }
    }

    /// Recompute the shared "fantasy_rr_delta" bucket from the ledger plus
    /// the Tiers/Bracket component that BestBallViewModel.reconcileFantasyLedger
    /// snapshots into "fantasy_tiers_delta" — so survivor charges show up on
    /// the home RR pill without waiting for the next Best Ball reconcile.
    private func refreshFantasyDelta() async {
        guard let uid = userID, let token = accessToken else { return }
        guard let ledger = try? await SupabaseService.shared.fetchFantasyLedger(userID: uid, accessToken: token) else { return }
        // Only the survivor component is computed here — Best Ball entry
        // fees don't count until their league completes, and this VM
        // can't see league statuses. Recompose from the persisted
        // components BestBallViewModel.reconcileFantasyLedger maintains.
        let survivorNet = ledger.filter { $0.kind.hasPrefix("survivor") || $0.kind.hasPrefix("bbt") }.reduce(0) { $0 + $1.rrDelta }
        let total = survivorNet
            + UserDefaults.standard.integer(forKey: "fantasy_bestball_delta")
            + UserDefaults.standard.integer(forKey: "fantasy_tiers_delta")
        if UserDefaults.standard.integer(forKey: "fantasy_rr_delta") != total {
            UserDefaults.standard.set(total, forKey: "fantasy_rr_delta")
        }
    }
}
