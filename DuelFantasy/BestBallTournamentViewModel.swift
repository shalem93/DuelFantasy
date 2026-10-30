import Foundation
import SwiftUI

/// Best Ball Tournament (NFL or NBA, per `config`) — season-long
/// salary-cap best ball against a 5,000-bot field. Client-driven like every other mode: this VM mints the
/// season's tournament row on first sight, prices the pool, generates and
/// persists the bot field, scores every week from ESPN box scores (cached
/// server-side once a week is final), and settles RR through the fantasy
/// ledger at season end.
@MainActor
@Observable
final class BestBallTournamentViewModel {
    let config: BBTConfig
    init(config: BBTConfig = .nfl) { self.config = config }

    // Auth (synced from ContentView)
    var userID: String?
    var accessToken: String?
    var profileName: String = ""

    var tournament: BBTTournamentRecord?
    var pool: [BBTPlayer] = []
    /// Every real user's entries (including mine).
    var userEntries: [BBTEntry] = [] {
        didSet { hasLoadedLockedEntries = isLocked || isSettled; rebuildOwnership() }
    }
    var bots: [BBTEntry] = [] {
        didSet { rebuildOwnership() }
    }
    private(set) var hasLoadedLockedEntries = false
    private(set) var ownership = BBTFieldOwnership(entries: [])
    /// week → playerID → points (weeks with any data).
    var weekPoints: [Int: [String: Double]] = [:]
    var standings: [BBTStanding] = []
    var isLoading = false
    var isScoring = false
    var isSubmitting = false
    var hasAttemptedLoad = false
    var error: String?
    var lastScoredAt: Date?
    /// NFL bye week by team abbreviation (ESPN fantasy pro-team schedule,
    /// cached per season). Shown beside every roster/builder row.
    var byeWeeks: [String: Int] = [:]
    private var byeWeeksAttempted = false
    func loadByeWeeksIfNeeded() async {
        guard config.sport == "NFL", byeWeeks.isEmpty, !byeWeeksAttempted else { return }
        byeWeeksAttempted = true
        byeWeeks = await NFLByeWeekProvider.fetchByeWeeks()
    }
    func byeLabel(_ team: String) -> String? {
        byeWeeks[team.uppercased()].map { "Bye \($0)" }
    }

    private let playerProvider = ESPNBestBallPlayerProvider()
    private let scoringProvider = ESPNBestBallWeeklyScoringProvider()
    private var scoringTask: Task<Void, Never>?
    private var pollingOwner: UUID?

    // MARK: - Derived

    var lockTime: Date { tournament?.lockTime ?? config.lockTime }
    var isLocked: Bool { Date() >= lockTime }
    var isSettled: Bool { tournament?.status == "settled" }
    var isLive: Bool { isLocked && !isSettled }
    var myEntries: [BBTEntry] { userEntries.filter { $0.isCurrentUser }.sorted { $0.entryNumber < $1.entryNumber } }
    var hasEntered: Bool { !myEntries.isEmpty }
    var canAddEntry: Bool { !isLocked && !isSettled && myEntries.count < config.maxEntriesPerUser && accessToken != nil }
    var fieldSize: Int { userEntries.count + bots.count }
    var myStandings: [BBTStanding] { standings.filter { $0.entry.isCurrentUser } }
    /// Only meaningful once the bot field is in: before lock (or while the
    /// bots are still loading) the user's entries rank only against each
    /// other and every one reads "#1".
    var bestRank: Int? {
        guard isLocked, !bots.isEmpty else { return nil }
        return myStandings.map(\.rank).min()
    }
    var currentWeek: Int { config.currentWeek }
    var statusLabel: String {
        if isSettled { return "FINAL" }
        if isLocked { return "LIVE" }
        return "OPEN"
    }

    /// Wait for both parts of the field and lock, so a partial load never
    /// displays inflated ownership from just the user's entries.
    var ownershipAvailable: Bool { (isLocked || isSettled) && hasLoadedLockedEntries && !bots.isEmpty }

    func ownershipLabel(for playerID: String) -> String? {
        ownershipAvailable ? ownership.label(for: playerID) : nil
    }

    private func rebuildOwnership() {
        // Rebuild once when rosters change, rather than scanning 75,000+
        // picks for every player row or every live score update.
        ownership = BBTFieldOwnership(entries: userEntries + bots)
    }

    // MARK: - Load

    func loadAll(force: Bool = false) async {
        guard let token = accessToken else { return }
        if isLoading { return }
        if hasAttemptedLoad, !force, !pool.isEmpty {
            // Status/lock can change between visits (open → live at lock).
            try? await syncTournament(token: token)
            // Include entries submitted since the last visit, especially
            // when this client crossed lock with a pre-lock roster cache.
            await loadEntries()
            // Bots arrive at lock (loadOrGenerateBots is a no-op before it).
            await loadOrGenerateBots()
            await refreshScores()
            return
        }
        isLoading = true
        defer { isLoading = false; hasAttemptedLoad = true }
        error = nil
        do {
            try await syncTournament(token: token)

            // 2. Priced pool.
            if pool.isEmpty || force {
                pool = try await fetchPricedPool()
            }

            // 3. Entries + bots.
            await loadEntries()
            await loadOrGenerateBots(force: force)

            // 4. Scores.
            await refreshScores()
        } catch {
            // A pull-to-refresh that ends early cancels the task — that's
            // not an error to show ("cancelled" banner).
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            self.error = error.localizedDescription
            print("[BBT] load failed: \(error)")
        }
    }

    /// Tournament row: mint once per season, keep the lock time in step with
    /// the config while open, and roll open → live at lock.
    private func syncTournament(token: String) async throws {
        if let rec = try await SupabaseService.shared.fetchBBTTournament(id: config.tournamentID, accessToken: token) {
            tournament = rec
        } else {
            let rec = BBTTournamentRecord(id: config.tournamentID, title: config.title, season: config.season, status: "open", lockTime: config.lockTime)
            try await SupabaseService.shared.ensureBBTTournament(record: rec, accessToken: token)
            tournament = (try? await SupabaseService.shared.fetchBBTTournament(id: config.tournamentID, accessToken: token)) ?? rec
        }
        // The persisted lock time is whatever BBTConfig said when the row
        // was minted (Thu Sep 10 for a while); while still open, the
        // config is the source of truth — correct the row so every
        // client locks at the real opener kickoff.
        if let t = tournament, t.status == "open",
           let serverLock = t.lockTime, abs(serverLock.timeIntervalSince(config.lockTime)) > 60 {
            try? await SupabaseService.shared.updateBBTTournamentLockTime(id: t.id, lockTime: config.lockTime, accessToken: token)
            tournament = BBTTournamentRecord(id: t.id, title: t.title, season: t.season, status: t.status, lockTime: config.lockTime)
        }
        // Status roll-forward: open → live at lock (any client may flip it).
        if let t = tournament, t.status == "open", Date() >= (t.lockTime ?? config.lockTime) {
            try? await SupabaseService.shared.updateBBTTournamentStatus(id: t.id, status: "live", accessToken: token)
            tournament = BBTTournamentRecord(id: t.id, title: t.title, season: t.season, status: "live", lockTime: t.lockTime)
        }
    }

    private func fetchPricedPool() async throws -> [BBTPlayer] {
        let players = try await playerProvider.fetchPlayers(sport: config.sport, cfbPool: nil)
        guard config.sport == "NBA" else { return BBTPricing.pricedPool(from: players) }
        let values = try await BBTNBAAuctionValueProvider.fetch(season: config.season)
        return BBTPricing.pricedNBAPool(from: players, values: values)
    }

    func loadEntries() async {
        guard let token = accessToken else { return }
        do {
            let records = try await SupabaseService.shared.fetchBBTEntries(tournamentID: config.tournamentID, accessToken: token)
            userEntries = records.map { r in
                BBTEntry(id: r.id, userID: r.userID, entryName: r.entryName, entryNumber: r.entryNumber,
                         picks: r.picks, isBot: false, isCurrentUser: r.userID == userID)
            }
        } catch {
            print("[BBT] entries fetch failed: \(error)")
        }
    }

    // MARK: - Bots

    private func botCacheURL() -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("bbt_bots_\(config.tournamentID)_v\(BBTBotDrafter.fieldVersion).json")
    }

    private func loadOrGenerateBots(force: Bool = false) async {
        guard (bots.isEmpty || force), isLocked, let token = accessToken, !pool.isEmpty else { return }
        let serverField: [[String: Any]]
        do {
            serverField = try await SupabaseService.shared.fetchBBTBotField(id: config.tournamentID, accessToken: token)
        } catch {
            // A failed read is not an empty field. Keep the shared snapshot
            // from disk rather than generate a different field while offline.
            if bots.isEmpty, let url = botCacheURL(), let data = try? Data(contentsOf: url),
               let cached = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                _ = applySavedBotField(cached)
            }
            self.error = "Couldn't refresh the bot field. Try again."
            return
        }
        if !serverField.isEmpty {
            guard applySavedBotField(serverField) else {
                error = "Couldn't load the complete bot field. Try refreshing."
                return
            }
            return
        }
        let poolSnapshot = pool
        let config = config
        let generated = await Task.detached(priority: .userInitiated) {
            BBTBotDrafter.generate(pool: poolSnapshot, config: config, seedSalt: config.tournamentID)
        }.value
        guard generated.count == config.botCount,
              let field = try? BBTBotField.encode(generated) else {
            error = "Player prices are incomplete. Refresh to load the bot field."
            return
        }
        do {
            // Publish before displaying/caching: all clients play the same
            // saved field, and failed uploads remain retryable on refresh.
            try await SupabaseService.shared.saveBBTBotField(id: config.tournamentID, botField: field, accessToken: token)
            _ = applySavedBotField(field)
            print("[BBT] generated + saved \(generated.count) bots")
        } catch {
            self.error = "Couldn't save the bot field. Try refreshing."
            print("[BBT] bot field save failed: \(error.localizedDescription)")
        }
    }

    private func applySavedBotField(_ field: [[String: Any]]) -> Bool {
        guard field.count >= 500 else { return false }
        let restored = BBTBotField.restore(field, pool: pool, rosterSize: config.rosterSize)
        guard restored.count == field.count else { return false }
        bots = restored
        if let data = try? JSONSerialization.data(withJSONObject: field), let url = botCacheURL() {
            try? data.write(to: url, options: .atomic)
        }
        return true
    }

    // MARK: - Scoring

    /// Weeks 1…current: finalized weeks come from the shared server cache
    /// (any client writes it once), the in-progress week refetches live.
    func refreshScores() async {
        guard let token = accessToken, isLocked else {
            // Pre-lock: nothing to score; standings are just the field.
            standings = await BBTScoringEngine.standingsAsync(entries: userEntries + bots, weekPointsByWeek: [:], constraints: config.lineupConstraints)
            return
        }
        if isScoring { return }
        isScoring = true
        defer { isScoring = false }

        let cached = (try? await SupabaseService.shared.fetchBBTWeekPoints(tournamentID: config.tournamentID, accessToken: token)) ?? []
        for rec in cached where rec.isFinal { weekPoints[rec.week] = rec.playerPoints }

        let lastWeek = currentWeek
        let provider = scoringProvider.scoring(dk: config.usesDKScoring)
        for week in 1...max(1, lastWeek) {
            if let cachedFinal = cached.first(where: { $0.week == week && $0.isFinal }), !cachedFinal.playerPoints.isEmpty { continue }
            let (start, end) = config.weekDateRange(week: week)
            guard Date() >= start else { continue }
            let weekEnded = Date() > (Calendar.current.date(byAdding: .day, value: 1, to: end) ?? end)
            guard let result = try? await provider.fetchWeeklyAllPlayerStats(
                sport: config.sport, weekStartDate: start, weekEndDate: end, restrictToPlayerIDs: nil
            ) else { continue }
            // Zero-clobber: never replace real points with an empty fetch.
            if result.playerPoints.isEmpty, !(weekPoints[week] ?? [:]).isEmpty { continue }
            weekPoints[week] = result.playerPoints
            if weekEnded, !result.playerPoints.isEmpty {
                try? await SupabaseService.shared.upsertBBTWeekPoints(
                    record: BBTWeekPointsRecord(tournamentID: config.tournamentID, week: week, playerPoints: result.playerPoints, isFinal: true),
                    accessToken: token
                )
            }
        }

        standings = await BBTScoringEngine.standingsAsync(entries: userEntries + bots, weekPointsByWeek: weekPoints, constraints: config.lineupConstraints)
        lastScoredAt = Date()
        await persistMyScores()
        await settleIfSeasonOver()
    }

    private func persistMyScores() async {
        guard let token = accessToken else { return }
        for s in myStandings {
            try? await SupabaseService.shared.updateBBTEntryScore(entryID: s.entry.id, totalPoints: s.totalPoints, rank: s.rank, accessToken: token)
        }
    }

    func startLivePolling(owner: UUID? = nil) {
        stopLivePolling()
        pollingOwner = owner
        scoringTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) }
                catch { return }
                guard !Task.isCancelled, let self, self.isLive else { continue }
                if !self.ownershipAvailable {
                    await self.loadEntries()
                    await self.loadOrGenerateBots()
                }
                await self.refreshScores()
            }
        }
    }

    func stopLivePolling(owner: UUID? = nil) {
        // The outgoing screen must not stop the incoming screen’s new poller.
        if let owner, owner != pollingOwner { return }
        scoringTask?.cancel()
        scoringTask = nil
        pollingOwner = nil
    }

    // MARK: - Entry

    /// Validates and submits a roster as the user's next entry, charging
    /// the entry fee through the idempotent fantasy ledger.
    func submitEntry(picks: [BBTPlayer]) async -> Bool {
        guard let uid = userID, let token = accessToken else { error = "Sign in to enter"; return false }
        guard canAddEntry else { error = isLocked ? "Entries are locked" : "Entry limit reached (\(config.maxEntriesPerUser))"; return false }
        if let v = BBTRosterRules.violation(for: picks, config: config) { error = v; return false }
        let ids = Set(picks.map(\.id))
        if myEntries.contains(where: { Set($0.picks.map(\.playerID)) == ids }) {
            error = "You already have this exact roster — change at least one player"
            return false
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let number = (myEntries.map(\.entryNumber).max() ?? 0) + 1
        let base = profileName.isEmpty ? "Player" : profileName
        let name = number == 1 ? base : "\(base) #\(number)"
        let bbtPicks = picks.map { BBTPick(playerID: $0.id, name: $0.name, team: $0.team, position: $0.position, price: $0.price) }
        do {
            let rec = try await SupabaseService.shared.insertBBTEntry(
                tournamentID: config.tournamentID, userID: uid, entryName: name,
                entryNumber: number, picks: bbtPicks, accessToken: token
            )
            try? await SupabaseService.shared.insertFantasyLedgerRow(
                userID: uid, refID: rec.id, kind: "bbt_entry", rrDelta: -config.entryFeeRR, accessToken: token
            )
            await refreshFantasyDelta()
            await loadEntries()
            standings = await BBTScoringEngine.standingsAsync(entries: userEntries + bots, weekPointsByWeek: weekPoints, constraints: config.lineupConstraints)
            return true
        } catch {
            self.error = "Couldn't submit: \(error.localizedDescription)"
            return false
        }
    }

    /// Pre-lock roster edit of one of my entries. Same legality + uniqueness
    /// rules as a new entry; no fee.
    func updateEntry(entryID: String, picks: [BBTPlayer]) async -> Bool {
        guard let token = accessToken else { error = "Sign in to edit"; return false }
        guard !isLocked else { error = "Entries are locked"; return false }
        guard let existing = myEntries.first(where: { $0.id == entryID }) else { error = "Entry not found"; return false }
        if let v = BBTRosterRules.violation(for: picks, config: config) { error = v; return false }
        let ids = Set(picks.map(\.id))
        if myEntries.contains(where: { $0.id != existing.id && Set($0.picks.map(\.playerID)) == ids }) {
            error = "You already have this exact roster — change at least one player"
            return false
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let bbtPicks = picks.map { BBTPick(playerID: $0.id, name: $0.name, team: $0.team, position: $0.position, price: $0.price) }
        do {
            try await SupabaseService.shared.updateBBTEntryPicks(entryID: entryID, picks: bbtPicks, accessToken: token)
            await loadEntries()
            standings = await BBTScoringEngine.standingsAsync(entries: userEntries + bots, weekPointsByWeek: weekPoints, constraints: config.lineupConstraints)
            error = nil
            return true
        } catch {
            self.error = "Couldn't save: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Settlement

    /// After the final week has fully ended: flip the tournament to settled (any
    /// client), pay my entries through the ledger (idempotent per entry),
    /// and write Past Results rows. Settled data is never rescored.
    private func settleIfSeasonOver() async {
        guard let token = accessToken, let uid = userID, !isSettled else { return }
        let (_, lastEnd) = config.weekDateRange(week: config.totalWeeks)
        guard Date() > (Calendar.current.date(byAdding: .day, value: 2, to: lastEnd) ?? lastEnd) else { return }
        guard !standings.isEmpty, weekPoints.count >= config.totalWeeks - 1 else { return }
        try? await SupabaseService.shared.updateBBTTournamentStatus(id: config.tournamentID, status: "settled", accessToken: token)
        if let t = tournament {
            tournament = BBTTournamentRecord(id: t.id, title: t.title, season: t.season, status: "settled", lockTime: t.lockTime)
        }
        let field = standings.count
        for s in myStandings {
            let delta = DFSEngine.rrDelta(forRank: s.rank, entryCount: field)
            if delta != 0 {
                try? await SupabaseService.shared.insertFantasyLedgerRow(
                    userID: uid, refID: s.entry.id, kind: "bbt_payout", rrDelta: delta, accessToken: token
                )
            }
            saveHistoryRow(standing: s, fieldSize: field, rrDelta: delta)
        }
        await refreshFantasyDelta()
    }

    private func saveHistoryRow(standing: BBTStanding, fieldSize: Int, rrDelta: Int) {
        let key = "dfs_history_data"
        var history: [[String: Any]] = []
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            history = decoded
        }
        let tid = "\(config.tournamentID)-e\(standing.entry.entryNumber)"
        guard !history.contains(where: { ($0["tournamentId"] as? String) == tid }) else { return }
        history.insert([
            "id": UUID().uuidString,
            "tournamentTitle": config.title,
            "rank": standing.rank,
            "totalEntries": fieldSize,
            "lineupPoints": standing.totalPoints,
            "rrDelta": rrDelta,
            "loggedAt": ISO8601DateFormatter().string(from: Date()),
            "tournamentId": tid,
            "lineupNumber": standing.entry.entryNumber
        ], at: 0)
        if let encoded = try? JSONSerialization.data(withJSONObject: history) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }

    /// Recompose the home RR pill's fantasy bucket the same way Survivor
    /// does, including this mode's ledger rows.
    private func refreshFantasyDelta() async {
        guard let uid = userID, let token = accessToken else { return }
        guard let ledger = try? await SupabaseService.shared.fetchFantasyLedger(userID: uid, accessToken: token) else { return }
        let net = ledger.filter { $0.kind.hasPrefix("survivor") || $0.kind.hasPrefix("bbt") }.reduce(0) { $0 + $1.rrDelta }
        let total = net
            + UserDefaults.standard.integer(forKey: "fantasy_bestball_delta")
            + UserDefaults.standard.integer(forKey: "fantasy_tiers_delta")
        if UserDefaults.standard.integer(forKey: "fantasy_rr_delta") != total {
            UserDefaults.standard.set(total, forKey: "fantasy_rr_delta")
        }
    }
}
