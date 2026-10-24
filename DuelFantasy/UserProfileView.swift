import SwiftUI

struct UserProfileView: View {
    let profile: LeaderboardProfile
    let accessToken: String

    @EnvironmentObject private var auth: AuthViewModel
    @State private var settledPicks: [SettledPickRecord] = []
    @State private var activePicks: [ActivePickRecord] = []
    @State private var dfsResults: [DFSTournamentResultRecord] = []
    @State private var dfsTournaments: [String: DFSTournamentRecord] = [:]
    @State private var bestBallResults: [BestBallProfileRow] = []
    @State private var survivorResults: [SurvivorProfileRow] = []
    @State private var isLoading: Bool = true
    @State private var friendship: FriendshipRecord?
    @State private var friendshipLoaded: Bool = false
    @State private var isSendingFriendRequest: Bool = false
    /// Pick'em / DFS / Fantasy split of `profile.rrScore`, like the home
    /// pill row. nil until every source loaded — a partial fetch would
    /// push its shortfall into the Fantasy remainder.
    @State private var rrBreakdown: (pickem: Int, dfs: Int, fantasy: Int)?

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

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var appBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.94, green: 0.98, blue: 0.95),
                Color(red: 0.95, green: 0.97, blue: 1.00),
                Color(red: 0.98, green: 0.99, blue: 1.00)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var winRate: Int {
        let total = profile.wins + profile.losses
        guard total > 0 else { return 0 }
        return Int((Double(profile.wins) / Double(total)) * 100.0)
    }

    private var streakText: String {
        guard !settledPicks.isEmpty else { return "-" }
        let firstResult = settledPicks.first!.rrDelta >= 0
        var count = 0
        for pick in settledPicks {
            if (pick.rrDelta >= 0) == firstResult {
                count += 1
            } else {
                break
            }
        }
        return "\(firstResult ? "W" : "L")\(count)"
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 16) {
                // Profile hero
                VStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(brandPurple)
                            .frame(width: 72, height: 72)
                        Text(String(profile.username.prefix(1)).uppercased())
                            .font(.title.weight(.bold))
                            .foregroundStyle(.white)
                    }

                    Text(profile.username)
                        .font(.title2.weight(.bold))

                    HStack(spacing: 6) {
                        Image(systemName: "trophy.fill")
                            .foregroundStyle(.yellow)
                        Text("\(profile.rrScore) RR")
                            .font(.headline.monospacedDigit())
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Color(.systemGray6))
                    .clipShape(Capsule())

                    if let rrBreakdown {
                        HStack(spacing: 16) {
                            rrBreakdownPill(label: "Pick'em", delta: rrBreakdown.pickem)
                            rrBreakdownPill(label: "DFS", delta: rrBreakdown.dfs)
                            rrBreakdownPill(label: "Fantasy", delta: rrBreakdown.fantasy)
                        }
                    }

                    // Message + Add Friend — only shown for other users
                    if let currentUserID = auth.userID, currentUserID != profile.id {
                        let dmID = SupabaseService.dmConversationID(userA: currentUserID, userB: profile.id)
                        HStack(spacing: 10) {
                            NavigationLink {
                                ChatRoomView(leagueId: dmID, title: profile.username)
                            } label: {
                                Label("Message", systemImage: "bubble.left.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 8)
                                    .background(brandPurple)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            }
                            friendButton(currentUserID: currentUserID)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 4)

                // Stats grid
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    statCard(title: "Record", value: "\(profile.wins)-\(profile.losses)", icon: "chart.bar.fill", color: .blue)
                    statCard(title: "Win Rate", value: "\(winRate)%", icon: "percent", color: .purple)
                    statCard(title: "Streak", value: streakText, icon: "flame.fill", color: .orange)
                }

                // Analytics
                NavigationLink {
                    AnalyticsView(userID: profile.id, accessToken: accessToken)
                } label: {
                    HStack {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .foregroundStyle(brandPurple)
                        Text("Analytics")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                }

                // Active picks
                if isLoading {
                    ProgressView()
                        .padding(.vertical, 20)
                } else {
                    if !activePicks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Active Picks")
                                .font(.headline)

                            ForEach(activePicks) { pick in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(.orange)
                                        .frame(width: 6, height: 6)
                                    Text(Self.cleanMatchName(pick.matchName))
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(pick.pickedTeam)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(brandPurple.opacity(0.15))
                                        .foregroundStyle(brandPurple)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(16)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                    }

                    // Recent results
                    if !settledPicks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recent Results")
                                .font(.headline)

                            ForEach(settledPicks.prefix(20)) { pick in
                                HStack {
                                    Image(systemName: pick.result == "win" ? "checkmark.circle.fill" : pick.result == "expired" ? "clock.fill" : "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(pick.result == "win" ? .green : pick.result == "expired" ? .secondary : .red)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(Self.cleanMatchName(pick.matchName))
                                            .font(.subheadline)
                                            .lineLimit(1)
                                        Text("Picked \(pick.pickedTeam)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if let date = pick.settledAt ?? pick.createdAt {
                                            Text(date.formatted(date: .abbreviated, time: .omitted))
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Spacer()
                                    Text("\(pick.rrDelta >= 0 ? "+" : "")\(pick.rrDelta)")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(pick.rrDelta >= 0 ? .green : .red)
                                }
                                .padding(.vertical, 2)
                            }

                            if settledPicks.count > 3 {
                                NavigationLink {
                                    AnalyticsView(userID: profile.id, accessToken: accessToken)
                                } label: {
                                    Text("See All Picks")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(brandPurple)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                            }
                        }
                        .padding(16)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                    }

                    // Split into DFS Results vs Fantasy Results (Tiers, Brackets).
                    // Both read from dfs_tournament_results — partition by tid.
                    let dfsTabResults = dfsResults.filter { !isFantasyTabResult($0.tournamentID) }
                    let fantasyTabResults = dfsResults.filter { isFantasyTabResult($0.tournamentID) }

                    // DFS Results (with RR delta — DFS uses RR mechanics)
                    if !dfsTabResults.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("DFS Results")
                                .font(.headline)

                            ForEach(dfsTabResults.prefix(20)) { result in
                                let sport = dfsResultSport(result.tournamentID)
                                let tournament = dfsTournaments[result.tournamentID]
                                let totalEntries = tournament?.totalEntries ?? 500
                                let title = tournament?.title
                                let date = result.createdAt ?? tournament?.lockTime

                                HStack {
                                    Image(systemName: dfsResultIcon(sport))
                                        .font(.caption)
                                        .foregroundStyle(dfsResultColor(sport))
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(displaySportLabel(sport))
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(dfsResultColor(sport).opacity(0.15))
                                                .foregroundStyle(dfsResultColor(sport))
                                                .clipShape(Capsule())
                                            if let title {
                                                Text(title)
                                                    .font(.caption.weight(.medium))
                                                    .lineLimit(1)
                                            }
                                        }
                                        HStack(spacing: 4) {
                                            Text("#\(result.rank)/\(totalEntries)")
                                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                            Text("•")
                                                .foregroundStyle(.tertiary)
                                            Text(String(format: "%.1f pts", result.totalPoints))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let date {
                                            Text(date.formatted(date: .abbreviated, time: .omitted))
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Spacer()
                                    Text("\(result.rrDelta >= 0 ? "+" : "")\(result.rrDelta)")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(result.rrDelta >= 0 ? .green : .red)
                                }
                                .padding(.vertical, 2)
                            }

                            if dfsTabResults.count > 3 {
                                NavigationLink {
                                    AnalyticsView(userID: profile.id, accessToken: accessToken, initialTab: 1)
                                } label: {
                                    Text("See All DFS Results")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(brandPurple)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                            }
                        }
                        .padding(16)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                    }

                    // Fantasy Results (Best Ball + Survivor + Tiers/Brackets) with
                    // each league's RR: the buy-in while running, the net once settled.
                    if !fantasyTabResults.isEmpty || !bestBallResults.isEmpty || !survivorResults.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Fantasy Results")
                                .font(.headline)

                            // Best Ball leagues first — completed go on top.
                            ForEach(bestBallResults.prefix(20)) { row in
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

                            ForEach(survivorResults) { row in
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

                            ForEach(fantasyTabResults.prefix(20)) { result in
                                let sport = dfsResultSport(result.tournamentID)
                                let tournament = dfsTournaments[result.tournamentID]
                                let totalEntries = tournament?.totalEntries ?? 0
                                let title = tournament?.title
                                let date = result.createdAt ?? tournament?.lockTime

                                HStack {
                                    Image(systemName: dfsResultIcon(sport))
                                        .font(.caption)
                                        .foregroundStyle(dfsResultColor(sport))
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(displaySportLabel(sport))
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(dfsResultColor(sport).opacity(0.15))
                                                .foregroundStyle(dfsResultColor(sport))
                                                .clipShape(Capsule())
                                            if let title {
                                                Text(title)
                                                    .font(.caption.weight(.medium))
                                                    .lineLimit(1)
                                            }
                                        }
                                        HStack(spacing: 4) {
                                            if totalEntries > 0 {
                                                Text("#\(result.rank) of \(totalEntries)")
                                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                            } else {
                                                Text("#\(result.rank)")
                                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                            }
                                            if result.totalPoints > 0 {
                                                Text("•")
                                                    .foregroundStyle(.tertiary)
                                                Text(String(format: "%.1f pts", result.totalPoints))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        if let date {
                                            Text(date.formatted(date: .abbreviated, time: .omitted))
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Spacer()
                                    Text("\(result.rrDelta >= 0 ? "+" : "")\(result.rrDelta)")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(result.rrDelta >= 0 ? .green : .red)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(16)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                    }

                    if activePicks.isEmpty && settledPicks.isEmpty && dfsResults.isEmpty && bestBallResults.isEmpty && survivorResults.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "sportscourt")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("No pick history")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(appBackground.ignoresSafeArea())
        .navigationTitle(profile.username)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            async let friends: () = loadFriendship()
            async let breakdown: () = loadRRBreakdown()
            async let survivor: () = loadSurvivorResults()
            await loadUserPicks()
            await friends
            await breakdown
            await survivor
        }
        .refreshable {
            async let breakdown: () = loadRRBreakdown()
            async let survivor: () = loadSurvivorResults()
            await loadUserPicks()
            await loadFriendship()
            await breakdown
            await survivor
        }
    }

    // MARK: - Friends

    /// Add Friend / Requested / Accept / Friends, from the friendships
    /// table. Same control the chat profile sheet exposes.
    @ViewBuilder
    private func friendButton(currentUserID: String) -> some View {
        let status = friendship?.status ?? ""
        if status == "accepted" {
            Label("Friends", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemGray5))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        } else if status == "pending", friendship?.requesterID.lowercased() == currentUserID.lowercased() {
            Label("Requested", systemImage: "clock")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemGray5))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        } else {
            let incoming = status == "pending"
            Button {
                Task { incoming ? await acceptFriend() : await sendFriendRequest() }
            } label: {
                HStack(spacing: 6) {
                    if isSendingFriendRequest {
                        ProgressView().tint(brandPurple)
                    } else {
                        Image(systemName: incoming ? "person.crop.circle.badge.checkmark" : "person.badge.plus")
                    }
                    Text(incoming ? "Accept" : "Add Friend")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(brandPurple.opacity(0.12))
                .foregroundStyle(brandPurple)
                .clipShape(Capsule())
            }
            .disabled(isSendingFriendRequest || !friendshipLoaded)
        }
    }

    /// A request Sam sent Jack read back as "Add Friend" after a relaunch
    /// although the row existed and RLS allowed it; the fetch error was
    /// swallowed. Retry once, and report a failure so it can be diagnosed.
    private func loadFriendship() async {
        guard let uid = auth.userID else { return }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let rows = try await SupabaseService.shared.fetchFriendships(userID: uid, accessToken: auth.accessToken ?? accessToken)
                friendship = rows.first { $0.requesterID.lowercased() == profile.id.lowercased() || $0.addresseeID.lowercased() == profile.id.lowercased() }
                friendshipLoaded = true
                return
            } catch {
                lastError = error
                if Task.isCancelled { return }
                if attempt == 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            }
        }
        CrashReporter.shared.reportEvent(kind: "friendship_load_failed", reason: String(describing: lastError).prefix(500).description)
        friendshipLoaded = true
    }

    private func sendFriendRequest() async {
        guard let uid = auth.userID else { return }
        isSendingFriendRequest = true
        defer { isSendingFriendRequest = false }
        do {
            try await SupabaseService.shared.sendFriendRequest(fromUserID: uid, toUserID: profile.id, accessToken: accessToken)
            Haptics.medium()
            await loadFriendship()
            if friendship == nil {
                friendship = FriendshipRecord(id: "", requesterID: uid, addresseeID: profile.id, status: "pending", createdAt: Date())
            }
        } catch {
            // Already requested (unique requester/addressee): the row exists,
            // so the button should say so rather than offer Add Friend again.
            let message = error.localizedDescription
            if (error as NSError).code == 409 || message.contains("23505") {
                friendship = FriendshipRecord(id: "", requesterID: uid, addresseeID: profile.id, status: "pending", createdAt: Date())
            } else {
                CrashReporter.shared.reportEvent(kind: "friend_request_failed", reason: String(message.prefix(500)))
            }
            print("[UserProfile] friend request failed: \(message)")
        }
    }

    private func acceptFriend() async {
        guard let id = friendship?.id, !id.isEmpty else { return }
        isSendingFriendRequest = true
        defer { isSendingFriendRequest = false }
        do {
            try await SupabaseService.shared.acceptFriendRequest(friendshipID: id, accessToken: accessToken)
            Haptics.medium()
            await loadFriendship()
        } catch {
            print("[UserProfile] accept failed: \(error.localizedDescription)")
        }
    }

    private func rrBreakdownPill(label: String, delta: Int) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(delta >= 0 ? "+" : "")\(delta)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(delta >= 0 ? .green : .red)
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

    /// Grades this user's Survivor pools from server rows only. A week
    /// counts once any pick in the pool has a final result (or the season
    /// was concluded through it); a loss or a missing pick in a graded week
    /// is that entry's elimination. Persisted "eliminated" status wins when
    /// it's earlier — each device grades only its own entry.
    private func loadSurvivorResults() async {
        let service = SupabaseService.shared
        let poolIDs = SurvivorSeason.entryFees.map { SurvivorSeason.poolID(fee: $0) }
        guard let entries = try? await service.fetchSurvivorEntries(poolIDs: poolIDs, accessToken: accessToken) else { return }
        let uid = profile.id.lowercased()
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
        survivorResults = rows
    }

    /// Rebuilds the home screen's RR split for this user from the server.
    /// Pick'em sums every settled pick; DFS sums their contest results with
    /// the leaderboard's rules (newest row per contest + lineup — re-settles
    /// insert duplicates — no Fantasy-mode or #group- rows, no admin-excluded
    /// contests). Fantasy is the remainder of rr_score: its sources (Best
    /// Ball / Survivor / BBT ledger rows, Tiers results) are settled lazily
    /// by each user's own device and aren't all readable here, while every
    /// device pushes rr_score as baseline + pickem + dfs + fantasy.
    private func loadRRBreakdown() async {
        let service = SupabaseService.shared
        let pageSize = 200
        var settled: [SettledPickRecord] = []
        while true {
            guard let page = try? await service.fetchSettledPicks(
                userID: profile.id, limit: pageSize, offset: settled.count, accessToken: accessToken
            ) else { return }
            settled.append(contentsOf: page)
            if page.count < pageSize { break }
        }
        var results: [DFSTournamentResultRecord] = []
        while true {
            guard let page = try? await service.fetchUserDFSHistory(
                userID: profile.id, limit: pageSize, offset: results.count, accessToken: accessToken
            ) else { return }
            results.append(contentsOf: page)
            if page.count < pageSize { break }
        }

        let pickem = settled.reduce(0) { $0 + $1.rrDelta }
        let excluded = DFSViewModel.excludedTournamentIDs
        var latestByKey: [String: DFSTournamentResultRecord] = [:]
        for row in results {
            let tid = row.tournamentID
            let baseTid = tid.components(separatedBy: "#group-").first ?? tid
            guard !DFSViewModel.isFantasyModeTid(baseTid), !tid.contains("#group-"),
                  !excluded.contains(tid) else { continue }
            let key = "\(tid)|\(Self.lineupOrdinal(row.entryName))"
            if let existing = latestByKey[key],
               (existing.createdAt ?? .distantPast) >= (row.createdAt ?? .distantPast) { continue }
            latestByKey[key] = row
        }
        let dfs = latestByKey.values.reduce(0) { $0 + $1.rrDelta }
        let fantasy = profile.rrScore - rrBaselineScore - pickem - dfs
        rrBreakdown = (pickem, dfs, fantasy)
    }

    /// "Name #3" → 3; unnumbered → 1 (same as AllUserDFSResult).
    private static func lineupOrdinal(_ entryName: String) -> Int {
        guard let hash = entryName.range(of: "#", options: .backwards),
              let n = Int(entryName[hash.upperBound...].trimmingCharacters(in: .whitespaces)) else { return 1 }
        return n
    }

    private func statCard(title: String, value: String, icon: String, color: Color) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    /// True when this `dfs_tournament_results` row originated from the
    /// Fantasy tab (tier games, brackets) rather than the DFS tab (daily
    /// salary-cap lineups). Tier/bracket tids carry distinct slugs —
    /// "playoffs", grand-slam names, major names, etc. — instead of the
    /// `<sport>-<YYYYMMDD>-...` date pattern that DFS tids use.
    private func isFantasyTabResult(_ tournamentID: String) -> Bool {
        if tournamentID.contains("playoffs") { return true }
        if tournamentID.contains("postseason") { return true }
        if tournamentID.contains("masters") { return true }
        if tournamentID.contains("pga-championship") { return true }
        if tournamentID.contains("us-open") { return true }
        if tournamentID.contains("the-open") { return true }
        if tournamentID.contains("french-open") { return true }
        if tournamentID.contains("wimbledon") { return true }
        if tournamentID.contains("us-open-tennis") { return true }
        if tournamentID.contains("australian-open") { return true }
        if tournamentID.contains("tennis") { return true }
        if tournamentID.contains("tiers") { return true }
        if tournamentID.contains("bracket") { return true }
        return false
    }

    private func dfsResultSport(_ tournamentID: String) -> String {
        if tournamentID.hasPrefix("nba-playoffs") { return "NBA Tiers" }
        if tournamentID.hasPrefix("mlb-postseason") { return "MLB Tiers" }
        if tournamentID.hasPrefix("nba-") { return "NBA" }
        if tournamentID.hasPrefix("ncaam-") { return "NCAAM" }
        if tournamentID.hasPrefix("wnba-") { return "WNBA" }
        if tournamentID.hasPrefix("mlb-") { return "MLB" }
        if tournamentID.contains("masters") || tournamentID.contains("pga-championship")
            || tournamentID.contains("us-open") || tournamentID.contains("the-open") { return "Golf Tiers" }
        if tournamentID.hasPrefix("pga-") { return "PGA" }
        if tournamentID.contains("french-open") || tournamentID.contains("wimbledon")
            || tournamentID.contains("us-open-tennis") || tournamentID.contains("australian-open")
            || tournamentID.contains("tennis") { return "Tennis" }
        if tournamentID.hasPrefix("epl-") || tournamentID.hasPrefix("ucl-")
            || tournamentID.hasPrefix("wc-") || tournamentID.hasPrefix("soccer-") { return "Soccer" }
        return "DFS"
    }

    private func dfsResultIcon(_ sport: String) -> String {
        switch sport {
        case "NBA", "NCAAM", "WNBA", "NBA Tiers": return "basketball.fill"
        case "MLB": return "baseball.fill"
        case "PGA", "Golf Tiers": return "figure.golf"
        case "Tennis": return "tennisball.fill"
        case "Soccer": return "soccerball"
        default: return "trophy.fill"
        }
    }

    private func dfsResultColor(_ sport: String) -> Color {
        switch sport {
        case "NBA": return .orange
        case "NBA Tiers": return .orange
        case "NCAAM": return .blue
        case "WNBA": return .orange
        case "MLB": return .red
        case "PGA", "Golf Tiers": return .green
        case "Tennis": return .yellow
        case "Soccer": return .mint
        default: return brandPurple
        }
    }

    /// Cleans up matchName if it's a raw ID (odds- or espn-) instead of a display name.
    static func cleanMatchName(_ name: String) -> String {
        if name.hasPrefix("odds-") || name.hasPrefix("espn-") {
            return "Pending Match"
        }
        return name
    }

    private func loadUserPicks() async {
        isLoading = true
        async let fetchedSettled = SupabaseService.shared.fetchSettledPicks(
            userID: profile.id, limit: 50, accessToken: accessToken
        )
        async let fetchedActive = SupabaseService.shared.fetchActivePicks(
            userID: profile.id, accessToken: accessToken
        )
        async let fetchedDFS = SupabaseService.shared.fetchUserDFSHistory(
            userID: profile.id, accessToken: accessToken
        )
        async let fetchedTournaments = SupabaseService.shared.fetchRecentTournaments(
            accessToken: accessToken
        )
        async let fetchedMemberships = SupabaseService.shared.fetchUserMemberships(
            userID: profile.id, accessToken: accessToken
        )
        do {
            let (settled, active, dfs, tournaments, memberships) = try await (fetchedSettled, fetchedActive, fetchedDFS, fetchedTournaments, fetchedMemberships)
            settledPicks = settled
            // Filter out stale active picks older than 7 days — these are unsettleable
            // (the ESPN lookback is 7 days, so they'll never resolve).
            let staleThreshold: TimeInterval = 7 * 24 * 3600
            let now = Date()
            activePicks = active.filter { pick in
                guard let createdAt = pick.createdAt else { return false }
                return now.timeIntervalSince(createdAt) < staleThreshold
            }
            dfsResults = dfs
            dfsTournaments = Dictionary(tournaments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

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
                    bestBallResults = rows.sorted { a, b in
                        if a.isCompleted != b.isCompleted { return a.isCompleted }
                        let aDate = a.endedAt ?? .distantPast
                        let bDate = b.endedAt ?? .distantPast
                        return aDate > bDate
                    }
                } catch {
                    print("[UserProfile] Failed to load Best Ball results: \(error.localizedDescription)")
                }
            } else {
                bestBallResults = []
            }
        } catch {
            print("[UserProfile] Failed to load picks: \(error.localizedDescription)")
        }
        isLoading = false
    }
}
