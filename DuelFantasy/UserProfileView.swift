import SwiftUI

struct UserProfileView: View {
    let profile: LeaderboardProfile
    let accessToken: String

    @EnvironmentObject private var auth: AuthViewModel
    @State private var settledPicks: [SettledPickRecord] = []
    @State private var activePicks: [ActivePickRecord] = []
    @State private var dfsResults: [DFSTournamentResultRecord] = []
    @State private var dfsTournaments: [String: DFSTournamentRecord] = [:]
    @State private var dfsParticipation: [DFSProfileParticipationRecord] = []
    @State private var isLoadingDFS = true
    @State private var dfsError: String?
    @State private var dfsRequestID = UUID()
    @State private var dfsOwnerID: String?
    @State private var dfsClock = Date()
    @Environment(\.scenePhase) private var scenePhase
    @State private var bestBallResults: [BestBallProfileRow] = []
    @State private var survivorResults: [SurvivorProfileRow] = []
    @State private var isLoading: Bool = true
    @State private var page: ProfilePage = .overview
    @State private var historyCategory: ProfileHistoryCategory = .all
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var friendship: FriendshipRecord?
    @State private var friendshipLoaded: Bool = false
    @State private var isSendingFriendRequest: Bool = false
    /// Pick'em / DFS / Fantasy split of `profile.rrScore`, like the home
    /// pill row. nil until every source loaded — a partial fetch would
    /// push its shortfall into the Fantasy remainder.
    @State private var rrBreakdown: (pickem: Int, dfs: Int, fantasy: Int)?

    private var brandPurple: Color { DuelStyle.purple }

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
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 16) {
                    Color.clear.frame(height: 0).id("user-profile-top")
                    if page == .overview { overview }
                    else { history }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                ProfilePageTabs(selection: $page, pages: [.overview, .history])
                    .padding(.horizontal, 16)
            }
            .onChange(of: page) { scroll.scrollTo("user-profile-top", anchor: .top) }
            .pullToRefresh {
                async let dfs: () = loadDFSActivity()
                async let breakdown: () = loadRRBreakdown()
                async let survivor: () = loadSurvivorResults()
                await loadUserPicks()
                await loadFriendship()
                await breakdown
                await survivor
                await dfs
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle(profile.username)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "profile-dfs-\(profile.id)-\(auth.userID ?? "")") {
            await loadDFSActivity()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
                guard scenePhase == .active else { continue }
                if page == .history && (historyCategory == .all || historyCategory == .dfs) { await loadDFSActivity() }
            }
        }
        .task {
            async let friends: () = loadFriendship()
            async let breakdown: () = loadRRBreakdown()
            async let survivor: () = loadSurvivorResults()
            await loadUserPicks()
            await friends
            await breakdown
            await survivor
        }
    }

    private var overview: some View {
        VStack(spacing: 16) {
            DuelProfileHero(name: profile.username, subtitle: "Player profile", rr: profile.rrScore,
                            breakdown: rrBreakdown.map { [("Pick’em", $0.pickem), ("DFS", $0.dfs), ("Fantasy", $0.fantasy)] } ?? []) {
                DuelAvatar(name: profile.username, size: 72, url: profile.avatarUrl.flatMap(URL.init(string:)))
            }
            if let currentUserID = auth.userID, currentUserID != profile.id {
                let dmID = SupabaseService.dmConversationID(userA: currentUserID, userB: profile.id)
                HStack(spacing: 10) {
                    NavigationLink {
                        ChatRoomView(leagueId: dmID, title: profile.username)
                    } label: {
                        Label("Message", systemImage: "bubble.left.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 20).frame(minHeight: 44)
                            .background(brandPurple, in: Capsule()).foregroundStyle(.white)
                    }.buttonStyle(.plain)
                    friendButton(currentUserID: currentUserID)
                }.frame(maxWidth: .infinity)
            }
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                profileMetric(value: "\(profile.wins)–\(profile.losses)", label: "Record", icon: "chart.bar.fill")
                profileMetric(value: "\(winRate)%", label: "Win rate", icon: "percent")
                profileMetric(value: isLoading ? "—" : streakText, label: "Pick'em streak", icon: "flame.fill")
            }.profileSurface()
            Button { page = .history } label: {
                ProfileJumpCard(title: "History", subtitle: "Picks, contests & league finishes", icon: "clock.arrow.circlepath")
            }.buttonStyle(.plain)
            NavigationLink {
                AnalyticsView(userID: profile.id, accessToken: accessToken)
            } label: {
                ProfileJumpCard(title: "Analytics", subtitle: "Performance by sport & game mode", icon: "chart.xyaxis.line")
            }.buttonStyle(.plain)
        }
    }

    private func profileMetric(value: String, label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: icon).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.heavy).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var history: some View {
        VStack(spacing: 16) {
            DuelSectionHeading(title: "\(profile.username)'s history", subtitle: "Picks, contests and league finishes.")
            historyFilters
            if isLoading {
                ProgressView("Loading history…").frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                if historyCategory == .all || historyCategory == .pickem { pickemHistory }
                if historyCategory == .all || historyCategory == .dfs { dfsHistory }
                if historyCategory == .all || historyCategory == .fantasy { fantasyHistory }
            }
        }
    }

    @ViewBuilder private var historyFilters: some View {
        if textSize.isAccessibilitySize {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ProfileHistoryCategory.allCases, id: \.self) { category in
                        Button { Haptics.light(); historyCategory = category } label: {
                            Text(category.rawValue).font(.caption.weight(.bold)).fixedSize()
                                .padding(.horizontal, 16).frame(minHeight: 44)
                                .foregroundStyle(historyCategory == category ? DuelStyle.lime : .secondary)
                                .background(historyCategory == category ? DuelStyle.ink : Color.card, in: Capsule())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(historyCategory == category ? .isSelected : [])
                    }
                }
            }
        } else {
            DuelSegmentedControl(options: ProfileHistoryCategory.allCases, selection: $historyCategory) { $0.rawValue }
        }
    }

    private var pickemHistory: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProfileSectionTitle(title: "Pick'em", icon: "checkmark.seal.fill", subtitle: "Active picks & recent results")
            if activePicks.isEmpty && settledPicks.isEmpty {
                emptyHistory("No picks yet", icon: "checkmark.seal")
            }
            ForEach(activePicks) { pick in
                ProfilePickHistoryRow(title: Self.cleanMatchName(pick.matchName), pick: pick.pickedTeam,
                    date: pick.createdAt?.formatted(date: .abbreviated, time: .omitted) ?? "", status: .active)
                Divider()
            }
            ForEach(settledPicks.prefix(6)) { pick in
                ProfilePickHistoryRow(title: Self.cleanMatchName(pick.matchName), pick: pick.pickedTeam,
                    date: (pick.settledAt ?? pick.createdAt)?.formatted(date: .abbreviated, time: .omitted) ?? "",
                    status: pick.result == "win" ? .won : pick.result == "expired" ? .settled : .lost,
                    rrChange: pick.rrDelta, finalScoreMatchID: pick.matchId, dateStyle: .dateTime.month(.abbreviated).day().year())
                if pick.id != settledPicks.prefix(6).last?.id { Divider() }
            }
            if settledPicks.count > 6 {
                NavigationLink { AnalyticsView(userID: profile.id, accessToken: accessToken) }
                    label: { ProfileMoreLabel(title: "View all picks") }
            }
        }.profileSurface()
    }

    private var dfsHistory: some View {
        let rows = dfsResults.filter {
            !isFantasyTabResult($0.tournamentID) && !$0.tournamentID.contains("#group-")
                && !DFSViewModel.excludedTournamentIDs.contains($0.tournamentID)
        }
        let participation = DFSProfileActivity.participation(dfsParticipation, results: dfsResults,
            userID: profile.id, now: dfsClock, excluded: DFSViewModel.excludedTournamentIDs)
        return VStack(alignment: .leading, spacing: 10) {
            ProfileSectionTitle(title: "DFS", icon: "person.3.fill", subtitle: "Active, upcoming & recent results", count: rows.count + participation.count)
            if let dfsError { Text(dfsError).font(.caption).foregroundStyle(.secondary) }
            if isLoadingDFS && rows.isEmpty && participation.isEmpty {
                ProgressView("Loading contests…").frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if rows.isEmpty && participation.isEmpty && dfsError == nil {
                emptyHistory("No DFS contests yet", icon: "trophy")
            }
            ForEach(participation) { entry in
                ProfileDFSParticipationRow(entry: entry, now: dfsClock)
                Divider()
            }
            ForEach(rows.prefix(6)) { result in
                let tournament = dfsTournaments[result.tournamentID]
                NavigationLink {
                    DFSEntryResultView(tournamentID: result.tournamentID, entryID: result.id,
                        accessToken: accessToken, entryName: result.entryName,
                        initialRecord: result, initialTournament: tournament)
                } label: {
                    ProfileContestHistoryRow(title: tournament?.title ?? "\(dfsResultSport(result.tournamentID)) contest",
                        category: ProfileResultStyle.sport(result.tournamentID), rank: result.rank,
                        total: tournament?.totalEntries ?? DFSViewModel.entryCountFromTournamentID(result.tournamentID),
                        points: result.totalPoints, date: tournament?.lockTime ?? result.createdAt,
                        rrChange: result.rrDelta,
                        detail: DFSHistoryFriends.lineupNumber(result.entryName).map { "Lineup \($0)" }, showsChevron: true)
                }.buttonStyle(.plain)
                if result.id != rows.prefix(6).last?.id { Divider() }
            }
            if rows.count > 6 {
                NavigationLink { AnalyticsView(userID: profile.id, accessToken: accessToken, initialTab: 1) }
                    label: { ProfileMoreLabel(title: "View all DFS results") }
            }
        }.profileSurface()
    }

    private var fantasyHistory: some View {
        let rows = dfsResults.filter { isFantasyTabResult($0.tournamentID) }
        return VStack(alignment: .leading, spacing: 10) {
            ProfileSectionTitle(title: "Fantasy", icon: "star.circle.fill", subtitle: "Leagues, brackets & tiers")
            ProfileFantasyLeagueRows(bestBall: Array(bestBallResults.prefix(5)), survivor: survivorResults)
            if rows.isEmpty && bestBallResults.isEmpty && survivorResults.isEmpty {
                emptyHistory("No fantasy results yet", icon: "star.circle")
            }
            ForEach(rows.prefix(5)) { result in
                let tournament = dfsTournaments[result.tournamentID]
                ProfileContestHistoryRow(title: tournament?.title ?? "Fantasy contest", category: "Fantasy",
                    rank: result.rank, total: tournament?.totalEntries ?? 0, points: result.totalPoints,
                    date: result.createdAt ?? tournament?.lockTime, rrChange: result.rrDelta)
                if result.id != rows.prefix(5).last?.id { Divider() }
            }
            if !rows.isEmpty || !bestBallResults.isEmpty || !survivorResults.isEmpty {
                NavigationLink { AnalyticsView(userID: profile.id, accessToken: accessToken, initialTab: 2) }
                    label: { ProfileMoreLabel(title: "View all fantasy results") }
            }
        }.profileSurface()
    }

    private func emptyHistory(_ title: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.subheadline)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 16)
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
                .frame(minHeight: 44)
                .background(Color(.systemGray5))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        } else if status == "pending", friendship?.requesterID.lowercased() == currentUserID.lowercased() {
            Label("Requested", systemImage: "clock")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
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
                .frame(minHeight: 44)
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

    private func loadSurvivorResults() async {
        if let rows = await ProfileFantasyLeagues.loadSurvivor(userID: profile.id, accessToken: accessToken) {
            survivorResults = rows
        }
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
        guard let split = try? await SupabaseService.shared.fetchPlayerRRBreakdown(
            userID: profile.id, totalRR: profile.rrScore, accessToken: accessToken
        ) else { return }
        rrBreakdown = (split.pickem, split.dfs, split.fantasy)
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
        if tournamentID.hasPrefix(CFBPlayoffTiers.tournamentPrefix) { return "CFB Tiers" }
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
        if tournamentID.hasPrefix("nfl-") { return "NFL" }
        if tournamentID.hasPrefix("cfb-") { return "CFB" }
        if tournamentID.hasPrefix("nhl-") { return "NHL" }
        if tournamentID.hasPrefix("ufc-") { return "UFC" }
        if tournamentID.hasPrefix("nascar-") { return "NASCAR" }
        return "DFS"
    }

    /// Cleans up matchName if it's a raw ID (odds- or espn-) instead of a display name.
    static func cleanMatchName(_ name: String) -> String {
        if name.hasPrefix("odds-") || name.hasPrefix("espn-") {
            return "Pending Match"
        }
        return name
    }

    private func loadDFSActivity() async {
        let request = UUID(), owner = profile.id, viewer = auth.userID
        if dfsOwnerID != owner {
            dfsOwnerID = owner; dfsResults = []; dfsParticipation = []; dfsTournaments = [:]
        }
        dfsRequestID = request; isLoadingDFS = true; dfsError = nil
        defer { if dfsRequestID == request { isLoadingDFS = false } }
        let token = auth.accessToken ?? accessToken
        async let finals = try? SupabaseService.shared.fetchUserDFSHistory(userID: owner, accessToken: token)
        async let participation = try? SupabaseService.shared.fetchProfileDFSParticipation(userID: owner, accessToken: token)
        let (results, entries) = await (finals, participation)
        var metadata = entries?.map(\.tournament) ?? []
        if let results {
            let known = Set(metadata.map(\.id))
            let ids = Array(Set(results.map(\.tournamentID)).subtracting(known)).sorted()
            metadata += (try? await SupabaseService.shared.fetchTournaments(ids: ids, accessToken: token)) ?? []
        }
        guard !Task.isCancelled, dfsRequestID == request, profile.id == owner, auth.userID == viewer else { return }
        for tournament in metadata { dfsTournaments[tournament.id] = tournament }
        if let results {
            dfsResults = DFSProfileActivity.results(results, userID: owner, tournaments: dfsTournaments)
                .sortedByContestDate(dfsTournaments)
        }
        if let entries { dfsParticipation = entries }
        dfsClock = Date()
        if results == nil || entries == nil { dfsError = "Couldn't update DFS activity. Pull to refresh." }
    }

    private func loadUserPicks() async {
        isLoading = true
        async let fetchedSettled = SupabaseService.shared.fetchSettledPicks(
            userID: profile.id, limit: 50, accessToken: accessToken
        )
        async let fetchedActive = SupabaseService.shared.fetchActivePicks(
            userID: profile.id, accessToken: accessToken
        )
        do {
            let (settled, active) = try await (fetchedSettled, fetchedActive)
            settledPicks = settled
            // Filter out stale active picks older than 7 days — these are unsettleable
            // (the ESPN lookback is 7 days, so they'll never resolve).
            let staleThreshold: TimeInterval = 7 * 24 * 3600
            let now = Date()
            activePicks = active.filter { pick in
                guard let createdAt = pick.createdAt else { return false }
                return now.timeIntervalSince(createdAt) < staleThreshold
            }
            if let rows = await ProfileFantasyLeagues.loadBestBall(userID: profile.id, accessToken: accessToken) {
                bestBallResults = rows
            }
        } catch {
            print("[UserProfile] Failed to load picks: \(error.localizedDescription)")
        }
        isLoading = false
    }
}
