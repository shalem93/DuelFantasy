import SwiftUI

    enum DFSSport: String, CaseIterable {
        case nba = "NBA"
        case nhl = "NHL"
        case mlb = "MLB"
        case pga = "PGA"
        case wc = "WC"
        case ufc = "UFC"
        case epl = "EPL"
        case ucl = "UCL"
        case nfl = "NFL"
        case cfb = "CFB"
        case wnba = "WNBA"
        case ncaam = "NCAAM"
        case nascar = "NASCAR"

        var isSoccer: Bool { self == .epl || self == .ucl || self == .wc }

        var competitionName: String {
            switch self {
            case .epl: return "Premier League"
            case .ucl: return "Champions League"
            case .wc: return "World Cup"
            default: return displaySportLabel(rawValue)
            }
        }

        static func soccerCompetitions(on date: Date = Date(), hasWorldCupFixtures: Bool = false) -> [DFSSport] {
            [.epl, .ucl] + ((hasWorldCupFixtures || DFSSport.wc.isInSeason(on: date)) ? [.wc] : [])
        }

        /// In-season check by today's date. Sports out-of-season are pushed
        /// to the end of the pill row so the user always sees active leagues
        /// first without us having to ship a release every solstice.
        /// Windows are intentionally generous on the edges (preseason +
        /// playoffs) so the pills don't disappear mid-tournament.
        func isInSeason(on date: Date = Date()) -> Bool {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            let mmdd = (comps.month ?? 1) * 100 + (comps.day ?? 1)
            switch self {
            case .ufc:
                return true                              // year-round
            case .pga:
                return mmdd >= 105 && mmdd <= 825        // The Sentry → Tour Championship (fall series demoted)
            case .nba:
                return mmdd >= 1015 || mmdd <= 613       // opening week (2026 opener Oct 20) → Finals (2026 title decided Jun 13)
            case .nhl:
                return mmdd >= 1007 || mmdd <= 613       // preseason → Cup (2026 Cup decided Jun 13)
            case .mlb:
                return mmdd >= 327 && mmdd <= 1101       // regular + postseason
            case .nfl:
                return mmdd >= 801 || mmdd <= 215        // preseason → Super Bowl
            case .cfb:
                return mmdd >= 820 || mmdd <= 120        // Week 0 → bowl season
            case .wc:
                // This is an event, not an annual June/July season. Future
                // editions appear when the provider actually has fixtures.
                return comps.year == 2026 && mmdd >= 611 && mmdd <= 719
            case .epl:
                return mmdd >= 815 || mmdd <= 525
            case .ucl:
                return mmdd >= 815 || mmdd <= 607        // play-off round (late Aug) → final; slates ran Sep 7 2026
            case .wnba:
                return mmdd >= 515 && mmdd <= 1020       // regular season → Finals
            case .ncaam:
                return mmdd >= 1103 || mmdd <= 408       // Nov tip-off → April championship
            case .nascar:
                return mmdd >= 201 && mmdd <= 1110       // Clash/Daytona → championship
            }
        }

        /// Within-group priority: in-season sports keep this order, then
        /// out-of-season sports follow in the same order. Lower = earlier.
        /// Sequence reflects "what the user is most likely to want to play"
        /// during the headline pro-sports windows: NFL > NBA > MLB > NHL >
        /// WC (when active) > PGA > CFB > UFC > EPL > UCL.
        private var pillPriority: Int {
            switch self {
            case .nfl: return 0
            case .nba: return 1
            case .mlb: return 2
            case .nhl: return 3
            case .wc:  return 4
            case .pga: return 5
            case .cfb: return 6
            case .ufc: return 7
            case .epl: return 8
            case .ucl: return 9
            case .wnba: return 10
            case .ncaam: return 11
            case .nascar: return 12
            }
        }

        /// All sports ordered for display: in-season first, then off-season.
        static func orderedForToday(_ date: Date = Date()) -> [DFSSport] {
            let inSeason = allCases.filter { $0.isInSeason(on: date) }
                .sorted { $0.pillPriority < $1.pillPriority }
            let offSeason = allCases.filter { !$0.isInSeason(on: date) }
                .sorted { $0.pillPriority < $1.pillPriority }
            return inSeason + offSeason
        }

        /// Selecting a hidden sport is allowed while expanded. Folding the
        /// row or finishing its last contest returns to a visible sport.
        static func pillSelection(_ selected: DFSSport, visible: [DFSSport], expanded: Bool) -> DFSSport {
            if expanded || visible.contains(selected) { return selected }
            return visible.first ?? selected
        }
    }

struct DFSContestView: View {
    @Bindable var viewModel: DFSViewModel
    @Bindable var nhlViewModel: DFSViewModel
    @Bindable var mlbViewModel: DFSViewModel
    @Bindable var pgaViewModel: DFSViewModel
    @Bindable var eplViewModel: DFSViewModel
    @Bindable var uclViewModel: DFSViewModel
    @Bindable var wcViewModel: DFSViewModel
    @Bindable var ufcViewModel: DFSViewModel
    @Bindable var nflViewModel: DFSViewModel
    @Bindable var cfbViewModel: DFSViewModel
    @Bindable var ncaamViewModel: DFSViewModel
    @Bindable var wnbaViewModel: DFSViewModel
    @Bindable var nascarViewModel: DFSViewModel
    /// ADMIN ONLY. Permanently delete a past contest and claw back its RR.
    var onDeletePastContest: (String) -> Void
    /// ADMIN ONLY. Re-grade a past contest (regen bots + re-score) instead of deleting.
    var onRegradePastContest: (String) -> Void
    /// ADMIN ONLY. Re-score a past contest with the current formula, keeping its field.
    var onRescorePastContest: (String) -> Void = { _ in }
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.scenePhase) private var scenePhase
    /// A past result the admin is confirming deletion of.
    @State private var pendingDeletion: DFSResult?
    @State private var pendingWithdrawal: DFSEntryRecord?
    @State private var selectedTab: DFSTab = .today
    // Open on the highest-priority IN-SEASON sport (the off-season ones sort to
    // the back), so the tab never lands on a dead pill like NBA in June showing
    // "No DFS Slate Available". Falls back to MLB if nothing reads as in-season.
    /// DF_DEBUG_SPORT env var (simulator reproduction only) preselects a sport pill.
    @State private var selectedSport: DFSSport = ProcessInfo.processInfo.environment["DF_DEBUG_SPORT"].flatMap(DFSSport.init(rawValue:)) ?? (DFSSport.orderedForToday().first ?? .mlb)
    /// Entries from previous tournaments that are still in progress (not yet settled)
    @State private var previousInProgressEntries: [DFSEntryRecord] = []
    @State private var statsSportFilter: String = "All"
    /// Comma-separated list of sport labels the user has ever had a result
    /// for. Persisted across sessions so a transient sync failure for any
    /// sport (UCL/NCAAM/etc.) doesn't make its pill vanish from My Contests.
    @AppStorage("dfsSportsEverCompetedIn") private var sportsEverCompetedRaw: String = ""

    private enum DFSTab: String, CaseIterable {
        case today = "Today"
        case myContests = "My Contests"
    }

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    /// View model for the currently selected sport pill.
    private var selectedSportViewModel: DFSViewModel { viewModel(for: selectedSport) }

    private var soccerCompetitions: [DFSSport] {
        let now = Date()
        let hasWorldCupFixtures = wcViewModel.slateGames.contains {
            $0.startTime >= now.addingTimeInterval(-24 * 3600)
                && $0.startTime <= now.addingTimeInterval(10 * 24 * 3600)
        }
        return DFSSport.soccerCompetitions(on: now, hasWorldCupFixtures: hasWorldCupFixtures)
    }

    /// Reveal pills for sports with nothing to play right now (off-season,
    /// no slate today). Off by default to keep the row uncluttered.
    @State private var showAllSports = false

    /// Restore the previous row on launch. Each sport keeps its place during
    /// its own fetch and updates once its slate/entries are ready.
    @State private var pillSports: [DFSSport] = DFSContestView.rememberedPillSports()
    @AppStorage("dfsPillSportsRemembered") private var rememberedPillsRaw: String = ""

    private static func rememberedPillSports() -> [DFSSport] {
        let raw = UserDefaults.standard.string(forKey: "dfsPillSportsRemembered") ?? ""
        let remembered = raw.split(separator: ",").compactMap { DFSSport(rawValue: String($0)) }
        let ordered = DFSSport.orderedForToday()
        if remembered.isEmpty { return ordered.filter { $0.isInSeason() } }
        return ordered.filter { remembered.contains($0) }
    }

    private var computedVisibleSports: [DFSSport] {
        DFSSport.orderedForToday().filter { sport in
            guard sport != .wc || soccerCompetitions.contains(.wc) else { return false }
            return viewModel(for: sport).shouldShowSportPill(wasVisible: pillSports.contains(sport))
        }
    }

    private var visibleSports: [DFSSport] {
        if showAllSports { return DFSSport.orderedForToday() }
        return pillSports
    }

    private func viewModel(for sport: DFSSport) -> DFSViewModel {
        switch sport {
        case .nba: return viewModel
        case .nhl: return nhlViewModel
        case .mlb: return mlbViewModel
        case .pga: return pgaViewModel
        case .epl: return eplViewModel
        case .ucl: return uclViewModel
        case .wc:  return wcViewModel
        case .ufc: return ufcViewModel
        case .nfl: return nflViewModel
        case .cfb: return cfbViewModel
        case .ncaam: return ncaamViewModel
        case .wnba: return wnbaViewModel
        case .nascar: return nascarViewModel
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Tab selector
                HStack(spacing: 0) {
                    ForEach(DFSTab.allCases, id: \.self) { tab in
                        Button {
                            Haptics.light()
                            withAnimation(.easeInOut(duration: 0.15)) {
                                selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: tab == .today ? "square.grid.2x2.fill" : "ticket.fill")
                                Text(tab.rawValue)
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selectedTab == tab ? DuelStyle.purple : .secondary)
                            .background(selectedTab == tab ? Color.card : .clear, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(4)
                .background(Color.chip.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 16)
                .padding(.top, 4)

                // Sport selector (only shown on Today tab)
                if selectedTab == .today {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            let eligible = DFSSport.allCases.filter { $0 != .wc || soccerCompetitions.contains(.wc) }
                            let shown = visibleSports.filter { eligible.contains($0) }
                            let hiddenCount = eligible.count - shown.count
                            ForEach(shown, id: \.self) { sport in
                                Button {
                                    Haptics.light()
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        selectedSport = sport
                                    }
                                } label: {
                                    Text(displaySportLabel(sport.rawValue))
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(selectedSport == sport ? DuelStyle.ink : Color.card)
                                        .foregroundStyle(selectedSport == sport ? DuelStyle.lime : .secondary)
                                        .clipShape(Capsule())
                                }
                            }
                            // Sports with nothing on today collapse behind a
                            // "+N" pill (past results for them still live
                            // under My Contests); tap to reveal, tap to fold.
                            if hiddenCount > 0 || showAllSports {
                                Button {
                                    Haptics.light()
                                    withAnimation(.easeInOut(duration: 0.15)) { showAllSports.toggle() }
                                } label: {
                                    Text(showAllSports ? "Less" : "+\(hiddenCount)")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color.chip)
                                        .foregroundStyle(.secondary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                    // Invites from every sport, whatever pill is selected —
                    // an NBA invite was invisible on the NFL pill (only the
                    // tab badge hinted at it).
                    if !pendingInvitesAll.isEmpty {
                        invitesBanner
                    }
                }

                // Content
                Group {
                    if selectedTab == .myContests {
                        unifiedMyContestsContent
                    } else if selectedSport == .pga {
                        pgaTodayContent
                    } else if selectedSport == .mlb {
                        mlbTodayContent
                    } else if selectedSport == .nhl {
                        nhlTodayContent
                    } else if selectedSport == .epl {
                        soccerTodayContent(viewModel: eplViewModel, sport: "EPL")
                    } else if selectedSport == .ucl {
                        soccerTodayContent(viewModel: uclViewModel, sport: "UCL")
                    } else if selectedSport == .wc {
                        soccerTodayContent(viewModel: wcViewModel, sport: "WC")
                    } else if selectedSport == .ufc {
                        ufcTodayContent
                    } else if selectedSport == .nfl {
                        nflTodayContent
                    } else if selectedSport == .cfb {
                        cfbTodayContent
                    } else if selectedSport == .ncaam {
                        basketballTodayContent(viewModel: ncaamViewModel)
                    } else if selectedSport == .wnba {
                        basketballTodayContent(viewModel: wnbaViewModel)
                    } else if selectedSport == .nascar {
                        nascarTodayContent
                    } else {
                        basketballTodayContent(viewModel: viewModel)
                    }
                }
            }
            .navigationTitle("DFS Arena")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DFSResult.self) { result in
                DFSPastStandingsView(viewModel: viewModelForResult(result), result: result)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.light()
                        Task {
                            await refreshAuthAndSync()
                            switch selectedSport {
                            case .pga:
                                await pgaViewModel.loadSlate(force: true)
                                await pgaViewModel.refreshLive()
                            case .mlb:
                                await mlbViewModel.loadSlate(force: true)
                                await mlbViewModel.refreshLive()
                            case .nhl:
                                await nhlViewModel.loadSlate(force: true)
                                await nhlViewModel.refreshLive()
                            case .epl:
                                await eplViewModel.loadSlate(force: true)
                                await eplViewModel.refreshLive()
                            case .ucl:
                                await uclViewModel.loadSlate(force: true)
                                await uclViewModel.refreshLive()
                            case .wc:
                                await wcViewModel.loadSlate(force: true)
                                await wcViewModel.refreshLive()
                            case .ufc:
                                await ufcViewModel.loadSlate(force: true)
                                await ufcViewModel.refreshLive()
                            case .nfl:
                                await nflViewModel.loadSlate(force: true)
                                await nflViewModel.refreshLive()
                            case .cfb:
                                await cfbViewModel.loadSlate(force: true)
                                await cfbViewModel.refreshLive()
                            case .nba:
                                await viewModel.loadSlate(force: true)
                                await viewModel.refreshLive()
                            case .ncaam:
                                await ncaamViewModel.loadSlate(force: true)
                                await ncaamViewModel.refreshLive()
                            case .wnba:
                                await wnbaViewModel.loadSlate(force: true)
                                await wnbaViewModel.refreshLive()
                            case .nascar:
                                await nascarViewModel.loadSlate(force: true)
                                await nascarViewModel.refreshLive()
                            }
                            // Retry settlement for ended-but-unsettled contests
                            // across ALL sports. Settlement otherwise only runs
                            // once on cold launch — so a contest whose games
                            // finalized AFTER launch (e.g. a late/cross-midnight
                            // WC or WNBA game) stays a LIVE 0.0 card until the
                            // app is relaunched, because neither this refresh nor
                            // refreshLive settles it. Detached so the tap stays
                            // responsive; settlement skips already-settled tids.
                            for vm in [viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                                       eplViewModel, uclViewModel, wcViewModel, ufcViewModel,
                                       nflViewModel, cfbViewModel, ncaamViewModel, wnbaViewModel,
                                       nascarViewModel] {
                                Task.detached { [vm] in await vm.checkAndSettleUnsettledTournaments() }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .onChange(of: soccerCompetitions, initial: true) { _, choices in
            if selectedSport == .wc, !choices.contains(.wc) { selectedSport = .ucl }
        }
        .onChange(of: computedVisibleSports, initial: true) { _, fresh in
            withAnimation(.easeInOut(duration: 0.2)) {
                pillSports = fresh
                selectedSport = DFSSport.pillSelection(selectedSport, visible: fresh, expanded: showAllSports)
            }
            rememberedPillsRaw = fresh.map(\.rawValue).joined(separator: ",")
        }
        .onChange(of: showAllSports) { _, expanded in
            selectedSport = DFSSport.pillSelection(selectedSport, visible: pillSports, expanded: expanded)
        }
        .task {
            // The VISIBLE sport's slate loads before anything else — the
            // shimmer can't clear without it, and the auth refresh + global
            // history sync below are serial network calls that otherwise gate
            // first paint. The slate fetch hits public ESPN endpoints, so it
            // doesn't need the refreshed token; entries hydrate right after.
            await selectedSportViewModel.loadSlateIfNeeded()

            await refreshAuthAndSync()

            // Restore each sport's cached private-contest list synchronously
            // so the Active Contests view renders the right number of cards
            // (in shimmer) on the very first frame, instead of going 2 → 3
            // when the network fetch eventually returns the private contest.
            for vm in [viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                       eplViewModel, uclViewModel, wcViewModel,
                       ufcViewModel, nflViewModel, cfbViewModel,
                       ncaamViewModel, wnbaViewModel, nascarViewModel] {
                vm.loadCachedPrivateContests()
            }

            // Shared cross-sport history fetch: ONE call to Postgres for
            // user_history + ONE for tournament metadata, dispatched into
            // each VM's `applyServerHistory`. Previously this did an NBA-
            // only sync and then `propagateHistory(from: viewModel)` —
            // which overwrote each VM's `dfsHistoryData` with NBA's blob,
            // wiping any UCL/UFC rows that the launch shared sync had just
            // ingested. By the time the user got to My Contests, UCL was
            // gone and only reappeared after the next sync cycle re-pulled
            // it from the server. The shared fetch keeps every sport's
            // rows intact in their respective VMs.
            let allVMs: [DFSViewModel] = [
                viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                eplViewModel, uclViewModel, wcViewModel,
                ufcViewModel, nflViewModel, cfbViewModel,
                ncaamViewModel, wnbaViewModel, nascarViewModel
            ]
            if let userID = viewModel.userID, let token = viewModel.accessToken {
                await DFSViewModel.syncAllSportsHistoryFromServer(
                    vms: allVMs, userID: userID, accessToken: token
                )
            }

            // SERIAL, not parallel: concurrent pipelines all run their CPU
            // on the SAME main actor — "parallel" just interleaved every
            // sport's chunks into one continuous grind and Task.yield()
            // handed frames to other pipelines instead of SwiftUI (My
            // Contests froze on open/scroll). TWO serial phases:
            //   1. paint: slate/entries/refresh per sport, VISIBLE sport
            //      first — every sport's cards render before any grinding.
            //   2. settle: the slow settlement sweeps (10-30s per sport
            //      with many entered contests) run only after all cards
            //      are painted.
            var pipelineVMs: [DFSViewModel] = [viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                                               eplViewModel, uclViewModel, wcViewModel, ufcViewModel,
                                               nflViewModel, cfbViewModel]
            let visible = selectedSportViewModel
            if let idx = pipelineVMs.firstIndex(where: { $0 === visible }) {
                pipelineVMs.remove(at: idx)
                pipelineVMs.insert(visible, at: 0)
            }
            for vm in pipelineVMs {
                await initSportPipeline(vm)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            for vm in pipelineVMs {
                await vm.checkAndSettleUnsettledTournaments()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            // Load previous in-progress entries for My Contests
            await loadPreviousInProgressEntries()
        }
        // DFS polling strategy:
        //   • Only the currently-selected sport polls at full rate (35s).
        //     The other 9 sports' polls sleep — when the user switches to
        //     them, an immediate refresh fires via `.onChange(of: selectedSport)`.
        //   • Polling is skipped entirely while the app is backgrounded
        //     (scenePhase != .active).
        // Net effect: the DFS tab generates ~10× less DB load while still
        // feeling instant when the user switches sports.
        .task(id: "nba-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .nba else { continue }
                await refreshAuthAndSync()
                await viewModel.refreshLive()
            }
        }
        .task(id: "nhl-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .nhl else { continue }
                await refreshAuthAndSync()
                await nhlViewModel.refreshLive()
            }
        }
        .task(id: "mlb-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .mlb else { continue }
                await refreshAuthAndSync()
                await mlbViewModel.refreshLive()
            }
        }
        .task(id: "pga-polling") {
            while !Task.isCancelled {
                let interval = UInt64(pgaViewModel.pollingInterval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: interval)
                guard scenePhase == .active, selectedSport == .pga else { continue }
                await refreshAuthAndSync()
                await pgaViewModel.refreshLive()
            }
        }
        .task(id: "epl-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .epl else { continue }
                await refreshAuthAndSync()
                await eplViewModel.refreshLive()
            }
        }
        .task(id: "ucl-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .ucl else { continue }
                await refreshAuthAndSync()
                await uclViewModel.refreshLive()
            }
        }
        .task(id: "wc-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .wc else { continue }
                await refreshAuthAndSync()
                await wcViewModel.refreshLive()
            }
        }
        .task(id: "ufc-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .ufc else { continue }
                await refreshAuthAndSync()
                await ufcViewModel.refreshLive()
            }
        }
        .task(id: "nfl-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .nfl else { continue }
                await refreshAuthAndSync()
                await nflViewModel.refreshLive()
            }
        }
        .task(id: "cfb-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .cfb else { continue }
                await refreshAuthAndSync()
                await cfbViewModel.refreshLive()
            }
        }
        .task(id: "ncaam-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .ncaam else { continue }
                await refreshAuthAndSync()
                await ncaamViewModel.refreshLive()
            }
        }
        .task(id: "wnba-polling") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard scenePhase == .active, selectedSport == .wnba else { continue }
                await refreshAuthAndSync()
                await wnbaViewModel.refreshLive()
            }
        }
        .task(id: "nascar-polling") {
            while !Task.isCancelled {
                // NASCAR polls on its own cadence (each snapshot fans out
                // ~80 per-driver core-API fetches, so 35s would be abusive).
                let interval = UInt64(nascarViewModel.pollingInterval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: interval)
                guard scenePhase == .active, selectedSport == .nascar else { continue }
                await refreshAuthAndSync()
                await nascarViewModel.refreshLive()
            }
        }
        // Immediate refresh on sport switch — the active polling loop
        // won't fire for up to 35s after the switch, so kick off a one-shot
        // refresh right away so the new tab's data feels fresh.
        // A contest deep link (invite push) names its sport; the pill
        // selection lives here, so switch it and let onChange(selectedSport)
        // below load + refresh that slate.
        .task(id: DeepLinkRouter.shared.requestedSport) {
            guard let raw = DeepLinkRouter.shared.requestedSport,
                  let sport = DFSSport(rawValue: raw) else { return }
            DeepLinkRouter.shared.requestedSport = nil
            selectedTab = .today
            if selectedSport != sport { selectedSport = sport }
        }
        .onChange(of: selectedSport) { _, newSport in
            Task {
                await refreshAuthAndSync()
                // Load the slate FIRST. This handler only refreshed, and
                // refreshLive is a no-op without a slate — so a sport the
                // serial init pipeline hadn't reached yet showed nothing
                // until its turn came (or the 2s watchdog fired). Opening My
                // Contests starts that pipeline across ten sports, which is
                // why "My Contests, then tap MLB" looked broken while going
                // straight to MLB (it sorts to the front of the pipeline as
                // the visible sport) worked. No-op once the slate is loaded.
                await selectedSportViewModel.loadSlateIfNeeded()
                switch newSport {
                case .nba: await viewModel.refreshLive()
                case .nhl: await nhlViewModel.refreshLive()
                case .mlb: await mlbViewModel.refreshLive()
                case .pga: await pgaViewModel.refreshLive()
                case .epl: await eplViewModel.refreshLive()
                case .ucl: await uclViewModel.refreshLive()
                case .wc:  await wcViewModel.refreshLive()
                case .ufc: await ufcViewModel.refreshLive()
                case .nfl: await nflViewModel.refreshLive()
                case .cfb: await cfbViewModel.refreshLive()
                case .ncaam: await ncaamViewModel.refreshLive()
                case .wnba: await wnbaViewModel.refreshLive()
                case .nascar: await nascarViewModel.refreshLive()
                }
            }
        }
        // Watchdog for the selected sport's initial load. The launch `.task`
        // chain (auth refresh → global history sync → 10 sport pipelines) can
        // be cancelled by a SwiftUI re-render or stall on one slow request —
        // leaving the visible sport's shimmer up forever with nothing
        // retrying until the user taps another sport (whose onChange kicks a
        // refresh). This re-checks a few times after the sport appears and
        // loads the slate itself if the chain never got there.
        .task(id: selectedSport) {
            let vm = selectedSportViewModel
            // Finished football/soccer entries need no current salary/slate load. Start
            // their recovery here instead of waiting behind every other sport.
            await vm.recoverRecentContestsIfNeeded()
            // ~2 minutes of coverage. With the 45s fetch timeout and the
            // 60s stuck-load takeover in loadSlate, a wedged first attempt
            // resolves and this picks it back up; loadSlateIfNeeded is a
            // no-op once the slate is loaded.
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                // Stop only once the slate is truly loaded — a non-nil
                // tournament with an empty player pool (synthetic/instance
                // stub from a saved entry) still needs the real fetch, else
                // contest details shimmer forever. slateGames must be loaded
                // too: stub players injected from the user's own entry made a
                // failed PGA load read as "loaded" (6 players, 0 games).
                let poolLoaded = vm.tournament != nil && !vm.slateGames.isEmpty
                    && !(vm.players.isEmpty && vm.singleGamePlayers.isEmpty)
                if poolLoaded { return }
                if !vm.isLoading {
                    await vm.loadSlateIfNeeded()
                }
            }
        }
    }

    // MARK: - PGA Today Content

    private var pgaTodayContent: some View {
        Group {
            if pgaViewModel.tournament == nil && (pgaViewModel.isLoading || !pgaViewModel.hasAttemptedLoad) {
                pgaLoadingView
            } else if pgaViewModel.noActiveEvent {
                pgaEmptyStateView
            } else if pgaViewModel.isFullyLocked {
                lockedContestList(viewModel: pgaViewModel)
            } else if pgaViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: pgaViewModel)
            } else {
                DFSLobbyView(viewModel: pgaViewModel)
            }
        }
        // Fire refreshLive immediately on tab appear so the PGA self-heal
        // (orphaned past tournament settlement) doesn't wait the 30-minute
        // pre-tournament polling interval. Without this, stale Memorial /
        // past-event cards stay in Active Contests until the next poll cycle.
        .task {
            await pgaViewModel.refreshLive()
        }
    }

    private var pgaLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading PGA tournament...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var pgaEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "figure.golf")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No PGA Event This Week")
                .font(.title3.weight(.semibold))

            Text("There's no active PGA Tour event right now. Check back next week!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await pgaViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - NASCAR Today Content

    private var nascarTodayContent: some View {
        Group {
            // Loading view only before the FIRST attempt. Retries (the
            // sport watchdog re-fires every 2s while the slate is missing)
            // run behind the stable empty state — gating on isLoading here
            // made the tab flash loading ↔ empty on every retry.
            if nascarViewModel.tournament == nil && !nascarViewModel.hasAttemptedLoad {
                nascarLoadingView
            } else if nascarViewModel.noActiveEvent {
                nascarEmptyStateView
            } else if nascarViewModel.isFullyLocked {
                lockedContestList(viewModel: nascarViewModel)
            } else if nascarViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: nascarViewModel)
            } else {
                DFSLobbyView(viewModel: nascarViewModel)
            }
        }
        // Same rationale as PGA: fire refreshLive on tab appear so past-race
        // self-heal doesn't wait out the pre-race polling interval.
        .task {
            await nascarViewModel.refreshLive()
        }
    }

    private var nascarLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading NASCAR race...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var nascarEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "flag.checkered")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("Race Not Open Yet")
                .font(.title3.weight(.semibold))

            Text("The next Cup race opens once salary data posts — usually a few days before the green flag. Check back soon!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await nascarViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - MLB Today Content

    private var mlbTodayContent: some View {
        Group {
            if mlbViewModel.tournament == nil && (mlbViewModel.isLoading || !mlbViewModel.hasAttemptedLoad) {
                mlbLoadingView
            } else if mlbViewModel.tournament == nil {
                mlbEmptyStateView
            } else if mlbViewModel.isFullyLocked {
                lockedContestList(viewModel: mlbViewModel)
            } else if mlbViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: mlbViewModel)
            } else {
                DFSLobbyView(viewModel: mlbViewModel)
            }
        }
    }

    // MARK: - MLB My Contests Content

    private var mlbGradientBackground: some View {
        LinearGradient(
            colors: [
                Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                Color.wash(red: 0.98, green: 0.99, blue: 1.00)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var mlbMyContestsContent: some View {
        ZStack {
            mlbGradientBackground
            if mlbViewModel.dfsHistory.isEmpty && mlbViewModel.currentUserEntry == nil {
                VStack(spacing: 14) {
                    Image(systemName: "figure.baseball")
                        .font(.system(size: 44))
                        .foregroundStyle(brandPurple.opacity(0.35))
                    Text("No Past Results")
                        .font(.title3.weight(.semibold))
                    Text("Enter today's MLB tournament\nto see your results here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        Haptics.light()
                        selectedTab = .today
                    } label: {
                        Text("View Today's Slate")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(brandPurple)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 4)
                }
                .offset(y: -30)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        // Show a card for each entered MLB tournament
                        ForEach(mlbActiveEntries, id: \.id) { entry in
                            inProgressContestCard(entry)
                        }

                        if !mlbViewModel.dfsHistory.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Past Results")
                                    .font(.headline)

                                ForEach(mlbViewModel.dfsHistory.filter { $0.tournamentId?.hasPrefix("mlb-") == true }) { result in
                                    resultRow(result)
                                }
                            }
                            .padding(16)
                            .background(Color.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func mlbActiveContestCard(_ tournament: DFSTournament) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    if mlbViewModel.isTournamentLocked {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("LIVE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "clock.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text("UPCOMING")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
                Text("MLB")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.0, green: 0.2, blue: 0.5))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }

            Text(tournament.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            if let result = mlbViewModel.latestResult {
                HStack(spacing: 20) {
                    VStack(spacing: 2) {
                        Text("RANK")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("#\(result.rank)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    VStack(spacing: 2) {
                        Text("SCORE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(String(format: "%.1f", result.lineupPoints))
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer()
                }
            }

            Button {
                Haptics.light()
                selectedSport = .mlb
                selectedTab = .today
            } label: {
                Text(mlbViewModel.isTournamentLocked ? "View Live Contest" : "View Lobby")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.2))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.10, blue: 0.25),
                    Color(red: 0.10, green: 0.18, blue: 0.35)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    private var mlbLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading MLB games...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var mlbEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "figure.baseball")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No MLB Games Today")
                .font(.title3.weight(.semibold))

            Text("There are no MLB games scheduled today. Check back when the season starts!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await mlbViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - NHL Today Content

    private var nhlTodayContent: some View {
        Group {
            if nhlViewModel.tournament == nil && (nhlViewModel.isLoading || !nhlViewModel.hasAttemptedLoad) {
                nhlLoadingView
            } else if nhlViewModel.tournament == nil {
                nhlEmptyStateView
            } else if nhlViewModel.isFullyLocked {
                lockedContestList(viewModel: nhlViewModel)
            } else if nhlViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: nhlViewModel)
            } else {
                DFSLobbyView(viewModel: nhlViewModel)
            }
        }
    }

    // MARK: - NHL My Contests Content

    private var nhlGradientBackground: some View {
        LinearGradient(
            colors: [
                Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                Color.wash(red: 0.95, green: 0.96, blue: 1.00),
                Color.wash(red: 0.98, green: 0.99, blue: 1.00)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var nhlMyContestsContent: some View {
        ZStack {
            nhlGradientBackground
            if nhlViewModel.dfsHistory.isEmpty && nhlViewModel.currentUserEntry == nil {
                VStack(spacing: 14) {
                    Image(systemName: "hockey.puck")
                        .font(.system(size: 44))
                        .foregroundStyle(brandPurple.opacity(0.35))
                    Text("No Past Results")
                        .font(.title3.weight(.semibold))
                    Text("Enter today's NHL tournament\nto see your results here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        Haptics.light()
                        selectedTab = .today
                    } label: {
                        Text("View Today's Slate")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(brandPurple)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 4)
                }
                .offset(y: -30)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        // Show a card for each entered NHL tournament
                        ForEach(nhlActiveEntries, id: \.id) { entry in
                            inProgressContestCard(entry)
                        }

                        if !nhlViewModel.dfsHistory.isEmpty {
                            nhlContestStatsCard

                            VStack(alignment: .leading, spacing: 10) {
                                Text("Past Results")
                                    .font(.headline)

                                ForEach(nhlViewModel.dfsHistory) { result in
                                    NavigationLink(value: result) {
                                        resultRow(result)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                            .background(Color.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func nhlActiveContestCard(_ tournament: DFSTournament) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    if nhlViewModel.isTournamentLocked {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("LIVE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "clock.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text("UPCOMING")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
                Text("NHL")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.1, green: 0.3, blue: 0.6))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }

            Text(tournament.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            if let result = nhlViewModel.latestResult {
                HStack(spacing: 20) {
                    VStack(spacing: 2) {
                        Text("RANK")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("#\(result.rank)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    VStack(spacing: 2) {
                        Text("SCORE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(String(format: "%.1f", result.lineupPoints))
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer()
                }
            }

            Button {
                Haptics.light()
                selectedSport = .nhl
                selectedTab = .today
            } label: {
                Text(nhlViewModel.isTournamentLocked ? "View Live Contest" : "View Lobby")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.2))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.15, blue: 0.35),
                    Color(red: 0.12, green: 0.25, blue: 0.50)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    private var nhlContestStatsCard: some View {
        let history = nhlViewModel.dfsHistory
        let totalPlayed = history.count
        let totalRR = history.reduce(0) { $0 + recalculatedRR($1) }
        let bestRank = history.map { $0.rank }.min() ?? 0
        let avgPts = history.isEmpty ? 0.0 : history.reduce(0.0) { $0 + $1.lineupPoints } / Double(history.count)

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            contestStatBox(title: "Played", value: "\(totalPlayed)", icon: "gamecontroller.fill", color: .blue)
            contestStatBox(title: "Net RR", value: "\(totalRR >= 0 ? "+" : "")\(totalRR)", icon: "arrow.up.arrow.down", color: totalRR >= 0 ? .green : .red)
            contestStatBox(title: "Best Rank", value: bestRank > 0 ? "#\(bestRank)" : "-", icon: "star.fill", color: .yellow)
            contestStatBox(title: "Avg Score", value: String(format: "%.1f", avgPts), icon: "chart.line.uptrend.xyaxis", color: .purple)
        }
    }

    private var nhlLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading NHL games...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.95, green: 0.96, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var nhlEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "hockey.puck")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No NHL Games Today")
                .font(.title3.weight(.semibold))

            Text("There are no NHL games scheduled today. Check back later!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await nhlViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.95, green: 0.96, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - UFC Today Content

    private var ufcTodayContent: some View {
        Group {
            if ufcViewModel.tournament == nil && (ufcViewModel.isLoading || !ufcViewModel.hasAttemptedLoad) {
                ufcLoadingView
            } else if ufcViewModel.tournament == nil {
                ufcEmptyStateView
            } else if ufcViewModel.isFullyLocked {
                lockedContestList(viewModel: ufcViewModel)
            } else if ufcViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: ufcViewModel)
            } else {
                DFSLobbyView(viewModel: ufcViewModel)
            }
        }
    }

    private var ufcLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading UFC card...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.95, green: 0.93, blue: 0.93),
                    Color.wash(red: 0.97, green: 0.95, blue: 0.95),
                    Color.wash(red: 0.99, green: 0.98, blue: 0.98)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var ufcEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "figure.martial.arts")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No UFC Card Today")
                .font(.title3.weight(.semibold))

            Text("There is no UFC event scheduled today. Check back later!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await ufcViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.95, green: 0.93, blue: 0.93),
                    Color.wash(red: 0.97, green: 0.95, blue: 0.95),
                    Color.wash(red: 0.99, green: 0.98, blue: 0.98)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - NFL Today Content

    private var nflTodayContent: some View {
        Group {
            if nflViewModel.tournament == nil && (nflViewModel.isLoading || !nflViewModel.hasAttemptedLoad) {
                nflLoadingView
            } else if nflViewModel.tournament == nil {
                nflEmptyStateView
            } else if nflViewModel.isFullyLocked {
                lockedContestList(viewModel: nflViewModel)
            } else if nflViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: nflViewModel)
            } else {
                DFSLobbyView(viewModel: nflViewModel)
            }
        }
    }

    private var nflLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading NFL slate...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.92, green: 0.93, blue: 0.96),
                    Color.wash(red: 0.94, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.97, green: 0.98, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var nflEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "football.fill")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No NFL Games Today")
                .font(.title3.weight(.semibold))

            Text("There are no NFL games scheduled today. Check back on game day!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await nflViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.92, green: 0.93, blue: 0.96),
                    Color.wash(red: 0.94, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.97, green: 0.98, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - CFB Today Content

    private var cfbTodayContent: some View {
        Group {
            if cfbViewModel.tournament == nil && (cfbViewModel.isLoading || !cfbViewModel.hasAttemptedLoad) {
                cfbLoadingView
            } else if cfbViewModel.tournament == nil {
                cfbEmptyStateView
            } else if cfbViewModel.isFullyLocked {
                lockedContestList(viewModel: cfbViewModel)
            } else if cfbViewModel.isPartiallyLocked {
                partiallyLockedView(viewModel: cfbViewModel)
            } else {
                DFSLobbyView(viewModel: cfbViewModel)
            }
        }
    }

    private var cfbLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading college football slate...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.92, blue: 0.95),
                    Color.wash(red: 0.95, green: 0.94, blue: 0.97),
                    Color.wash(red: 0.98, green: 0.97, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var cfbEmptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "football.fill")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No NCAAF Games Today")
                .font(.title3.weight(.semibold))

            Text("There are no college football games scheduled today. Check back on Saturday!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await cfbViewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.92, blue: 0.95),
                    Color.wash(red: 0.95, green: 0.94, blue: 0.97),
                    Color.wash(red: 0.98, green: 0.97, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - Soccer Today Content

    private func soccerTodayContent(viewModel vm: DFSViewModel, sport: String) -> some View {
        Group {
            if vm.tournament == nil && (vm.isLoading || !vm.hasAttemptedLoad) {
                soccerLoadingView(sport: sport)
            } else if vm.tournament == nil {
                soccerEmptyStateView(sport: sport, viewModel: vm)
            } else if vm.isFullyLocked {
                lockedContestList(viewModel: vm)
            } else if vm.isPartiallyLocked {
                partiallyLockedView(viewModel: vm)
            } else {
                DFSLobbyView(viewModel: vm)
            }
        }
    }

    private func soccerLoadingView(sport: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading \(sport) fixtures...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private func soccerEmptyStateView(sport: String, viewModel vm: DFSViewModel) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "sportscourt")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No \(sport) Fixtures Today")
                .font(.title3.weight(.semibold))

            Text("There are no \(sport) matches scheduled today. Check back on matchday!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task {
                    await vm.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.97, blue: 0.93),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    // MARK: - Today Content

    /// Generic basketball-style Today content (lobby / locked / empty). Shared
    /// by NBA, NCAAM and WNBA — they have the same classic + showdown structure,
    /// so the only difference is which view model drives it.
    private func basketballTodayContent(viewModel vm: DFSViewModel) -> some View {
        Group {
            if vm.tournament == nil && (vm.isLoading || !vm.hasAttemptedLoad) {
                loadingView
            } else if vm.tournament == nil {
                emptyStateView
            } else if vm.isFullyLocked {
                lockedContestList(viewModel: vm)
            } else if vm.isPartiallyLocked {
                partiallyLockedView(viewModel: vm)
            } else {
                DFSLobbyView(viewModel: vm)
            }
        }
    }

    /// When the slate is locked, show a list of entered tournament cards.
    /// Tapping a card sets the active tournament and navigates to the live view.
    private func lockedContestList(viewModel vm: DFSViewModel) -> some View {
        // Build a flat list of (tournament, lineupNumber) for each entry.
        // Iterate `enteredTournamentIDs` directly — NOT `vm.tournaments.filter`
        // — because `loadSlate(force: true)` (the refresh button) replaces
        // `tournaments` and may not include yesterday's / in-progress SG IDs.
        // If a tournament isn't in the slate anymore, synthesize a stub from
        // the entry's metadata so the card still appears.
        let tournamentByID = Dictionary(vm.tournaments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Any tournament IDs the user references as the parent of a private
        // contest are NOT public contests they joined — they're slates used
        // as the basis for a private contest's player pool. Hide those from
        // the public Active Contests list to prevent ghost "H2H" cards from
        // showing up when the underlying `dfs_tournaments` row was created
        // solely as a private contest's parent reference.
        // Only hide private-contest parents that the user hasn't actually
        // entered as a public contest. If they DID submit a public entry,
        // it should appear in Active Contests even when the same slate is
        // referenced as a private contest's parent.
        let unenteredPrivateParents: Set<String> = {
            var set = Set<String>()
            for contest in vm.myPrivateContests {
                let pid = contest.parentTournamentID
                let hasPublicEntry = (vm.userEntryRecords[pid]?.isEmpty == false)
                if !hasPublicEntry { set.insert(pid) }
            }
            return set
        }()
        let enteredTournaments: [DFSTournament] = vm.enteredTournamentIDs
            .filter { !vm.isTournamentFinished($0) && !unenteredPrivateParents.contains($0) }
            .compactMap { tid -> DFSTournament? in
                if let existing = tournamentByID[tid] { return existing }
                // Synthesize from entry data (best-effort — preserves the card
                // through slate refreshes even when the SG ID rotates out).
                guard let entry = vm.userEntryRecords[tid]?.first else { return nil }
                let entryCount = DFSViewModel.entryCountFromTournamentID(tid)
                let lineupSize = entry.lineupPlayerIDs.count
                let isSG = tid.contains("-sg-")
                return DFSTournament(
                    id: tid,
                    title: "\(vm.sport) Contest",
                    league: vm.sport,
                    entryCount: entryCount,
                    lineupSize: lineupSize,
                    salaryCap: 50000,
                    isSingleGame: isSG,
                    tournamentType: DFSTournamentType.from(tournamentID: tid)
                )
            }
        let _ = print("[DFS-\(vm.sport)] lockedContestList: enteredIDs=\(vm.enteredTournamentIDs.count) \(Array(vm.enteredTournamentIDs.prefix(6))), passedFilter=\(enteredTournaments.count), tournaments=\(vm.tournaments.count), available=\(vm.availableTournaments.count), settled=\(vm.settledTournaments.count)")
        struct EntryItem: Identifiable {
            let id: String  // unique key for ForEach
            let tournament: DFSTournament
            let lineupNumber: Int
        }
        var rawEntries: [(tournament: DFSTournament, entry: DFSEntryRecord)] = []
        for tournament in enteredTournaments {
            let entries = vm.userEntryRecords[tournament.id] ?? []
            guard !entries.isEmpty else { continue }
            // Skip entries whose lineup size doesn't match the tournament's
            // expected lineup size (catches malformed cross-format submissions).
            let validEntries = entries.filter { entry in
                let actual = entry.lineupPlayerIDs.count
                let expected = tournament.lineupSize
                return expected == 0 || actual == expected
            }
            for entry in validEntries {
                rawEntries.append((tournament, entry))
            }
        }

        // Deduplicate cross-size shadow entries. The user has been seeing
        // "phantom" small contests (H2H, 3-Man, etc.) auto-created alongside
        // intended large contest submissions. To prevent these from cluttering
        // the active list, group entries by (slate, slate-type, lineupNumber)
        // — i.e. all entries for the same slate identity with the same lineup
        // number — and keep only the LARGEST entry count.
        //
        // Slate identity = tournament ID with the trailing "-<entryCount>" stripped
        // (e.g. "mlb-20260528-sg-401815525-2000" → "mlb-20260528-sg-401815525").
        // This groups H2H + 3-Man + 2000-Entry for the same slate together.
        func slateIdentity(_ tid: String) -> String {
            var id = tid
            if let range = id.range(of: #"-i\d+$"#, options: .regularExpression) {
                id.removeSubrange(range)
            }
            let parts = id.components(separatedBy: "-")
            if let last = parts.last, let n = Int(last),
               [2, 3, 5, 10, 100, 500, 1000, 2000].contains(n) {
                return parts.dropLast().joined(separator: "-")
            }
            return id
        }
        // Dedup by (full tournament ID, lineupNumber). The previous
        // size-collapsing logic ("keep largest size per slate identity")
        // was a workaround for the phantom-H2H bug — cross-tournament
        // data leak via stale `remoteEntries` — that's now fixed at the
        // source. Submitting the SAME lineup to multiple sizes of the
        // same slate (e.g. Red Sox SG H2H + 5-Man + 2000) is legitimate;
        // each should show as its own active-contest card.
        let dedupedByLineup: [(tournament: DFSTournament, entry: DFSEntryRecord)] = {
            var seen = Set<String>()
            var kept: [(tournament: DFSTournament, entry: DFSEntryRecord)] = []
            for row in rawEntries {
                let key = "\(row.tournament.id)#\(row.entry.lineupNumber ?? 1)"
                if seen.insert(key).inserted {
                    kept.append(row)
                }
            }
            return kept
        }()
        _ = slateIdentity  // silence unused-function warning; helper retained for potential future use

        // Sort by (tournament.id, lineupNumber) for a stable order so the
        // Active Contests list doesn't visibly reshuffle on every return
        // from a navigation (root cause: enteredTournamentIDs is a Set).
        let sortedEntries = dedupedByLineup.sorted { lhs, rhs in
            if lhs.tournament.id != rhs.tournament.id {
                return lhs.tournament.id < rhs.tournament.id
            }
            return (lhs.entry.lineupNumber ?? 1) < (rhs.entry.lineupNumber ?? 1)
        }
        let allEntries: [EntryItem] = sortedEntries.enumerated().map { idx, row in
            let num = row.entry.lineupNumber ?? (idx + 1)
            return EntryItem(id: "\(row.tournament.id)-\(num)", tournament: row.tournament, lineupNumber: num)
        }

        let activePrivateContests = vm.activePrivateContests

        let totalItems = allEntries.count + activePrivateContests.count
        // Per-card readiness: each card flips out of shimmer as soon as its
        // own data is loaded. The previous all-or-nothing gate made every
        // card wait for the slowest one (typically a non-active contest
        // stuck in background bot generation), so the user's active contest
        // — which was already populated by refreshLive — was held behind
        // shimmer for the full pre-cache cycle.
        return Group {
            if totalItems == 0 {
                noEntriesTodayView(viewModel: vm)
            } else if allEntries.count == 1 && activePrivateContests.isEmpty {
                DFSLiveContestView(viewModel: vm,
                                   expectedTournamentID: allEntries[0].tournament.id,
                                   expectedLineupNumber: allEntries[0].lineupNumber)
                    .task {
                        let item = allEntries[0]
                        vm.selectTournament(item.tournament.id, lineupNumber: item.lineupNumber)
                        if vm.leaderboardEntries.isEmpty {
                            await vm.refreshLive()
                        }
                    }
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        // Invites across EVERY sport, not just the selected pill:
                        // each sport's view model keeps its own list, so an EPL
                        // invite was invisible unless the EPL pill was selected.
                        let invitesAll = pendingInvitesAll
                        if !invitesAll.isEmpty {
                            crossSportInvitesSection(invitesAll)
                        }
                        Text("Active Contests")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)

                        ForEach(allEntries) { item in
                            NavigationLink {
                                DFSLiveContestView(viewModel: vm,
                                                   expectedTournamentID: item.tournament.id,
                                                   expectedLineupNumber: item.lineupNumber)
                                    .task {
                                        vm.selectTournament(item.tournament.id, lineupNumber: item.lineupNumber)
                                        if vm.leaderboardEntries.isEmpty {
                                            await vm.refreshLive()
                                        }
                                    }
                            } label: {
                                Group {
                                    if vm.isTournamentReady(item.tournament.id) {
                                        lockedContestCard(tournament: item.tournament, lineupNumber: item.lineupNumber, viewModel: vm)
                                    } else {
                                        activeContestShimmer
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(activePrivateContests) { contest in
                            NavigationLink {
                                DFSPrivateContestDetailView(viewModel: vm, contest: contest)
                            } label: {
                                Group {
                                    if vm.isPrivateContestReady(contest.id) {
                                        activePrivateContestCard(contest: contest, viewModel: vm)
                                    } else {
                                        activeContestShimmer
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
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
            }
        }
    }

    /// Shown when all games are locked and the user has no active entries
    /// (either they didn't enter or all their entries have settled).
    private func noEntriesTodayView(viewModel vm: DFSViewModel) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "sportscourt")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No Active Entries")
                .font(.title3.weight(.semibold))

            Text(vm.sport == "PGA"
                 ? "This week's PGA tournament has locked.\nCheck back for next week's event!"
                 : vm.sport == "NASCAR"
                 ? "This week's Cup race has locked.\nCheck back for next week's race!"
                 : "Today's \(vm.sport) games have locked.\nCheck back for tomorrow's slate!")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                Task { await vm.loadSlate(force: true) }
            } label: {
                Text("Refresh Slate")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.93, green: 0.95, blue: 0.98),
                    Color.wash(red: 0.95, green: 0.96, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    /// When some games have started but others haven't, show live contests at top
    /// and the lobby (filtered to available tournaments) below.
    private func partiallyLockedView(viewModel vm: DFSViewModel) -> some View {
        let settledIDs = vm.settledTournaments
        let enteredLocked = vm.lockedTournaments.filter { vm.enteredTournamentIDs.contains($0.id) && !vm.isTournamentFinished($0.id) }
        // Build per-entry items for locked tournaments
        struct LockedEntryItem: Identifiable {
            let id: String
            let tournament: DFSTournament
            let lineupNumber: Int
        }

        // Collect raw (tournament, entry) pairs first so we can dedup phantom
        // small contests (H2H, 3-Man, 5-Man) that occasionally get auto-created
        // alongside the user's real large-contest submission. Without this,
        // the same lineup shows up as multiple rows (H2H + 2000-Entry).
        var rawPairs: [(tournament: DFSTournament, entry: DFSEntryRecord?, lineupNumber: Int)] = []
        for tournament in enteredLocked {
            let entries = vm.userEntryRecords[tournament.id] ?? []
            if entries.isEmpty {
                rawPairs.append((tournament, nil, 1))
            } else {
                for (idx, entry) in entries.enumerated() {
                    rawPairs.append((tournament, entry, entry.lineupNumber ?? (idx + 1)))
                }
            }
        }

        // Dedup by FULL (tournament.id, lineupNumber) — same convention as
        // `lockedContestList` and `unifiedMyContestsContent`. The previous
        // slate-identity collapse (strip the trailing entry count and keep
        // only the largest size) was a holdover from the phantom-H2H bug
        // and incorrectly hid legitimate multi-size submissions. Submitting
        // the same lineup to H2H + 5-Man + 2000-person for the same SG game
        // is supported — each tournament gets its own active-contest card.
        var seenKeys = Set<String>()
        var deduped: [(tournament: DFSTournament, lineupNumber: Int)] = []
        for row in rawPairs {
            let key = "\(row.tournament.id)#\(row.lineupNumber)"
            if seenKeys.insert(key).inserted {
                deduped.append((row.tournament, row.lineupNumber))
            }
        }
        let lockedEntryItems: [LockedEntryItem] = deduped
            // Sort by (tournament.id, lineupNumber) for a stable order — without
            // this, `enteredTournamentIDs` (a Set) yields a different iteration
            // order on every render and the cards visibly reshuffle each time
            // the user returns from a navigation.
            .sorted { lhs, rhs in
                if lhs.tournament.id != rhs.tournament.id {
                    return lhs.tournament.id < rhs.tournament.id
                }
                return lhs.lineupNumber < rhs.lineupNumber
            }
            .map { row in
                LockedEntryItem(id: "\(row.tournament.id)-\(row.lineupNumber)",
                                tournament: row.tournament, lineupNumber: row.lineupNumber)
            }

        // Private contests for the current sport — same filter as
        // `lockedContestList` so contests appear consistently regardless of
        // whether the slate is fully locked or only partially locked. Without
        // this, MLB users sitting in the mid-afternoon partial-lock state
        // (some games started, others haven't) couldn't see any of their
        // private contests until the entire slate locked.
        let sportPrefixForPartial = vm.sport.lowercased() + "-"
        let partialActivePrivateContests: [DFSPrivateContest] = vm.myPrivateContests.filter { contest in
            guard contest.parentTournamentID.hasPrefix(sportPrefixForPartial) else { return false }
            guard !settledIDs.contains(contest.parentTournamentID) else { return false }
            if let parent = vm.tournaments.first(where: { $0.id == contest.parentTournamentID }) {
                let lockTime = vm.lockTimeForTournament(parent)
                // Not active until the parent slate actually locks — until
                // then it belongs in the Private Contests section of the lobby.
                if Date() < lockTime { return false }
                if Date().timeIntervalSince(lockTime) > 6 * 3600 { return false }
            } else if let slateDate = parsedSlateDate(from: contest.parentTournamentID),
                      !Calendar.current.isDateInToday(slateDate) {
                return false
            }
            return true
        }

        return ScrollView {
            VStack(spacing: 16) {
                // MARK: Live contests section (entered tournaments that have locked)
                if !lockedEntryItems.isEmpty || !partialActivePrivateContests.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(.red)
                                .frame(width: 8, height: 8)
                            Text("LIVE")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.red)
                            Text("Active Contests")
                                .font(.headline)
                        }
                        .padding(.horizontal, 16)

                        ForEach(lockedEntryItems) { item in
                            NavigationLink {
                                DFSLiveContestView(viewModel: vm,
                                                   expectedTournamentID: item.tournament.id,
                                                   expectedLineupNumber: item.lineupNumber)
                                    .task {
                                        vm.selectTournament(item.tournament.id, lineupNumber: item.lineupNumber)
                                        if vm.leaderboardEntries.isEmpty {
                                            await vm.refreshLive()
                                        }
                                    }
                            } label: {
                                lockedContestCard(tournament: item.tournament, lineupNumber: item.lineupNumber, viewModel: vm)
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(partialActivePrivateContests) { contest in
                            NavigationLink {
                                DFSPrivateContestDetailView(viewModel: vm, contest: contest)
                            } label: {
                                if vm.isPrivateContestReady(contest.id) {
                                    activePrivateContestCard(contest: contest, viewModel: vm)
                                } else {
                                    activeContestShimmer
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider()
                        .padding(.horizontal, 16)
                }

                // MARK: Available tournaments section
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Available Contests")
                            .font(.headline)
                        if let league = DFSSport(rawValue: vm.sport), league.isSoccer,
                           let nextLock = vm.availableTournaments.map({ vm.lockTimeForTournament($0) })
                            .filter({ $0 != .distantFuture }).min() {
                            Text("\(league.competitionName) · \(nextLock.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)

                    // Re-use the lobby but it will only show available (unlocked) tournaments
                    DFSLobbyView(viewModel: vm)
                }
            }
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
    }

    /// Skeleton placeholder for an active-contest card while the tournament's
    /// data is still loading. Matches the layout of `lockedContestCard` so the
    /// row doesn't jump when the real data lands.
    private var activeContestShimmer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    shimmerBox(width: 60, height: 18)
                    shimmerBox(width: 30, height: 14)
                }
                shimmerBox(width: 140, height: 16)
                shimmerBox(width: 100, height: 12)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                shimmerBox(width: 50, height: 18)
                shimmerBox(width: 36, height: 14)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        .padding(.horizontal, 16)
    }

    private func shimmerBox(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color(.systemGray5))
            .frame(width: width, height: height)
            .shimmering()
    }

    /// Active-contest card for a private contest. Mirrors `lockedContestCard`'s
    /// layout so both card types sit comfortably in the same list.
    private func activePrivateContestCard(contest: DFSPrivateContest, viewModel vm: DFSViewModel) -> some View {
        let memberCount = vm.privateContestMembers[contest.id]?.count ?? 0
        let parentTitle = vm.tournaments.first(where: { $0.id == contest.parentTournamentID })?.title ?? "Private Contest"

        // Compute live FPTS directly from the user's submitted entry + current
        // live points — don't rely on `privateContestLeaderboards`, which only
        // uses live points when the active tournament IS this contest's parent.
        let isSG = vm.tournaments.first(where: { $0.id == contest.parentTournamentID })?.isSingleGame
            ?? contest.parentTournamentID.contains("-sg-")
        let myUUID = vm.userID.flatMap(UUID.init(uuidString:))
        let myEntry: DFSPrivateContestEntry? = {
            guard let me = myUUID else { return nil }
            return (vm.privateContestEntries[contest.id] ?? []).first(where: { $0.userID == me })
        }()
        let myScore: Double = {
            // Prefer the settled / box-score-derived final score if it's
            // been computed. Live points only cover today's slate, so a
            // contest whose parent slate has rotated would otherwise read
            // a partial 0-padded total here even though the contest is done.
            if let finalScore = vm.privateContestFinalScores[contest.id], finalScore > 0 {
                return finalScore
            }
            guard let entry = myEntry else { return 0 }
            var total = 0.0
            for (i, pid) in entry.lineupPlayerIDs.enumerated() {
                let pts = vm.livePlayerPoints[pid] ?? 0
                total += (isSG && i == 0) ? pts * 1.5 : pts
            }
            return total
        }()
        let myRank: Int? = (vm.privateContestLeaderboards[contest.id] ?? []).first(where: { $0.isCurrentUser })?.rank

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("PRIVATE")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(brandPurple)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    Text(contest.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text(parentTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("· \(memberCount) member\(memberCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let rank = myRank {
                    Text("#\(rank)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(brandPurple)
                }
                Text(String(format: "%.1f", myScore))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
                Text("FPTS")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
        .padding(.horizontal, 16)
    }

    private var allViewModels: [DFSViewModel] {
        [viewModel, nhlViewModel, mlbViewModel, pgaViewModel, eplViewModel, uclViewModel, wcViewModel,
         ufcViewModel, nflViewModel, cfbViewModel, ncaamViewModel, wnbaViewModel, nascarViewModel]
    }

    /// Every sport's pending invites, once each.
    private var pendingInvitesAll: [(DFSViewModel, DFSTournamentInviteRecord)] {
        var seen = Set<String>()
        return allViewModels.flatMap { vm in vm.pendingInvites.map { (vm, $0) } }
            .filter { seen.insert($0.1.id).inserted }
    }

    /// Accept + open that contest's lineup builder (same path as tapping the
    /// invite push): flips the pill, loads the slate, accepts, builds.
    private func joinInvite(_ invite: DFSTournamentInviteRecord) {
        Haptics.medium()
        DeepLinkRouter.shared.pendingTournamentID = invite.tournamentID
    }

    private var invitesBanner: some View {
        let invites = pendingInvitesAll
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "envelope.badge.fill")
                    .foregroundStyle(.white, .red)
                Text(invites.count == 1 ? "You're invited!" : "You have \(invites.count) invites")
                    .font(.subheadline.weight(.bold))
            }
            ForEach(invites.prefix(3), id: \.1.id) { vm, invite in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(vm.remoteProfileNames[invite.inviterID] ?? "A friend") invited you")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(vm.inviteTitle(for: invite))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button { joinInvite(invite) } label: {
                        Text("Build Lineup")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(brandPurple).foregroundStyle(.white).clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Button { Task { await vm.declineInvite(invite) } } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            if invites.count > 3 {
                Text("+\(invites.count - 3) more under My Contests")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(brandPurple.opacity(0.10))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(brandPurple.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func crossSportInvitesSection(_ invites: [(DFSViewModel, DFSTournamentInviteRecord)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "envelope.fill").foregroundStyle(.red)
                Text("Invites").font(.headline)
                Spacer()
                Text("\(invites.count)")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(.red).foregroundStyle(.white).clipShape(Capsule())
            }
            ForEach(invites, id: \.1.id) { vm, invite in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.remoteProfileNames[invite.inviterID] ?? "Friend")
                            .font(.subheadline.weight(.medium))
                        Text(vm.inviteTitle(for: invite))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        selectedTab = .today
                        joinInvite(invite)
                    } label: {
                        Text("Join")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(brandPurple).foregroundStyle(.white).clipShape(Capsule())
                    }
                    Button { Task { await vm.declineInvite(invite) } } label: {
                        Image(systemName: "xmark").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.red.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(12)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
        .padding(.horizontal, 16)
    }

    private func lockedContestCard(tournament: DFSTournament, lineupNumber: Int = 1, viewModel vm: DFSViewModel) -> some View {
        let typeLabel: String = {
            let prefix: String
            switch tournament.tournamentType {
            case .main: prefix = ""
            case .singleGame: prefix = "SG "
            case .evening:
                switch DFSTournamentType.windowLabel(for: tournament.id) {
                case "Afternoon Only": prefix = "Aft "
                case "Night Only": prefix = "Night "
                default: prefix = "Eve "
                }
            }
            switch tournament.entryCount {
            case 2: return "\(prefix)H2H"
            case 3: return "\(prefix)3-Man"
            case 5: return "\(prefix)5-Man WTA"
            case 10: return "\(prefix)10-Man"
            default: return "\(prefix)\(tournament.entryCount)-Entry"
            }
        }()

        // Compute live score for this lineup from entry records + live points
        let lineupScore: Double = {
            guard let entry = vm.entryRecord(for: tournament.id, lineupNumber: lineupNumber) else { return 0 }
            let isSG = tournament.isSingleGame
            var total = 0.0
            for (i, pid) in entry.lineupPlayerIDs.enumerated() {
                let pts = vm.livePlayerPoints[pid] ?? 0
                total += (isSG && i == 0) ? pts * 1.5 : pts
            }
            return total
        }()

        // Get rank: prefer cached live rank, then live leaderboard, then history
        let lineupRank: Int? = {
            // Check cached live ranks (computed when any tournament's leaderboard is built)
            let cacheKey = "\(tournament.id)-\(lineupNumber)"
            if let cached = vm.cachedLiveRanks[cacheKey] {
                return cached
            }
            // Half-loaded scoring: the field carries points but the user's own
            // player points haven't arrived, so lineupScore is a bogus 0 and
            // "entries above me" is the whole field (#2,000 flashing before it
            // corrects). Skip the live-computed fallbacks in that state and
            // let the history/last-known rank stand.
            let userScoringLoaded = !vm.livePlayerPoints.isEmpty || lineupScore > 0
            // If this tournament's leaderboard is loaded, compute rank from live scores
            if vm.activeTournamentID == tournament.id, !vm.leaderboardEntries.isEmpty,
               userScoringLoaded || !vm.leaderboardEntries.contains(where: { $0.points > 0 }),
               DFSViewModel.rankIsMeaningful(vm.leaderboardEntries, userTotal: lineupScore, entryCount: tournament.entryCount) {
                let higherCount = vm.leaderboardEntries.filter { $0.points > lineupScore }.count
                return higherCount + 1
            }
            // Fall back to the per-tournament cache (built by pre-cache or by a
            // previous live-view session). Lets the card show a rank for any
            // entered contest whose field has been generated, not just the
            // currently-selected one.
            if let cachedLB = vm.cachedLeaderboard(for: tournament.id), !cachedLB.isEmpty,
               userScoringLoaded || !cachedLB.contains(where: { $0.points > 0 }),
               DFSViewModel.rankIsMeaningful(cachedLB, userTotal: lineupScore, entryCount: tournament.entryCount) {
                let higherCount = cachedLB.filter { $0.points > lineupScore }.count
                return higherCount + 1
            }
            // Fall back to saved history result for this specific lineup
            let match = vm.dfsHistory.first(where: {
                $0.tournamentId == tournament.id && ($0.lineupNumber ?? 1) == lineupNumber
            })
            return match?.rank
        }()

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(typeLabel)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(brandPurple)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    Text("#\(lineupNumber)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(tournament.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text("\(tournament.entryCount) entries")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("$\(vm.formatSalary(tournament.salaryCap)) cap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let rank = lineupRank {
                    Text("#\(rank)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(brandPurple)
                }
                Text(String(format: "%.1f", lineupScore))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
                Text("FPTS")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
        .padding(.horizontal, 16)
    }

    // MARK: - Unified My Contests (all sports combined)

    /// Active entries for a single view model (excluding settled). One card
    /// per LINEUP — taking only `.first` hid every multi-entry lineup beyond
    /// the user's first in My Contests.
    private func activeEntries(for vm: DFSViewModel) -> [DFSEntryRecord] {
        // Ghosted contests (past + provably ungradeable, e.g. an event ESPN has
        // no scores for) are excluded permanently so they can't reappear as a
        // perpetual LIVE 0.0 card after a server re-fetch re-adds the entry.
        let excluded = DFSViewModel.excludedTournamentIDs
        var entries: [DFSEntryRecord] = []
        for tid in vm.enteredTournamentIDs {
            // `isTournamentFinished` covers settled + history (by slate identity,
            // so a midnight game graded under one date excludes its twin under
            // the adjacent date). That's why settled WC/WNBA SG contests stopped
            // reappearing as LIVE 0.0 cards.
            guard !vm.isTournamentFinished(tid), !excluded.contains(tid) else { continue }
            // Past-event PGA lineups (finished weeks whose results are still
            // cycling through settlement) aren't active — keep them out of the
            // Active Contests list so a Monday-playoff week doesn't linger there.
            guard !vm.isStalePGAEntryEvent(tid) else { continue }
            let records = (vm.userEntryRecords[tid] ?? []).sorted {
                ($0.lineupNumber ?? 1) < ($1.lineupNumber ?? 1)
            }
            entries.append(contentsOf: records)
        }
        return entries
    }

    private var nbaActiveEntries: [DFSEntryRecord] { activeEntries(for: viewModel) }
    private var nhlActiveEntries: [DFSEntryRecord] { activeEntries(for: nhlViewModel) }
    private var mlbActiveEntries: [DFSEntryRecord] { activeEntries(for: mlbViewModel) }
    private var pgaActiveEntries: [DFSEntryRecord] { activeEntries(for: pgaViewModel) }
    private var eplActiveEntries: [DFSEntryRecord] { activeEntries(for: eplViewModel) }
    private var uclActiveEntries: [DFSEntryRecord] { activeEntries(for: uclViewModel) }
    private var wcActiveEntries: [DFSEntryRecord] { activeEntries(for: wcViewModel) }
    private var ufcActiveEntries: [DFSEntryRecord] { activeEntries(for: ufcViewModel) }
    private var nflActiveEntries: [DFSEntryRecord] { activeEntries(for: nflViewModel) }
    private var cfbActiveEntries: [DFSEntryRecord] { activeEntries(for: cfbViewModel) }
    private var ncaamActiveEntries: [DFSEntryRecord] { activeEntries(for: ncaamViewModel) }
    private var wnbaActiveEntries: [DFSEntryRecord] { activeEntries(for: wnbaViewModel) }
    private var nascarActiveEntries: [DFSEntryRecord] { activeEntries(for: nascarViewModel) }

    /// All active DFS entries across all sports (one per entered tournament, excluding settled).
    private var allActiveEntries: [DFSEntryRecord] {
        nbaActiveEntries + nhlActiveEntries + mlbActiveEntries + pgaActiveEntries
        + eplActiveEntries + uclActiveEntries + wcActiveEntries
        + ufcActiveEntries + nflActiveEntries + cfbActiveEntries
        + ncaamActiveEntries + wnbaActiveEntries + nascarActiveEntries
    }

    private var hasAnyActiveEntry: Bool {
        !allActiveEntries.isEmpty || !previousInProgressEntries.isEmpty
    }

    /// Tuple pairing a private contest with its owning sport view model so
    /// the row knows which VM to pass to the detail view (different sports
    /// hold their private contests in different DFSViewModel instances).
    private struct PrivatePastEntry: Identifiable {
        let id: UUID
        let viewModel: DFSViewModel
        let contest: DFSPrivateContest
    }

    /// One row in the unified Past Results list — either a public DFS result
    /// or a private contest entry. Sorted by date alongside each other.
    private enum MergedPastRow: Identifiable {
        case `public`(DFSResult)
        case privateContest(PrivatePastEntry)

        var id: String {
            switch self {
            case .public(let r): return "pub-\(r.id.uuidString)"
            case .privateContest(let p): return "priv-\(p.id.uuidString)"
            }
        }
    }

    private func rowDate(_ row: MergedPastRow) -> Date {
        switch row {
        case .public(let r): return r.loggedAt
        case .privateContest(let p): return parsedDate(for: p.contest)
        }
    }

    /// Returns the sport view model whose `sport` matches the prefix of the
    /// given parent tournament ID (e.g. "mlb-..." → mlbViewModel). All VMs
    /// hold the same `myPrivateContests` payload (the fetch is per user, not
    /// per sport), but the detail view's `parentTournament` lookup is per-VM
    /// — so we route each contest to the VM that's most likely to have it.
    private func viewModelForContest(_ contest: DFSPrivateContest) -> DFSViewModel {
        let id = contest.parentTournamentID.lowercased()
        if id.hasPrefix("nhl-") { return nhlViewModel }
        if id.hasPrefix("nascar-") { return nascarViewModel }
        if id.hasPrefix("mlb-") { return mlbViewModel }
        if id.hasPrefix("pga-") { return pgaViewModel }
        if id.hasPrefix("epl-") { return eplViewModel }
        if id.hasPrefix("ucl-") { return uclViewModel }
        if id.hasPrefix("wc-") { return wcViewModel }
        if id.hasPrefix("ufc-") { return ufcViewModel }
        if id.hasPrefix("nfl-") { return nflViewModel }
        if id.hasPrefix("cfb-") { return cfbViewModel }
        return viewModel  // NBA / NCAAM default
    }

    /// Past private contests, deduped by contest ID and sorted newest first
    /// by the date embedded in the parent tournament ID. We pull from a
    /// single VM because `fetchMyDFSPrivateContests` is keyed by userID
    /// (not sport), so every VM holds the same list — iterating all 9 VMs
    /// would produce 9× duplicates.
    private var allPastPrivateContests: [PrivatePastEntry] {
        var entries: [PrivatePastEntry] = []
        var seen: Set<UUID> = []
        for contest in viewModel.myPrivateContests {
            guard !seen.contains(contest.id) else { continue }
            seen.insert(contest.id)
            let owningVM = viewModelForContest(contest)
            // A contest counts as "past" if EITHER its parent slate isn't
            // the currently-displayed one (different date), OR its parent
            // locked more than 6 hours ago (games of any sport are done by
            // then) — without the second clause, a contest entered earlier
            // today would stay pinned in "Active Contests" indefinitely
            // and never surface in Past Results.
            let isPastBySlate = !owningVM.privateContestBelongsToCurrentSlate(contest)
            let isPastByTime: Bool = {
                guard let parent = owningVM.tournaments.first(where: { $0.id == contest.parentTournamentID }) else {
                    return false
                }
                let lockTime = owningVM.lockTimeForTournament(parent)
                return Date().timeIntervalSince(lockTime) > 6 * 3600
            }()
            guard isPastBySlate || isPastByTime else { continue }
            entries.append(PrivatePastEntry(id: contest.id, viewModel: owningVM, contest: contest))
        }
        return entries.sorted { dateString(for: $0.contest) > dateString(for: $1.contest) }
    }

    private func dateString(for contest: DFSPrivateContest) -> String {
        let parts = contest.parentTournamentID.split(separator: "-")
        return parts.first(where: { $0.count == 8 && Int($0) != nil }).map(String.init) ?? ""
    }

    /// Parses the YYYYMMDD date out of any tournament ID. Used as a
    /// fallback to determine whether a private contest's slate is today
    /// when the parent tournament isn't in `vm.tournaments` anymore.
    private func parsedSlateDate(from tournamentID: String) -> Date? {
        let parts = tournamentID.split(separator: "-")
        guard let dateStr = parts.first(where: { $0.count == 8 && Int($0) != nil }) else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        return fmt.date(from: String(dateStr))
    }

    /// Converts a private contest's parent-ID date string to a Date for
    /// merge-sorting with public results' `loggedAt`.
    private func parsedDate(for contest: DFSPrivateContest) -> Date {
        let str = dateString(for: contest)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        return fmt.date(from: str) ?? .distantPast
    }

    private var unifiedMyContestsContent: some View {
        // Aggregate dfsHistory across every sport view model. `propagateHistory`
        // runs once at launch but each VM's own settlement (UFC, NHL, etc.)
        // writes only to its own `dfsHistory` afterwards — without merging
        // here, a UFC result settled mid-session would only appear in the
        // UFC lobby's Recent Results, never in the unified Past Results.
        //
        // Dedupe key is `slateIdentity(tid)#lineupNumber` — we strip the
        // trailing entry-count and instance suffix (e.g. "-i2") from the
        // tournament ID so that entries persisted under slightly different
        // IDs for the same slate+lineup (cross-VM settlement, multi-entry
        // padding, phantom small-contest shadows) collapse into a single
        // row per actual user lineup.
        func slateIdentity(_ tid: String) -> String {
            var id = tid
            if let range = id.range(of: #"-i\d+$"#, options: .regularExpression) {
                id.removeSubrange(range)
            }
            let parts = id.components(separatedBy: "-")
            if let last = parts.last, let n = Int(last),
               [2, 3, 5, 10, 100, 500, 1000, 2000].contains(n) {
                return parts.dropLast().joined(separator: "-")
            }
            return id
        }
        let mergedHistory: [DFSResult] = {
            let sources: [DFSViewModel] = [
                viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                eplViewModel, uclViewModel, wcViewModel,
                ufcViewModel, nflViewModel, cfbViewModel,
                ncaamViewModel, wnbaViewModel, nascarViewModel
            ]
            // Each tournament has a canonical owner — the sport VM whose
            // prefix matches the tournament ID (e.g. PGA tournaments belong
            // to pgaViewModel). When the owner un-settles a tournament it
            // removes the row from ITS history, but other VMs still hold
            // a stale copy from the initial cross-VM propagation. Keeping
            // them in the merge would zombie the row back into Past Results
            // after un-settle. So when we have a canonical owner, only
            // accept rows from that VM.
            func canonicalVM(for tid: String) -> DFSViewModel? {
                if tid.hasPrefix("pga-") { return pgaViewModel }
                if tid.hasPrefix("nascar-") { return nascarViewModel }
                if tid.hasPrefix("nhl-") { return nhlViewModel }
                if tid.hasPrefix("ncaam-") { return ncaamViewModel }
                if tid.hasPrefix("wnba-") { return wnbaViewModel }
                if tid.hasPrefix("mlb-") { return mlbViewModel }
                if tid.hasPrefix("epl-") { return eplViewModel }
                if tid.hasPrefix("ucl-") { return uclViewModel }
                if tid.hasPrefix("wc-") { return wcViewModel }
                if tid.hasPrefix("ufc-") { return ufcViewModel }
                if tid.hasPrefix("nfl-") { return nflViewModel }
                if tid.hasPrefix("cfb-") { return cfbViewModel }
                if tid.hasPrefix("nba-") { return viewModel }
                return nil
            }
            var byKey: [String: DFSResult] = [:]
            for vm in sources {
                for result in vm.dfsHistory {
                    let tid = result.tournamentId ?? result.id.uuidString
                    // If the tournament has a canonical owner and this VM
                    // isn't it, skip — the owner's view is the truth.
                    if let owner = canonicalVM(for: tid), owner !== vm {
                        continue
                    }
                    let ln = result.lineupNumber ?? 1
                    // Dedup key strategy:
                    //   • SG tournaments — `<sport>-sg-<gameID>-<entryCount>#<ln>`.
                    //     Drops the date prefix so two settle paths that logged
                    //     the same game under both yesterday's and today's
                    //     date prefix (e.g. `nba-20260605-sg-401859964-2000`
                    //     and `nba-20260606-sg-401859964-2000`) collapse to
                    //     one row. Different entry counts (H2H vs 5-Man vs
                    //     2000) stay separate because the count is in the key.
                    //   • Main slate — full `<tid>#<ln>`. Each date's main
                    //     slate is a genuinely different set of games, so
                    //     the date IS the identity.
                    let key: String = {
                        var stripped = tid
                        if let range = stripped.range(of: #"-i\d+$"#, options: .regularExpression) {
                            stripped.removeSubrange(range)
                        }
                        if let sgRange = stripped.range(of: "-sg-"),
                           let firstDash = stripped.firstIndex(of: "-") {
                            let sport = String(stripped[..<firstDash])
                            let afterSG = String(stripped[sgRange.upperBound...])
                            return "\(sport)-sg-\(afterSG)#\(ln)"
                        }
                        return "\(stripped)#\(ln)"
                    }()
                    if byKey[key] == nil {
                        byKey[key] = result
                    }
                }
            }
            return Array(byKey.values)
        }()
        let allHistory = mergedHistory.sorted {
            if $0.loggedAt != $1.loggedAt { return $0.loggedAt > $1.loggedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        let filteredHistory: [DFSResult] = {
            guard statsSportFilter != "All" else { return allHistory }
            let prefix = statsSportFilter.lowercased() + "-"
            return allHistory.filter { $0.tournamentId?.hasPrefix(prefix) == true }
        }()
        let allPrivates = allPastPrivateContests
        let filteredPrivates: [PrivatePastEntry] = {
            guard statsSportFilter != "All" else { return allPrivates }
            let prefix = statsSportFilter.lowercased() + "-"
            return allPrivates.filter { $0.contest.parentTournamentID.hasPrefix(prefix) }
        }()
        let availableSports: [String] = {
            var sports = Set<String>()
            for result in allHistory {
                sports.insert(sportLabel(for: result))
            }
            let persisted: Set<String> = Set(
                sportsEverCompetedRaw
                    .split(separator: ",")
                    .map { String($0) }
                    .filter { !$0.isEmpty }
            )
            let newOnes = sports.subtracting(persisted)
            if !newOnes.isEmpty {
                let next = persisted.union(newOnes).sorted().joined(separator: ",")
                Task { @MainActor in
                    sportsEverCompetedRaw = next
                }
            }
            return ["All"] + sports.union(persisted).sorted()
        }()
        return ZStack {
            nbaGradientBackground
            if allHistory.isEmpty && allPrivates.isEmpty && !hasAnyActiveEntry {
                VStack(spacing: 14) {
                    Image(systemName: "trophy")
                        .font(.system(size: 44))
                        .foregroundStyle(brandPurple.opacity(0.35))
                    Text("No Past Results")
                        .font(.title3.weight(.semibold))
                    Text("Enter a DFS tournament\nto see your results here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        Haptics.light()
                        selectedTab = .today
                    } label: {
                        Text("View Today's Slate")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(brandPurple)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 4)
                }
                .offset(y: -30)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        // Active contest cards for each entered tournament per sport
                        ForEach(allActiveEntries, id: \.id) { entry in
                            inProgressContestCard(entry)
                        }

                        // In-progress entries from previous days / other sources
                        ForEach(previousInProgressEntries) { entry in
                            inProgressContestCard(entry)
                        }

                        // Sport filter pills
                        if availableSports.count > 2 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(availableSports, id: \.self) { sport in
                                        Button {
                                            Haptics.light()
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                statsSportFilter = sport
                                            }
                                        } label: {
                                            Text(displaySportLabel(sport))
                                                .font(.subheadline.weight(.semibold))
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 7)
                                                .background(statsSportFilter == sport ? brandPurple : Color.chip)
                                                .foregroundStyle(statsSportFilter == sport ? .white : .primary)
                                                .clipShape(Capsule())
                                        }
                                    }
                                }
                            }
                        }

                        // Combined stats (filtered by sport)
                        if !filteredHistory.isEmpty {
                            unifiedContestStatsCard(filteredHistory)
                        }

                        // Merge public and private rows into one date-sorted
                        // list — yesterday's private contest belongs right
                        // next to yesterday's public results, not pinned at
                        // the bottom of the section.
                        let mergedRows: [MergedPastRow] = {
                            var rows: [MergedPastRow] = filteredHistory.map { .public($0) }
                            rows.append(contentsOf: filteredPrivates.map { .privateContest($0) })
                            rows.sort { rowDate($0) > rowDate($1) }
                            return rows
                        }()

                        if !mergedRows.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Past Results")
                                    .font(.headline)

                                ForEach(mergedRows) { row in
                                    switch row {
                                    case .public(let result):
                                        NavigationLink(value: result) {
                                            resultRowWithSport(result)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if isAdmin, let tid = result.tournamentId {
                                                Button {
                                                    onRescorePastContest(tid)
                                                } label: {
                                                    Label("Re-score, keep field (admin)", systemImage: "sum")
                                                }
                                                Button {
                                                    onRegradePastContest(tid)
                                                } label: {
                                                    Label("Re-grade Contest (admin)", systemImage: "arrow.clockwise")
                                                }
                                                Button(role: .destructive) {
                                                    pendingDeletion = result
                                                } label: {
                                                    Label("Delete Contest (admin)", systemImage: "trash")
                                                }
                                            }
                                        }
                                    case .privateContest(let entry):
                                        NavigationLink {
                                            DFSPrivateContestDetailView(viewModel: entry.viewModel, contest: entry.contest)
                                        } label: {
                                            pastPrivateRow(entry: entry)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(16)
                            .background(Color.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    // Pin content width to the scroll viewport: any oversized
                    // child (wide title, fixedSize text, nested horizontal
                    // scroller) used to make the WHOLE vertical list pannable
                    // sideways. With the width clamped, horizontal panning is
                    // structurally impossible and wide texts truncate instead.
                    .containerRelativeFrame(.horizontal)
                }
            }
        }
        .task {
            // Compute the user's final FPTS for each past private contest by
            // pulling the parent slate's box scores. Each VM's pool gets its
            // own scores; we kick all of them off in parallel.
            await withTaskGroup(of: Void.self) { group in
                for vm in [viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                           eplViewModel, uclViewModel, wcViewModel,
                           ufcViewModel, nflViewModel, cfbViewModel,
                           ncaamViewModel, wnbaViewModel, nascarViewModel] {
                    group.addTask { await vm.loadAllPrivateContestFinalScores() }
                }
            }
        }
        .confirmationDialog(
            "Delete this contest? (admin)",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { result in
            Button("Delete & Reverse RR", role: .destructive) {
                if let tid = result.tournamentId {
                    onDeletePastContest(tid)
                }
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { result in
            let total = result.tournamentId.map { totalRRForContest($0) } ?? result.rrDelta
            Text("Permanently removes all your lineups in this contest and reverses the \(total >= 0 ? "+" : "")\(total) RR it gave you. It won't come back.")
        }
    }

    /// Admin accounts that can see the destructive delete affordance — it
    /// never reaches regular users.
    private var isAdmin: Bool {
        AdminAccess.isAdmin(email: auth.userEmail, userID: auth.userID)
    }

    /// Sum of the RR delta across every one of the user's lineups in a contest,
    /// so the confirmation reflects the full amount being clawed back (e.g. a
    /// contest with two lineups at +1000 and +700 reverses +1700).
    private func totalRRForContest(_ tournamentID: String) -> Int {
        let owner: DFSViewModel = {
            if tournamentID.hasPrefix("nhl-") { return nhlViewModel }
            if tournamentID.hasPrefix("ncaam-") { return ncaamViewModel }
            if tournamentID.hasPrefix("wnba-") { return wnbaViewModel }
            if tournamentID.hasPrefix("nascar-") { return nascarViewModel }
            if tournamentID.hasPrefix("mlb-") { return mlbViewModel }
            if tournamentID.hasPrefix("pga-") { return pgaViewModel }
            if tournamentID.hasPrefix("epl-") { return eplViewModel }
            if tournamentID.hasPrefix("ucl-") { return uclViewModel }
            if tournamentID.hasPrefix("wc-")  { return wcViewModel }
            if tournamentID.hasPrefix("ufc-") { return ufcViewModel }
            if tournamentID.hasPrefix("nfl-") { return nflViewModel }
            if tournamentID.hasPrefix("cfb-") { return cfbViewModel }
            return viewModel
        }()
        return owner.dfsHistory
            .filter { $0.tournamentId == tournamentID }
            .reduce(0) { $0 + $1.rrDelta }
    }

    private func sportLabel(for result: DFSResult) -> String {
        guard let tid = result.tournamentId else { return "DFS" }
        if tid.hasPrefix("nhl-") { return "NHL" }
        if tid.hasPrefix("ncaam-") { return "NCAAM" }
        if tid.hasPrefix("wnba-") { return "WNBA" }
        if tid.hasPrefix("nascar-") { return "NASCAR" }
        if tid.hasPrefix("mlb-") { return "MLB" }
        if tid.hasPrefix("pga-") { return "PGA" }
        if tid.hasPrefix("epl-") { return "EPL" }
        if tid.hasPrefix("ucl-") { return "UCL" }
        if tid.hasPrefix("wc-") { return "WC" }
        if tid.hasPrefix("ufc-") { return "UFC" }
        if tid.hasPrefix("nfl-") { return "NFL" }
        if tid.hasPrefix("cfb-") { return "CFB" }
        return "NBA"
    }

    private func sportColor(for result: DFSResult) -> Color {
        guard let tid = result.tournamentId else { return brandPurple }
        if tid.hasPrefix("nascar-") { return Color(red: 0.85, green: 0.15, blue: 0.10) }
        if tid.hasPrefix("nhl-") { return Color(red: 0.1, green: 0.3, blue: 0.6) }
        if tid.hasPrefix("ncaam-") { return Color(red: 0.1, green: 0.3, blue: 0.6) }
        if tid.hasPrefix("wnba-") { return Color(red: 0.90, green: 0.35, blue: 0.10) }
        if tid.hasPrefix("mlb-") { return Color(red: 0.0, green: 0.2, blue: 0.5) }
        if tid.hasPrefix("pga-") { return Color(red: 0.0, green: 0.5, blue: 0.2) }
        if tid.hasPrefix("epl-") { return Color(red: 0.3, green: 0.0, blue: 0.5) }
        if tid.hasPrefix("ucl-") { return Color(red: 0.0, green: 0.1, blue: 0.4) }
        if tid.hasPrefix("wc-") { return Color(red: 0.85, green: 0.55, blue: 0.05) }
        if tid.hasPrefix("ufc-") { return Color(red: 0.6, green: 0.1, blue: 0.1) }
        if tid.hasPrefix("nfl-") { return Color(red: 0.0, green: 0.2, blue: 0.5) }
        if tid.hasPrefix("cfb-") { return Color(red: 0.55, green: 0.10, blue: 0.10) }
        return brandPurple
    }

    private func resultRowWithSport(_ result: DFSResult) -> some View {
        HStack(spacing: 12) {
            // Rank badge with field context
            VStack(spacing: 1) {
                Text("#\(result.rank)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if result.totalEntries > 0 {
                    Text("of \(result.totalEntries)")
                        .font(.system(size: 8, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minWidth: 44, minHeight: 40)
            .padding(.horizontal, 4)
            .background(result.rank <= 3 ? Color(red: 0.95, green: 0.78, blue: 0.20) : Color(.systemGray4))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(result.tournamentTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let lineupNum = result.lineupNumber {
                        Text("#\(lineupNum)")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color(.systemGray5))
                            .clipShape(Capsule())
                    }
                    Text(displaySportLabel(sportLabel(for: result)))
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(sportColor(for: result))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                Text("\(result.totalEntries) entries • \(String(format: "%.1f", result.lineupPoints)) pts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(result.loggedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            let rr = recalculatedRR(result)
            Text("\(rr >= 0 ? "+" : "")\(rr)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(rr >= 0 ? Color.green : .red)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
    }

    /// Row for a past private contest in the unified Past Results list.
    /// Mirrors `resultRowWithSport` layout (rank badge + title + meta + score)
    /// but reads rank/score from the private contest's own entries instead of
    /// the public `dfsHistory` payload.
    private func pastPrivateRow(entry: PrivatePastEntry) -> some View {
        let vm = entry.viewModel
        let contest = entry.contest
        let myUUID: UUID? = vm.userID.flatMap(UUID.init(uuidString:))
        let entries = vm.privateContestEntries[contest.id] ?? []
        let myEntry: DFSPrivateContestEntry? = {
            guard let me = myUUID else { return nil }
            return entries.first(where: { $0.userID == me })
        }()
        // Prefer the live leaderboard score (in-progress contests where games
        // are still playing — `lineupTotalPoints` is 0 until settlement) → then
        // the box-score-derived final FPTS for settled contests → then the
        // stored value at submission time as a last resort.
        let myLiveRow = (vm.privateContestLeaderboards[contest.id] ?? []).first(where: { $0.isCurrentUser })
        let myFinalScore: Double? = vm.privateContestFinalScores[contest.id]
        let myRank: Int? = {
            if let live = myLiveRow, live.hasSubmitted { return live.rank }
            guard let me = myUUID,
                  let myPts = entries.first(where: { $0.userID == me })?.lineupTotalPoints else { return nil }
            let higher = entries.filter { $0.lineupTotalPoints > myPts }.count
            return higher + 1
        }()
        let totalMembers = vm.privateContestMembers[contest.id]?.count ?? entries.count
        let dateLabel: String = {
            let parts = contest.parentTournamentID.split(separator: "-")
            guard let str = parts.first(where: { $0.count == 8 && Int($0) != nil }) else { return "" }
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd"
            guard let date = fmt.date(from: String(str)) else { return "" }
            return date.formatted(date: .abbreviated, time: .omitted)
        }()
        let sportLabel: String = {
            let prefix = contest.parentTournamentID.split(separator: "-").first.map(String.init) ?? ""
            return prefix.uppercased()
        }()
        return HStack(spacing: 12) {
            VStack(spacing: 1) {
                if let rank = myRank {
                    Text("#\(rank)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if totalMembers > 0 {
                        Text("of \(totalMembers)")
                            .font(.system(size: 8, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                } else {
                    Text("—")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
            .frame(minWidth: 44, minHeight: 40)
            .padding(.horizontal, 4)
            .background((myRank ?? 99) <= 3 ? Color(red: 0.95, green: 0.78, blue: 0.20) : Color(.systemGray4))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(contest.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text("PRIVATE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(brandPurple)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    if !sportLabel.isEmpty {
                        Text(sportLabel)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.systemGray2))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                if myEntry != nil {
                    // For past contests, prefer the box-score-derived final
                    // score over the live leaderboard's row. The live row
                    // can be cached at 0 points if the leaderboard was
                    // computed before `pastTournamentPlayerStats` was
                    // loaded — and a stored 0 would beat a real final
                    // score in the old fallback chain.
                    let displayScore = myFinalScore
                        ?? myLiveRow?.points
                        ?? myEntry?.lineupTotalPoints
                        ?? 0
                    Text("\(totalMembers) members • \(String(format: "%.1f", displayScore)) pts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(totalMembers) members")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !dateLabel.isEmpty {
                    Text(dateLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
    }

    private func unifiedContestStatsCard(_ history: [DFSResult]) -> some View {
        let totalPlayed = history.count
        let totalRR = history.reduce(0) { $0 + recalculatedRR($1) }
        let bestRank = history.map { $0.rank }.min() ?? 0
        let avgPts = history.isEmpty ? 0.0 : history.reduce(0.0) { $0 + $1.lineupPoints } / Double(history.count)

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            contestStatBox(title: "Played", value: "\(totalPlayed)", icon: "gamecontroller.fill", color: .blue)
            contestStatBox(title: "Net RR", value: "\(totalRR >= 0 ? "+" : "")\(totalRR)", icon: "arrow.up.arrow.down", color: totalRR >= 0 ? .green : .red)
            contestStatBox(title: "Best Rank", value: bestRank > 0 ? "#\(bestRank)" : "-", icon: "star.fill", color: .yellow)
            contestStatBox(title: "Avg Score", value: String(format: "%.1f", avgPts), icon: "chart.line.uptrend.xyaxis", color: .purple)
        }
    }

    // MARK: - My Contests Content (NBA-specific, kept for reference)

    private var nbaGradientBackground: some View {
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
    }

    private var myContestsContent: some View {
        ZStack {
            nbaGradientBackground
            if viewModel.dfsHistory.isEmpty && viewModel.currentUserEntry == nil {
                VStack(spacing: 14) {
                    Image(systemName: "trophy")
                        .font(.system(size: 44))
                        .foregroundStyle(brandPurple.opacity(0.35))
                    Text("No Past Results")
                        .font(.title3.weight(.semibold))
                    Text("Enter today's NBA tournament\nto see your results here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        Haptics.light()
                        selectedTab = .today
                    } label: {
                        Text("View Today's Slate")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(brandPurple)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 4)
                }
                .offset(y: -30)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        // Show a card for each entered NBA tournament
                        ForEach(nbaActiveEntries, id: \.id) { entry in
                            inProgressContestCard(entry)
                        }

                        if !viewModel.dfsHistory.isEmpty {
                            contestStatsCard

                            VStack(alignment: .leading, spacing: 10) {
                                Text("Past Results")
                                    .font(.headline)

                                ForEach(viewModel.dfsHistory) { result in
                                    NavigationLink(value: result) {
                                        resultRow(result)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                            .background(Color.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    // MARK: - Active Contest Card

    private func activeContestCard(_ tournament: DFSTournament) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    if viewModel.isTournamentLocked {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("LIVE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "clock.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text("UPCOMING")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                Text(tournament.league)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }

            Text(tournament.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            if let result = viewModel.latestResult {
                HStack(spacing: 20) {
                    VStack(spacing: 2) {
                        Text("RANK")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("#\(result.rank)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    VStack(spacing: 2) {
                        Text("SCORE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(String(format: "%.1f", result.lineupPoints))
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer()
                    VStack(spacing: 2) {
                        Text("ENTRIES")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("\(viewModel.remoteEntries.count)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            } else {
                HStack {
                    Text("Your lineup is set")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Text("\(viewModel.selectedPlayers.count) players")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                }
            }

            Button {
                Haptics.light()
                selectedSport = .nba
                selectedTab = .today
            } label: {
                Text(viewModel.isTournamentLocked ? "View Live Contest" : "View Lobby")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.2))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.12, blue: 0.22),
                    Color(red: 0.15, green: 0.20, blue: 0.35)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    // MARK: - Contest Stats Card

    private var contestStatsCard: some View {
        let history = viewModel.dfsHistory
        let totalPlayed = history.count
        let totalRR = history.reduce(0) { $0 + recalculatedRR($1) }
        let bestRank = history.map { $0.rank }.min() ?? 0
        let avgPts = history.isEmpty ? 0.0 : history.reduce(0.0) { $0 + $1.lineupPoints } / Double(history.count)

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            contestStatBox(title: "Played", value: "\(totalPlayed)", icon: "gamecontroller.fill", color: .blue)
            contestStatBox(title: "Net RR", value: "\(totalRR >= 0 ? "+" : "")\(totalRR)", icon: "arrow.up.arrow.down", color: totalRR >= 0 ? .green : .red)
            contestStatBox(title: "Best Rank", value: bestRank > 0 ? "#\(bestRank)" : "-", icon: "star.fill", color: .yellow)
            contestStatBox(title: "Avg Score", value: String(format: "%.1f", avgPts), icon: "chart.line.uptrend.xyaxis", color: .purple)
        }
    }

    private func contestStatBox(title: String, value: String, icon: String, color: Color) -> some View {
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
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    /// Return the stored rrDelta which accounts for tie-pooling.
    /// Previously this recalculated from rank alone (non-pooled), which
    /// gave incorrect values when multiple entries tied at the same rank.
    private func recalculatedRR(_ result: DFSResult) -> Int {
        result.rrDelta
    }

    // MARK: - Result Row

    private func resultRow(_ result: DFSResult) -> some View {
        HStack(spacing: 12) {
            // Rank badge with field context
            VStack(spacing: 1) {
                Text("#\(result.rank)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if result.totalEntries > 0 {
                    Text("of \(result.totalEntries)")
                        .font(.system(size: 8, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minWidth: 44, minHeight: 40)
            .padding(.horizontal, 4)
            .background(result.rank <= 3 ? Color(red: 0.95, green: 0.78, blue: 0.20) : Color(.systemGray4))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text(result.tournamentTitle)
                    .font(.subheadline.weight(.medium))
                Text("\(result.totalEntries) entries • \(String(format: "%.1f", result.lineupPoints)) pts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(result.loggedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            let rr = recalculatedRR(result)
            Text("\(rr >= 0 ? "+" : "")\(rr)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(rr >= 0 ? Color.green : .red)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
    }

    /// Returns the correct DFSViewModel for a given result based on tournament ID prefix
    private func viewModelForResult(_ result: DFSResult) -> DFSViewModel {
        if let tid = result.tournamentId {
            if tid.hasPrefix("nhl-") { return nhlViewModel }
            if tid.hasPrefix("ncaam-") { return ncaamViewModel }
            if tid.hasPrefix("wnba-") { return wnbaViewModel }
            if tid.hasPrefix("nascar-") { return nascarViewModel }
            if tid.hasPrefix("mlb-") { return mlbViewModel }
            if tid.hasPrefix("pga-") { return pgaViewModel }
            if tid.hasPrefix("epl-") { return eplViewModel }
            if tid.hasPrefix("ucl-") { return uclViewModel }
            if tid.hasPrefix("wc-") { return wcViewModel }
            if tid.hasPrefix("ufc-") { return ufcViewModel }
            if tid.hasPrefix("nfl-") { return nflViewModel }
            if tid.hasPrefix("cfb-") { return cfbViewModel }
        }
        return viewModel
    }

    private func refreshAuthAndSync() async {
        await auth.refreshSessionIfNeeded()
        viewModel.accessToken = auth.accessToken
        viewModel.userID = auth.userID
        viewModel.userEmail = auth.userEmail
        nhlViewModel.accessToken = auth.accessToken
        nhlViewModel.userID = auth.userID
        nhlViewModel.userEmail = auth.userEmail
        mlbViewModel.accessToken = auth.accessToken
        mlbViewModel.userID = auth.userID
        mlbViewModel.userEmail = auth.userEmail
        pgaViewModel.accessToken = auth.accessToken
        pgaViewModel.userID = auth.userID
        pgaViewModel.userEmail = auth.userEmail
        eplViewModel.accessToken = auth.accessToken
        eplViewModel.userID = auth.userID
        eplViewModel.userEmail = auth.userEmail
        uclViewModel.accessToken = auth.accessToken
        uclViewModel.userID = auth.userID
        uclViewModel.userEmail = auth.userEmail
        wcViewModel.accessToken = auth.accessToken
        wcViewModel.userID = auth.userID
        wcViewModel.userEmail = auth.userEmail
        ufcViewModel.accessToken = auth.accessToken
        ufcViewModel.userID = auth.userID
        ufcViewModel.userEmail = auth.userEmail
        nflViewModel.accessToken = auth.accessToken
        nflViewModel.userID = auth.userID
        nflViewModel.userEmail = auth.userEmail
        cfbViewModel.accessToken = auth.accessToken
        cfbViewModel.userID = auth.userID
        cfbViewModel.userEmail = auth.userEmail
        ncaamViewModel.accessToken = auth.accessToken
        ncaamViewModel.userID = auth.userID
        ncaamViewModel.userEmail = auth.userEmail
        wnbaViewModel.accessToken = auth.accessToken
        wnbaViewModel.userID = auth.userID
        wnbaViewModel.userEmail = auth.userEmail
        nascarViewModel.accessToken = auth.accessToken
        nascarViewModel.userID = auth.userID
        nascarViewModel.userEmail = auth.userEmail
    }

    /// Fetch the user's recent entries and keep only those for tournaments not currently
    /// loaded by any view model and not already settled in history.
    /// Filters out entries older than 3 days to avoid showing stale contests.
    private func loadPreviousInProgressEntries() async {
        guard let userID = auth.userID, let token = auth.accessToken else { return }
        do {
            let allEntries = try await SupabaseService.shared.fetchUserRecentEntries(userID: userID, accessToken: token)

            // IDs of tournaments already tracked by the live view models (all entered, not just active)
            let currentTournamentIDs: Set<String> = viewModel.enteredTournamentIDs
                .union(nhlViewModel.enteredTournamentIDs)
                .union(mlbViewModel.enteredTournamentIDs)
                .union(pgaViewModel.enteredTournamentIDs)
                .union(eplViewModel.enteredTournamentIDs)
                .union(uclViewModel.enteredTournamentIDs)
                .union(wcViewModel.enteredTournamentIDs)
                .union(ufcViewModel.enteredTournamentIDs)
                .union(nflViewModel.enteredTournamentIDs)
                .union(cfbViewModel.enteredTournamentIDs)
                .union(ncaamViewModel.enteredTournamentIDs)
                .union(wnbaViewModel.enteredTournamentIDs)
                .union(nascarViewModel.enteredTournamentIDs)

            // Only show entries from the last 3 days to avoid stale cards
            let staleThreshold = Date().addingTimeInterval(-3 * 24 * 3600)

            let excludedIDs = DFSViewModel.excludedTournamentIDs
            previousInProgressEntries = allEntries.filter { entry in
                let tid = entry.tournamentID
                // Use the OWNING sport's VM for the finished check — the previous
                // code only consulted the NBA VM's history/settled set, so a
                // graded WC/WNBA/etc. contest wasn't recognized as finished and
                // lingered as an in-progress card. isTournamentFinished matches
                // by slate identity (handles midnight date-bucket twins).
                let ownerVM = viewModelForTournament(tid) ?? viewModel
                return !currentTournamentIDs.contains(tid)
                    && !ownerVM.isTournamentFinished(tid)
                    && !excludedIDs.contains(tid)
                    && (entry.submittedAt ?? .distantPast) > staleThreshold
            }
        } catch {
            print("[DFS] Failed to load previous in-progress entries: \(error.localizedDescription)")
        }
    }

    private func sportLabelForTournament(_ tournamentID: String) -> String {
        if tournamentID.hasPrefix("nhl-") { return "NHL" }
        if tournamentID.hasPrefix("ncaam-") { return "NCAAM" }
        if tournamentID.hasPrefix("wnba-") { return "WNBA" }
        if tournamentID.hasPrefix("nascar-") { return "NASCAR" }
        if tournamentID.hasPrefix("mlb-") { return "MLB" }
        if tournamentID.hasPrefix("pga-") { return "PGA" }
        if tournamentID.hasPrefix("epl-") { return "EPL" }
        if tournamentID.hasPrefix("ucl-") { return "UCL" }
        if tournamentID.hasPrefix("wc-") { return "WC" }
        if tournamentID.hasPrefix("ufc-") { return "UFC" }
        if tournamentID.hasPrefix("nfl-") { return "NFL" }
        if tournamentID.hasPrefix("cfb-") { return "CFB" }
        return "NBA"
    }

    private func sportColorForTournament(_ tournamentID: String) -> Color {
        if tournamentID.hasPrefix("nhl-") { return Color(red: 0.1, green: 0.3, blue: 0.6) }
        if tournamentID.hasPrefix("ncaam-") { return Color(red: 0.1, green: 0.3, blue: 0.6) }
        if tournamentID.hasPrefix("wnba-") { return Color(red: 0.90, green: 0.35, blue: 0.10) }
        if tournamentID.hasPrefix("nascar-") { return Color(red: 0.85, green: 0.15, blue: 0.10) }
        if tournamentID.hasPrefix("mlb-") { return Color(red: 0.0, green: 0.2, blue: 0.5) }
        if tournamentID.hasPrefix("pga-") { return Color(red: 0.0, green: 0.5, blue: 0.2) }
        if tournamentID.hasPrefix("epl-") { return Color(red: 0.3, green: 0.0, blue: 0.5) }
        if tournamentID.hasPrefix("ucl-") { return Color(red: 0.0, green: 0.1, blue: 0.4) }
        if tournamentID.hasPrefix("wc-") { return Color(red: 0.85, green: 0.55, blue: 0.05) }
        if tournamentID.hasPrefix("ufc-") { return Color(red: 0.6, green: 0.1, blue: 0.1) }
        if tournamentID.hasPrefix("nfl-") { return Color(red: 0.0, green: 0.2, blue: 0.5) }
        if tournamentID.hasPrefix("cfb-") { return Color(red: 0.3, green: 0.1, blue: 0.5) }
        return brandPurple
    }

    private func gradientForTournament(_ tournamentID: String) -> LinearGradient {
        if tournamentID.hasPrefix("nhl-") {
            return LinearGradient(
                colors: [Color(red: 0.08, green: 0.15, blue: 0.35), Color(red: 0.12, green: 0.25, blue: 0.50)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("ncaam-") {
            return LinearGradient(
                colors: [Color(red: 0.08, green: 0.15, blue: 0.35), Color(red: 0.12, green: 0.25, blue: 0.50)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("wnba-") {
            return LinearGradient(
                colors: [Color(red: 0.70, green: 0.28, blue: 0.06), Color(red: 0.90, green: 0.40, blue: 0.12)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("mlb-") {
            return LinearGradient(
                colors: [Color(red: 0.05, green: 0.10, blue: 0.30), Color(red: 0.08, green: 0.18, blue: 0.45)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("pga-") {
            return LinearGradient(
                colors: [Color(red: 0.05, green: 0.25, blue: 0.12), Color(red: 0.08, green: 0.35, blue: 0.18)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("epl-") {
            return LinearGradient(
                colors: [Color(red: 0.2, green: 0.0, blue: 0.35), Color(red: 0.35, green: 0.05, blue: 0.50)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("ucl-") {
            return LinearGradient(
                colors: [Color(red: 0.0, green: 0.05, blue: 0.25), Color(red: 0.05, green: 0.10, blue: 0.40)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("wc-") {
            return LinearGradient(
                colors: [Color(red: 0.55, green: 0.30, blue: 0.0), Color(red: 0.85, green: 0.55, blue: 0.05)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("ufc-") {
            return LinearGradient(
                colors: [Color(red: 0.35, green: 0.05, blue: 0.05), Color(red: 0.50, green: 0.10, blue: 0.10)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("nfl-") {
            return LinearGradient(
                colors: [Color(red: 0.0, green: 0.10, blue: 0.30), Color(red: 0.05, green: 0.20, blue: 0.45)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("cfb-") {
            return LinearGradient(
                colors: [Color(red: 0.20, green: 0.05, blue: 0.30), Color(red: 0.30, green: 0.10, blue: 0.45)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if tournamentID.hasPrefix("nascar-") {
            return LinearGradient(
                colors: [Color(red: 0.45, green: 0.05, blue: 0.05), Color(red: 0.70, green: 0.12, blue: 0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.15, green: 0.20, blue: 0.35)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// Builds a human-readable title from tournament ID, e.g. "nhl-20260320" → "NHL • Mar 20" (also handles legacy "ncaam-20260320" → "NCAAM • Mar 20")
    private func titleForTournament(_ tournamentID: String) -> String {
        let sport = sportLabelForTournament(tournamentID)
        // Parse date from tournament ID suffix (format: sport-YYYYMMDD)
        let parts = tournamentID.split(separator: "-")
        if let dateStr = parts.last, dateStr.count == 8,
           let year = Int(dateStr.prefix(4)),
           let month = Int(dateStr.dropFirst(4).prefix(2)),
           let day = Int(dateStr.suffix(2)) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/New_York")!
            if let date = cal.date(from: DateComponents(year: year, month: month, day: day)) {
                let fmt = DateFormatter()
                fmt.dateFormat = "MMM d"
                return "\(sport) DFS • \(fmt.string(from: date))"
            }
        }
        return "\(sport) DFS"
    }

    /// Determine whether a previous-entry tournament is still upcoming (today's date, games not started)
    private func isEntryUpcoming(_ entry: DFSEntryRecord) -> Bool {
        let tid = entry.tournamentID
        // Check if any view model knows the lock time for this tournament.
        // MUST include every sport's VM — WC/WNBA/NCAAM were omitted, so their
        // contests fell through to the crude date fallback below and showed as
        // LIVE 0.0 hours before the games actually started.
        let lockTime: Date? = [viewModel, nhlViewModel, mlbViewModel, pgaViewModel,
                               eplViewModel, uclViewModel, wcViewModel, ufcViewModel,
                               nflViewModel, cfbViewModel, ncaamViewModel, wnbaViewModel,
                               nascarViewModel].lazy.compactMap { vm in
            vm.tournaments.first(where: { $0.id == tid }).map { vm.lockTimeForTournament($0) }
        }.first
        if let lt = lockTime {
            return Date() < lt
        }
        // Fallback: compare tournament date to today
        let prefixLen = tid.hasPrefix("ncaam-") ? 6 : (tid.components(separatedBy: "-").first?.count ?? 3) + 1
        let dateStr = String(tid.dropFirst(prefixLen).prefix(8))
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        fmt.timeZone = TimeZone(identifier: "America/New_York")
        guard let tournamentDate = fmt.date(from: dateStr) else { return false }
        let todayStr = fmt.string(from: Date())
        guard let today = fmt.date(from: todayStr) else { return false }
        // Today-dated contest with no loaded lock time: we can't prove its games
        // have started, and DFS slates lock in the afternoon/evening ET — so a
        // morning app-open was wrongly flagging not-yet-started WC/WNBA contests
        // as LIVE. Default such contests to UPCOMING; once the owning sport's VM
        // loads the real lock time (the branch above), it flips to LIVE exactly
        // at lock. A just-submitted contest is also clearly upcoming.
        if tournamentDate == today {
            return true
        }
        return tournamentDate > today
    }

    /// Returns the appropriate view model for a tournament ID based on sport prefix.
    private func viewModelForTournament(_ tournamentID: String) -> DFSViewModel? {
        if tournamentID.hasPrefix("nba-") { return viewModel }
        if tournamentID.hasPrefix("ncaam-") { return ncaamViewModel }
        if tournamentID.hasPrefix("wnba-") { return wnbaViewModel }
        if tournamentID.hasPrefix("nascar-") { return nascarViewModel }
        if tournamentID.hasPrefix("nhl-") { return nhlViewModel }
        if tournamentID.hasPrefix("mlb-") { return mlbViewModel }
        if tournamentID.hasPrefix("pga-") { return pgaViewModel }
        if tournamentID.hasPrefix("epl-") { return eplViewModel }
        if tournamentID.hasPrefix("ucl-") { return uclViewModel }
        if tournamentID.hasPrefix("wc-") { return wcViewModel }
        if tournamentID.hasPrefix("ufc-") { return ufcViewModel }
        if tournamentID.hasPrefix("nfl-") { return nflViewModel }
        if tournamentID.hasPrefix("cfb-") { return cfbViewModel }
        return nil
    }

    /// Computes a live score for a previous in-progress entry using the appropriate view model's live data.
    private func liveScoreForEntry(_ entry: DFSEntryRecord) -> Double {
        guard let vm = viewModelForTournament(entry.tournamentID) else {
            return entry.lineupTotalPoints ?? 0
        }
        // Check if this tournament is a single game (has "sg" in the ID)
        let isSG = entry.tournamentID.contains("-sg-")
        var total = 0.0
        for (i, pid) in entry.lineupPlayerIDs.enumerated() {
            let pts = vm.livePlayerPoints[pid] ?? 0
            total += (isSG && i == 0) ? pts * 1.5 : pts
        }
        // If live data returned 0 but DB has a score, use the DB score
        if total == 0 { return entry.lineupTotalPoints ?? 0 }
        return total
    }

    /// Builds a descriptive title for a tournament from its ID (e.g. "NHL H2H" or "NBA 3-Man SG").
    private func typeAndTitleForTournament(_ tournamentID: String) -> (type: String, title: String) {
        let sport = sportLabelForTournament(tournamentID)
        let entryCount = DFSViewModel.entryCountFromTournamentID(tournamentID)
        let isSG = tournamentID.contains("-sg-")
        let prefix = isSG ? "SG " : ""
        let typeLabel: String
        switch entryCount {
        case 2: typeLabel = "\(prefix)H2H"
        case 3: typeLabel = "\(prefix)3-Man"
        case 5: typeLabel = "\(prefix)5-Man WTA"
        case 10: typeLabel = "\(prefix)10-Man"
        default: typeLabel = "\(prefix)\(entryCount)-Entry"
        }
        // For SG tournaments, try to find the loaded tournament object's
        // title (e.g. "CAR @ VGK", "TB @ MIA") and prepend it so the user
        // sees which matchup the card refers to. Falls back to the generic
        // sport+type label when no VM has the tournament loaded.
        if isSG {
            let allVMs: [DFSViewModel] = [viewModel, nhlViewModel, mlbViewModel, pgaViewModel, eplViewModel, uclViewModel, wcViewModel, ufcViewModel, nflViewModel, cfbViewModel, ncaamViewModel, wnbaViewModel, nascarViewModel]
            for vm in allVMs {
                if let t = vm.tournaments.first(where: { $0.id == tournamentID }),
                   !t.title.isEmpty,
                   t.title != "\(vm.sport) Contest" {
                    return (typeLabel, "\(t.title) · \(typeLabel)")
                }
            }
        }
        return (typeLabel, "\(sport) \(typeLabel)")
    }

    private func inProgressContestCard(_ entry: DFSEntryRecord) -> some View {
        let upcoming = isEntryUpcoming(entry)
        let entryCount = DFSViewModel.entryCountFromTournamentID(entry.tournamentID)
        let (typeLabel, fullTitle) = typeAndTitleForTournament(entry.tournamentID)
        let liveScore = liveScoreForEntry(entry)
        let vm = viewModelForTournament(entry.tournamentID) ?? viewModel
        let lineupNumber = entry.lineupNumber ?? 1

        // Try to get rank from cached live ranks
        let rank: Int? = {
            let cacheKey = "\(entry.tournamentID)-\(lineupNumber)"
            if let cached = vm.cachedLiveRanks[cacheKey] { return cached }
            return nil
        }()

        // Pre-lock cards aren't tappable — tapping in only reveals bots
        // and a meaningless leaderboard before games start. After lock,
        // the card becomes a NavigationLink to the live contest.
        @ViewBuilder
        func cardWrapper<Content: View>(@ViewBuilder content: () -> Content) -> some View {
            if upcoming {
                content()
            } else {
                NavigationLink {
                    DFSLiveContestView(viewModel: vm)
                        .task {
                            vm.selectTournament(entry.tournamentID, lineupNumber: lineupNumber)
                            // Ensure field is rebuilt if cache didn't exist for this tournament
                            if vm.leaderboardEntries.isEmpty {
                                await vm.refreshLive()
                            }
                        }
                } label: {
                    content()
                }
                .buttonStyle(.plain)
            }
        }
        return cardWrapper {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    if upcoming {
                        Image(systemName: "clock.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text("UPCOMING")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("LIVE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Text(typeLabel)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.2))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())

                    Text(displaySportLabel(sportLabelForTournament(entry.tournamentID)))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(sportColorForTournament(entry.tournamentID))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
            }

            // Distinguish multi-entry lineups in the same tournament
            let siblingCount = (vm.userEntryRecords[entry.tournamentID] ?? []).count
            Text(siblingCount > 1 ? "\(fullTitle) · Lineup #\(lineupNumber)" : fullTitle)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            HStack(spacing: 20) {
                if upcoming {
                    // Pre-lock: hide rank/score against pre-generated bots —
                    // the leaderboard isn't real yet. Show when the contest
                    // locks so the user has a useful signal instead.
                    let lockLabel: String = {
                        let tid = entry.tournamentID
                        let allVMs: [DFSViewModel] = [viewModel, nhlViewModel, mlbViewModel, pgaViewModel, eplViewModel, uclViewModel, wcViewModel, ufcViewModel, nflViewModel, cfbViewModel, ncaamViewModel, wnbaViewModel, nascarViewModel]
                        for vm in allVMs {
                            if let t = vm.tournaments.first(where: { $0.id == tid }) {
                                let lt = vm.lockTimeForTournament(t)
                                let formatter = DateFormatter()
                                formatter.dateFormat = "h:mm a"
                                return formatter.string(from: lt)
                            }
                        }
                        return ""
                    }()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lockLabel.isEmpty ? "LOCKS SOON" : "LOCKS AT")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(lockLabel)
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    VStack(spacing: 2) {
                        Text("FIELD")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("\(entryCount)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer()
                    // Pre-lock only: back out of the contest entirely
                    // (confirmation → entry fee refunded).
                    Button {
                        Haptics.light()
                        pendingWithdrawal = entry
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.subheadline)
                            Text("WITHDRAW")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                } else {
                    if let rank {
                        VStack(spacing: 2) {
                            Text("RANK")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.6))
                            Text("#\(rank)")
                                .font(.title2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    VStack(spacing: 2) {
                        Text("SCORE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(String(format: "%.1f", liveScore))
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    VStack(spacing: 2) {
                        Text("FIELD")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("\(entryCount)")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer()
                }
            }

            if upcoming {
                DFSChallengeFriendsButton(viewModel: vm, tournamentID: entry.tournamentID,
                                          includeInstances: false, onDark: true)
            }
        }
        .padding(20)
        .background(gradientForTournament(entry.tournamentID))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
        .confirmationDialog(
            "Withdraw this lineup?",
            isPresented: Binding(
                get: { pendingWithdrawal?.tournamentID == entry.tournamentID
                    && (pendingWithdrawal?.lineupNumber ?? 1) == lineupNumber },
                set: { if !$0 { pendingWithdrawal = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Withdraw & Refund Entry", role: .destructive) {
                pendingWithdrawal = nil
                Haptics.medium()
                Task { await vm.unregisterEntry(tournamentID: entry.tournamentID, lineupNumber: lineupNumber) }
            }
            Button("Cancel", role: .cancel) { pendingWithdrawal = nil }
        } message: {
            Text("Removes this lineup from the contest and refunds your entry fee. You can re-enter any time before lock.")
        }
        .contextMenu {
            if isAdmin {
                Button(role: .destructive) {
                    vm.adminRemoveStuckContest(tournamentID: entry.tournamentID)
                    Haptics.light()
                } label: {
                    Label("Remove Stuck Contest (admin)", systemImage: "trash")
                }
            }
        }
        }
    }

    // MARK: - Loading View

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
            Text("Loading today's slate...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "sportscourt")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("No DFS Slate Available")
                .font(.title3.weight(.semibold))

            if let error = viewModel.error {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            } else {
                Text("There are no NBA games on today's slate. Check back later!")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Button {
                Task {
                    await viewModel.loadSlate(force: true)
                }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(brandPurple)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    }

    /// After a DFSViewModel syncs history, copy its updated dfsHistoryData to all other VMs
    /// so the next sync sees the combined entries.
    /// Per-sport init pipeline — loads the slate, the user's entries, settles
    /// anything pending, refreshes live scoring, and pre-caches entered tournaments.
    /// History sync is intentionally NOT included here because it's already
    /// done once globally before this helper is called for each sport (the
    /// payload is shared, so syncing 9 times sequentially was wasted work).
    private func initSportPipeline(_ vm: DFSViewModel) async {
        // Kick off the private-contests fetch in parallel — it's a single quick
        // query and doesn't depend on the slate. Without this, private contests
        // only load when the user scrolls to the lobby's Private Contests
        // section, so they never appear in Active Contests on first launch.
        async let privates: () = vm.loadMyPrivateContests()
        await vm.loadSlateIfNeeded()
        await vm.fetchEntriesIfNeeded()
        // Settlement moved to phase 2 of the serial init (after every
        // sport's cards have painted) — a slow settle here starved the
        // VISIBLE sport's refreshLive and left its cards shimmering.
        await vm.refreshLive()
        // Pre-cache OTHER entered tournaments runs in the background — it can
        // take 30–60s on a slow refresh cycle (2000-bot regeneration per
        // contest), and blocking on it kept the shimmer up far longer than
        // needed. The user-visible active contest is already populated by
        // refreshLive above; other cards' real data trickles in as pre-cache
        // finishes each one.
        Task.detached { [vm] in
            await vm.preCacheAllEnteredTournaments()
        }
        _ = await privates
    }

    private func propagateHistory(from source: DFSViewModel) {
        let data = source.dfsHistoryData
        viewModel.dfsHistoryData = data
        nhlViewModel.dfsHistoryData = data
        mlbViewModel.dfsHistoryData = data
        pgaViewModel.dfsHistoryData = data
        eplViewModel.dfsHistoryData = data
        uclViewModel.dfsHistoryData = data
        ufcViewModel.dfsHistoryData = data
        nflViewModel.dfsHistoryData = data
        cfbViewModel.dfsHistoryData = data
    }
}

// MARK: - Shimmer

private struct ShimmerModifier: ViewModifier {
    // Shared cycle duration — every shimmer in the app derives its phase from
    // the same wall clock, so cards that appear at different times still
    // animate in lockstep instead of starting their own cycle on mount.
    private static let cycle: Double = 1.4

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        let progress = (t.truncatingRemainder(dividingBy: Self.cycle)) / Self.cycle
                        let phase = CGFloat(progress * 2.5 - 1.0) // -1.0 → 1.5

                        // Gray-on-gray shimmer: stays in the gray family so the
                        // effect reads as a subtle highlight, not a white flash.
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color(white: 0.85).opacity(0.0), location: 0.0),
                                .init(color: Color(white: 0.78).opacity(0.9), location: 0.5),
                                .init(color: Color(white: 0.85).opacity(0.0), location: 1.0)
                            ]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: geo.size.width * 2, height: geo.size.height)
                        .offset(x: geo.size.width * phase)
                    }
                }
            )
            .clipped()
    }
}

extension View {
    func shimmering() -> some View {
        modifier(ShimmerModifier())
    }
}
