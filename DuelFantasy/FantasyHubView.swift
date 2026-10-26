import SwiftUI

/// Hashable destinations for past-result NavigationLink rows.
enum PastResultDestination: Hashable {
    case tennis(slamRaw: String, drawRaw: String)
    case playoffTiers
    case mlbPostseasonTiers
    case soccerTiers
    case golfTiers(tid: String)
    case bestBall(leagueID: String)
    case survivor(fee: Int)
}

/// Loads a specific finished Golf Tiers major and shows its settled results.
/// Without carrying the tid, tapping a past golf result opened the LIVE lobby,
/// which shows the "no major this week" state instead of the completed event.
struct GolfTiersPastResultDestination: View {
    @Bindable var viewModel: GolfTiersViewModel
    let tournamentID: String
    @State private var record: GolfTiersTournamentRecord?
    @State private var loading = true

    var body: some View {
        Group {
            if let record {
                GolfTiersSettledDetailView(viewModel: viewModel, tournamentRecord: record)
            } else if loading {
                ProgressView("Loading results…")
                    .tint(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Results unavailable", systemImage: "figure.golf")
            }
        }
        .task {
            if let token = viewModel.accessToken {
                record = try? await SupabaseService.shared.fetchGolfTiersTournament(
                    tournamentID: tournamentID, accessToken: token
                )
            }
            loading = false
        }
    }
}

/// Wraps `TennisBracketLobbyView` so we can switch the underlying VM to
/// the slam/draw the user tapped before the view loads. Without this
/// the tap on "2026 French Open ATP" past result would land on whatever
/// slam was already selected (Wimbledon, by default this week).
struct TennisBracketPastResultDestination: View {
    @Bindable var viewModel: TennisBracketViewModel
    let slam: GrandSlam
    let draw: DrawType

    var body: some View {
        TennisBracketLobbyView(viewModel: viewModel)
            .task {
                if viewModel.selectedGrandSlam != slam || viewModel.selectedDrawType != draw {
                    viewModel.selectedGrandSlam = slam
                    viewModel.selectedDrawType = draw
                    viewModel.hasAttemptedLoad = false
                    await viewModel.loadTournament()
                }
            }
    }
}

struct FantasyHubView: View {
    @Bindable var bestBallViewModel: BestBallViewModel
    @Bindable var survivorViewModel: SurvivorViewModel
    @Bindable var playoffTiersViewModel: PlayoffTiersViewModel
    @Bindable var mlbPostseasonTiersViewModel: PlayoffTiersViewModel
    @Bindable var tennisBracketViewModel: TennisBracketViewModel
    @Bindable var golfTiersViewModel: GolfTiersViewModel
    @Bindable var soccerTiersViewModel: SoccerTiersViewModel
    @Bindable var bbtViewModel: BestBallTournamentViewModel
    @Bindable var nbaBBTViewModel: BestBallTournamentViewModel

    /// Past Fantasy-hub results fetched directly from the server. Backed
    /// by @AppStorage so the rows survive tab switches and view
    /// recreations — otherwise the @State would reset on every mount and
    /// the section flickered to empty for the duration of the next fetch.
    /// We still refresh in the background on each appearance, but the
    /// UI renders the cached blob instantly.
    // On disk, not UserDefaults: this caches every fantasy/tiers past result and
    // was a major contributor to the 4MB CFPreferences overflow that silently
    // dropped writes AND returned corrupt reads (`decode: bad range`) for other
    // keys — scrambling the live RR aggregation. FileBlob auto-migrates it.
    @FileBlob("fantasyPastResultsCache") private var fantasyPastResultsCache: Data
    /// Whose results `fantasyPastResultsCache` holds. Two accounts on one
    /// phone (SmartManWhoop2 → Sam.i.am) showed the first account's Fantasy
    /// history under the second: the cache only ever MERGED.
    @AppStorage("fantasyPastResultsOwner") private var fantasyPastResultsOwner: String = ""
    /// Tids the server confirmed for THIS user on the last successful fetch;
    /// local history rows (shared device blob) must appear here to show.
    @State private var verifiedServerFantasyTids: Set<String>?
    /// Persisted snapshot of the last-known ACTIVE (unsettled) fantasy
    /// tournament ids. The live `activeFantasyTournamentIDs` set is empty
    /// until the mode view models finish loading (several seconds after the
    /// tab opens), during which cached past-result rows for LIVE tournaments
    /// leaked through and then visibly vanished once the VMs warmed. The
    /// filter unions this snapshot so it knows from the very first frame;
    /// the snapshot is rewritten whenever the VMs are warm, so a tournament
    /// that settles gets released promptly.
    @AppStorage("fantasyActiveTidsSnapshot") private var activeTidsSnapshotData: Data = Data()
    /// True only when we have neither cached data nor a completed fetch.
    /// Used to show a loading indicator instead of the "No past results"
    /// empty state during the cold-load window.
    @State private var pastResultsLoading = false
    /// Settled contests whose field data no longer supports a standings
    /// screen (bots wiped, everyone on one score). Their row stays — rank,
    /// points, RR — but doesn't open the empty-state leaderboard.
    @State private var archivedTIDs: Set<String> = Set(
        (UserDefaults.standard.array(forKey: "fantasyArchivedTids") as? [String]) ?? []
    )
    @State private var hasCompletedAtLeastOneFetch = false
    /// Bumped to force the past-results list to re-filter after an admin removes
    /// a corrupt result (the exclusion set lives in UserDefaults, not @State).
    @State private var excludeTick = 0

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    /// Admin accounts that may remove a corrupt fantasy result.
    private var isAdmin: Bool {
        AdminAccess.isAdmin(email: golfTiersViewModel.userEmail, userID: golfTiersViewModel.userID)
    }

    /// A fantasy result is hidden when its base tournament (ignoring any
    /// `#group-…` suffix) is in the shared exclusion set.
    private func isExcludedFantasy(_ tid: String) -> Bool {
        _ = excludeTick   // re-read after an admin removal
        let base = tid.split(separator: "#").first.map(String.init) ?? tid
        return DFSViewModel.excludedTournamentIDs.contains(base)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Active contests section
                    activeContestsSection

                    // Game type cards
                    gameTypeCardsSection

                    // Past results across every Fantasy-hub game
                    pastResultsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(
                LinearGradient(
                    colors: [
                        Color.wash(red: 0.94, green: 0.98, blue: 0.95),
                        Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                        Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
            .navigationTitle("Fantasy")
            .navigationBarTitleDisplayMode(.inline)
            // SwiftUI cancels the gesture's task when the hub re-renders
            // mid-refresh (any card's VM publishing), and every URLSession
            // fetch then throws — loadMyLeagues bailed and the matchup cards
            // kept their old scores. Run it in its own task.
            .refreshable { await Task { await pullToRefresh() }.value }
            .task {
                // Preload playoff tiers data so navigation can correctly route
                // to LobbyView vs LiveView when the user taps the card.
                if !playoffTiersViewModel.hasAttemptedLoad {
                    await playoffTiersViewModel.loadTournament()
                }
                if !tennisBracketViewModel.hasAttemptedLoad {
                    await tennisBracketViewModel.loadTournament()
                }
                tennisBracketViewModel.hasAttemptedLoad = true
                if !golfTiersViewModel.hasAttemptedLoad {
                    await golfTiersViewModel.loadTournament()
                }
                golfTiersViewModel.hasAttemptedLoad = true
                if !soccerTiersViewModel.hasAttemptedLoad {
                    await soccerTiersViewModel.loadTournament()
                }
                soccerTiersViewModel.hasAttemptedLoad = true
                // Load Best Ball leagues (with matchup previews) so the
                // ACTIVE CONTESTS section shows live scoreboards without the
                // user having to open Best Ball first. Stale-aware: an
                // empty-only guard once froze a partially-loaded list (a
                // single league) for the whole session.
                await bestBallViewModel.refreshMyLeaguesIfStale()
                await bestBallViewModel.refreshLivePreviews()
            }
            // Load past results keyed on accessToken — `.task(id:)` fires
            // both on initial appearance AND every time the id changes,
            // so it's the right primitive for "fetch when auth lands"
            // without juggling separate .task + .onChange paths.
            // ACTIVE CONTESTS on first visit: the main .task above can run
            // before auth finishes wiring, in which case loadMyLeagues bails
            // on its token guard and the section stays empty until the user
            // opens Best Ball. Re-fire when the token lands.
            .task(id: bestBallViewModel.accessToken) {
                if bestBallViewModel.accessToken != nil {
                    await bestBallViewModel.refreshMyLeaguesIfStale()
                    await bestBallViewModel.refreshLivePreviews()
                }
            }
            // MLB Postseason Tiers preloads on its own task so it isn't
            // queued behind the NBA load (standings + 16 rosters + a 1000-row
            // field) — the card sat empty for ~30s and looked like it was
            // missing. Re-fires when auth lands so the mint/entry fetch has a token.
            .task(id: mlbPostseasonTiersViewModel.accessToken) {
                // Wait for auth: a token-less first load found no entry,
                // marked itself done, and never looked again — a submitted
                // entry was missing from ACTIVE CONTESTS all night.
                guard mlbPostseasonTiersViewModel.accessToken != nil else { return }
                if !mlbPostseasonTiersViewModel.hasAttemptedLoad || mlbPostseasonTiersViewModel.tournament == nil {
                    await mlbPostseasonTiersViewModel.loadTournament()
                }
                await mlbPostseasonTiersViewModel.restoreUserPicksIfMissing()
                // Live standings/score so the card has a rank.
                if mlbPostseasonTiersViewModel.hasSubmitted, mlbPostseasonTiersViewModel.isLocked {
                    await mlbPostseasonTiersViewModel.refreshLive()
                }
            }
            // NFL Best Ball Tournament: its ACTIVE CONTESTS row needs the
            // user's entries, which only loaded inside the tournament screen —
            // the row was missing until you opened BBT and backed out. Fetch
            // entries here (cheap), then the full load for the rank.
            .task(id: bbtViewModel.accessToken) {
                guard bbtViewModel.accessToken != nil else { return }
                await bbtViewModel.loadEntries()
                if bbtViewModel.hasEntered && !bbtViewModel.hasAttemptedLoad {
                    await bbtViewModel.loadAll()
                }
            }
            .task(id: nbaBBTViewModel.accessToken) {
                guard nbaBBTViewModel.accessToken != nil else { return }
                await nbaBBTViewModel.loadEntries()
                if nbaBBTViewModel.hasEntered && !nbaBBTViewModel.hasAttemptedLoad {
                    await nbaBBTViewModel.loadAll()
                }
            }
            .task(id: survivorViewModel.accessToken) {
                // Survivor is hidden once concluded; settle its RR here.
                await survivorViewModel.settleConcludedPools()
            }
            .task(id: tennisBracketViewModel.accessToken) {
                // Import settled tennis brackets (e.g. a finished French Open)
                // from the server into the shared local history blob. The DFS
                // cross-VM history sync filters by sport prefix and drops tennis
                // tids (`<slam>-(atp|wta)-YYYY`), so without this a completed
                // bracket never reaches Profile → Past Results.
                await tennisBracketViewModel.syncSettledTennisHistoryFromServer()
                await loadServerFantasyResults()
            }
            .navigationDestination(for: PastResultDestination.self) { dest in
                pastResultDestinationView(for: dest)
            }
        }
    }

    /// Pull to refresh: re-fetch every ACTIVE CONTESTS row past its
    /// staleness/throttle guards, in parallel so the spinner doesn't wait
    /// on each mode in turn.
    private func pullToRefresh() async {
        async let bestBall: Void = {
            await bestBallViewModel.loadMyLeagues()
            await bestBallViewModel.refreshLivePreviews(force: true)
        }()
        async let bbt: Void = refreshBBT(bbtViewModel)
        async let nbaBBT: Void = refreshBBT(nbaBBTViewModel)
        async let mlbTiers: Void = {
            guard mlbPostseasonTiersViewModel.accessToken != nil else { return }
            await mlbPostseasonTiersViewModel.restoreUserPicksIfMissing()
            if mlbPostseasonTiersViewModel.hasSubmitted, mlbPostseasonTiersViewModel.isLocked {
                await mlbPostseasonTiersViewModel.refreshLive()
            }
        }()
        async let results: Void = loadServerFantasyResults()
        _ = await (bestBall, bbt, nbaBBT, mlbTiers, results)
    }

    private func refreshBBT(_ vm: BestBallTournamentViewModel) async {
        guard vm.accessToken != nil else { return }
        await vm.loadEntries()
        guard vm.hasEntered else { return }
        // loadAll re-syncs the tournament row, loads the bot field once
        // locked, and re-scores — refreshScores alone ranked the user's
        // entries against each other when the bots weren't in yet.
        await vm.loadAll()
    }

    @ViewBuilder
    private func pastResultDestinationView(for dest: PastResultDestination) -> some View {
        switch dest {
        case .tennis(let slamRaw, let drawRaw):
            TennisBracketPastResultDestination(
                viewModel: tennisBracketViewModel,
                slam: GrandSlam(rawValue: slamRaw) ?? .frenchOpen,
                draw: DrawType(rawValue: drawRaw) ?? .atp
            )
        case .playoffTiers:
            PlayoffTiersLobbyView(viewModel: playoffTiersViewModel)
        case .mlbPostseasonTiers:
            PlayoffTiersLobbyView(viewModel: mlbPostseasonTiersViewModel)
        case .soccerTiers:
            SoccerTiersLobbyView(viewModel: soccerTiersViewModel)
        case .golfTiers(let tid):
            GolfTiersPastResultDestination(viewModel: golfTiersViewModel, tournamentID: tid)
        case .bestBall(let leagueID):
            BestBallLeagueDetailView(viewModel: bestBallViewModel, leagueID: leagueID)
        case .survivor(let fee):
            SurvivorPoolView(viewModel: survivorViewModel, fee: fee)
        }
    }

    // MARK: - Active Contests

    @ViewBuilder
    private var activeContestsSection: some View {
        let hasActiveBestBall = !bestBallViewModel.myLeagues.isEmpty
        let hasActivePlayoffTiers = playoffTiersViewModel.hasSubmitted && !playoffTiersViewModel.isSettled
        let hasActiveMLBTiers = mlbPostseasonTiersViewModel.hasSubmitted && !mlbPostseasonTiersViewModel.isSettled
        let hasActiveTennisBracket = tennisBracketViewModel.hasSubmitted && !tennisBracketViewModel.isSettled
        let hasActiveGolfTiers = golfTiersViewModel.hasSubmitted && !golfTiersViewModel.isSettled
        let hasActiveSoccerTiers = soccerTiersViewModel.hasSubmitted && !soccerTiersViewModel.isSettled
            && !soccerTiersConcluded
        let hasActiveBBT = bbtViewModel.hasEntered && !bbtViewModel.isSettled
        let hasActiveNBABBT = nbaBBTViewModel.hasEntered && !nbaBBTViewModel.isSettled

        if hasActiveBestBall || hasActivePlayoffTiers || hasActiveMLBTiers || hasActiveTennisBracket || hasActiveGolfTiers || hasActiveSoccerTiers || hasActiveBBT || hasActiveNBABBT {
            VStack(alignment: .leading, spacing: 12) {
                Text("ACTIVE CONTESTS")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)

                if hasActiveNBABBT {
                    bbtActiveContestRow(nbaBBTViewModel)
                }
                if hasActiveBBT {
                    bbtActiveContestRow(bbtViewModel)
                }

                if hasActivePlayoffTiers {
                    NavigationLink {
                        PlayoffTiersLobbyView(viewModel: playoffTiersViewModel)
                    } label: {
                        activeContestCard(
                            title: playoffTiersViewModel.tournament?.title ?? "NBA Playoff Tiers",
                            subtitle: playoffTiersViewModel.isLive ? "LIVE" : (playoffTiersViewModel.isLocked ? "LOCKED" : "PICKS SUBMITTED"),
                            icon: "basketball.fill",
                            isLive: playoffTiersViewModel.isLive,
                            detail: playoffTiersViewModel.userRank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                }

                if hasActiveMLBTiers {
                    NavigationLink {
                        PlayoffTiersLobbyView(viewModel: mlbPostseasonTiersViewModel)
                    } label: {
                        activeContestCard(
                            title: mlbPostseasonTiersViewModel.tournament?.title ?? MLBPostseasonTiers.title,
                            subtitle: mlbPostseasonTiersViewModel.isLive ? "LIVE" : (mlbPostseasonTiersViewModel.isLocked ? "LOCKED" : "PICKS SUBMITTED"),
                            icon: "figure.baseball",
                            isLive: mlbPostseasonTiersViewModel.isLive,
                            detail: mlbPostseasonTiersViewModel.userRank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Show ATP and WTA brackets as separate cards when the user has
                // submitted both AND the slam isn't settled yet. Without the
                // `!isSettled` gate, navigating into a past-result French
                // Open row leaves the VM pointed at the settled slam, and
                // the Fantasy tab then re-renders showing it as if it were
                // still active.
                if tennisBracketViewModel.hasSubmittedATP && !tennisBracketViewModel.isSettled {
                    NavigationLink {
                        if tennisBracketViewModel.isLocked {
                            TennisBracketLiveView(viewModel: tennisBracketViewModel)
                        } else {
                            TennisBracketLobbyView(viewModel: tennisBracketViewModel)
                        }
                    } label: {
                        let isAtpLoaded = tennisBracketViewModel.selectedDrawType == .atp
                        let live = isAtpLoaded ? tennisBracketViewModel.isLive : tennisBracketViewModel.atpIsLive
                        let rank = isAtpLoaded ? tennisBracketViewModel.userRank : tennisBracketViewModel.atpUserRank
                        activeContestCard(
                            title: "\(Calendar.current.component(.year, from: Date())) \(tennisBracketViewModel.selectedGrandSlam.displayName) — ATP",
                            subtitle: live ? "LIVE" : "PICKS SUBMITTED",
                            icon: "tennisball.fill",
                            isLive: live,
                            detail: rank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture().onEnded {
                        if tennisBracketViewModel.selectedDrawType != .atp {
                            tennisBracketViewModel.selectedDrawType = .atp
                            tennisBracketViewModel.hasAttemptedLoad = false
                            Task { await tennisBracketViewModel.loadTournament() }
                        }
                    })
                }
                if tennisBracketViewModel.hasSubmittedWTA && !tennisBracketViewModel.isSettled {
                    NavigationLink {
                        if tennisBracketViewModel.isLocked {
                            TennisBracketLiveView(viewModel: tennisBracketViewModel)
                        } else {
                            TennisBracketLobbyView(viewModel: tennisBracketViewModel)
                        }
                    } label: {
                        let isWtaLoaded = tennisBracketViewModel.selectedDrawType == .wta
                        let live = isWtaLoaded ? tennisBracketViewModel.isLive : tennisBracketViewModel.wtaIsLive
                        let rank = isWtaLoaded ? tennisBracketViewModel.userRank : tennisBracketViewModel.wtaUserRank
                        activeContestCard(
                            title: "\(Calendar.current.component(.year, from: Date())) \(tennisBracketViewModel.selectedGrandSlam.displayName) — WTA",
                            subtitle: live ? "LIVE" : "PICKS SUBMITTED",
                            icon: "tennisball.fill",
                            isLive: live,
                            detail: rank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture().onEnded {
                        if tennisBracketViewModel.selectedDrawType != .wta {
                            tennisBracketViewModel.selectedDrawType = .wta
                            tennisBracketViewModel.hasAttemptedLoad = false
                            Task { await tennisBracketViewModel.loadTournament() }
                        }
                    })
                }
                // Fallback: if neither dual flag is set but the active flag says yes, show one card.
                if !tennisBracketViewModel.hasSubmittedATP && !tennisBracketViewModel.hasSubmittedWTA && hasActiveTennisBracket {
                    NavigationLink {
                        if tennisBracketViewModel.isLocked {
                            TennisBracketLiveView(viewModel: tennisBracketViewModel)
                        } else {
                            TennisBracketLobbyView(viewModel: tennisBracketViewModel)
                        }
                    } label: {
                        activeContestCard(
                            title: tennisBracketViewModel.tournament?.title ?? "Tennis Grand Slam Brackets",
                            subtitle: tennisBracketViewModel.isLive ? "LIVE" : (tennisBracketViewModel.isLocked ? "LOCKED" : "PICKS SUBMITTED"),
                            icon: "tennisball.fill",
                            isLive: tennisBracketViewModel.isLive,
                            detail: tennisBracketViewModel.userRank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                }

                if hasActiveGolfTiers {
                    NavigationLink {
                        GolfTiersLobbyView(viewModel: golfTiersViewModel)
                    } label: {
                        activeContestCard(
                            title: golfTiersViewModel.tournament?.title ?? "Golf Major Tiers",
                            subtitle: golfTiersViewModel.isLive ? "LIVE" : (golfTiersViewModel.isLocked ? "LOCKED" : "PICKS SUBMITTED"),
                            icon: "figure.golf",
                            isLive: golfTiersViewModel.isLive,
                            detail: golfTiersViewModel.userRank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                }

                if hasActiveSoccerTiers {
                    NavigationLink {
                        SoccerTiersLobbyView(viewModel: soccerTiersViewModel)
                    } label: {
                        activeContestCard(
                            title: soccerTiersViewModel.tournament?.title ?? "World Cup Tiers",
                            subtitle: soccerTiersViewModel.isLive ? "LIVE" : (soccerTiersViewModel.isLocked ? "LOCKED" : "PICKS SUBMITTED"),
                            icon: "soccerball",
                            isLive: soccerTiersViewModel.isLive,
                            detail: soccerTiersViewModel.userRank.map { "Rank #\($0)" }
                        )
                    }
                    .buttonStyle(.plain)
                }

                if hasActiveBestBall {
                    // One card per league, Yahoo-style: live matchup
                    // scoreboard for active H2H leagues, a compact status
                    // card otherwise. Tapping goes straight into the league.
                    ForEach(bestBallViewModel.myLeagues, id: \.id) { league in
                        NavigationLink {
                            BestBallLeagueDetailView(viewModel: bestBallViewModel, leagueID: league.id)
                        } label: {
                            bestBallLeagueContestCard(league)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if isAdmin {
                                Button(role: .destructive) {
                                    Task { _ = await bestBallViewModel.adminDeleteLeague(league) }
                                } label: {
                                    Label(league.createdBy == bestBallViewModel.userID
                                          ? "Delete League (admin)"
                                          : "Leave League (admin)",
                                          systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Yahoo-style Best Ball league card for ACTIVE CONTESTS: header with
    /// title/sport/week, plus a live matchup scoreboard when the league is
    /// active and its weekly preview has loaded.
    private func bestBallLeagueContestCard(_ league: BestBallLeague) -> some View {
        let preview = bestBallViewModel.leagueMatchupPreviews[league.id]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: bestBallIcon(for: [league]))
                    .font(.subheadline)
                    .foregroundStyle(brandPurple)
                Text(league.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text(league.entryFee > 0 ? "\(league.entryFee) RR" : "FREE")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.12))
                    .foregroundStyle(Color(red: 0.1, green: 0.55, blue: 0.25))
                    .clipShape(Capsule())
                Text(displaySportLabel(league.sport))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(brandPurple.opacity(0.12))
                    .foregroundStyle(brandPurple)
                    .clipShape(Capsule())
                if league.status == "active" {
                    // Calendar week (from the preview), not the stored
                    // currentWeek — which lags until last week gets scored.
                    Text("Wk \(preview?.week ?? league.currentWeek)/\(league.totalWeeks)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(league.status == "drafting" ? "DRAFTING" : league.status.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(league.status == "drafting" ? .orange : .secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if let preview, league.status == "active" {
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 2) {
                        Text(preview.myName)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Text(String(format: "%.1f", preview.myScore))
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(preview.myScore >= preview.opponentScore ? brandPurple : .primary)
                        if let record = preview.myRecord {
                            Text(preview.myStanding.map { "\(record) · \($0)" } ?? record)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    Text("vs")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.quaternary)
                    VStack(spacing: 2) {
                        Text(preview.opponentName)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Text(String(format: "%.1f", preview.opponentScore))
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(preview.opponentScore > preview.myScore ? brandPurple : .primary)
                        if let record = preview.opponentRecord {
                            Text(preview.opponentStanding.map { "\(record) · \($0)" } ?? record)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(12)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
    }

    private func activeContestCard(title: String, subtitle: String, icon: String, isLive: Bool, detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(brandPurple)
                .frame(width: 44, height: 44)
                .background(brandPurple.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    if isLive {
                        Circle()
                            .fill(.red)
                            .frame(width: 6, height: 6)
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(isLive ? .red : .secondary)
                }
            }

            Spacer()

            if let detail {
                Text(detail)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(brandPurple)
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
    }

    // MARK: - Game Type Cards

    private var gameTypeCardsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("GAME TYPES")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            // NBA Playoff Tiers — only offered while it's still joinable.
            // Once the postseason locks/finishes (e.g. the season's over after
            // the Finals), it drops out of GAME TYPES; an in-progress entry
            // shows under ACTIVE CONTESTS and a finished one under PAST RESULTS.
            if showPlayoffTiersGameTypeCard {
                NavigationLink {
                    PlayoffTiersLobbyView(viewModel: playoffTiersViewModel)
                } label: {
                    gameTypeCard(
                        title: "NBA Playoff Tiers",
                        subtitle: "Pick 1 player from each of 6 tiers for the entire NBA postseason",
                        icon: "basketball.fill",
                        gradient: [Color(red: 0.10, green: 0.15, blue: 0.30), Color(red: 0.15, green: 0.25, blue: 0.50)],
                        status: playoffTiersCardStatus
                    )
                }
                .buttonStyle(.plain)
            }

            // MLB Postseason Tiers — same lifecycle as the NBA card above.
            if showMLBTiersGameTypeCard {
                NavigationLink {
                    PlayoffTiersLobbyView(viewModel: mlbPostseasonTiersViewModel)
                } label: {
                    gameTypeCard(
                        title: "MLB Postseason Tiers",
                        subtitle: "Pick 2 starting pitchers and 4 hitters from 6 tiers for the entire MLB postseason",
                        icon: "figure.baseball",
                        gradient: [Color(red: 0.35, green: 0.08, blue: 0.10), Color(red: 0.62, green: 0.15, blue: 0.18)],
                        status: mlbTiersCardStatus
                    )
                }
                .buttonStyle(.plain)
            }

            // Best Ball Fantasy (season-long, multi-sport)
            NavigationLink {
                BestBallContestView(viewModel: bestBallViewModel)
            } label: {
                gameTypeCard(
                    title: "Best Ball Fantasy",
                    subtitle: "Season-long: draft a roster in NFL, CFB, EPL, MLB, NBA, NCAAB, or NHL and the best lineup auto-sets each week",
                    icon: "figure.baseball",
                    gradient: [Color(red: 0.12, green: 0.28, blue: 0.12), Color(red: 0.18, green: 0.42, blue: 0.18)],
                    status: .open,
                    extraIcons: ["football.fill", "soccerball", "basketball.fill", "hockey.puck.fill"]
                )
            }
            .buttonStyle(.plain)

            // Tennis Grand Slam Brackets — hidden between slams
            if showTennisBracketGameTypeCard {
            NavigationLink {
                TennisBracketLobbyView(viewModel: tennisBracketViewModel)
            } label: {
                gameTypeCard(
                    title: "Tennis Grand Slam Brackets",
                    subtitle: "Pick every match winner across 7 rounds of a Grand Slam draw",
                    icon: "tennisball.fill",
                    gradient: [Color(red: 0.15, green: 0.30, blue: 0.15), Color(red: 0.25, green: 0.50, blue: 0.20)],
                    status: tennisBracketCardStatus
                )
            }
            .buttonStyle(.plain)
            }

            // Golf Major Tiers — hidden during the long offseason
            if showGolfTiersGameTypeCard {
            NavigationLink {
                GolfTiersLobbyView(viewModel: golfTiersViewModel)
            } label: {
                gameTypeCard(
                    title: "Golf Major Tiers",
                    subtitle: "Pick 1 golfer from each of 6 tiers — best 4 of 6 scores count, lowest wins",
                    icon: "figure.golf",
                    gradient: [Color(red: 0.05, green: 0.25, blue: 0.10), Color(red: 0.10, green: 0.40, blue: 0.18)],
                    status: golfTiersCardStatus
                )
            }
            .buttonStyle(.plain)
            }

            // World Cup Tiers — hidden unless a joinable tournament exists
            if showSoccerTiersGameTypeCard {
            NavigationLink {
                SoccerTiersLobbyView(viewModel: soccerTiersViewModel)
            } label: {
                gameTypeCard(
                    title: "World Cup Tiers",
                    subtitle: "Pick 1 player from each of 6 tiers for the entire FIFA World Cup",
                    icon: "soccerball",
                    gradient: [Color(red: 0.05, green: 0.30, blue: 0.12), Color(red: 0.10, green: 0.48, blue: 0.22)],
                    status: soccerTiersCardStatus
                )
            }
            .buttonStyle(.plain)
            }

            // NFL Survivor — hidden once the season's pools are final
            if !survivorViewModel.isConcluded {
                comingSoonSection
            }

            // Best Ball Tournaments (salary-cap season-long best ball)
            bbtGameTypeCard(nbaBBTViewModel)
            bbtGameTypeCard(bbtViewModel)
        }
    }

    private enum GameStatus {
        case open, live, locked, settled, comingSoon

        var label: String {
            switch self {
            case .open: return "OPEN"
            case .live: return "LIVE"
            case .locked: return "LOCKED"
            case .settled: return "FINAL"
            case .comingSoon: return "COMING SOON"
            }
        }

        var color: Color {
            switch self {
            case .open: return Color(red: 0.48, green: 0.23, blue: 0.93)
            case .live: return .red
            case .locked: return .orange
            case .settled: return .secondary
            case .comingSoon: return .secondary
            }
        }
    }

    private var tennisBracketCardStatus: GameStatus {
        guard let tournament = tennisBracketViewModel.tournament else { return .open }
        switch tournament.status {
        case "live": return .live
        case "locked": return .locked
        case "settled": return .settled
        default: return .open
        }
    }

    /// Tennis Grand Slam Brackets: four slams a year with a ~4-month gap
    /// after the US Open. Once the current slam settles the card leaves
    /// the launcher until the next slam's draw window (past results and
    /// active entries still reach the lobby through their own sections).
    /// An unsettled tournament always shows so a live slam never vanishes.
    private var showTennisBracketGameTypeCard: Bool {
        // An unsettled tournament shows only while it's actually current:
        // entries opening within ~6 weeks, or a draw locked within the last
        // 3 weeks (a slam runs two). A stale "locked" row from a past slam
        // (AO 2026 in September) or a far-off next edition stays hidden.
        if let tournament = tennisBracketViewModel.tournament, tournament.status != "settled" {
            let lock = tournament.lockTime ?? .distantFuture
            let now = Date()
            if lock > now.addingTimeInterval(-21 * 24 * 3600), lock < now.addingTimeInterval(45 * 24 * 3600) {
                return true
            }
            return false
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let comps = cal.dateComponents([.month, .day], from: Date())
        let mmdd = (comps.month ?? 1) * 100 + (comps.day ?? 1)
        // Draw windows: Australian Open (Jan 1–Feb 1), Roland Garros
        // (May 15–Jun 8), Wimbledon (Jun 20–Jul 15), US Open (Aug 15–Sep 10).
        let inWindow = (101...201).contains(mmdd) || (515...608).contains(mmdd)
            || (620...715).contains(mmdd) || (815...910).contains(mmdd)
        return inWindow && tennisBracketViewModel.tournament == nil
    }

    private var playoffTiersCardStatus: GameStatus {
        guard let tournament = playoffTiersViewModel.tournament else { return .open }
        switch tournament.status {
        case "live": return .live
        case "locked": return .locked
        case "settled": return .settled
        default: return .open
        }
    }

    /// Show NBA Playoff Tiers in GAME TYPES only while it's still joinable
    /// (status "open"). Once it locks/goes live/settles — or there's no active
    /// postseason tournament at all (off-season) — it's hidden from the
    /// launcher. Participants still reach a live entry via ACTIVE CONTESTS and
    /// a finished one via PAST RESULTS.
    private var showPlayoffTiersGameTypeCard: Bool {
        playoffTiersViewModel.tournament?.status == "open" && PlayoffTiersTournament.isPostseasonWindow()
    }

    private var mlbTiersCardStatus: GameStatus {
        guard let tournament = mlbPostseasonTiersViewModel.tournament else { return .open }
        switch tournament.status {
        case "live": return .live
        case "locked": return .locked
        case "settled": return .settled
        default: return .open
        }
    }

    /// Stable during the entry window: shown from launch (before the load
    /// finishes, and through a failed fetch) and only dropped once the
    /// tournament is known to be locked / live / settled.
    private var showMLBTiersGameTypeCard: Bool {
        guard MLBPostseasonTiers.isInWindow() else { return false }
        if let t = mlbPostseasonTiersViewModel.tournament { return t.status == "open" }
        // Still loading: trust last session's status so a locked/live
        // contest never flashes OPEN.
        return (mlbPostseasonTiersViewModel.cachedStatus ?? "open") == "open"
    }

    /// Golf Major Tiers: majors run April–July, then a ~7-month offseason —
    /// keep the card off outside the window. The old always-shown card also
    /// FLASHED "OPEN" → "FINAL" on every launch (status read .open until the
    /// settled tournament loaded). An unsettled tournament overrides the
    /// window so a live major never disappears mid-event.
    private var showGolfTiersGameTypeCard: Bool {
        if let tournament = golfTiersViewModel.tournament, tournament.status != "settled" {
            return true
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let comps = cal.dateComponents([.month, .day], from: Date())
        let mmdd = (comps.month ?? 1) * 100 + (comps.day ?? 1)
        // Masters lead-up (mid-March) through the Open Championship (~Jul 20)
        return mmdd >= 315 && mmdd <= 720 && golfTiersViewModel.tournament == nil
    }

    /// World Cup Tiers: the 2026 Cup is settled and the next is 2030 — show
    /// the launcher card only when a joinable (non-settled) tournament
    /// actually exists on the server. nil-while-loading stays hidden, which
    /// also kills the launch flash.
    private var showSoccerTiersGameTypeCard: Bool {
        guard let tournament = soccerTiersViewModel.tournament else { return false }
        return tournament.status != "settled" && !soccerTiersConcluded
    }

    /// The server row for the 2026 Cup was never flipped to "settled" (stuck
    /// on "live"), which kept the launcher card up with a LIVE badge a month
    /// after the final. The Cup runs ~5.5 weeks from lock — 45 days past lock
    /// it is over regardless of what the status column says.
    private var soccerTiersConcluded: Bool {
        guard let tournament = soccerTiersViewModel.tournament else { return false }
        if soccerTiersViewModel.isSettled { return true }
        guard let lockTime = tournament.lockTime else { return false }
        return Date() > lockTime.addingTimeInterval(45 * 86400)
    }

    private var golfTiersCardStatus: GameStatus {
        guard let tournament = golfTiersViewModel.tournament else { return .open }
        switch tournament.status {
        case "live": return .live
        case "locked": return .locked
        case "settled": return .settled
        default: return .open
        }
    }

    private var soccerTiersCardStatus: GameStatus {
        guard let tournament = soccerTiersViewModel.tournament else { return .open }
        switch tournament.status {
        case "live": return .live
        case "locked": return .locked
        case "settled": return .settled
        default: return .open
        }
    }

    /// Pick a representative SF Symbol for the active-best-ball card
    /// based on which sports the user actually has leagues in. Single
    /// sport gets the obvious symbol; mixed leagues default to the
    /// football icon since the active-contest card only shows one.
    private func bestBallIcon(for leagues: [BestBallLeague]) -> String {
        let sports = Set(leagues.map(\.sport))
        if sports.count == 1, let only = sports.first {
            switch only {
            case "NBA", "NCAAB": return "basketball.fill"
            case "NFL", "CFB": return "football.fill"
            case "MLB": return "figure.baseball"
            case "NHL": return "hockey.puck.fill"
            case "EPL": return "soccerball"
            // A sport with no symbol of its own must not borrow another
            // sport's: an NHL league showed a batter on its contest card.
            default: return "sportscourt.fill"
            }
        }
        return "football.fill"
    }

    private func gameTypeCard(title: String, subtitle: String, icon: String, gradient: [Color], status: GameStatus, extraIcons: [String] = []) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                ForEach(extraIcons, id: \.self) { extra in
                    Image(systemName: extra)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }

                Spacer()

                Text(status.label)
                    .font(.caption.weight(.heavy))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(status.color)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }

            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(2)

            HStack {
                Spacer()
                HStack(spacing: 4) {
                    Text("Enter")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "arrow.right")
                        .font(.caption)
                }
                .foregroundStyle(.white)
            }
        }
        .padding(16)
        .background(
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
    }

    // MARK: - Coming Soon

    private var comingSoonSection: some View {
        NavigationLink {
            SurvivorLobbyView(viewModel: survivorViewModel)
        } label: {
            gameTypeCard(
                title: "NFL Survivor",
                subtitle: "Pick one team to win each week — lose and you're out. Winner takes the pot.",
                icon: "football.fill",
                gradient: [Color(red: 0.08, green: 0.15, blue: 0.30), Color(red: 0.15, green: 0.28, blue: 0.50)],
                status: survivorCardStatus
            )
        }
        .buttonStyle(.plain)
    }

    private func bbtGameTypeCard(_ vm: BestBallTournamentViewModel) -> some View {
        let config = vm.config
        return NavigationLink {
            BBTLobbyView(viewModel: vm)
        } label: {
            gameTypeCard(
                title: config.title,
                subtitle: "Build a \(config.rosterSize)-man roster under a $\(config.budget) auction budget. Best ball scoring all season vs \(config.botCount.formatted()) bots — up to \(config.maxEntriesPerUser) entries.",
                icon: config.icon,
                gradient: [Color(red: 0.20, green: 0.10, blue: 0.45), Color(red: 0.48, green: 0.23, blue: 0.93)],
                status: vm.isSettled ? .settled : (vm.isLocked ? .live : .open)
            )
        }
        .buttonStyle(.plain)
    }

    private func bbtActiveContestRow(_ vm: BestBallTournamentViewModel) -> some View {
        NavigationLink {
            BBTLobbyView(viewModel: vm)
        } label: {
            activeContestCard(
                title: vm.config.title,
                subtitle: vm.isLive ? "LIVE · Week \(vm.currentWeek)" : "\(vm.myEntries.count) ENTR\(vm.myEntries.count == 1 ? "Y" : "IES") · LOCKS \(vm.lockTime.formatted(.dateTime.month(.abbreviated).day()))",
                icon: "dollarsign.circle.fill",
                isLive: vm.isLive,
                detail: vm.bestRank.map { "Rank #\($0.formatted())" }
            )
        }
        .buttonStyle(.plain)
    }

    private var survivorCardStatus: GameStatus {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let seasonStart = cal.date(from: DateComponents(year: 2026, month: 9, day: 10)) ?? .distantFuture
        let seasonEnd = cal.date(from: DateComponents(year: 2027, month: 1, day: 11)) ?? .distantFuture
        let now = Date()
        if now < seasonStart { return .open }
        if now < seasonEnd { return .live }
        return .settled
    }

    // MARK: - Past Results (Fantasy)

    /// Identifies a tournament ID as belonging to one of the Fantasy
    /// hub game types (tennis bracket, playoff tiers, soccer tiers,
    /// golf tiers, best ball) rather than the DFS lobby. Both kinds
    /// flow through the same `dfs_tournament_results` table and into
    /// the shared `dfsHistoryData` blob, so we have to look at the tid
    /// shape to separate them.
    private func fantasyKind(for tid: String) -> (label: String, icon: String, color: Color)? {
        let lower = tid.lowercased()
        // Tennis bracket: "<grandSlam>-(atp|wta)-YYYY"
        if lower.contains("-atp-") || lower.contains("-wta-") {
            return ("Tennis Bracket", "tennisball.fill", Color(red: 0.85, green: 0.50, blue: 0.20))
        }
        // MLB Postseason Tiers: "mlb-postseason-YYYY"
        if lower.hasPrefix("mlb-postseason-") {
            return ("MLB Postseason Tiers", "figure.baseball", Color(red: 0.62, green: 0.15, blue: 0.18))
        }
        // Playoff Tiers (NBA): "nba-playoffs-YYYY"
        if lower.contains("-playoffs-") {
            return ("Playoff Tiers", "figure.basketball", .orange)
        }
        // World Cup / Soccer Tiers: "world-cup-YYYY"
        if lower.hasPrefix("world-cup-") {
            return ("Soccer Tiers", "soccerball", .green)
        }
        // Golf Tiers: tournament-named IDs we know are golf majors.
        // Note: tid uses "masters-" (no leading "the-").
        let golfPrefixes = ["masters-", "the-masters-", "us-open-", "the-open-", "pga-championship-"]
        if golfPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return ("Golf Tiers", "figure.golf", Color(red: 0.05, green: 0.45, blue: 0.25))
        }
        // Best Ball Tournaments: "bbt-<nfl|nba>-YYYY-e<entryNumber>"
        if lower.hasPrefix("bbt-") {
            return ("Best Ball Tournament", "dollarsign.circle.fill", Color(red: 0.48, green: 0.23, blue: 0.93))
        }
        // Best Ball league: synthetic tid `bestball-<leagueID>` we mint
        // when surfacing completed leagues in Past Results.
        if lower.hasPrefix("bestball-") {
            return ("Best Ball", "football.fill", Color(red: 0.20, green: 0.45, blue: 0.85))
        }
        // NFL Survivor pool: "survivor-nfl-YYYY-<fee>"
        if lower.hasPrefix("survivor-") {
            return ("NFL Survivor", "shield.fill", Color(red: 0.15, green: 0.28, blue: 0.50))
        }
        return nil
    }

    /// Tournaments still IN PROGRESS in their own VM. A live score push can
    /// land the user's row in `dfs_tournament_results` mid-tournament (Soccer
    /// Tiers pushes leaderboard scores while the World Cup is live), and Past
    /// Results must never show a contest that's still running.
    /// Which fantasy mode a tid belongs to — used for per-mode snapshot
    /// reconciliation below.
    private func fantasyMode(forTid tid: String) -> String? {
        let t = tid.lowercased()
        if t.hasPrefix("world-cup-") { return "soccer" }
        if t.hasPrefix("mlb-postseason-") { return "mlbtiers" }
        if t.contains("-playoffs-") { return "playoff" }
        if t.contains("-atp-") || t.contains("-wta-") { return "tennis" }
        let golfPrefixes = ["masters-", "the-masters-", "us-open-", "the-open-", "pga-championship-"]
        if golfPrefixes.contains(where: { t.hasPrefix($0) }) { return "golf" }
        return nil
    }

    private var activeFantasyTournamentIDs: Set<String> {
        var s = Set<String>()
        // PER-MODE reconciliation with the persisted snapshot: each mode's
        // contribution comes from its VM when that VM is WARM (tournament
        // loaded); a still-cold VM carries over the snapshot's tids for its
        // mode. Rewriting the whole snapshot when only SOME VMs were warm
        // dropped the cold modes' tids — golf loading first wiped
        // world-cup-2026 from the snapshot and the WC rows flashed into Past
        // Results until the soccer VM warmed.
        let snapshot = snapshotActiveTids
        func contribute(mode: String, id: String?, settled: Bool) {
            if let id {
                if !settled { s.insert(id) }
            } else {
                s.formUnion(snapshot.filter { fantasyMode(forTid: $0) == mode })
            }
        }
        contribute(mode: "playoff", id: playoffTiersViewModel.tournament?.id, settled: playoffTiersViewModel.isSettled)
        contribute(mode: "mlbtiers", id: mlbPostseasonTiersViewModel.tournament?.id, settled: mlbPostseasonTiersViewModel.isSettled)
        contribute(mode: "soccer", id: soccerTiersViewModel.tournament?.id, settled: soccerTiersViewModel.isSettled)
        contribute(mode: "golf", id: golfTiersViewModel.tournament?.id, settled: golfTiersViewModel.isSettled)
        contribute(mode: "tennis", id: tennisBracketViewModel.tournament?.id, settled: tennisBracketViewModel.isSettled)
        // Sorted array for a deterministic encoding (Set order varies per run,
        // which would spuriously dirty the stored data every render).
        if let encoded = try? JSONEncoder().encode(Array(s).sorted()), encoded != activeTidsSnapshotData {
            DispatchQueue.main.async { activeTidsSnapshotData = encoded }
        }
        return s
    }

    /// Last-known active set from the previous warm pass — bridges the
    /// cold-launch window before the mode VMs load.
    private var snapshotActiveTids: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: activeTidsSnapshotData)) ?? [])
    }

    /// Union of (1) locally-cached results from `dfsHistoryData` and
    /// (2) results freshly fetched from the server, filtered to just
    /// the Fantasy-hub games. Deduped by `tournamentId`; the locally-
    /// cached row wins (it has accurate `totalEntries` from the VM's
    /// own computation) and server-only rows fill the gaps.
    private var fantasyPastResults: [DFSResult] {
        let local: [DFSResult] = {
            guard let decoded = try? JSONDecoder().decode([DFSResult].self, from: tennisBracketViewModel.dfsHistoryData) else {
                return []
            }
            return decoded.filter { result in
                guard let tid = result.tournamentId else { return false }
                guard fantasyKind(for: tid) != nil else { return false }
                if let verified = verifiedServerFantasyTids {
                    return verified.contains(tid) || verified.contains(tid.components(separatedBy: "#group-").first ?? tid)
                }
                return true
            }
        }()
        let serverCached: [DFSResult] = {
            guard fantasyPastResultsOwner == (tennisBracketViewModel.userID ?? ""),
                  !fantasyPastResultsCache.isEmpty,
                  let decoded = try? JSONDecoder().decode([DFSResult].self, from: fantasyPastResultsCache) else {
                return []
            }
            return decoded
        }()
        let localTids = Set(local.compactMap { $0.tournamentId })
        let serverOnly = serverCached.filter { result in
            guard let tid = result.tournamentId else { return false }
            return !localTids.contains(tid)
        }
        let combined = local + serverOnly
        // Union the live set with the persisted snapshot: on a cold launch the
        // VMs haven't loaded yet, the live set is empty, and cached rows for
        // LIVE tournaments flashed in Past Results until the VMs warmed.
        let activeTids = activeFantasyTournamentIDs.union(snapshotActiveTids)
        // Match by BASE tid: private-group rows use "<tid>#group-<id>", which
        // slipped past an exact-match filter and showed a LIVE World Cup
        // group as a past result.
        func isActive(_ tid: String?) -> Bool {
            guard let tid else { return false }
            let base = tid.components(separatedBy: "#group-").first ?? tid
            return activeTids.contains(base)
        }
        return combined
            .filter { !isExcludedFantasy($0.tournamentId ?? "") }
            .filter { !isActive($0.tournamentId) }
            // Heal incoherent rows already persisted with a bad field size
            // ("#99 of 1"/"of 0" from counting only the user's own result
            // row): a rank above totalEntries is impossible — fantasy fields
            // are 999 bots + user = 1000.
            .map { r -> DFSResult in
                guard r.totalEntries < max(r.rank, 2) else { return r }
                return DFSResult(
                    id: r.id, tournamentTitle: r.tournamentTitle, rank: r.rank,
                    totalEntries: max(1000, r.rank), lineupPoints: r.lineupPoints,
                    rrDelta: r.rrDelta, loggedAt: r.loggedAt, tournamentId: r.tournamentId,
                    lineupNumber: r.lineupNumber
                )
            }
            .sorted { $0.loggedAt > $1.loggedAt }
    }

    /// Fetch the user's past Fantasy-hub results directly from server
    /// tables. Two sources:
    ///   1. `dfs_tournament_results` — covers playoff/golf/soccer tiers
    ///      and any tennis bracket whose `settle()` upserted here.
    ///   2. `tennis_bracket_entries` — fallback for graded brackets
    ///      that never made it to `dfs_tournament_results`.
    private func loadServerFantasyResults() async {
        print("[FantasyHub] loadServerFantasyResults: enter — userID=\(tennisBracketViewModel.userID ?? "nil"), token=\(tennisBracketViewModel.accessToken == nil ? "nil" : "set")")
        guard let userID = tennisBracketViewModel.userID,
              let token = tennisBracketViewModel.accessToken else {
            print("[FantasyHub] loadServerFantasyResults: bailing — auth not ready")
            return
        }
        if pastResultsLoading {
            print("[FantasyHub] loadServerFantasyResults: bailing — already loading")
            return
        }
        pastResultsLoading = true
        defer { pastResultsLoading = false }

        var collected: [String: DFSResult] = [:]   // tid → result

        // SOURCE 1: dfs_tournament_results
        let dfsRowsResult: [DFSTournamentResultRecord]?
        do {
            dfsRowsResult = try await SupabaseService.shared.fetchUserDFSHistory(
                userID: userID, limit: 200, offset: 0, accessToken: token
            )
            print("[FantasyHub] Source 1: fetched \(dfsRowsResult?.count ?? 0) DFS history rows")
        } catch {
            print("[FantasyHub] Source 1 FAILED: \(error.localizedDescription)")
            dfsRowsResult = nil
        }
        if let rows = dfsRowsResult {
            // Look up tournament titles (and total entries) in batch.
            let fantasyRows = rows.filter { r in
                fantasyKind(for: r.tournamentID) != nil && r.userID == userID && !r.isBot
            }
            // Best-effort: pull recent DFS tournaments for titles.
            let metaList = (try? await SupabaseService.shared.fetchRecentTournaments(
                limit: 200, accessToken: token
            )) ?? []
            let metaByID = Dictionary(uniqueKeysWithValues: metaList.map { ($0.id, $0) })
            for row in fantasyRows {
                let title = metaByID[row.tournamentID]?.title ?? derivedFantasyTitle(row.tournamentID)
                // Fantasy-mode fields are always 999 bots + user = 1000. A
                // missing/zero metadata row used to fall back to 0 and the
                // Past Results row read "#99 of 0".
                let totalEntries: Int = {
                    if let n = metaByID[row.tournamentID]?.totalEntries, n > 0 { return n }
                    return 1000
                }()
                collected[row.tournamentID] = DFSResult(
                    id: UUID(),
                    tournamentTitle: title,
                    rank: row.rank,
                    totalEntries: totalEntries,
                    lineupPoints: row.totalPoints,
                    rrDelta: row.rrDelta,
                    loggedAt: row.createdAt ?? Date(),
                    tournamentId: row.tournamentID
                )
            }
        }

        // SOURCE 2: tennis_bracket_entries (entries-table fallback)
        let currentYear = Calendar.current.component(.year, from: Date())
        var candidates: [String] = []
        for y in (currentYear - 1)...currentYear {
            for slam in GrandSlam.allCases {
                for draw in DrawType.allCases {
                    candidates.append("\(slam.rawValue)-\(draw.rawValue)-\(y)")
                }
            }
        }
        // Iterate ALL candidates (not `where collected[tid] == nil`): a settled
        // bracket's public result is already in SOURCE 1, and the old guard then
        // skipped the tid entirely, dropping its PRIVATE GROUPS. Only the public
        // write is guarded below; the group loop (distinct `#group-` tids) runs.
        for tid in candidates {
            let entryOpt: TennisBracketEntryRecord?
            do {
                entryOpt = try await SupabaseService.shared.fetchUserTennisBracketEntry(
                    tournamentID: tid, userID: userID, accessToken: token
                )
            } catch {
                print("[FantasyHub] tennis entry fetch failed for \(tid): \(error.localizedDescription)")
                continue
            }
            guard let entry = entryOpt, !entry.picks.isEmpty else { continue }

            // Always compute the leaderboard locally — the server's
            // `rank`/`total_points` columns aren't reliably populated
            // (settle() runs on whichever device gets there first and
            // can skip rows that weren't in its `fieldEntries` at that
            // moment). Local computation is the source of truth.
            // No structural prune here: this path only grades tournaments
            // whose final (F-1) is decided, and settled maps can carry holes
            // that the prune would cascade into wiped late rounds.
            let matchResults = (try? await SupabaseService.shared.fetchTennisBracketResults(
                tournamentID: tid, accessToken: token
            )) ?? [:]
            guard !matchResults.isEmpty else {
                print("[FantasyHub] \(tid): no results yet on server — skipping")
                continue
            }
            // Past Results = COMPLETED brackets only. A bracket is done once its
            // final (slot "F-1") is decided; while a slam is still in progress
            // (e.g. a live Wimbledon with only early-round results) it must NOT
            // appear here — it's shown in Active Contests instead.
            guard matchResults["F-1"] != nil else {
                print("[FantasyHub] \(tid): final (F-1) not decided yet — in progress, not a past result")
                continue
            }
            let allFieldRecords = (try? await SupabaseService.shared.fetchTennisBracketEntries(
                tournamentID: tid, accessToken: token
            )) ?? []
            guard !allFieldRecords.isEmpty else {
                print("[FantasyHub] \(tid): no entries fetched — skipping")
                continue
            }
            let asEntries: [TennisBracketEntry] = allFieldRecords.map { rec in
                TennisBracketEntry(
                    id: UUID(uuidString: rec.id) ?? UUID(),
                    tournamentID: rec.tournamentID,
                    userID: rec.userID,
                    entryName: rec.entryName,
                    picks: rec.picks,
                    totalPoints: rec.totalPoints ?? 0,
                    rank: rec.rank ?? 0,
                    isBot: rec.isBot ?? false,
                    isCurrentUser: rec.userID == userID
                )
            }
            let leaderboard = await TennisBracketEngine.computeLeaderboardAsync(
                entries: asEntries, results: matchResults, currentUserID: userID
            )
            guard let me = leaderboard.first(where: { $0.isCurrentUser }) else {
                print("[FantasyHub] \(tid): user not in computed leaderboard, skipping")
                continue
            }

            let tRec = try? await SupabaseService.shared.fetchTennisBracketTournament(
                tournamentID: tid, accessToken: token
            )
            let title = (tRec?.title.isEmpty == false ? tRec!.title : derivedFantasyTitle(tid))

            // Main public bracket result — only if SOURCE 1 didn't already add it.
            if collected[tid] == nil {
                collected[tid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: title,
                    rank: me.rank,
                    totalEntries: leaderboard.count,
                    lineupPoints: me.totalPoints,
                    rrDelta: 0,                                   // no RR for fantasy
                    loggedAt: entry.createdAt ?? Date(),
                    tournamentId: tid
                )
                print("[FantasyHub] \(tid): COMPUTED public rank=\(me.rank)/\(leaderboard.count) pts=\(me.totalPoints)")
            }

            // Private group results for this tournament.
            let groups = (try? await SupabaseService.shared.fetchMyTennisBracketGroups(
                userID: userID, tournamentID: tid, accessToken: token
            )) ?? []
            for group in groups {
                let members = (try? await SupabaseService.shared.fetchTennisBracketGroupMembers(
                    groupID: group.id, accessToken: token
                )) ?? []
                let memberUserIDs = Set(members.map { $0.userID })
                let groupEntries = asEntries.filter { e in
                    guard let uid = e.userID else { return false }
                    return memberUserIDs.contains(uid)
                }
                guard groupEntries.count >= 2 else { continue }
                let groupLeaderboard = await TennisBracketEngine.computeLeaderboardAsync(
                    entries: groupEntries, results: matchResults, currentUserID: userID
                )
                guard let meGroup = groupLeaderboard.first(where: { $0.isCurrentUser }) else { continue }
                // Synthetic tid so the dedupe map treats each group as
                // its own row, and the display path can still recognize
                // the underlying slam via the prefix.
                let syntheticTid = "\(tid)#group-\(group.id)"
                collected[syntheticTid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: group.name,
                    rank: meGroup.rank,
                    totalEntries: groupLeaderboard.count,
                    lineupPoints: meGroup.totalPoints,
                    rrDelta: 0,
                    loggedAt: entry.createdAt ?? Date(),
                    tournamentId: syntheticTid
                )
                print("[FantasyHub] \(tid) group '\(group.name)': COMPUTED rank=\(meGroup.rank)/\(groupLeaderboard.count) pts=\(meGroup.totalPoints)")
            }
        }

        // SOURCE 3: NBA Playoff Tiers
        // MLB Postseason Tiers rides the same tables, keyed "mlb-postseason-YYYY".
        let playoffTids = [(currentYear - 1), currentYear].map { "nba-playoffs-\($0)" }
            + [(currentYear - 1), currentYear].map { "mlb-postseason-\($0)" }
        // Iterate all (not `where collected[tid] == nil`) so private groups load
        // even when the public result is already in SOURCE 1.
        for tid in playoffTids {
            guard let myEntry = try? await SupabaseService.shared.fetchUserPlayoffTiersEntry(
                tournamentID: tid, userID: userID, accessToken: token
            ), myEntry.totalPoints > 0 else { continue }
            let allEntries = (try? await SupabaseService.shared.fetchPlayoffTiersEntries(
                tournamentID: tid, accessToken: token
            )) ?? []
            let sorted = allEntries.sorted { $0.totalPoints > $1.totalPoints }
            let totalEntries = max(sorted.count, 1)
            if collected[tid] == nil {
                let rank = fantasyPublicRank(stored: myEntry.rank, points: sorted.map { $0.totalPoints }, computed: sorted.firstIndex { $0.userID == userID }.map { $0 + 1 })
                let title = derivedFantasyTitle(tid)
                collected[tid] = DFSResult(
                    id: UUID(), tournamentTitle: title, rank: rank,
                    totalEntries: totalEntries, lineupPoints: myEntry.totalPoints,
                    rrDelta: 0, loggedAt: myEntry.createdAt ?? Date(), tournamentId: tid
                )
                print("[FantasyHub] \(tid): rank=\(rank)/\(totalEntries) pts=\(myEntry.totalPoints)")
            }

            let groups = (try? await SupabaseService.shared.fetchMyPlayoffTiersGroups(
                userID: userID, tournamentID: tid, accessToken: token
            )) ?? []
            for group in groups {
                let members = (try? await SupabaseService.shared.fetchPlayoffTiersGroupMembers(
                    groupID: group.id, accessToken: token
                )) ?? []
                let memberUserIDs = Set(members.map { $0.userID })
                let groupSorted = sorted.filter { memberUserIDs.contains($0.userID ?? "") }
                guard groupSorted.count >= 2,
                      let myIdx = groupSorted.firstIndex(where: { $0.userID == userID })
                else { continue }
                let syntheticTid = "\(tid)#group-\(group.id)"
                collected[syntheticTid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: group.name,
                    rank: myIdx + 1, totalEntries: groupSorted.count,
                    lineupPoints: myEntry.totalPoints, rrDelta: 0,
                    loggedAt: myEntry.createdAt ?? Date(),
                    tournamentId: syntheticTid
                )
            }
        }

        // SOURCE 4: World Cup Tiers (soccer_tiers_entries)
        let soccerTids = [(currentYear - 1), currentYear, currentYear + 1].map { "world-cup-\($0)" }
        // Iterate all (not `where collected[tid] == nil`) so private groups load
        // even when the public result is already in SOURCE 1.
        for tid in soccerTids {
            guard let myEntry = try? await SupabaseService.shared.fetchUserSoccerTiersEntry(
                tournamentID: tid, userID: userID, accessToken: token
            ), myEntry.totalPoints > 0 else { continue }
            let allEntries = (try? await SupabaseService.shared.fetchSoccerTiersEntries(
                tournamentID: tid, accessToken: token
            )) ?? []
            let sorted = allEntries.sorted { $0.totalPoints > $1.totalPoints }
            let totalEntries = max(sorted.count, 1)
            if collected[tid] == nil {
                let rank = fantasyPublicRank(stored: myEntry.rank, points: sorted.map { $0.totalPoints }, computed: sorted.firstIndex { $0.userID == userID }.map { $0 + 1 })
                let title = derivedFantasyTitle(tid)
                collected[tid] = DFSResult(
                    id: UUID(), tournamentTitle: title, rank: rank,
                    totalEntries: totalEntries, lineupPoints: myEntry.totalPoints,
                    rrDelta: 0, loggedAt: myEntry.createdAt ?? Date(), tournamentId: tid
                )
                print("[FantasyHub] \(tid): rank=\(rank)/\(totalEntries) pts=\(myEntry.totalPoints)")
            }

            let groups = (try? await SupabaseService.shared.fetchMySoccerTiersGroups(
                userID: userID, tournamentID: tid, accessToken: token
            )) ?? []
            for group in groups {
                let members = (try? await SupabaseService.shared.fetchSoccerTiersGroupMembers(
                    groupID: group.id, accessToken: token
                )) ?? []
                let memberUserIDs = Set(members.map { $0.userID })
                let groupSorted = sorted.filter { memberUserIDs.contains($0.userID ?? "") }
                guard groupSorted.count >= 2,
                      let myIdx = groupSorted.firstIndex(where: { $0.userID == userID })
                else { continue }
                let syntheticTid = "\(tid)#group-\(group.id)"
                collected[syntheticTid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: group.name,
                    rank: myIdx + 1, totalEntries: groupSorted.count,
                    lineupPoints: myEntry.totalPoints, rrDelta: 0,
                    loggedAt: myEntry.createdAt ?? Date(),
                    tournamentId: syntheticTid
                )
            }
        }

        // SOURCE 5: Golf Tiers (golf_tiers_entries). 4 majors × current
        // year + prior year. The Masters tid uses bare "masters-" not
        // "the-masters-".
        let golfMajors = ["masters", "pga-championship", "us-open", "the-open"]
        var golfTids: [String] = []
        for y in [currentYear - 1, currentYear] {
            for major in golfMajors { golfTids.append("\(major)-\(y)") }
        }
        // NOTE: iterate ALL golf tids (not `where collected[tid] == nil`). The
        // public result is usually already collected by SOURCE 1 (Golf Tiers
        // writes to dfs_tournament_results), and the old guard then skipped the
        // whole tid — so the user's PRIVATE GROUPS for it (e.g. a U.S. Open golf
        // group) never loaded. Only the public-result WRITE is guarded now; the
        // private-group loop always runs (it uses distinct `#group-` tids).
        for tid in golfTids {
            guard let myEntry = try? await SupabaseService.shared.fetchUserGolfTiersEntry(
                tournamentID: tid, userID: userID, accessToken: token
            ), myEntry.totalPoints > 0 else { continue }
            let allEntries = (try? await SupabaseService.shared.fetchGolfTiersEntries(
                tournamentID: tid, accessToken: token
            )) ?? []
            let sorted = allEntries.sorted { $0.totalPoints > $1.totalPoints }
            let totalEntries = max(sorted.count, 1)
            if collected[tid] == nil {
                let rank = fantasyPublicRank(stored: myEntry.rank, points: sorted.map { $0.totalPoints }, computed: sorted.firstIndex { $0.userID == userID }.map { $0 + 1 })
                let title = derivedFantasyTitle(tid)
                collected[tid] = DFSResult(
                    id: UUID(), tournamentTitle: title, rank: rank,
                    totalEntries: totalEntries, lineupPoints: myEntry.totalPoints,
                    rrDelta: 0, loggedAt: myEntry.createdAt ?? Date(), tournamentId: tid
                )
                print("[FantasyHub] \(tid): rank=\(rank)/\(totalEntries) pts=\(myEntry.totalPoints)")
            }

            let groups = (try? await SupabaseService.shared.fetchMyGolfTiersGroups(
                userID: userID, tournamentID: tid, accessToken: token
            )) ?? []
            for group in groups {
                let members = (try? await SupabaseService.shared.fetchGolfTiersGroupMembers(
                    groupID: group.id, accessToken: token
                )) ?? []
                let memberUserIDs = Set(members.map { $0.userID })
                let groupSorted = sorted.filter { memberUserIDs.contains($0.userID ?? "") }
                guard groupSorted.count >= 2,
                      let myIdx = groupSorted.firstIndex(where: { $0.userID == userID })
                else { continue }
                let syntheticTid = "\(tid)#group-\(group.id)"
                collected[syntheticTid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: group.name,
                    rank: myIdx + 1, totalEntries: groupSorted.count,
                    lineupPoints: myEntry.totalPoints, rrDelta: 0,
                    loggedAt: myEntry.createdAt ?? Date(),
                    tournamentId: syntheticTid
                )
            }
        }

        // SOURCE 6: Best Ball completed leagues. Memberships → leagues
        // → standings, find user's standing by memberID. Synthetic tid
        // is `bestball-<leagueID>` so the dedupe + fantasyKind paths
        // recognize it without colliding with any sport prefix.
        let memberships = (try? await SupabaseService.shared.fetchUserMemberships(
            userID: userID, accessToken: token
        )) ?? []
        let memberByLeague: [String: String] = Dictionary(
            memberships.map { ($0.leagueId, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        if !memberByLeague.isEmpty {
            let allLeagues = (try? await SupabaseService.shared.fetchLeaguesByIDs(
                Array(memberByLeague.keys), accessToken: token
            )) ?? []
            let completedLeagues = allLeagues.filter { $0.status == "completed" }
            for leagueRec in completedLeagues {
                let syntheticTid = "bestball-\(leagueRec.id)"
                guard collected[syntheticTid] == nil else { continue }
                guard let myMemberID = memberByLeague[leagueRec.id] else { continue }
                let standings = (try? await SupabaseService.shared.fetchStandings(
                    leagueID: leagueRec.id, accessToken: token
                )) ?? []
                guard let mine = standings.first(where: { $0.memberId == myMemberID }) else {
                    continue
                }
                let totalEntries = max(standings.count, leagueRec.maxMembers ?? 1)
                let loggedAt: Date = mine.updatedAt ?? Date()
                collected[syntheticTid] = DFSResult(
                    id: UUID(),
                    tournamentTitle: leagueRec.title,
                    rank: mine.rank,
                    totalEntries: totalEntries,
                    lineupPoints: mine.totalPoints,
                    rrDelta: 0,
                    loggedAt: loggedAt,
                    tournamentId: syntheticTid
                )
                print("[FantasyHub] bestball \(leagueRec.id): rank=\(mine.rank)/\(totalEntries) pts=\(mine.totalPoints)")
            }
        }

        // SOURCE 7: NFL Survivor pools, graded client-side from final scores
        // (settling my RR ledger rows first). Synthetic tid = the pool ID;
        // RR lives in fantasy_rr_ledger, so these never go to
        // dfs_tournament_results (the backstop below skips them).
        await survivorViewModel.settleConcludedPools()
        for r in survivorViewModel.myFinalResults() where collected[r.poolID] == nil {
            collected[r.poolID] = DFSResult(
                id: UUID(),
                tournamentTitle: "\(r.fee) RR Survivor Pool",
                rank: r.rank,
                totalEntries: r.totalEntries,
                lineupPoints: Double(r.weeksSurvived),
                rrDelta: r.rrDelta,
                loggedAt: survivorViewModel.weekLockDate(survivorViewModel.finalWeek) ?? Date(),
                tournamentId: r.poolID
            )
        }

        // Durable-persist backstop. Ensure every FINISHED public fantasy result
        // is written to dfs_tournament_results — the canonical Past Results source
        // — so a contest that finished while nobody had the Fantasy tab open (its
        // settle() never ran) is still stored and shows up + survives across
        // devices. Writes the user's row exactly like each mode's settle() does.
        // Skips: private-group / best-ball synthetic tids (not this table), rows
        // already persisted, contests still in progress, and admin-excluded ones.
        // rrDelta is 0 — fantasy RR is credited separately per VM and isn't shown
        // on these rows — and isFantasyModeTid keeps these tids out of DFS.
        // If Source 1 failed we don't know what's already stored — a blind
        // upsert here rewrote the World Cup row (rank 20, +50) as
        // "#1 of 1,002 +696" after the bot field was wiped (Sep 12 2026).
        // Never persist on an unknown server state.
        let alreadyPersisted: Set<String> = Set((dfsRowsResult ?? []).map { $0.tournamentID })
        let serverStateKnown = dfsRowsResult != nil
        let activeFantasyTids = activeFantasyTournamentIDs
        // Drop in-progress tournaments from the collected set entirely so a
        // live score push (Soccer Tiers writes the user's row mid-World Cup)
        // can't land in the persisted Past Results cache. Base-tid match so
        // "<tid>#group-<id>" private-group rows are excluded too.
        collected = collected.filter { entry in
            let base = entry.key.components(separatedBy: "#group-").first ?? entry.key
            return !activeFantasyTids.contains(base)
        }
        let entryName = tennisBracketViewModel.profileName.isEmpty ? "Player" : tennisBracketViewModel.profileName
        for (tid, result) in collected where serverStateKnown {
            guard !tid.contains("#group-"), !tid.hasPrefix("bestball-"), !tid.hasPrefix("survivor-") else { continue }
            guard !alreadyPersisted.contains(tid), !activeFantasyTids.contains(tid) else { continue }
            guard !isExcludedFantasy(tid) else { continue }
            let record = DFSTournamentResultRecord(
                id: UUID().uuidString, tournamentID: tid, userID: userID, entryName: entryName,
                lineupPlayerIDs: [], lineupPlayerNames: [],
                totalPoints: result.lineupPoints, playerPoints: nil, playerSalaries: nil,
                rank: result.rank,
                rrDelta: result.rank > 0 ? FantasyRRPayouts.rrDelta(forRank: result.rank, entries: max(result.totalEntries, result.rank)) : 0,
                isCurrentUser: true, isBot: false, createdAt: result.loggedAt
            )
            try? await SupabaseService.shared.upsertTournamentResults(
                tournamentID: tid, results: [record], accessToken: token
            )
            print("[FantasyHub] backstop-persisted \(tid) rank=\(result.rank)/\(result.totalEntries) pts=\(result.lineupPoints)")
        }

        let results = Array(collected.values)
            .filter { !isExcludedFantasy($0.tournamentId ?? "") }
            .sorted { $0.loggedAt > $1.loggedAt }
        print("[FantasyHub] loadServerFantasyResults: \(results.count) result(s) — tids: \(results.compactMap { $0.tournamentId }.joined(separator: ", "))")
        await refreshArchivedFlags(for: results, token: token)
        // MERGE into the persisted cache instead of replacing it. This load
        // runs inside a SwiftUI .task and gets CANCELLED whenever the view
        // remounts — a cancelled/failed run used to encode an EMPTY array
        // over the cache, which is why past results vanished between
        // sessions and took a full slow re-fetch to reappear.
        // Another account's cache is not ours to merge into.
        let existing: [DFSResult] = fantasyPastResultsOwner == userID
            ? ((try? JSONDecoder().decode([DFSResult].self, from: fantasyPastResultsCache)) ?? [])
            : []
        var merged: [String: DFSResult] = [:]
        for r in existing { if let tid = r.tournamentId { merged[tid] = r } }
        for r in results { if let tid = r.tournamentId { merged[tid] = r } }   // fresh rows win
        let mergedResults = Array(merged.values)
            .filter { !isExcludedFantasy($0.tournamentId ?? "") }
            .sorted { $0.loggedAt > $1.loggedAt }
        if !mergedResults.isEmpty || dfsRowsResult != nil {
            if let encoded = try? JSONEncoder().encode(mergedResults) {
                fantasyPastResultsCache = encoded
                fantasyPastResultsOwner = userID
            }
        }
        if dfsRowsResult != nil {
            verifiedServerFantasyTids = Set(results.compactMap(\.tournamentId))
        }
        hasCompletedAtLeastOneFetch = true
    }

    /// Title fallback when no tournament metadata row is available.
    private func derivedFantasyTitle(_ tid: String) -> String {
        let lower = tid.lowercased()
        if lower.contains("-atp-") || lower.contains("-wta-") {
            // french_open-atp-2026 → "2026 French Open ATP"
            let parts = tid.split(separator: "-")
            guard parts.count >= 3 else { return "Tennis Bracket" }
            let slamRaw = String(parts.dropLast(2).joined(separator: "-"))
            let draw = String(parts[parts.count - 2]).uppercased()
            let year = String(parts.last ?? "")
            let slam = GrandSlam(rawValue: slamRaw)?.displayName
                ?? slamRaw.replacingOccurrences(of: "_", with: " ").capitalized
            return "\(year) \(slam) \(draw)"
        }
        if lower.hasPrefix("mlb-postseason-") { return "MLB Postseason Tiers" }
        if lower.contains("-playoffs-") { return "NBA Playoff Tiers" }
        if lower.hasPrefix("world-cup-") { return "World Cup Tiers" }
        if lower.hasPrefix("masters-") || lower.hasPrefix("the-masters-") { return "The Masters" }
        if lower.hasPrefix("us-open-") { return "US Open" }
        if lower.hasPrefix("the-open-") { return "The Open" }
        if lower.hasPrefix("pga-championship-") { return "PGA Championship" }
        if lower.hasPrefix("bestball-") { return "Best Ball League" }
        if lower.hasPrefix("survivor-") { return "\(SurvivorSeason.fee(fromPoolID: tid)) RR Survivor Pool" }
        return "Tournament"
    }

    @ViewBuilder
    private var pastResultsSection: some View {
        let results = fantasyPastResults
        VStack(alignment: .leading, spacing: 12) {
            Text("PAST RESULTS")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            if results.isEmpty && (pastResultsLoading || !hasCompletedAtLeastOneFetch) {
                // Cold-load: cache is empty AND we haven't finished a
                // server fetch yet. Show a progress indicator instead of
                // the "No past results" empty state so the user doesn't
                // see false-negative copy for the first ~10s.
                HStack(spacing: 12) {
                    ProgressView()
                        .frame(width: 44, height: 44)
                        .background(Color(.systemGray6))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Loading past results…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Pulling settled brackets and tiers from server")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color.card.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if results.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(Color(.systemGray6))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No past Fantasy results yet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Settled brackets and tiers will appear here")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color.card.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 8) {
                    ForEach(results) { result in
                        pastResultRow(result)
                    }
                }
            }
        }
    }

    @ViewBuilder
    /// Probe each settled contest's field once per load and remember which
    /// ones can't back a standings screen. Threshold: fewer than 20 ranked
    /// entries, or the top 25 all sharing at most two scores (a wiped
    /// bracket field reads "16, 16, 16…").
    /// Rank to show for a public Tiers field. A live sort of the entries
    /// table is only trustworthy when the field itself is intact; once a
    /// bot field has been wiped (999 rows at 0.0) the user tops the sort at
    /// "#1" regardless of where he actually finished. In that case the rank
    /// stored on his entry row (written at settlement) is the real one.
    private func fantasyPublicRank(stored: Int, points: [Double], computed: Int?) -> Int {
        let scored = points.filter { $0 > 0 }
        let distinct = Set(scored.map { ($0 * 10).rounded() }).count
        let fieldIntact = scored.count >= 20 && distinct > 2
        if stored > 0, !fieldIntact { return stored }
        return computed ?? stored
    }

    private func refreshArchivedFlags(for results: [DFSResult], token: String) async {
        let bases = Set(results.compactMap { r -> String? in
            guard let tid = r.tournamentId else { return nil }
            return tid.split(separator: "#").first.map(String.init)
        })
        func probe(_ tid: String) -> (table: String, column: String)? {
            let l = tid.lowercased()
            if l.contains("-atp-") || l.contains("-wta-") { return ("tennis_bracket_entries", "total_points") }
            if l.contains("-playoffs-") || l.hasPrefix("mlb-postseason-") { return ("playoff_tiers_entries", "total_points") }
            if l.hasPrefix("world-cup-") { return ("soccer_tiers_entries", "total_points") }
            if l.hasPrefix("masters-") || l.hasPrefix("pga-championship-") || l.hasPrefix("us-open-") || l.hasPrefix("the-open-") {
                return ("golf_tiers_entries", "total_points")
            }
            return nil
        }
        var archived = archivedTIDs
        await withTaskGroup(of: (String, Bool)?.self) { group in
            for tid in bases {
                guard let p = probe(tid) else { continue }
                group.addTask {
                    guard let health = try? await SupabaseService.shared.fetchFantasyFieldHealth(
                        table: p.table, pointsColumn: p.column, tournamentID: tid, accessToken: token
                    ) else { return nil }
                    return (tid, health.scored < 20 || health.distinctScores <= 2)
                }
            }
            for await r in group {
                guard let (tid, isArchived) = r else { continue }
                if isArchived { archived.insert(tid) } else { archived.remove(tid) }
            }
        }
        if archived != archivedTIDs {
            archivedTIDs = archived
            UserDefaults.standard.set(Array(archived).sorted(), forKey: "fantasyArchivedTids")
            print("[FantasyHub] Archived (no standings) fantasy tids: \(archived.sorted())")
        }
    }

    private func pastResultRow(_ result: DFSResult) -> some View {
        let tid = result.tournamentId ?? ""
        let dest = destination(for: tid)
        let base = tid.split(separator: "#").first.map(String.init) ?? tid
        let archived = archivedTIDs.contains(base)
        return Group {
            if let dest, !archived {
                NavigationLink(value: dest) { pastResultRowContent(result, tid: tid) }
                    .buttonStyle(.plain)
            } else {
                pastResultRowContent(result, tid: tid, archived: archived)
            }
        }
        .contextMenu {
            if isAdmin {
                Button(role: .destructive) {
                    // Hide a corrupt result (e.g. a Golf Tiers major built against
                    // the wrong event) from Past Results + RR. Excludes the BASE
                    // tid so both the public row and its private-group rows go.
                    let base = tid.split(separator: "#").first.map(String.init) ?? tid
                    DFSViewModel.excludeTournament(base)
                    excludeTick += 1
                } label: {
                    Label("Remove Result (admin)", systemImage: "trash")
                }
            }
        }
    }

    private func pastResultRowContent(_ result: DFSResult, tid: String, archived: Bool = false) -> some View {
        let kind = fantasyKind(for: tid)
        let drawPill = drawTypePill(for: tid)
        let isPrivate = tid.contains("#group-")
        return HStack(spacing: 12) {
            Image(systemName: kind?.icon ?? "trophy.fill")
                .font(.title3)
                .foregroundStyle(kind?.color ?? brandPurple)
                .frame(width: 44, height: 44)
                .background((kind?.color ?? brandPurple).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(result.tournamentTitle.isEmpty ? "Tournament" : result.tournamentTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let kind {
                        smallPill(text: kind.label, color: kind.color)
                    }
                    if let drawPill {
                        smallPill(text: drawPill, color: Color(red: 0.20, green: 0.45, blue: 0.85))
                    }
                    if isPrivate {
                        smallPill(text: "PRIVATE", color: brandPurple)
                    }
                }
                HStack(spacing: 8) {
                    Text("#\(result.rank) of \(result.totalEntries)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    // Golf Tiers scores are to par (lower wins): "+10", "-30", "E".
                    Text(kind?.label == "Golf Tiers"
                         ? GolfTiersEngine.scoreToParDisplay(Int(result.lineupPoints))
                         : kind?.label == "NFL Survivor"
                         ? "Survived \(Int(result.lineupPoints)) wk\(Int(result.lineupPoints) == 1 ? "" : "s")"
                         : String(format: "%.1f pts", result.lineupPoints))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(result.loggedAt.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if result.rrDelta != 0 {
                Text("\(result.rrDelta >= 0 ? "+" : "")\(result.rrDelta)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(result.rrDelta >= 0 ? .green : .red)
            }
            if archived {
                Text("Final")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.systemGray5))
                    .foregroundStyle(.secondary)
                    .clipShape(Capsule())
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
    }

    private func smallPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func drawTypePill(for tid: String) -> String? {
        let lower = tid.lowercased()
        if lower.contains("-atp-") { return "ATP" }
        if lower.contains("-wta-") { return "WTA" }
        return nil
    }

    /// Map a result tid to a hashable navigation destination. Returns nil
    /// if the row isn't tied to a known Fantasy-hub destination (e.g.,
    /// when a future game type is added but no view is wired yet).
    private func destination(for tid: String) -> PastResultDestination? {
        // Strip the synthetic `#group-…` suffix before pattern matching.
        let base = tid.split(separator: "#").first.map(String.init) ?? tid
        let lower = base.lowercased()
        if lower.contains("-atp-") || lower.contains("-wta-") {
            let parts = base.split(separator: "-").map(String.init)
            guard parts.count >= 3 else { return nil }
            let drawRaw = parts[parts.count - 2]
            let slamRaw = parts.dropLast(2).joined(separator: "-")
            return .tennis(slamRaw: slamRaw, drawRaw: drawRaw)
        }
        if lower.hasPrefix("mlb-postseason-") { return .mlbPostseasonTiers }
        if lower.contains("-playoffs-") { return .playoffTiers }
        if lower.hasPrefix("world-cup-") { return .soccerTiers }
        let golfPrefixes = ["masters-", "the-masters-", "us-open-", "the-open-", "pga-championship-"]
        if golfPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return .golfTiers(tid: base)
        }
        if lower.hasPrefix("bestball-") {
            let leagueID = String(base.dropFirst("bestball-".count))
            return .bestBall(leagueID: leagueID)
        }
        if lower.hasPrefix("survivor-") {
            return .survivor(fee: SurvivorSeason.fee(fromPoolID: base))
        }
        return nil
    }

    private func comingSoonCard(title: String, icon: String, sport: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(Color(.systemGray6))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Stay tuned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("COMING SOON")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(.systemGray5))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        }
        .padding(12)
        .background(Color.card.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
