import SwiftUI

struct BestBallLeagueDetailView: View {
    @Bindable var viewModel: BestBallViewModel
    let leagueID: String
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: LeagueTab = .standings
    /// One best_ball_league_viewed per visit, not one per return from a pushed screen.
    @State private var trackedView = false
    @State private var selectedMatchupMemberID: String?
    @State private var showAllMatchups = false
    @State private var settingsLeague: BestBallLeague? = nil  // non-nil triggers sheet
    @State private var showJoinCodePrompt: Bool = false
    @State private var showRankingsSheet: Bool = false
    @State private var joinCodeInput: String = ""

    enum LeagueTab: String, CaseIterable {
        case standings = "Standings"
        case myTeam = "My Team"
        case myMatchup = "Matchup"
        case leaders = "Leaders"

        static func tabs(for league: BestBallLeague?) -> [LeagueTab] {
            if league?.isDingersOnly == true {
                return [.standings, .myTeam, .leaders]
            }
            return allCases
        }
    }

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var league: BestBallLeague? { viewModel.currentLeague }

    @State private var hasTriggeredCatchUp = false
    /// Payout breakdown popover from the entry-fee pill in the toolbar.
    @State private var showPayouts = false
    /// League rules sheet (lineup + scoring) from the toolbar info button.
    @State private var showLeagueInfo = false

    var body: some View {
        Group {
            if let league {
                switch league.status {
                case "open":
                    openLeagueContent(league)
                case "drafting":
                    BestBallDraftView(viewModel: viewModel)
                case "active", "completed":
                    activeLeagueContent
                default:
                    Text("Unknown status")
                }
            } else if viewModel.isLoading {
                ProgressView()
            } else {
                Text("League not found")
                    .foregroundStyle(.secondary)
            }
        }
        .background(DuelStyle.page)
        .navigationTitle(league?.title ?? "League")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let league {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.light()
                        showLeagueInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("League rules")
                    .sheet(isPresented: $showLeagueInfo) {
                        BestBallLeagueInfoSheet(league: league)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.light()
                        showPayouts = true
                    } label: {
                        Text(league.entryFee > 0 ? "\(league.entryFee) RR" : "FREE")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.12))
                            .foregroundStyle(Color(red: 0.1, green: 0.55, blue: 0.25))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showPayouts, arrowEdge: .top) {
                        BestBallPayoutsCard(
                            fee: league.entryFee,
                            members: league.status == "open" ? league.maxMembers : max(viewModel.currentMembers.count, 2),
                            isProjected: league.status == "open"
                        )
                        .presentationCompactAdaptation(.popover)
                    }
                }
            }
            if let league, league.status == "open", viewModel.isCommish {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.light()
                        settingsLeague = league
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
        }
        .sheet(item: $settingsLeague) { leagueSnapshot in
            CommishSettingsSheet(
                league: leagueSnapshot,
                viewModel: viewModel,
                leagueID: leagueID,
                onDismiss: { settingsLeague = nil }
            )
        }
        .sheet(isPresented: $showAllMatchups) {
            BestBallAllMatchupsView(viewModel: viewModel, onSelectMatchup: selectMatchup)
        }
        .task {
            await viewModel.loadLeagueDetail(leagueID: leagueID)
            if !trackedView, let league = viewModel.currentLeague, league.id == leagueID {
                trackedView = true
                AppAnalytics.track(.bestBallLeagueViewed, ["sport": league.sport.lowercased(), "status": league.status])
            }
            // Auto-catch-up on initial load for ANY member opening the
            // league. `catchUpScoring` already skips weeks that are
            // fully scored, and `batchUpsertWeeklyScores` is idempotent
            // on conflict — so opening the door beyond just the host
            // means a member who joined mid-week sees correct standings
            // without waiting for the host to log in. Race against
            // another member triggering the same compute is acceptable:
            // both writes converge on the same values via upsert.
            if viewModel.currentLeague?.status == "active",
               !isCatchingUp, !hasTriggeredCatchUp {
                hasTriggeredCatchUp = true
                isCatchingUp = true
                await viewModel.catchUpScoring(leagueID: leagueID)
                isCatchingUp = false
            }
            // Lobby polling: while the league is still open, keep
            // refreshing so every member's screen flips into the draft
            // the moment the host starts it — previously non-hosts sat
            // on "Waiting for host..." until they backed out and
            // re-entered the league.
            await viewModel.autoStartScheduledDraftIfDue()
            while !Task.isCancelled,
                  viewModel.currentLeague?.id == leagueID,
                  viewModel.currentLeague?.status == "open" {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { break }
                await viewModel.loadLeagueDetail(leagueID: leagueID)
                await viewModel.autoStartScheduledDraftIfDue()
            }
        }
    }

    // MARK: - Active League Content (Tabs)

    @State private var isCatchingUp = false

    private var activeLeagueContent: some View {
        VStack(spacing: 0) {
            // Catch-up scoring runs silently in the background — the old
            // purple "Scoring past weeks..." banner on every league open
            // read as a loading screen. The Standings refresh button still
            // shows inline progress for user-triggered scoring.

            // Segmented control
            HStack(spacing: 0) {
                ForEach(LeagueTab.tabs(for: viewModel.currentLeague), id: \.self) { tab in
                    Button {
                        Haptics.light()
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(selectedTab == tab ? DuelStyle.purple : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if selectedTab == tab {
                                    Capsule().fill(DuelStyle.purple).frame(height: 3).padding(.horizontal, 12)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedTab == tab ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 8)
            .onChange(of: selectedTab) { _, newTab in
                if newTab != .myMatchup {
                    selectedMatchupMemberID = nil
                }
            }

            switch selectedTab {
            case .standings:
                BestBallStandingsView(viewModel: viewModel, leagueID: leagueID,
                                      onSelectMatchup: selectMatchup,
                                      onShowAllMatchups: { showAllMatchups = true })
            case .myTeam:
                if let myID = viewModel.myMemberID {
                    BestBallRosterView(viewModel: viewModel, memberID: myID)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "person.crop.rectangle.stack")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Team not found")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 60)
                }
            case .leaders:
                BestBallLeadersView(viewModel: viewModel, leagueID: leagueID)
            case .myMatchup:
                if let memberID = selectedMatchupMemberID ?? viewModel.myMemberID {
                    BestBallMatchupView(viewModel: viewModel, memberID: memberID,
                                        onShowAllMatchups: { showAllMatchups = true })
                        .pullToRefresh { await viewModel.refreshSelectedWeekScores() }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "sportscourt")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No matchup found")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("All Matchups") { showAllMatchups = true }
                            .font(.subheadline.weight(.semibold))
                            .tint(brandPurple)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 60)
                }
            }
        }
        .onChange(of: viewModel.currentLeague?.status) {
            // Trigger auto-catchup when status transitions to "active"
            guard viewModel.currentLeague?.status == "active", viewModel.isHost,
                  !isCatchingUp, !hasTriggeredCatchUp else { return }
            hasTriggeredCatchUp = true
            isCatchingUp = true
            Task {
                await viewModel.catchUpScoring(leagueID: leagueID)
                isCatchingUp = false
            }
        }
    }

    // MARK: - Open League Content

    private func selectMatchup(_ matchup: BestBallMatchup) {
        viewModel.selectedWeek = matchup.week
        if let league {
            viewModel.loadMatchupsForWeek(week: matchup.week, league: league)
        }
        // My matchup keeps following me even when I am listed second.
        if let myID = viewModel.myMemberID,
           matchup.member1ID == myID || matchup.member2ID == myID {
            selectedMatchupMemberID = myID
        } else {
            selectedMatchupMemberID = matchup.member1ID
        }
        selectedTab = .myMatchup
        showAllMatchups = false
    }

    private func openLeagueContent(_ league: BestBallLeague) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                // League info card
                VStack(spacing: 12) {
                    HStack {
                        Label(league.sport, systemImage: sportIcon(league.sport))
                            .font(.headline)
                        if league.isDingersOnly {
                            Text("DINGERS ONLY")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.15))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                        Spacer()
                        Text(league.season)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    HStack {
                        VStack(spacing: 4) {
                            Text("\(viewModel.currentMembers.count)")
                                .font(.title2.weight(.bold))
                            Text("Joined")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)

                        Divider().frame(height: 40)

                        VStack(spacing: 4) {
                            Text("\(league.maxMembers - viewModel.currentMembers.count)")
                                .font(.title2.weight(.bold))
                            Text("Open Spots")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)

                        Divider().frame(height: 40)

                        VStack(spacing: 4) {
                            Text("\(league.rosterSize)")
                                .font(.title2.weight(.bold))
                            Text("Roster Size")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    // Scoring starters info
                    Divider()
                    HStack {
                        if league.sport == "MLB" && !league.isDingersOnly {
                            VStack(spacing: 4) {
                                Text("\(league.pitcherSlots)")
                                    .font(.title2.weight(.bold))
                                Text("Pitchers")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)

                            Divider().frame(height: 40)

                            VStack(spacing: 4) {
                                Text("\(league.batterSlots)")
                                    .font(.title2.weight(.bold))
                                Text("Batters")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)

                            Divider().frame(height: 40)
                        }

                        VStack(spacing: 4) {
                            // Derive from the league's actual lineup config —
                            // reading pitcher+batter slots showed NFL/CFB
                            // leagues a hardcoded 8 regardless of their
                            // configured QB/RB/WR/TE/FLEX/SFLEX total.
                            Text("\(BestBallLineupConfig.requirements(for: league).starters)")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(brandPurple)
                            Text(league.isDingersOnly ? "Batters" : "Starters")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    // Invite code for private leagues
                    if league.isPrivate, let code = league.inviteCode {
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Invite Code")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(code)
                                    .font(.title3.weight(.bold).monospaced())
                            }
                            Spacer()
                            Button {
                                Haptics.light()
                                UIPasteboard.general.string = code
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(brandPurple)
                            ShareLink(item: league.shareMessage(code: code)) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(brandPurple)
                        }
                    }
                }
                .padding(16)
                .background(Color.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 4)

                // Members list
                VStack(alignment: .leading, spacing: 10) {
                    Text("Members")
                        .font(.headline)

                    ForEach(viewModel.currentMembers) { member in
                        HStack {
                            Image(systemName: member.isBot ? "cpu" : "person.fill")
                                .font(.caption)
                                .foregroundStyle(member.isBot ? .orange : brandPurple)
                                .frame(width: 24)
                            Text(member.displayName)
                                .font(.subheadline)
                            if member.userID == auth.userID {
                                Text("(You)")
                                    .font(.caption)
                                    .foregroundStyle(brandPurple)
                            }
                            Spacer()
                            Text("Slot \(member.slotIndex + 1)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    // Empty slots
                    let filledSlots = viewModel.currentMembers.count
                    if filledSlots < league.maxMembers {
                        ForEach(filledSlots..<league.maxMembers, id: \.self) { i in
                            HStack {
                                Image(systemName: "person.badge.plus")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                Text("Open Slot \(i + 1)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(16)
                .background(Color.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 4)

                // Scheduled draft banner — live per-second countdown once
                // the start is under 2 minutes away.
                if let scheduled = league.draftStartTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = Int(scheduled.timeIntervalSince(context.date).rounded(.up))
                        HStack(spacing: 10) {
                            Image(systemName: "clock.fill")
                                .font(.subheadline)
                            VStack(alignment: .leading, spacing: 2) {
                                if remaining <= 0 {
                                    Text("Draft is starting…")
                                        .font(.subheadline.weight(.heavy))
                                } else if remaining <= 120 {
                                    Text("DRAFT STARTING IN")
                                        .font(.caption2.weight(.bold))
                                        .tracking(0.5)
                                    Text("\(remaining)s")
                                        .font(.title2.weight(.heavy).monospacedDigit())
                                } else {
                                    Text("Draft scheduled")
                                        .font(.caption.weight(.bold))
                                    Text(scheduled.formatted(date: .abbreviated, time: .shortened))
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                            Spacer()
                        }
                        .foregroundStyle(remaining <= 120 ? Color.orange : brandPurple)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((remaining <= 120 ? Color.orange : brandPurple).opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }

                // Player rankings preview — lets everyone waiting in the
                // lobby study the same board the draft will use.
                Button {
                    Haptics.light()
                    showRankingsSheet = true
                } label: {
                    HStack {
                        Image(systemName: "list.number")
                        Text("View Player Rankings")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(Color.card)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showRankingsSheet) {
                    BestBallRankingsSheet(viewModel: viewModel)
                }

                // Action buttons
                let isMember = viewModel.currentMembers.contains(where: { $0.userID == auth.userID })

                if !isMember {
                    Button {
                        Haptics.medium()
                        // Private leagues are visible in Browse (lock
                        // badge) but joining one requires its invite code.
                        if league.isPrivate, league.inviteCode != nil {
                            joinCodeInput = ""
                            showJoinCodePrompt = true
                        } else {
                            Task { _ = await viewModel.joinLeague(league) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if league.isPrivate {
                                Image(systemName: "lock.fill")
                                    .font(.subheadline)
                            }
                            Text("Join League")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(brandPurple)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .alert("Private League", isPresented: $showJoinCodePrompt) {
                        TextField("Invite code", text: $joinCodeInput)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("Join") {
                            let entered = joinCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            if entered == (league.inviteCode ?? "").uppercased() {
                                Task { _ = await viewModel.joinLeague(league) }
                            } else {
                                viewModel.error = "Wrong invite code — ask the commissioner for the current one."
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Enter the invite code to join \(league.title).")
                    }
                } else if viewModel.isHost {
                    Button {
                        Haptics.medium()
                        Task { await viewModel.startDraft(leagueID: league.id) }
                    } label: {
                        VStack(spacing: 4) {
                            if viewModel.isStartingDraft {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .tint(.white)
                                    Text("Starting Draft…")
                                        .font(.headline)
                                }
                                Text("Filling empty slots with bots and loading player pool")
                                    .font(.caption)
                                    .opacity(0.8)
                            } else {
                                Text("Start Draft")
                                    .font(.headline)
                                Text("Bots fill empty slots · 30s countdown before pick 1")
                                    .font(.caption)
                                    .opacity(0.8)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(brandPurple)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(viewModel.isStartingDraft)
                } else {
                    Text("Waiting for host to start draft...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)

                    // Allow leaving the league before the draft starts.
                    if league.status == "open" {
                        Button {
                            Haptics.medium()
                            Task {
                                if await viewModel.leaveLeague(league) {
                                    dismiss()
                                }
                            }
                        } label: {
                            Text("Leave League")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .foregroundStyle(.red)
                                .background(Color.red.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }

                if let error = viewModel.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
        }
    }

    private func sportIcon(_ sport: String) -> String {
        switch sport {
        case "NBA", "NCAAB": return "basketball"
        case "NHL": return "hockey.puck"
        case "MLB": return "baseball"
        case "NFL", "CFB": return "football"
        case "EPL": return "soccerball"
        default: return "sportscourt"
        }
    }

}

extension BestBallLeague {
    /// Pre-filled share message for the system share sheet. The invite
    /// code is the actionable bit; we wrap it in friendly copy so a
    /// recipient pasting from Messages/WhatsApp/etc. sees context, not
    /// just a code blob.
    func shareMessage(code: String) -> String {
        "Join my Best Ball league \"\(title)\" on DuelFantasy — invite code: \(code)"
    }
}

// MARK: - Commissioner Settings Sheet (standalone view so @State initializes from league)

private struct CommishSettingsSheet: View {
    let league: BestBallLeague
    @Bindable var viewModel: BestBallViewModel
    let leagueID: String
    let onDismiss: () -> Void

    @State private var editTitle: String
    @State private var editMaxMembers: Int
    @State private var editRosterSize: Int
    @State private var editIsPrivate: Bool
    @State private var editPitcherSlots: Int
    @State private var editBatterSlots: Int
    @State private var editNflQB: Int
    @State private var editNflRB: Int
    @State private var editNflWR: Int
    @State private var editNflTE: Int
    @State private var editNflFLEX: Int
    @State private var editNflSFLEX: Int
    @State private var editEplGK: Int
    @State private var editEplDEF: Int
    @State private var editEplMID: Int
    @State private var editEplFWD: Int
    @State private var editEplFLEX: Int
    // NBA lineup; NHL reuses the same stored columns (C→PG, W→SG, D→SF, G→PF).
    @State private var editNbaPG: Int
    @State private var editNbaSG: Int
    @State private var editNbaSF: Int
    @State private var editNbaPF: Int
    @State private var editNbaC: Int
    @State private var editNbaFLEX: Int
    @State private var editNhlC: Int
    @State private var editNhlW: Int
    @State private var editNhlD: Int
    @State private var editNhlG: Int
    @State private var editNhlFLEX: Int
    @State private var editEntryFee: Int
    @State private var editPickTimer: Int
    @State private var editCfbPool: String
    @State private var isSavingSettings: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var isDeletingLeague: Bool = false
    @State private var editScheduleDraft: Bool
    @State private var editDraftDate: Date

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var editNbaStarters: Int { editNbaPG + editNbaSG + editNbaSF + editNbaPF + editNbaC + editNbaFLEX }
    private var editNhlStarters: Int { editNhlC + editNhlW + editNhlD + editNhlG + editNhlFLEX }

    /// True only when this user created the league AND no other human
    /// has joined — the "solo open league" state. Once someone else
    /// signs up, deletion is hidden because tearing the league down
    /// would silently strand other players.
    private var canDeleteLeague: Bool {
        guard let uid = viewModel.userID, league.createdBy == uid else { return false }
        let humans = viewModel.currentMembers.filter { !$0.isBot }
        return humans.count <= 1 && humans.allSatisfy { $0.userID == uid }
    }

    init(league: BestBallLeague, viewModel: BestBallViewModel, leagueID: String, onDismiss: @escaping () -> Void) {
        self.league = league
        self.viewModel = viewModel
        self.leagueID = leagueID
        self.onDismiss = onDismiss
        _editTitle = State(initialValue: league.title)
        _editMaxMembers = State(initialValue: league.maxMembers)
        _editRosterSize = State(initialValue: league.rosterSize)
        _editIsPrivate = State(initialValue: league.isPrivate)
        _editPitcherSlots = State(initialValue: league.pitcherSlots)
        _editBatterSlots = State(initialValue: league.batterSlots)
        _editNflQB = State(initialValue: league.nflQbStarters)
        _editNflRB = State(initialValue: league.nflRbStarters)
        _editNflWR = State(initialValue: league.nflWrStarters)
        _editNflTE = State(initialValue: league.nflTeStarters)
        _editNflFLEX = State(initialValue: league.nflFlexStarters)
        _editNflSFLEX = State(initialValue: league.nflSflexStarters)
        _editEplGK = State(initialValue: league.eplGkStarters ?? 1)
        _editEplDEF = State(initialValue: league.eplDefStarters ?? 3)
        _editEplMID = State(initialValue: league.eplMidStarters ?? 4)
        _editEplFWD = State(initialValue: league.eplFwdStarters ?? 2)
        _editEplFLEX = State(initialValue: league.eplFlexStarters ?? 1)
        // Pre-config leagues: NBA was 1 of each + (starters − 5) FLEX,
        // NHL was 2C/2W/2D/1G + (starters − 7) FLEX.
        let legacyStarters = league.pitcherSlots + league.batterSlots
        let configured = league.nbaPgStarters != nil
        _editNbaPG = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaPgStarters ?? 1) : 1)
        _editNbaSG = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaSgStarters ?? 1) : 1)
        _editNbaSF = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaSfStarters ?? 1) : 1)
        _editNbaPF = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaPfStarters ?? 1) : 1)
        _editNbaC = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaCStarters ?? 1) : 1)
        _editNbaFLEX = State(initialValue: bbIsBasketball(league.sport) ? (league.nbaFlexStarters ?? max(0, legacyStarters - 5)) : 3)
        _editNhlC = State(initialValue: league.sport == "NHL" && configured ? (league.nbaPgStarters ?? 2) : 2)
        _editNhlW = State(initialValue: league.sport == "NHL" && configured ? (league.nbaSgStarters ?? 2) : 2)
        _editNhlD = State(initialValue: league.sport == "NHL" && configured ? (league.nbaSfStarters ?? 2) : 2)
        _editNhlG = State(initialValue: league.sport == "NHL" && configured ? (league.nbaPfStarters ?? 1) : 1)
        _editNhlFLEX = State(initialValue: league.sport == "NHL" ? (configured ? (league.nbaFlexStarters ?? 2) : max(0, legacyStarters - 7)) : 2)
        _editEntryFee = State(initialValue: league.entryFee)
        _editPickTimer = State(initialValue: league.pickTimerSeconds)
        _editCfbPool = State(initialValue: league.cfbPool ?? "all")
        _editScheduleDraft = State(initialValue: league.draftStartTime != nil)
        _editDraftDate = State(initialValue: league.draftStartTime ?? Date().addingTimeInterval(3600))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Header
                    VStack(spacing: 4) {
                        Text(displaySportLabel(league.sport))
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(brandPurple.opacity(0.15))
                            .foregroundStyle(brandPurple)
                            .clipShape(Capsule())
                        Text(league.season)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)

                    // League Info card
                    settingsCard(title: "League Info") {
                        VStack(spacing: 14) {
                            HStack {
                                Text("League Name")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                TextField("League Name", text: $editTitle)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 180)
                            }
                            Divider()
                            HStack {
                                Text("League Size")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Stepper("\(editMaxMembers)", value: $editMaxMembers, in: max(viewModel.currentMembers.count, 4)...16, step: 2)
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: 140)
                            }
                            Divider()
                            HStack {
                                Text("Roster Size")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                // Sport-aware floor: the roster can never be
                                // smaller than the configured starting lineup
                                // (the old MLB-only min let an NFL/CFB league
                                // set roster 8 under a 9-man lineup).
                                let minRoster: Int = {
                                    if league.sport == "NFL" || league.sport == "CFB" {
                                        return editNflQB + editNflRB + editNflWR + editNflTE + editNflFLEX + editNflSFLEX
                                    }
                                    if league.sport == "EPL" {
                                        return editEplGK + editEplDEF + editEplMID + editEplFWD + editEplFLEX
                                    }
                                    if bbIsBasketball(league.sport) { return editNbaStarters }
                                    if league.sport == "NHL" { return editNhlStarters }
                                    return editPitcherSlots + editBatterSlots
                                }()
                                Stepper("\(editRosterSize)", value: $editRosterSize, in: minRoster...20)
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: 140)
                                    .onChange(of: minRoster) { _, newMin in
                                        if editRosterSize < newMin { editRosterSize = newMin }
                                    }
                                    .onAppear {
                                        if editRosterSize < minRoster { editRosterSize = minRoster }
                                    }
                            }
                            Divider()
                            HStack {
                                Text("Private League")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Toggle("", isOn: $editIsPrivate)
                                    .labelsHidden()
                                    .tint(brandPurple)
                            }

                            if league.isPrivate, let code = league.inviteCode {
                                Divider()
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Invite Code")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(code)
                                            .font(.subheadline.weight(.bold).monospaced())
                                    }
                                    Spacer()
                                    Button {
                                        Haptics.light()
                                        UIPasteboard.general.string = code
                                    } label: {
                                        Label("Copy", systemImage: "doc.on.doc")
                                            .font(.caption.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(brandPurple)
                                    ShareLink(item: league.shareMessage(code: code)) {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                            .font(.caption.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(brandPurple)
                                }
                            }
                        }
                    }

                    // Draft schedule (only meaningful before the draft)
                    if league.status == "open" {
                        settingsCard(title: "Draft Schedule") {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("Scheduled Start")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Toggle("", isOn: $editScheduleDraft)
                                        .labelsHidden()
                                        .tint(brandPurple)
                                }
                                if editScheduleDraft {
                                    Divider()
                                    DatePicker(
                                        "Start Time",
                                        selection: $editDraftDate,
                                        in: Date()...,
                                        displayedComponents: [.date, .hourAndMinute]
                                    )
                                    .font(.subheadline)
                                    .tint(brandPurple)
                                }
                                Text(editScheduleDraft
                                     ? "The draft starts automatically at this time for everyone in the lobby. You can still hit Start Draft earlier."
                                     : "You start the draft manually from the league page.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    // Scoring Configuration card (sport-specific)
                    if league.sport == "MLB" {
                        settingsCard(title: "Scoring Configuration") {
                            VStack(spacing: 14) {
                                if !league.isDingersOnly {
                                    HStack {
                                        Text("Scoring Pitchers")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Stepper("\(editPitcherSlots)", value: $editPitcherSlots, in: 1...4)
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: 140)
                                            .onChange(of: editPitcherSlots) { _, _ in
                                                let totalStarters = editPitcherSlots + editBatterSlots
                                                if editRosterSize < totalStarters {
                                                    editRosterSize = totalStarters
                                                }
                                            }
                                    }
                                    Divider()
                                }
                                HStack {
                                    Text("Scoring Batters")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Stepper("\(editBatterSlots)", value: $editBatterSlots, in: 4...10)
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: 140)
                                        .onChange(of: editBatterSlots) { _, _ in
                                            let totalStarters = editPitcherSlots + editBatterSlots
                                            if editRosterSize < totalStarters {
                                                editRosterSize = totalStarters
                                            }
                                        }
                                }
                                Divider()
                                HStack {
                                    Text("Total Starters")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(league.isDingersOnly ? editBatterSlots : editPitcherSlots + editBatterSlots)")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(brandPurple)
                                }
                            }
                        }
                    } else if league.sport == "NFL" || league.sport == "CFB" {
                        settingsCard(title: "Starting Lineup") {
                            // NFL config is only editable before the
                            // draft starts — once it's drafting/active
                            // the player pool was generated against the
                            // current shape, so changing it mid-stream
                            // would invalidate everyone's roster.
                            let isEditable = league.status == "open"
                            nflLineupConfigStepper(label: "QB",   value: $editNflQB,   range: 0...2, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "RB",   value: $editNflRB,   range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "WR",   value: $editNflWR,   range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "TE",   value: $editNflTE,   range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "FLEX", value: $editNflFLEX, range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "SFLEX", value: $editNflSFLEX, range: 0...2, editable: isEditable)
                            Divider()
                            HStack {
                                Text("Total Starters")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(editNflQB + editNflRB + editNflWR + editNflTE + editNflFLEX + editNflSFLEX)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(brandPurple)
                            }
                            if !isEditable {
                                Text("Lineup is locked once the draft begins.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if league.sport == "EPL" {
                        settingsCard(title: "Starting Lineup") {
                            // Same pre-draft-only rule as NFL: the pool and
                            // rosters were drafted against this shape.
                            let isEditable = league.status == "open"
                            nflLineupConfigStepper(label: "GK",   value: $editEplGK,   range: 0...2, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "DEF",  value: $editEplDEF,  range: 0...5, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "MID",  value: $editEplMID,  range: 0...6, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "FWD",  value: $editEplFWD,  range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "FLEX", value: $editEplFLEX, range: 0...4, editable: isEditable)
                            Divider()
                            HStack {
                                Text("Total Starters")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(editEplGK + editEplDEF + editEplMID + editEplFWD + editEplFLEX)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(brandPurple)
                            }
                            Text("FLEX takes any outfield player (DEF/MID/FWD).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !isEditable {
                                Text("Lineup is locked once the draft begins.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if bbIsBasketball(league.sport) {
                        settingsCard(title: "Starting Lineup") {
                            let isEditable = league.status == "open"
                            nflLineupConfigStepper(label: "PG",   value: $editNbaPG,   range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "SG",   value: $editNbaSG,   range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "SF",   value: $editNbaSF,   range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "PF",   value: $editNbaPF,   range: 0...3, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "C",    value: $editNbaC,    range: 0...2, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "FLEX", value: $editNbaFLEX, range: 0...5, editable: isEditable)
                            Divider()
                            HStack {
                                Text("Total Starters")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(editNbaStarters)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(brandPurple)
                            }
                            Text("FLEX takes any position.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !isEditable {
                                Text("Lineup is locked once the draft begins.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if league.sport == "NHL" {
                        settingsCard(title: "Starting Lineup") {
                            let isEditable = league.status == "open"
                            nflLineupConfigStepper(label: "C",    value: $editNhlC,    range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "W",    value: $editNhlW,    range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "D",    value: $editNhlD,    range: 0...4, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "G",    value: $editNhlG,    range: 0...2, editable: isEditable)
                            Divider()
                            nflLineupConfigStepper(label: "FLEX", value: $editNhlFLEX, range: 0...4, editable: isEditable)
                            Divider()
                            HStack {
                                Text("Total Starters")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(editNhlStarters)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(brandPurple)
                            }
                            Text("FLEX takes any skater (C/W/D).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !isEditable {
                                Text("Lineup is locked once the draft begins.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if league.sport == "CFB" {
                        settingsCard(title: "Player Pool") {
                            // Editable only pre-draft — the pool defines what
                            // the draft board offers.
                            let poolEditable = league.status == "open"
                            Picker("", selection: $editCfbPool) {
                                Text("All FBS").tag("all")
                                Text("Power Conferences").tag("power")
                            }
                            .pickerStyle(.segmented)
                            .disabled(!poolEditable)
                            Text(poolEditable
                                 ? (editCfbPool == "power"
                                    ? "ACC, Big Ten, Big 12, SEC + Notre Dame — household names only."
                                    : "Every FBS program — a deep pool with plenty of sleepers.")
                                 : "Player pool is locked once the draft begins.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    settingsCard(title: "Entry Fee (RR)") {
                        // Editable only pre-draft — members are charged
                        // this amount when the draft starts.
                        let feeEditable = league.status == "open"
                        HStack(spacing: 8) {
                            ForEach(BestBallViewModel.entryFeeTiers, id: \.self) { fee in
                                let isSelected = editEntryFee == fee
                                Button {
                                    guard feeEditable else { return }
                                    Haptics.light()
                                    editEntryFee = fee
                                } label: {
                                    Text("\(fee)")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(isSelected ? brandPurple : Color.chip)
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .opacity(feeEditable || isSelected ? 1 : 0.4)
                            }
                        }
                        Text(feeEditable
                             ? "Charged to every member when the draft starts."
                             : "Entry fee is locked once the draft begins.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    settingsCard(title: "Pick Clock") {
                        // Editable only pre-draft — the clock is live once
                        // the draft starts.
                        let clockEditable = league.status == "open"
                        HStack(spacing: 8) {
                            ForEach([30, 45, 60], id: \.self) { secs in
                                let isSelected = editPickTimer == secs
                                Button {
                                    guard clockEditable else { return }
                                    Haptics.light()
                                    editPickTimer = secs
                                } label: {
                                    Text("\(secs)s")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(isSelected ? brandPurple : Color.chip)
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .opacity(clockEditable || isSelected ? 1 : 0.4)
                            }
                        }
                        Text(clockEditable
                             ? "Seconds each drafter has per pick."
                             : "Pick clock is locked once the draft begins.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    settingsCard(title: "Scoring Model") {
                        Text(BestBallLineupConfig.scoringDescription(for: league.sport, scoringMode: league.scoringMode, dk: league.usesDKScoring))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let error = viewModel.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                    }

                    // Buttons
                    VStack(spacing: 10) {
                        Button {
                            Haptics.medium()
                            isSavingSettings = true
                            Task {
                                // Make sure the roster can still hold
                                // the configured NFL lineup.
                                var effectiveRoster = editRosterSize
                                if league.sport == "NFL" || league.sport == "CFB" {
                                    let starters = editNflQB + editNflRB + editNflWR + editNflTE + editNflFLEX + editNflSFLEX
                                    effectiveRoster = max(effectiveRoster, starters)
                                } else if league.sport == "EPL" {
                                    effectiveRoster = max(effectiveRoster, editEplGK + editEplDEF + editEplMID + editEplFWD + editEplFLEX)
                                } else if bbIsBasketball(league.sport) {
                                    effectiveRoster = max(effectiveRoster, editNbaStarters)
                                } else if league.sport == "NHL" {
                                    effectiveRoster = max(effectiveRoster, editNhlStarters)
                                }
                                // Lineup shape is pre-draft only (rosters are drafted
                                // against it). NHL persists on the nba_* columns.
                                let lineupEditable = league.status == "open"
                                let isNBA = bbIsBasketball(league.sport), isNHL = league.sport == "NHL"
                                await viewModel.updateLeagueSettings(
                                    leagueID: leagueID,
                                    title: editTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                                    maxMembers: editMaxMembers,
                                    rosterSize: effectiveRoster,
                                    isPrivate: editIsPrivate,
                                    pitcherSlots: editPitcherSlots,
                                    batterSlots: editBatterSlots,
                                    nflQB: editNflQB,
                                    nflRB: editNflRB,
                                    nflWR: editNflWR,
                                    nflTE: editNflTE,
                                    nflFLEX: editNflFLEX,
                                    nflSFLEX: editNflSFLEX,
                                    nbaPG: lineupEditable ? (isNBA ? editNbaPG : isNHL ? editNhlC : nil) : nil,
                                    nbaSG: lineupEditable ? (isNBA ? editNbaSG : isNHL ? editNhlW : nil) : nil,
                                    nbaSF: lineupEditable ? (isNBA ? editNbaSF : isNHL ? editNhlD : nil) : nil,
                                    nbaPF: lineupEditable ? (isNBA ? editNbaPF : isNHL ? editNhlG : nil) : nil,
                                    nbaC: lineupEditable ? (isNBA ? editNbaC : isNHL ? 0 : nil) : nil,
                                    nbaFLEX: lineupEditable ? (isNBA ? editNbaFLEX : isNHL ? editNhlFLEX : nil) : nil,
                                    eplGK: league.sport == "EPL" ? editEplGK : nil,
                                    eplDEF: league.sport == "EPL" ? editEplDEF : nil,
                                    eplMID: league.sport == "EPL" ? editEplMID : nil,
                                    eplFWD: league.sport == "EPL" ? editEplFWD : nil,
                                    eplFLEX: league.sport == "EPL" ? editEplFLEX : nil,
                                    entryFee: league.status == "open" ? editEntryFee : nil,
                                    pickTimerSeconds: league.status == "open" ? editPickTimer : nil,
                                    cfbPool: (league.sport == "CFB" && league.status == "open") ? editCfbPool : nil
                                )
                                // Persist the draft schedule only when it changed.
                                let newSchedule: Date? = editScheduleDraft ? editDraftDate : nil
                                if league.status == "open", newSchedule != league.draftStartTime {
                                    await viewModel.setDraftStartTime(leagueID: leagueID, date: newSchedule)
                                }
                                isSavingSettings = false
                                onDismiss()
                            }
                        } label: {
                            Text("Save Changes")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(brandPurple)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .disabled(editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSavingSettings)

                        if canDeleteLeague {
                            deleteLeagueButton
                        }

                        Button {
                            Haptics.light()
                            onDismiss()
                        } label: {
                            Text("Cancel")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.chip)
                                .foregroundStyle(.primary)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("League Settings")
            .navigationBarTitleDisplayMode(.inline)
            .alert("Delete League?", isPresented: $showDeleteConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete", role: .destructive) {
                    Haptics.medium()
                    isDeletingLeague = true
                    Task {
                        let ok = await viewModel.deleteLeague(league)
                        isDeletingLeague = false
                        if ok { onDismiss() }
                    }
                }
            } message: {
                Text("This will permanently remove \"\(league.title)\". Since no one else has joined yet, you can safely delete it.")
            }
        }
    }

    @ViewBuilder
    private func nflLineupConfigStepper(label: String, value: Binding<Int>, range: ClosedRange<Int>, editable: Bool) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            if editable {
                Stepper("\(value.wrappedValue)", value: value, in: range)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: 140)
            } else {
                Text("\(value.wrappedValue)")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    @ViewBuilder
    private var deleteLeagueButton: some View {
        Button(role: .destructive) {
            Haptics.medium()
            showDeleteConfirmation = true
        } label: {
            HStack(spacing: 6) {
                if isDeletingLeague {
                    ProgressView().tint(.red)
                } else {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.semibold))
                }
                Text(isDeletingLeague ? "Deleting…" : "Delete League")
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.red.opacity(0.10))
            .foregroundStyle(.red)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .disabled(isDeletingLeague)
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
        }
    }
}


// MARK: - Pre-Draft Player Rankings Sheet

/// Top-200 player board for people waiting in the lobby. NFL and NBA rank
/// by projected fantasy points for the games left this season (or by
/// season average); other sports keep the draft room's projection order.
private struct BestBallRankingsSheet: View {
    @Bindable var viewModel: BestBallViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var detailPlayer: BBPlayerRef? = nil
    @State private var sortMode: SortMode = .restOfSeason
    @State private var positionFilter = "All"
    @State private var stats: BestBallRankingStats.Table?
    @State private var statsLoaded = false

    private enum SortMode: String, CaseIterable { case restOfSeason = "Rest of Season", seasonAvg = "Season Avg" }

    private var brandPurple: Color { Color(red: 0.48, green: 0.23, blue: 0.93) }
    private var sport: String { viewModel.currentLeague?.sport ?? "" }
    private var hasStats: Bool { stats != nil }

    private var positions: [String] {
        let set = Set(viewModel.availablePlayers.flatMap { BestBallLineupConfig.positionParts($0.position.uppercased()) }.filter { !$0.isEmpty })
        let preferred = ["QB", "RB", "WR", "TE", "K", "PG", "SG", "SF", "PF", "C", "G", "F", "GK", "DEF", "MID", "FWD", "SP", "RP", "1B", "2B", "3B", "SS", "OF", "W", "D"]
        return ["All"] + preferred.filter { set.contains($0) } + set.subtracting(preferred).sorted()
    }

    /// The board order, numbered before any search or position filter so a
    /// filtered row keeps its overall rank.
    private var board: [(rank: Int, player: BestBallPlayer, line: BestBallRankingStats.Line?)] {
        var pool = viewModel.availablePlayers.map { (player: $0, line: stats?.line(for: $0)) }
        if let _ = stats {
            switch sortMode {
            case .restOfSeason:
                pool.sort { ($0.line?.rosPoints ?? -1, $0.player.projectedPoints) > ($1.line?.rosPoints ?? -1, $1.player.projectedPoints) }
            case .seasonAvg:
                // Two games minimum so a one-game spike doesn't top the board.
                func key(_ l: BestBallRankingStats.Line?) -> Double {
                    guard let l, let avg = l.avgPoints, l.gamesPlayed >= 2 else { return -1 }
                    return avg
                }
                pool.sort { (key($0.line), $0.line?.rosPoints ?? 0) > (key($1.line), $1.line?.rosPoints ?? 0) }
            }
        } else if sport == "NFL" {
            let use2QB = (viewModel.currentLeague?.nflSflexStarters ?? 0) > 0
            pool.sort { a, b in
                let aADP = (use2QB ? a.player.adp2QB : a.player.adpPPR) ?? 999
                let bADP = (use2QB ? b.player.adp2QB : b.player.adpPPR) ?? 999
                if aADP != bADP { return aADP < bADP }
                return a.player.projectedPoints > b.player.projectedPoints
            }
        } else {
            pool.sort { $0.player.projectedPoints > $1.player.projectedPoints }
        }
        return pool.prefix(200).enumerated().map { (rank: $0.offset + 1, player: $0.element.player, line: $0.element.line) }
    }

    private var rows: [(rank: Int, player: BestBallPlayer, line: BestBallRankingStats.Line?)] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return board.filter { row in
            guard positionFilter == "All" || BestBallLineupConfig.matchesFilter(row.player.position, positionFilter, sport: sport) else { return false }
            return q.isEmpty || row.player.name.lowercased().contains(q) || row.player.team.lowercased().contains(q)
        }
    }

    private var valueHeader: String {
        guard hasStats else { return "SEASON PROJ" }
        return sortMode == .restOfSeason ? "PROJ LEFT" : "PTS / GAME"
    }

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.availablePlayers.isEmpty || (BestBallRankingStats.supports(sport) && !statsLoaded) {
                    ProgressView("Loading rankings…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(rows, id: \.player.id) { row in
                                Button {
                                    detailPlayer = BBPlayerRef(playerID: row.player.id, name: row.player.name, team: row.player.team, position: row.player.position)
                                } label: {
                                    playerRow(row)
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            header
                        }
                    }
                    .listStyle(.plain)
                    .searchable(text: $searchText, prompt: "Search players or teams")
                    .sheet(item: $detailPlayer) { ref in
                        BestBallPlayerDetailSheet(viewModel: viewModel, player: ref)
                    }
                }
            }
            .navigationTitle("Player Rankings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                async let players: () = viewModel.loadPlayerRankingsIfNeeded()
                if BestBallRankingStats.supports(sport) {
                    stats = await BestBallRankingStats.fetch(sport: sport)
                }
                statsLoaded = true
                await players
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            if hasStats {
                Picker("Sort", selection: $sortMode) {
                    ForEach(SortMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if positions.count > 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(positions, id: \.self) { pos in
                            Button {
                                positionFilter = pos
                            } label: {
                                Text(pos)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(positionFilter == pos ? brandPurple : Color.chip)
                                    .foregroundStyle(positionFilter == pos ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack {
                Text("PLAYER")
                Spacer()
                Text(valueHeader)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.leading, 40)
        }
        .padding(.vertical, 6)
        .textCase(nil)
    }

    private func playerRow(_ row: (rank: Int, player: BestBallPlayer, line: BestBallRankingStats.Line?)) -> some View {
        let player = row.player
        let (value, detail): (String, String?) = {
            guard hasStats else {
                return (String(format: "%.0f", BestBallSeasonHelper.seasonProjection(player.projectedPoints, sport: player.sport)), nil)
            }
            guard let line = row.line else { return ("–", nil) }
            switch sortMode {
            case .restOfSeason:
                let perGame = line.rosGames > 0 ? line.rosPoints / Double(line.rosGames) : 0
                return (String(format: "%.0f", line.rosPoints),
                        line.rosGames > 0 ? String(format: "%.1f × %d G", perGame, line.rosGames) : "No games left")
            case .seasonAvg:
                guard let avg = line.avgPoints else { return ("–", "No games yet") }
                return (String(format: "%.1f", avg), "\(line.gamesPlayed) G")
            }
        }()
        return HStack(spacing: 10) {
            Text("\(row.rank)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(player.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("\(player.team) · \(player.position)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(brandPurple)
                if let detail {
                    Text(detail)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }
}


// MARK: - League leaders

/// Season points leaderboard for every player in the league's pool —
/// who has the most fantasy points, how many, and which team owns them
/// (or "Free Agent"). Tap a name for the game log.
struct BestBallLeadersView: View {
    @Bindable var viewModel: BestBallViewModel
    let leagueID: String

    private enum Scope: String, CaseIterable { case all = "All", freeAgents = "Free Agents", mine = "My Team" }
    @State private var scope: Scope = .all
    @State private var positionFilter: String = "All"
    @State private var searchText: String = ""
    @State private var detailPlayer: BBPlayerRef? = nil

    private var brandPurple: Color { Color(red: 0.48, green: 0.23, blue: 0.93) }
    private var isDingers: Bool { viewModel.currentLeague?.isDingersOnly == true }

    private var positions: [String] {
        // Combo positions ("PF/C") contribute each part as its own pill.
        let set = Set(viewModel.leagueLeaders.flatMap { BestBallLineupConfig.positionParts($0.position.uppercased()) }.filter { !$0.isEmpty })
        let preferred = ["QB", "RB", "WR", "TE", "GK", "DEF", "MID", "FWD", "SP", "PG", "SG", "SF", "PF", "C", "1B", "2B", "3B", "SS", "OF"]
        let ordered = preferred.filter { set.contains($0) } + set.subtracting(preferred).sorted()
        return ["All"] + ordered
    }

    /// Rows paired with their overall rank so a search or filter keeps
    /// each player's true league rank instead of renumbering from 1.
    private var rows: [(rank: Int, row: BestBallViewModel.LeagueLeader)] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return viewModel.leagueLeaders.enumerated().compactMap { index, row in
            switch scope {
            case .all: break
            case .freeAgents: if row.ownerMemberID != nil { return nil }
            case .mine: if row.ownerMemberID != viewModel.myMemberID { return nil }
            }
            guard positionFilter == "All"
                    || BestBallLineupConfig.matchesFilter(row.position, positionFilter, sport: viewModel.currentLeague?.sport ?? "") else { return nil }
            if !query.isEmpty {
                let haystack = "\(row.name) \(row.team) \(row.ownerName ?? "")".lowercased()
                guard haystack.contains(query) else { return nil }
            }
            return (index + 1, row)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Search player, team, or owner", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.card)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    HStack(spacing: 8) {
                        ForEach(Scope.allCases, id: \.self) { s in
                            pill(s.rawValue, selected: scope == s) { scope = s }
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(positions, id: \.self) { p in
                                pill(p, selected: positionFilter == p) { positionFilter = p }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                VStack(spacing: 0) {
                    HStack {
                        Text("League Leaders")
                            .font(.headline)
                        Spacer()
                        if viewModel.leadersThroughWeek > 0 {
                            Text("Through Week \(viewModel.leadersThroughWeek)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    HStack(spacing: 0) {
                        Text("#").frame(width: 30, alignment: .leading)
                        Text("PLAYER").frame(maxWidth: .infinity, alignment: .leading)
                        Text("OWNER").frame(width: 96, alignment: .leading)
                        Text(isDingers ? "HR" : "PTS").frame(width: 56, alignment: .trailing)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)

                    if viewModel.isLoadingLeaders && viewModel.leagueLeaders.isEmpty {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("Scoring every player in the pool…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else if rows.isEmpty {
                        Text(viewModel.leagueLeaders.isEmpty ? "No games scored yet this season." : "No players match this filter.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.row.id) { index, item in
                            leaderRow(rank: item.rank, row: item.row)
                            if index < rows.count - 1 {
                                Divider().padding(.leading, 46)
                            }
                        }
                    }
                }
                .background(Color.card)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Color(.systemGroupedBackground))
        .sheet(item: $detailPlayer) { ref in
            BestBallPlayerDetailSheet(viewModel: viewModel, player: ref)
        }
        .task(id: leagueID) {
            await viewModel.loadLeagueLeaders(leagueID: leagueID)
        }
        .pullToRefresh {
            await viewModel.loadLeagueLeaders(leagueID: leagueID, force: true)
        }
        .onChange(of: viewModel.leagueLeaders) { _, _ in
            // A position that no longer exists in the list falls back to All.
            if !positions.contains(positionFilter) { positionFilter = "All" }
        }
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? brandPurple : Color(.systemGray5))
                .foregroundStyle(selected ? .white : .secondary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func leaderRow(rank: Int, row: BestBallViewModel.LeagueLeader) -> some View {
        let isMine = row.ownerMemberID != nil && row.ownerMemberID == viewModel.myMemberID
        return HStack(spacing: 0) {
            Text("\(rank)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(rank <= 3 ? brandPurple : .secondary)
                .frame(width: 30, alignment: .leading)

            Button {
                detailPlayer = BBPlayerRef(playerID: row.id, name: row.name, team: row.team, position: row.position)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text([row.team, row.position].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Text(row.ownerName ?? "Free Agent")
                .font(.caption.weight(row.ownerName == nil ? .semibold : .regular))
                .foregroundStyle(row.ownerName == nil ? Color.green : (isMine ? brandPurple : Color.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 96, alignment: .leading)

            Text(isDingers ? String(Int(row.points)) : String(format: "%.1f", row.points))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(brandPurple)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(isMine ? brandPurple.opacity(0.06) : Color.clear)
    }
}


// MARK: - Payouts card

/// Prize breakdown for a paid league: pot = entry × members, split
/// 50/30/20% (six or more teams) or 75/25% (smaller). Shown from the
/// entry-fee pill on the league screen and under the fee picker when
/// creating a league.
struct BestBallPayoutsCard: View {
    let fee: Int
    let members: Int
    var isProjected: Bool = false

    private var brandPurple: Color { Color(red: 0.48, green: 0.23, blue: 0.93) }

    private func fmt(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    var body: some View {
        let prizes = BestBallViewModel.bestBallPrizes(fee: fee, members: members)
        let pot = fee * members
        let labels = ["1st", "2nd", "3rd"]
        let shares = members >= 6 ? ["50%", "30%", "20%"] : ["75%", "25%"]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "trophy.fill")
                    .foregroundStyle(.yellow)
                Text("Season Payouts")
                    .font(.headline)
            }
            if fee <= 0 {
                Text("Free league — no RR at stake.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(fmt(fee)) RR × \(members) teams = \(fmt(pot)) RR pot\(isProjected ? " at full size" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                VStack(spacing: 6) {
                    ForEach(Array(prizes.enumerated()), id: \.offset) { i, prize in
                        HStack {
                            Text(labels[i])
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 34, alignment: .leading)
                            Text(shares[i])
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("+\(fmt(prize)) RR")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(brandPurple)
                        }
                    }
                }
                Text("Entry is charged when the draft starts and settles on the leaderboard when the season ends, together with any prize.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}


/// League rules at a glance: starting lineup by position, roster/bench size,
/// and the sport's scoring formula — what members otherwise had to dig into
/// the commish settings (or ask) to find out.
struct BestBallLeagueInfoSheet: View {
    let league: BestBallLeague
    @Environment(\.dismiss) private var dismiss

    private var lineup: (starters: Int, constraints: [BestBallPositionRequirement]) {
        BestBallLineupConfig.requirements(for: league)
    }

    /// "FLEX (RB/WR/TE)" for slots that take more than one position.
    private func slotLabel(_ req: BestBallPositionRequirement) -> String {
        guard req.eligible.count > 1, req.label.contains("FLEX") || req.label == "UTIL" else { return req.label }
        let order = ["QB", "RB", "WR", "TE", "PG", "SG", "SF", "PF", "G", "F", "C", "W", "D", "GK", "DEF", "MID", "FWD"]
        let names = req.eligible.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
        return "\(req.label) (\(names.joined(separator: "/")))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Starting Lineup") {
                    ForEach(Array(lineup.constraints.enumerated()), id: \.offset) { _, req in
                        HStack {
                            Text(slotLabel(req))
                            Spacer()
                            Text("\(req.count)").fontWeight(.semibold)
                        }
                    }
                    HStack {
                        Text("Total starters").fontWeight(.semibold)
                        Spacer()
                        Text("\(lineup.starters)").fontWeight(.bold)
                    }
                }
                Section {
                    HStack { Text("Roster size"); Spacer(); Text("\(league.rosterSize)") }
                    HStack { Text("Bench"); Spacer(); Text("\(max(0, league.rosterSize - lineup.starters))") }
                    HStack { Text("Teams"); Spacer(); Text("\(league.maxMembers)") }
                    if league.sport == "CFB", let pool = league.cfbPool, pool != "all" {
                        HStack { Text("Player pool"); Spacer(); Text(pool.uppercased()) }
                    }
                } header: {
                    Text("Roster")
                } footer: {
                    Text("Best ball: your highest-scoring eligible players fill the lineup automatically each week — no setting lineups.")
                }
                Section("Scoring") {
                    Text(BestBallLineupConfig.scoringDescription(for: league.sport, scoringMode: league.scoringMode, dk: league.usesDKScoring))
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("League Rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
