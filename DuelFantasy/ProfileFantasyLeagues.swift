import SwiftUI

// Best Ball leagues and NFL Survivor pools for a profile's Fantasy Results
// card, with each league's RR. Shared by the Profile tab and UserProfileView;
// loads from server rows only, so it works for any user.

/// Flattened Best Ball entry for the profile section. Built from a
/// (membership, league, standing) triple so the row has everything it
/// needs to render placement without further VM lookups.
struct BestBallProfileRow: Identifiable {
    let id: String           // league ID
    let title: String        // league title
    let sport: String        // e.g. "NFL", "MLB"
    let rank: Int            // user's final rank
    let totalMembers: Int    // field size for "X of N"
    let totalPoints: Double  // total fantasy points
    let isCompleted: Bool    // league.status == "completed"
    let endedAt: Date?       // updated_at on standing → proxy for "ended"
    let entryFee: Int        // RR buy-in; 0 = free
    let rrNet: Int?          // payout − fee once completed; nil while running
}

/// One NFL Survivor pool the user entered, graded from the pool's
/// persisted entries + pick results (the RR ledger isn't readable for
/// other users).
struct SurvivorProfileRow: Identifiable {
    let id: String           // pool ID
    let fee: Int
    let rank: Int
    let totalEntries: Int
    let eliminatedWeek: Int? // nil = still alive / survived
    let isFinal: Bool
    let isWinner: Bool
    let rrNet: Int?          // realized RR once final
}

enum ProfileFantasyLeagues {
    static func loadBestBall(userID: String, accessToken: String) async -> [BestBallProfileRow]? {
        guard let memberships = try? await SupabaseService.shared.fetchUserMemberships(
            userID: userID, accessToken: accessToken
        ) else { return nil }
        // Best Ball placements: take every league the user is a member of,
        // batch-fetch league metadata + standings, build profile rows.
        let leagueIDs = Array(Set(memberships.map(\.leagueId)))
        if !leagueIDs.isEmpty {
            async let fetchedLeagues = SupabaseService.shared.fetchLeaguesByIDs(leagueIDs, accessToken: accessToken)
            async let fetchedStandings = SupabaseService.shared.fetchStandingsBulk(leagueIDs: leagueIDs, accessToken: accessToken)
            do {
                let (leagues, standings) = try await (fetchedLeagues, fetchedStandings)
                let leaguesByID = Dictionary(uniqueKeysWithValues: leagues.map { ($0.id, $0) })
                // Count members per league for the "X of N" denominator,
                // and locate the user's standing within each league.
                let standingsByLeague = Dictionary(grouping: standings, by: \.leagueId)
                let myMembershipsByLeague = Dictionary(uniqueKeysWithValues: memberships.map { ($0.leagueId, $0.id) })

                var rows: [BestBallProfileRow] = []
                for leagueID in leagueIDs {
                    guard let league = leaguesByID[leagueID] else { continue }
                    let leagueStandings = standingsByLeague[leagueID] ?? []
                    let totalMembers = leagueStandings.count
                    // Match by member_id (the user's row in this league)
                    guard let myMemberID = myMembershipsByLeague[leagueID],
                          let myStanding = leagueStandings.first(where: { $0.memberId == myMemberID }) else {
                        continue
                    }
                    rows.append(BestBallProfileRow(
                        id: leagueID,
                        title: league.title,
                        sport: league.sport.uppercased(),
                        rank: myStanding.rank,
                        totalMembers: totalMembers,
                        totalPoints: myStanding.totalPoints,
                        isCompleted: league.status == "completed",
                        endedAt: myStanding.updatedAt,
                        entryFee: league.entryFee ?? 10,
                        rrNet: league.status == "completed"
                            ? BestBallViewModel.bestBallPayout(
                                fee: league.entryFee ?? 10, rank: myStanding.rank,
                                members: totalMembers > 0 ? totalMembers : (league.maxMembers ?? 12)
                            ) - (league.entryFee ?? 10)
                            : nil
                    ))
                }
                // Show completed leagues first (placement history), then
                // active leagues. Within each group, newest first.
                return rows.sorted { a, b in
                    if a.isCompleted != b.isCompleted { return a.isCompleted }
                    let aDate = a.endedAt ?? .distantPast
                    let bDate = b.endedAt ?? .distantPast
                    return aDate > bDate
                }
            } catch {
                print("[UserProfile] Failed to load Best Ball results: \(error.localizedDescription)")
                return nil
            }
        } else {
            return []
        }
    }

    /// Grades this user's Survivor pools from server rows only. A week
    /// counts once any pick in the pool has a final result (or the season
    /// was concluded through it); a loss or a missing pick in a graded week
    /// is that entry's elimination. Persisted "eliminated" status wins when
    /// it's earlier — each device grades only its own entry.
    static func loadSurvivor(userID: String, accessToken: String) async -> [SurvivorProfileRow]? {
        let service = SupabaseService.shared
        let poolIDs = SurvivorSeason.entryFees.map { SurvivorSeason.poolID(fee: $0) }
        guard let entries = try? await service.fetchSurvivorEntries(poolIDs: poolIDs, accessToken: accessToken) else { return nil }
        let uid = userID.lowercased()
        let myPools = Set(entries.filter { $0.userID.lowercased() == uid }.map(\.poolID))
        var rows: [SurvivorProfileRow] = []
        for fee in SurvivorSeason.entryFees {
            let poolID = SurvivorSeason.poolID(fee: fee)
            guard myPools.contains(poolID),
                  let picks = try? await service.fetchSurvivorPicks(poolID: poolID, accessToken: accessToken) else { continue }
            let poolEntries = entries.filter { $0.poolID == poolID }
            let gradedWeek = SurvivorSeason.concludedAfterWeek
                ?? picks.filter { $0.result != "pending" }.map(\.week).max() ?? 0
            var picksByUser: [String: [Int: SurvivorPickRecord]] = [:]
            for pick in picks { picksByUser[pick.userID.lowercased(), default: [:]][pick.week] = pick }
            // A pick only its owner's device grades can sit "pending" for
            // good; borrow the result anyone else's same team/week got.
            var teamResult: [String: String] = [:]
            for pick in picks where pick.result != "pending" { teamResult["\(pick.week)|\(pick.teamAbbr)"] = pick.result }
            func elimination(_ entry: SurvivorEntryRecord) -> Int? {
                var computed: Int?
                if gradedWeek >= 1 {
                    let mine = picksByUser[entry.userID.lowercased()] ?? [:]
                    computed = (1...gradedWeek).first { week in
                        guard let pick = mine[week] else { return true }
                        let result = pick.result == "pending" ? teamResult["\(week)|\(pick.teamAbbr)"] : pick.result
                        return result == "loss"
                    }
                }
                let persisted = entry.status == "eliminated" ? (entry.eliminatedWeek ?? 1) : nil
                switch (computed, persisted) {
                case let (c?, p?): return min(c, p)
                default: return computed ?? persisted
                }
            }
            let graded = poolEntries.map { ($0.userID.lowercased(), elimination($0)) }
            let alive = graded.filter { $0.1 == nil }
            let maxOut = graded.compactMap(\.1).max()
            let isFinal = SurvivorSeason.concludedAfterWeek != nil
                || (poolEntries.count >= 2 && gradedWeek >= 1 && alive.count <= 1)
                || gradedWeek >= SurvivorSeason.totalWeeks
            let winners: Set<String> = isFinal
                ? Set((alive.isEmpty ? graded.filter { $0.1 == maxOut } : alive).map(\.0))
                : []
            func survived(_ id: String, _ out: Int?) -> Int {
                if winners.contains(id) { return Int.max }
                return out.map { $0 - 1 } ?? gradedWeek
            }
            guard let me = graded.first(where: { $0.0 == uid }) else { continue }
            let mySurvived = survived(me.0, me.1)
            let rank = 1 + graded.filter { survived($0.0, $0.1) > mySurvived }.count
            let isWinner = winners.contains(uid)
            var net: Int?
            if isFinal {
                if poolEntries.count < 2 { net = 0 }
                else if isWinner { net = max(1, fee * poolEntries.count / max(1, winners.count)) - fee }
                else { net = -fee }
            }
            rows.append(SurvivorProfileRow(
                id: poolID, fee: fee, rank: rank, totalEntries: poolEntries.count,
                eliminatedWeek: me.1, isFinal: isFinal, isWinner: isWinner, rrNet: net
            ))
        }
        return rows
    }
}

struct ProfileFantasyLeagueRows: View {
    let bestBall: [BestBallProfileRow]
    let survivor: [SurvivorProfileRow]

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    var body: some View {
        // Best Ball leagues first — completed go on top.
        ForEach(bestBall) { row in
            HStack {
                Image(systemName: "trophy.fill")
                    .font(.caption)
                    .foregroundStyle(brandPurple)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("BB \(row.sport)")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(brandPurple.opacity(0.15))
                            .foregroundStyle(brandPurple)
                            .clipShape(Capsule())
                        Text(row.title)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if !row.isCompleted {
                            Text("Active")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.15))
                                .foregroundStyle(.green)
                                .clipShape(Capsule())
                        }
                    }
                    HStack(spacing: 4) {
                        if row.totalMembers > 0 {
                            Text("#\(row.rank) of \(row.totalMembers)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                        } else {
                            Text("#\(row.rank)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                        if row.totalPoints > 0 {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text(String(format: "%.1f pts", row.totalPoints))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let date = row.endedAt {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                fantasyRRColumn(fee: row.entryFee, net: row.rrNet)
            }
            .padding(.vertical, 2)
        }

        ForEach(survivor) { row in
            HStack {
                Image(systemName: "football.fill")
                    .font(.caption)
                    .foregroundStyle(brandPurple)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("NFL SURVIVOR")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(brandPurple.opacity(0.15))
                            .foregroundStyle(brandPurple)
                            .clipShape(Capsule())
                        Text("\(row.fee) RR Pool")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if row.isFinal && row.isWinner {
                            Text("Won")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.yellow.opacity(0.2))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        } else if !row.isFinal && row.eliminatedWeek == nil {
                            Text("Alive")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.15))
                                .foregroundStyle(.green)
                                .clipShape(Capsule())
                        }
                    }
                    HStack(spacing: 4) {
                        Text("#\(row.rank) of \(row.totalEntries)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        if let week = row.eliminatedWeek {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text("Out Week \(week)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\(String(SurvivorSeason.year)) season")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                fantasyRRColumn(fee: row.fee, net: row.rrNet)
            }
            .padding(.vertical, 2)
        }
    }

    /// Right-hand RR for a Fantasy Results row: the net once the league is
    /// settled (with its buy-in underneath), otherwise the buy-in at stake.
    private func fantasyRRColumn(fee: Int, net: Int?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let net {
                Text("\(net >= 0 ? "+" : "")\(net)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(net >= 0 ? .green : .red)
                Text(fee > 0 ? "\(fee) RR entry" : "Free")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else {
                Text(fee > 0 ? "\(fee) RR" : "Free")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(brandPurple)
                Text(fee > 0 ? "entry" : "no RR")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
