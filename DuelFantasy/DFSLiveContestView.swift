import SwiftUI

/// Accounts that see admin tools (re-grade, delete, exclude). Matched by
/// email or, for accounts whose email the app doesn't know, by user id.
enum AdminAccess {
    static let emails: Set<String> = ["shalem93@gmail.com", "sam@builderlabs.co"]
    /// Sam.i.am (Samuel's second account).
    static let userIDs: Set<String> = ["d864eaba-a1e8-49ea-a23b-b4d8b988e823"]

    static func isAdmin(email: String, userID: String?) -> Bool {
        emails.contains(email.lowercased()) || userID.map(userIDs.contains) == true
    }
}

/// Live and archived CFB entries share the same eight-row draft grid.
/// Locked legacy picks that don't fit are still accessible and still score.
struct CFBRosterRows<Content: View>: View {
    let layout: CFBRosterSlots.Layout
    let points: (Int) -> Double
    @ViewBuilder let playerRow: (Int, String) -> Content
    @State private var showAdditional = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(layout.slots.indices, id: \.self) { offset in
                let row = layout.slots[offset]
                if offset > 0 { Divider().padding(.leading, 45) }
                if let index = row.index {
                    playerRow(index, row.slot)
                } else {
                    HStack(spacing: 9) {
                        Text(row.slot)
                            .font(.caption2.weight(.heavy))
                            .frame(width: 36, height: 23)
                            .background(Color.chip, in: RoundedRectangle(cornerRadius: 6))
                        Text("Unfilled").font(.caption.weight(.medium))
                        Spacer()
                        Text("—").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
            }
            if !layout.additional.isEmpty {
                Divider()
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showAdditional.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.stack").foregroundStyle(DuelStyle.purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(layout.additional.count == 1 ? "1 additional pick" : "\(layout.additional.count) additional picks")
                                .font(.caption.weight(.semibold))
                            Text("Included in total").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        let subtotal = layout.additional.reduce(0.0) { $0 + points($1.index) }
                        Text(String(format: "%.1f FPTS", subtotal))
                            .font(.caption.weight(.bold).monospacedDigit())
                        Image(systemName: showAdditional ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold)).foregroundStyle(DuelStyle.purple)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showAdditional ? "Expanded" : "Collapsed")
                if showAdditional {
                    ForEach(layout.additional, id: \.index) { pick in
                        Divider().padding(.leading, 45)
                        playerRow(pick.index, pick.slot)
                    }
                }
            }
        }
    }
}

struct DFSLiveContestView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Bindable var viewModel: DFSViewModel
    /// Optional expected tournament ID. When provided, the view shows the
    /// shimmer placeholder until `viewModel.activeTournamentID` matches it,
    /// preventing the brief flash of the PREVIOUS tournament's data on
    /// navigation. Callers that pass nil get the legacy behavior.
    var expectedTournamentID: String? = nil
    var expectedLineupNumber: Int? = nil
    @State private var showLateSwap = false
    @State private var showOptimalLineup = false
    /// Player whose game-log sheet is open (tap a name in any lineup row).
    @State private var inspectedPlayer: DFSPlayer? = nil
    /// Basketball box-score page in expanded lineups: 0 = PTS…BLK,
    /// 1 = 3PM TO DD TD.
    @State private var hoopsStatPage = 0
    @State private var isRegeneratingBots = false
    @State private var showRegenConfirm = false

    private var brandPurple: Color {
        DuelStyle.purple
    }

    /// Admin accounts that may force-regenerate a live contest's bot field.
    private var isAdmin: Bool {
        AdminAccess.isAdmin(email: viewModel.userEmail, userID: viewModel.userID)
    }

    private var isPGA: Bool {
        viewModel.sport == "PGA"
    }

    /// True iff at least one of the contest's games was reported by ESPN
    /// as postponed/suspended/canceled. Used to surface a "PPD" badge and
    /// a "PUSH" status pill instead of stranding the contest in shimmer.
    private var isPostponed: Bool {
        guard !viewModel.liveGameInfo.isEmpty else { return false }
        return viewModel.liveGameInfo.values.contains(where: { $0.isPostponed })
    }

    private var allGamesFinal: Bool {
        guard let tournament = viewModel.tournament else { return false }
        // Check if already settled locally
        if viewModel.settledTournaments.contains(tournament.id) { return true }
        // PGA requires 3-day guard and round 4 check
        if isPGA {
            let daysSinceLock = Date().timeIntervalSince(viewModel.lockTime) / (24 * 3600)
            guard daysSinceLock >= 3.0 else { return false }
            let reportedRound = viewModel.liveGameInfo.values.first?.period ?? 1
            guard reportedRound >= 4 else { return false }
        }
        // Also check if live game info shows all games finished
        if !viewModel.liveGameInfo.isEmpty {
            let gamesFinal = viewModel.liveGameInfo.values.allSatisfy { $0.state == "post" }
            if gamesFinal { return true }
        }
        // Check if history has a non-zero RR delta (was settled on another device/session)
        let historyMatch = viewModel.dfsHistory.first(where: { $0.tournamentId == tournament.id })
        if let match = historyMatch, match.rrDelta != 0 { return true }
        return false
    }

    /// True iff the data backing this view is fully resolved. When false we
    /// render a single clean shimmer placeholder instead of partial state
    /// (raw IDs, "1 entries", "your lineup is locked in" pre-pitch, etc.).
    /// If `expectedTournamentID` was provided at construction, the view also
    /// requires the active tournament to match — otherwise we'd briefly show
    /// the previous tournament's data on navigation between contests.
    private var isReady: Bool {
        guard let tid = viewModel.activeTournamentID else { return false }
        if let expected = expectedTournamentID, expected != tid { return false }
        if let expectedLN = expectedLineupNumber, expectedLN != viewModel.activeLineupNumber { return false }
        // The active tournament can be right while the FIELD still belongs to
        // the contest we came from (main slate → single game). Shimmer until
        // refreshLive replaces it rather than showing a foreign leaderboard.
        guard viewModel.fieldMatchesActiveTournament else { return false }
        return viewModel.isTournamentReady(tid)
    }

    var body: some View {
        if let result = viewModel.dfsHistory.first(where: {
            $0.tournamentId == (expectedTournamentID ?? viewModel.activeTournamentID)
                && ($0.lineupNumber ?? 1) == (expectedLineupNumber ?? viewModel.activeLineupNumber)
        }) {
            // Recovery may finish while this screen is still loading. Show
            // the completed standings instead of leaving a rotated pool's
            // readiness check in a permanent shimmer.
            DFSPastStandingsView(viewModel: viewModel, result: result)
        } else {
            liveContent
        }
    }

    private var liveContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if isReady {
                    liveStatusHeader
                    if let error = viewModel.error {
                        errorBanner(error)
                    }
                    if viewModel.supportsLateSwap && viewModel.allowsLineupEditing
                        && viewModel.currentUserEntry != nil {
                        lateSwapBanner
                    }
                    yourLineupCard
                    leaderboardSection
                    if !isPGA {
                        gamesStatusSection
                    }
                    if isAdmin {
                        adminRegenButton
                    }
                } else {
                    shimmerPlaceholder
                    if let error = viewModel.error {
                        errorBanner(error)
                        Button("Try again") {
                            Task {
                                await viewModel.openContest(tournamentID: expectedTournamentID, lineupNumber: expectedLineupNumber)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DuelStyle.purple)
                    }
                }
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
        // Trigger an immediate refresh on view appearance so the user doesn't
        // have to wait up to 35s for the parent polling cycle to publish their rank.
        // Ensure the slate (player pool) is loaded first — landing here with an
        // empty pool (e.g. a synthetic/instance tournament after a cold start
        // where the fetch never completed) would otherwise sit in shimmer with
        // nothing triggering a load.
        .task(id: "\(expectedTournamentID ?? "active")|\(expectedLineupNumber ?? 1)") {
            await viewModel.openContest(tournamentID: expectedTournamentID, lineupNumber: expectedLineupNumber)
        }
        .sheet(item: $inspectedPlayer) { player in
            DFSPlayerDetailView(player: player, isSelected: false, showsToggle: false,
                                contestStats: viewModel.livePlayerStats[player.id]) {}
        }
        .sheet(isPresented: $showOptimalLineup) {
            if let id = expectedTournamentID ?? viewModel.tournament?.id {
                DFSOptimalLineupSheet(viewModel: viewModel, tournamentID: id,
                                      fieldOwnership: viewModel.fieldMatchesActiveTournament ? ownershipByPlayerID : nil)
                    .id(id)
            }
        }
        .sheet(isPresented: $showLateSwap) {
            NavigationStack {
                DFSLineupBuilderView(viewModel: viewModel)
                    .navigationTitle("Late Swap")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Cancel") {
                                viewModel.editingLineupNumber = nil
                                showLateSwap = false
                            }
                        }
                    }
            }
        }
        .confirmationDialog(
            "Regenerate bot field? (admin)",
            isPresented: $showRegenConfirm,
            titleVisibility: .visible
        ) {
            Button("Regenerate Bots", role: .destructive) {
                Task {
                    isRegeneratingBots = true
                    await viewModel.adminRegenerateBotField()
                    isRegeneratingBots = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Re-rolls every bot in this contest with the current logic and reshuffles the live leaderboard for ALL entrants. Best run while some games are still pre-game.")
        }
    }

    // MARK: - Admin: Regenerate Bots

    private var adminRegenButton: some View {
        Button {
            showRegenConfirm = true
        } label: {
            HStack(spacing: 8) {
                if isRegeneratingBots {
                    ProgressView().tint(.orange)
                } else {
                    Image(systemName: "arrow.clockwise.circle")
                }
                Text(isRegeneratingBots ? "Regenerating bots…" : "Regenerate Bots (admin)")
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(.orange)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.4), lineWidth: 1)
            )
        }
        .disabled(isRegeneratingBots)
    }

    // MARK: - Late Swap Banner

    private var lateSwapBanner: some View {
        Button {
            viewModel.startLateSwap(lineupNumber: viewModel.activeLineupNumber)
            showLateSwap = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.headline)
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Late Swap available")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("Edit any spot whose game hasn't started yet")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(14)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.48, green: 0.23, blue: 0.93), Color(red: 0.30, green: 0.15, blue: 0.70)],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Live Status Header

    private var liveStatusHeader: some View {
        VStack(spacing: 14) {
            HStack {
                if isPostponed {
                    HStack(spacing: 6) {
                        Image(systemName: "cloud.rain.fill")
                            .foregroundStyle(.white)
                        Text("PPD")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                } else if allGamesFinal {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.white)
                        Text("FINAL")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("LIVE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                if let tournament = viewModel.tournament {
                    let badge: String = {
                        let prefix: String
                        switch tournament.tournamentType {
                        case .singleGame: prefix = "SG "
                        case .evening:
                            switch DFSTournamentType.windowLabel(for: tournament.id) {
                            case "Afternoon Only": prefix = "AFT "
                            case "Night Only": prefix = "NIGHT "
                            default: prefix = "EVE "
                            }
                        case .main: prefix = ""
                        }
                        switch tournament.entryCount {
                        case 2: return "\(prefix)H2H"
                        case 3: return "\(prefix)3-MAN"
                        case 5: return "\(prefix)5-MAN WTA"
                        case 10: return "\(prefix)10-MAN"
                        default: return "\(prefix)\(tournament.entryCount)"
                        }
                    }()
                    Text(badge)
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.12))
                        .foregroundStyle(DuelStyle.lime)
                        .clipShape(Capsule())
                }

            }
            Text(viewModel.tournament?.title ?? "")
                .font(.duelDisplay(26)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let tournament = viewModel.tournament, let game = viewModel.gameSummary(for: tournament) {
                DFSGameScoreboard(summary: game, isHero: true)
            }

            // PGA round indicators (R1-R4)
            if isPGA {
                HStack(spacing: 8) {
                    ForEach(1...4, id: \.self) { round in
                        let current = viewModel.currentRound
                        let isComplete = round < current || (round == current && allGamesFinal)
                        let isActive = round == current && !allGamesFinal
                        HStack(spacing: 3) {
                            Circle()
                                .fill(isComplete ? Color.green : (isActive ? Color.red : Color.gray.opacity(0.4)))
                                .frame(width: 6, height: 6)
                            Text("R\(round)")
                                .font(.caption2.weight(isActive ? .bold : .medium))
                                .foregroundStyle(isActive ? .white : .white.opacity(0.6))
                        }
                    }
                    Spacer()
                    if !viewModel.venueName.isEmpty {
                        Text(viewModel.venueName)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
            }

            if let result = viewModel.latestResult {
                // Compute user's live total from actual live player points only (no projections)
                let sgMode = viewModel.tournament?.isSingleGame == true
                let userLiveTotal = viewModel.selectedPlayers.enumerated().reduce(0.0) { sum, pair in
                    let pts = viewModel.livePlayerPoints[pair.element.id] ?? 0.0
                    return sum + ((sgMode && pair.offset == 0) ? pts * 1.5 : pts)
                }
                let displayTotal = viewModel.livePlayerPoints.isEmpty ? result.lineupPoints : userLiveTotal

                // Compute rank LIVE against the loaded leaderboard so it
                // matches the score we're displaying. `result.rank` is
                // tied to whatever lineup `latestResult` was built for —
                // when the user switches between their multiple lineups
                // (or when an earlier lineup's history record is still
                // cached), `result.rank` and `displayTotal` can come from
                // different lineups, producing "#1 of 2" alongside the
                // worse lineup's 12.0 FPTS while the actual rank should
                // be #2. Falling back to result.rank only when the live
                // leaderboard hasn't loaded yet.
                let displayRank: Int = {
                    if !viewModel.leaderboardEntries.isEmpty {
                        let higher = viewModel.leaderboardEntries.filter { $0.points > displayTotal }.count
                        return higher + 1
                    }
                    return result.rank
                }()

                // Time remaining for user's entry
                let userTime = viewModel.timeRemainingSummary(playerIDs: viewModel.currentUserEntry?.lineupPlayerIDs
                    ?? viewModel.selectedPlayers.map(\.id))
                let userTimeLabel = userTime.text

                let fieldReady = DFSViewModel.rankIsMeaningful(
                    viewModel.leaderboardEntries, userTotal: displayTotal,
                    entryCount: viewModel.tournament?.entryCount ?? result.totalEntries)
                let metricLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                metricLayout {
                    DFSScoreMetric(title: "Rank", value: fieldReady ? "#\(displayRank)" : "—",
                                   detail: fieldReady ? "of \((viewModel.tournament?.entryCount ?? result.totalEntries).formatted())" : "Loading field")
                    DFSScoreMetric(title: allGamesFinal ? "Score" : "Live score", value: String(format: "%.1f", displayTotal),
                                   detail: "FPTS", color: DuelStyle.lime)
                    if !allGamesFinal, !isPostponed, let remaining = userTime.remaining, remaining.fractionRemaining != nil {
                        DFSRemainingTimeMetric(total: remaining)
                    } else {
                        DFSScoreMetric(title: allGamesFinal ? "Result" : "Status",
                                       value: isPostponed ? "PUSH" : (allGamesFinal ? "\(result.rrDelta >= 0 ? "+" : "")\(result.rrDelta)" : (userTimeLabel.isEmpty ? "—" : userTimeLabel)),
                                       detail: isPostponed ? "RR ±0" : (allGamesFinal ? "RR change" : "Remaining"),
                                       color: allGamesFinal && result.rrDelta < 0 ? Color(red: 1, green: 0.65, blue: 0.7) : .white)
                    }
                }
            } else if viewModel.currentUserEntry != nil {
                VStack(spacing: 8) {
                    Text("Your lineup is locked in")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                    Text("Scoring in progress...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else {
                Text("You haven't entered this contest")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(DuelHeroBackground())
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    // MARK: - Your Lineup Card

    @State private var showLineupDetail = true

    private var yourLineupCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showLineupDetail.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.rectangle.stack.fill").foregroundStyle(brandPurple)
                    Text("Your lineup").font(.headline.weight(.bold)).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: showLineupDetail ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }.frame(minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(showLineupDetail ? "Collapse player details" : "Expand player details")
            .padding(.bottom, 8)

            let lineup = viewModel.liveSelectedLineup
            let singleGame = viewModel.tournament?.isSingleGame == true
            if showLineupDetail {
                if isBasketball { scoreboardStatsPicker }
                ForEach(Array(lineup.enumerated()), id: \.element.player.id) { index, row in
                    scoreboardPlayerRow(row.player, slot: row.slot, isMVP: singleGame && index == 0)
                    if index < lineup.count - 1 { Divider().padding(.leading, isPGA ? 0 : 48) }
                }
                let total = lineup.enumerated().reduce(0.0) { sum, pair in
                    sum + (viewModel.livePlayerPoints[pair.element.player.id] ?? 0) * (singleGame && pair.offset == 0 ? 1.5 : 1)
                }
                let salary = lineup.enumerated().reduce(0) { sum, pair in
                    sum + Int(Double(pair.element.player.salary) * (singleGame && pair.offset == 0 ? 1.5 : 1))
                }
                HStack {
                    Text("$\(viewModel.formatSalary(min(salary, viewModel.tournament?.salaryCap ?? 50000))) salary")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f FPTS", total)).font(.subheadline.weight(.heavy).monospacedDigit()).foregroundStyle(brandPurple)
                }
                .padding(.top, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(lineup.enumerated()), id: \.element.player.id) { index, row in
                            let player = row.player
                            let mvp = singleGame && index == 0
                            let game = viewModel.gameSummary(for: player)
                            let stats = viewModel.livePlayerStats[player.id]
                            let started = game?.state == "in" || game?.state == "post" || stats != nil || viewModel.isPlayerLocked(player)
                            let points = (started ? (viewModel.livePlayerPoints[player.id] ?? 0) : player.projectedPoints) * (mvp ? 1.5 : 1)
                            Button { inspectedPlayer = player } label: {
                                DFSCollapsedLineupPlayerCard(playerID: player.id, name: player.name, team: player.team,
                                    position: player.position, slot: row.slot, points: points, isProjected: !started, isMVP: mvp,
                                    game: game, fallbackStatus: stats?.gameStatus)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.top, 6).padding(.bottom, 2)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
    }

    private var isBasketball: Bool { ["NBA", "WNBA", "NCAAM"].contains(viewModel.sport) }

    private var scoreboardStatsPicker: some View {
        HStack {
            Text("BOX SCORE").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("PTS · REB · AST · STL · BLK") { hoopsStatPage = 0 }
                Button("3PM · TO · Bonuses") { hoopsStatPage = 1 }
            } label: {
                HStack(spacing: 5) {
                    Text(hoopsStatPage == 0 ? "Box score" : "3PM · TO · Bonuses")
                    Image(systemName: "chevron.down")
                }.font(.caption.weight(.semibold)).foregroundStyle(brandPurple).frame(minHeight: 44)
            }
            .accessibilityLabel("Choose box score statistics")
        }
    }

    private func scoreboardPlayerRow(_ player: DFSPlayer, slot: String, isMVP: Bool, hidden: Bool = false) -> some View {
        let stats = viewModel.livePlayerStats[player.id]
        let gameID = player.gameID ?? stats?.gameID
        let state = gameID.flatMap { viewModel.liveGameInfo[$0]?.state } ?? "pre"
        let started = state == "in" || state == "post" || stats != nil || viewModel.isPlayerLocked(player)
        let rawPoints = viewModel.livePlayerPoints[player.id] ?? (started ? 0 : player.projectedPoints)
        let points = rawPoints * (isMVP ? 1.5 : 1)
        let rawName = player.name == player.id || player.name.isEmpty
        let name = rawName ? "Loading…" : player.name
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                if hidden {
                    Image(systemName: "lock.fill").font(.subheadline).foregroundStyle(.secondary)
                        .frame(width: 36, height: 36).background(Color.chip, in: RoundedRectangle(cornerRadius: 10))
                } else {
                    PlayerPortrait(playerID: player.id, name: name, team: player.team, position: player.position, size: 36)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        if !hidden && !rawName { inspectedPlayer = player }
                    } label: {
                        HStack(spacing: 4) {
                            Text(hidden ? "Reserved" : name)
                                .font(isPGA ? .body.weight(.semibold) : .subheadline.weight(.semibold)).foregroundStyle(hidden ? .secondary : .primary)
                                .lineLimit(isPGA ? nil : 1)
                            if !hidden && isPGA { DFSGolfStatusBadge(stats: stats) }
                            if !hidden && isSoccer && player.isConfirmedActive {
                                Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(hidden || rawName)
                    if isPGA && !hidden {
                        DFSGolfPlayerMetadata(salary: player.salary > 0 ? Int(Double(player.salary) * (isMVP ? 1.5 : 1)) : nil,
                            ownership: viewModel.isPlayerLocked(player) ? ownershipByPlayerID[player.id] : nil)
                    } else {
                        DFSOwnershipMetadata(ownership: hidden || !viewModel.isPlayerLocked(player) ? nil : ownershipByPlayerID[player.id]) {
                            Text(isMVP ? "MVP" : slot)
                                .font(.system(size: 9, weight: .heavy)).foregroundStyle(isMVP ? DuelStyle.ink : brandPurple)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(isMVP ? DuelStyle.lime : brandPurple.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                            if hidden {
                                Text("Hidden until game starts").font(.caption2).foregroundStyle(.secondary)
                            } else {
                                if !player.team.isEmpty { Text(player.team).font(.caption2).foregroundStyle(.secondary) }
                                if (isPGA || isNASCAR), let stats, !stats.minutes.isEmpty, stats.minutes != "999" {
                                    Text(stats.minutes).font(.caption2.weight(.semibold)).foregroundStyle(brandPurple)
                                }
                                if player.salary > 0 {
                                    Text("$\(viewModel.formatSalary(Int(Double(player.salary) * (isMVP ? 1.5 : 1))))")
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                battingOrderBadge(player.id)
                            }
                        }.lineLimit(1)
                    }
                }
                VStack(alignment: .trailing, spacing: 3) {
                    Text(hidden ? "—" : String(format: "%.1f", points))
                        .font(isPGA ? .title2.weight(.bold).monospacedDigit() : .headline.weight(.bold).monospacedDigit()).foregroundStyle(hidden || !started ? .secondary : brandPurple)
                    Text(hidden ? "" : (isMVP ? "1.5×" : (started ? "FPTS" : "PROJ")))
                        .font(isPGA ? .caption2.weight(.semibold) : .system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }.fixedSize(horizontal: true, vertical: false)
            }
            if !hidden {
                if isPGA, let stats {
                    DFSGolfScorecard(stats: stats).padding(.top, 6)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        if viewModel.showsTeamGameScores {
                            DFSGameScoreLine(summary: viewModel.gameSummary(for: player), fontSize: 10)
                        } else {
                            let status = stats?.gameStatus ?? (state == "post" ? "Final" : (state == "in" ? "Live" : "Upcoming"))
                            if !status.isEmpty {
                                Text(status).font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(stats?.gameFinal == true || state == "post" ? .green : .secondary)
                            }
                        }
                        if let stats {
                            scoreboardStats(stats, position: player.position)
                        } else if stats == nil && started {
                            Text("Stats pending").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(.leading, 45)
                }
            }
        }
        .padding(.vertical, isPGA ? 10 : 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func scoreboardStats(_ stats: DFSPlayerLiveStats, position: String) -> some View {
        if isFootball {
            DFSStatChipsRow(chips: DFSStatChipBuilder.football(stats))
        } else if isSoccer {
            DFSStatChipsRow(chips: DFSStatChipBuilder.soccer(stats))
        } else if isNHL {
            DFSStatChipsRow(chips: DFSStatChipBuilder.hockey(stats, isGoalie: isNHLGoalie(position)))
        } else if isMLB {
            mlbStatLine(stats: stats, position: position)
        } else if isNASCAR {
            ScrollView(.horizontal, showsIndicators: false) { nascarStatLine(stats: stats).fixedSize() }
        } else if isUFC {
            Text("\(stats.points) SIG · \(stats.rebounds) TD · \(stats.assists) KD · \(stats.steals) SUB · \(stats.turnovers) ABS · \(stats.blocks / 60):\(String(format: "%02d", stats.blocks % 60)) CTRL")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
        } else {
            DFSStatChipsRow(chips: DFSHoopsBox.columns(page: hoopsStatPage).map {
                DFSStatChip(value: DFSHoopsBox.value($0.label, stats), label: $0.label)
            })
        }
    }

    // MARK: - Leaderboard

    @State private var expandedEntryID: UUID? = nil
    @State private var leaderboardPageSize: Int = 25
    @State private var showPlayerSearch: Bool = false
    @State private var playerSearchText: String = ""
    /// Standings filter: only real users who are accepted friends (plus me).
    @State private var showFriendsOnly: Bool = false

    /// Entries to display: top N plus any user entries pinned at bottom if outside that range.
    /// Pre-lock, only the user's own rows are returned — bots are hidden so the
    /// user can't see/compare opposing lineups while their own is still editable.
    private var visibleLeaderboardEntries: [DFSLeaderboardEntry] {
        let isLocked: Bool = {
            guard let t = viewModel.tournament else { return false }
            return viewModel.isTournamentLocked(t)
        }()
        if !isLocked {
            return viewModel.leaderboardEntries.filter { $0.isCurrentUser }
        }
        if showFriendsOnly {
            // Friends' lineups in a public field: real-user rows whose id is
            // an accepted friend, plus mine, keeping their true field ranks.
            let friends = DFSViewModel.acceptedFriendIDs
            let friendFieldIDs: Set<UUID> = Set(viewModel.fieldEntries.compactMap { fe in
                guard fe.isRealUser, let id = fe.realUserID?.lowercased(), friends.contains(id) else { return nil }
                return fe.id
            })
            return viewModel.leaderboardEntries.filter { $0.isCurrentUser || friendFieldIDs.contains($0.id) }
        }
        let all = viewModel.leaderboardEntries
        let topSlice = Array(all.prefix(leaderboardPageSize))
        let topSliceIDs = Set(topSlice.map(\.id))
        // Find user entries that aren't already in the top slice
        let missingUserEntries = all.filter { $0.isCurrentUser && !topSliceIDs.contains($0.id) }
        if missingUserEntries.isEmpty {
            return topSlice
        }
        return topSlice + missingUserEntries
    }

    private func playersByID(including savedIDs: [String] = []) -> [String: DFSPlayer] {
        // Priority order for the salary every row (user + bot) displays:
        //   1. The user's frozen lineup snapshot — for every player the user
        //      drafted, use the exact price they paid. This is ground truth:
        //      "this is what was on screen when they submitted."
        //   2. The tournament's slate snapshot — covers players the user
        //      didn't pick. Frozen at first submitter time.
        //   3. activePlayers (current pool) — last-resort fallback when
        //      neither snapshot has the player.
        // Reversing (1) and (2) means a bad tournament-level snapshot (e.g.
        // $16K Wemby from the SG-fallback ceiling, written before RG loaded)
        // overrides the user's correct $12.8K view — making bot rows display
        // higher prices than the user's row in the same contest.
        let userLineupSalaries: [String: Int] = {
            guard let tid = viewModel.activeTournamentID else { return [:] }
            // Merge salaries from ALL of the user's entries for this
            // tournament, not just the active lineup. With multi-lineup
            // support, lineup #2 may contain Towns at $10.4K while the
            // view is currently focused on lineup #1 (no Towns) — without
            // the merge, Towns falls back to the tournament snapshot
            // ($13.4K) and bot rows display the wrong price.
            let entries = viewModel.userEntryRecords[tid] ?? []
            var merged: [String: Int] = [:]
            for entry in entries {
                guard let saved = entry.lineupPlayerSalaries else { continue }
                for (pid, sal) in saved where sal > 0 {
                    if merged[pid] == nil { merged[pid] = sal }
                }
            }
            return merged
        }()
        let tournamentSlateSalaries: [String: Int] = {
            guard let tid = viewModel.activeTournamentID else { return [:] }
            return viewModel.tournamentPlayerSalaries[tid] ?? [:]
        }()
        var dict: [String: DFSPlayer] = [:]
        var players = viewModel.activePlayers
        // A restored early window can omit a later game from the draft pool.
        // Recover only saved picks whose exact game is already live or final.
        // This is display-only and the normal lock check still applies.
        if viewModel.sport == "CFB", viewModel.tournament?.isSingleGame != true, !savedIDs.isEmpty {
            let missing = Set(savedIDs).subtracting(players.lazy.map(\.id))
            if !missing.isEmpty {
                players.append(contentsOf: viewModel.players.filter { player in
                    guard missing.contains(player.id), let game = player.gameID,
                          let state = viewModel.liveGameInfo[game]?.state else { return false }
                    return state == "in" || state == "post"
                })
            }
        }
        for p in players {
            let canonical: Int
            if let userSal = userLineupSalaries[p.id], userSal > 0 {
                canonical = userSal
            } else if let slateSal = tournamentSlateSalaries[p.id], slateSal > 0 {
                canonical = slateSal
            } else {
                canonical = 0
            }
            if canonical > 0, canonical != p.salary {
                var fixed = DFSPlayer(
                    id: p.id, name: p.name, team: p.team, position: p.position,
                    salary: canonical, projectedPoints: p.projectedPoints,
                    gameID: p.gameID, injuryStatus: p.injuryStatus,
                    battingOrder: p.battingOrder
                )
                fixed.gamesPlayed = p.gamesPlayed
                fixed.playedRecently = p.playedRecently
                fixed.isConfirmedActive = p.isConfirmedActive
                fixed.isStartingGoalie = p.isStartingGoalie
                dict[p.id] = fixed
            } else {
                dict[p.id] = p
            }
        }
        return dict
    }

    /// Total and captain shares always use the entire contest field,
    /// independent of the Friends filter or the leaderboard's current page.
    private var ownershipByPlayerID: DFSFieldOwnership {
        let entries = viewModel.fieldEntries
        let pool = playersByID()
        var counter = DFSOwnershipCounter(hasMVP: viewModel.tournament?.isSingleGame == true)
        var nameKeyByID: [String: String] = [:]
        for entry in entries {
            let keys = entry.playerIDs.map { pid in
                if let key = nameKeyByID[pid] { return key }
                let resolved = resolvePlayerName(pid, in: pool)
                let key = resolved == pid ? pid : dfsOwnershipNameKey(resolved)
                nameKeyByID[pid] = key
                return key
            }
            counter.record(lineup: keys)
        }
        return DFSFieldOwnership(tournamentID: viewModel.tournament?.id ?? "", counter: counter, nameKeyByID: nameKeyByID)
    }

    /// Resolves the display name for a player ID, trying multiple sources
    private func resolvePlayerName(_ playerID: String, in pool: [String: DFSPlayer]) -> String {
        if let player = pool[playerID] {
            return player.name
        }
        // Two-way player SP entries have IDs like "mlb-12345-sp" — look up the base batter entry
        if playerID.hasSuffix("-sp") {
            let baseID = String(playerID.dropLast(3))
            if let player = pool[baseID] {
                return player.name
            }
        }
        if let liveName = viewModel.livePlayerStats[playerID]?.name, liveName != playerID {
            return liveName
        }
        // Check the user's selected players (may have entry-record names for stubs)
        if let stubPlayer = viewModel.selectedPlayers.first(where: { $0.id == playerID }),
           stubPlayer.name != playerID {
            return stubPlayer.name
        }
        return playerID
    }

    private var leaderboardSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DFSLeaderboardHeader(
                entryCount: viewModel.leaderboardEntries.count,
                fieldSize: viewModel.tournament?.entryCount ?? 0,
                friendsOnly: showFriendsOnly,
                searching: showPlayerSearch,
                showOptimal: { showOptimalLineup = true },
                toggleFriends: { withAnimation(.easeInOut(duration: 0.2)) { showFriendsOnly.toggle() } },
                toggleSearch: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showPlayerSearch.toggle()
                        if !showPlayerSearch { playerSearchText = "" }
                    }
                }
            )
            if showFriendsOnly, visibleLeaderboardEntries.count <= 1 {
                Text(DFSViewModel.acceptedFriendIDs.isEmpty ? "Add friends from a profile to see their lineups here." : "None of your friends entered this contest.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if showPlayerSearch {
                playerSearchBar
            }

            if viewModel.leaderboardEntries.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading leaderboard…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 16)
            } else {
                // Header row
                HStack {
                    Text("#")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Text("ENTRY")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("FPTS")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 50, alignment: .trailing)
                }
                .padding(.horizontal, 12)

                // Hoisted ONCE: `visibleLeaderboardEntries` is an O(field)
                // filter with array copies, and the per-row pinned-separator
                // check below used to re-evaluate it PER ROW — O(rows x
                // field) work while scrolling, which froze the live screen.
                let entries = visibleLeaderboardEntries
                let firstPinnedIdx = entries.firstIndex { $0.isCurrentUser && $0.rank > leaderboardPageSize }
                // Per-row O(field) work, hoisted: the row used to scan all
                // 2000 fieldEntries AND rebuild an O(pool) player dictionary
                // (inside timeRemainingLabel) for EVERY row materialized
                // while scrolling.
                let fieldByID: [UUID: DFSFieldEntry] = {
                    let wanted = Set(entries.map(\.id))
                    var m: [UUID: DFSFieldEntry] = [:]
                    for fe in viewModel.fieldEntries where wanted.contains(fe.id) { m[fe.id] = fe }
                    return m
                }()
                let timeLabels = viewModel.timeRemainingLabels(for: Array(fieldByID.values))
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    // Show separator once before pinned user entries outside the current page
                    if entry.isCurrentUser && entry.rank > leaderboardPageSize {
                        if idx == firstPinnedIdx {
                            HStack {
                                Spacer()
                                Text("···")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    leaderboardRow(entry, fieldEntry: fieldByID[entry.id], timeLabel: timeLabels[entry.id] ?? DFSEntryTimeLabel(text: "", isLive: false))
                }
            }

            if viewModel.leaderboardEntries.count > leaderboardPageSize {
                let remaining = viewModel.leaderboardEntries.count - leaderboardPageSize
                HStack(spacing: 16) {
                    Button("Show More (\(remaining))") {
                        leaderboardPageSize += 100
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(brandPurple)
                    
                    if remaining > 100 {
                        Button("Show All") {
                            leaderboardPageSize = viewModel.leaderboardEntries.count
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private var playerSearchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search players…", text: $playerSearchText)
                    .font(.subheadline)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !playerSearchText.isEmpty {
                    Button {
                        playerSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.chip)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if !playerSearchText.isEmpty {
                let query = playerSearchText.lowercased()
                let matchingPlayers = viewModel.activePlayers.filter {
                    $0.name.lowercased().contains(query) ||
                    $0.team.lowercased().contains(query)
                }.prefix(20)

                if matchingPlayers.isEmpty {
                    Text("No players found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(matchingPlayers), id: \.id) { player in
                        playerSearchRow(player)
                    }
                }
            }
        }
    }

    private func playerSearchRow(_ player: DFSPlayer) -> some View {
        let own = ownershipByPlayerID[player.id]
        let livePts = viewModel.livePlayerPoints[player.id]
        let liveStats = viewModel.livePlayerStats[player.id]
        let playerGameState: String = {
            guard let gid = player.gameID else { return "pre" }
            return viewModel.liveGameInfo[gid]?.state ?? "pre"
        }()
        let gameStartedOrDone = playerGameState == "in" || playerGameState == "post"
        let fpts = livePts ?? (gameStartedOrDone ? 0.0 : player.projectedPoints)

        return HStack(spacing: 8) {
            let widePos = player.position.count > 2
            Text(player.position)
                .font(.system(size: widePos ? 8 : 9, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .frame(width: widePos ? 34 : 24, height: 24)
                .background(brandPurple.opacity(0.7))
                .clipShape(widePos ? AnyShape(Capsule()) : AnyShape(Circle()))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(player.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if isPGA { DFSGolfStatusBadge(stats: liveStats) }
                    if isSoccer && player.isConfirmedActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    }
                    // Ownership % only once the player's game has started.
                    if viewModel.isPlayerLocked(player), let own {
                        DFSOwnershipLabel(ownership: own)
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(brandPurple.opacity(0.6))
                            .clipShape(Capsule())
                    }
                    battingOrderBadge(player.id)
                }
                HStack(spacing: 4) {
                    Text(player.team)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if player.salary > 0 {
                        Text("$\(viewModel.formatSalary(player.salary))")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    if let stats = liveStats, !stats.gameStatus.isEmpty {
                        Text(stats.gameFinal ? "Final" : stats.gameStatus)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(stats.gameFinal ? .green : .red)
                    }
                }
            }

            Spacer()

            Text(String(format: "%.1f", fpts))
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(livePts != nil ? .primary : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.chip.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func leaderboardRow(_ entry: DFSLeaderboardEntry, fieldEntry: DFSFieldEntry?, timeLabel: DFSEntryTimeLabel) -> some View {
        let isExpanded = expandedEntryID == entry.id
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expandedEntryID = isExpanded ? nil : entry.id }
            } label: {
                HStack(spacing: 10) {
                    Text("\(entry.rank)").font(.caption.weight(.heavy).monospacedDigit())
                        .foregroundStyle(entry.rank <= 3 ? DuelStyle.ink : .secondary)
                        .frame(minWidth: 32, minHeight: 32)
                        .background(entry.rank <= 3 ? DuelStyle.lime : Color.chip.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            if entry.isCurrentUser { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(brandPurple) }
                            Text(entry.name).font(.subheadline.weight(.semibold))
                                .foregroundStyle(entry.isCurrentUser ? brandPurple : .primary).lineLimit(1)
                        }
                        if !timeLabel.text.isEmpty {
                            HStack(spacing: 4) {
                                if timeLabel.isLive { Circle().fill(.red).frame(width: 5, height: 5) }
                                Text(timeLabel.text).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%.1f", entry.points)).font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(entry.isCurrentUser ? brandPurple : .primary).fixedSize()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Collapse lineup" : "Show lineup and player scores")
            if isExpanded, let fieldEntry { expandedBoxScore(fieldEntry: fieldEntry) }
        }
        .background(entry.isCurrentUser ? brandPurple.opacity(0.08) : (isExpanded ? Color.chip.opacity(0.3) : .clear))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isExpanded ? DuelStyle.border : .clear))
    }

    private var isMLB: Bool {
        viewModel.sport == "MLB"
    }

    private var isNHL: Bool {
        viewModel.sport == "NHL"
    }

    private var isUFC: Bool {
        viewModel.sport == "UFC"
    }

    private var isSoccer: Bool {
        viewModel.sport == "EPL" || viewModel.sport == "UCL" || viewModel.sport == "WC"
    }

    private var isNASCAR: Bool {
        viewModel.sport == "NASCAR"
    }

    private var isFootball: Bool {
        viewModel.sport == "NFL" || viewModel.sport == "CFB"
    }

    /// Announced batting-order slot ("#4") for MLB, from the box score's
    /// batOrder. Sits next to the ownership pill so you can tell a cleanup
    /// bat from a bench bat at a glance.
    @ViewBuilder
    private func battingOrderBadge(_ playerID: String) -> some View {
        if isMLB, let order = viewModel.livePlayerStats[playerID]?.extraStats?["BO"], order > 0 {
            Text("#\(order)")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(Color.green.opacity(0.75))
                .clipShape(Capsule())
        }
    }

    /// NASCAR stat line from the repurposed live-stat fields:
    /// points = position, rebounds = laps led, assists = laps completed,
    /// ftm = start position.
    private func nascarStatLine(stats: DFSPlayerLiveStats) -> some View {
        let diff = stats.ftm >= 1 && stats.points >= 1 ? stats.ftm - stats.points : 0
        return Text("P\(stats.points)  ST \(stats.ftm >= 1 ? String(stats.ftm) : "—")  \(diff >= 0 ? "+" : "")\(diff) POS  \(stats.rebounds) LL  \(stats.assists) LAPS")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func fieldPlayerRow(id: String, slot: String, pool: [String: DFSPlayer], ownEntry: Bool, isMVP: Bool) -> some View {
        let stats = viewModel.livePlayerStats[id]
        let player = pool[id] ?? DFSPlayer(id: id, name: resolvePlayerName(id, in: pool),
            team: stats?.team ?? "", position: slot, salary: 0,
            projectedPoints: 0, gameID: stats?.gameID)
        let locked = pool[id].map { viewModel.isPlayerLocked($0) } ?? false
        return scoreboardPlayerRow(player, slot: slot.isEmpty ? player.position : slot,
                                   isMVP: isMVP, hidden: !ownEntry && !locked)
    }

    private func expandedBoxScore(fieldEntry: DFSFieldEntry) -> some View {
        VStack(spacing: 0) {
            if isBasketball { scoreboardStatsPicker.padding(.horizontal, 10) }
            let isSingleGame = viewModel.tournament?.isSingleGame == true
            // Arrange before masking so reserved picks keep their roster slots.
            let pool = playersByID(including: fieldEntry.playerIDs)
            if viewModel.sport == "CFB" && !isSingleGame {
                let ids = fieldEntry.playerIDs
                let layout = viewModel.cfbLineupLayout(ids, pool: pool)
                CFBRosterRows(layout: layout, points: { viewModel.livePlayerPoints[ids[$0]] ?? 0 }) { index, slot in
                    fieldPlayerRow(id: ids[index], slot: slot, pool: pool, ownEntry: fieldEntry.isCurrentUser, isMVP: false)
                }
                .padding(.horizontal, 10)
            } else {
                let arrangedLineup = viewModel.arrangedLineupForDisplay(fieldEntry.playerIDs, pool: pool)
                ForEach(Array(arrangedLineup.enumerated()), id: \.offset) { index, arranged in
                    fieldPlayerRow(id: arranged.playerID, slot: arranged.slot, pool: pool,
                                   ownEntry: fieldEntry.isCurrentUser, isMVP: isSingleGame && index == 0)
                        .padding(.horizontal, 10)
                    if index < arrangedLineup.count - 1 { Divider().padding(.leading, isPGA ? 10 : 55).padding(.trailing, 10) }
                }
            }

            // Totals row — only count actual live points, not projections
            // In single-game mode, MVP (index 0) gets 1.5x points
            let totalFPTS: Double = {
                var total = 0.0
                for (i, pid) in fieldEntry.playerIDs.enumerated() {
                    let pts = viewModel.livePlayerPoints[pid] ?? 0
                    total += (isSingleGame && i == 0) ? pts * 1.5 : pts
                }
                return total
            }()
            let rawTotalSalary: Int = {
                var total = 0
                for (i, pid) in fieldEntry.playerIDs.enumerated() {
                    // Skip hidden (not-yet-started) opponent picks — mirrors the
                    // per-row `hideOpponentPick` — so the displayed TOTAL only
                    // reflects the VISIBLE players and never reveals how much
                    // budget a bot reserved/spent on its masked, later-game spots.
                    let locked = pool[pid].map { viewModel.isPlayerLocked($0) } ?? false
                    if !fieldEntry.isCurrentUser && !locked { continue }
                    let sal = pool[pid]?.salary ?? 0
                    total += (isSingleGame && i == 0) ? Int(Double(sal) * 1.5) : sal
                }
                return total
            }()
            // Cap displayed salary at the sport's salary cap
            let liveSalaryCap = viewModel.tournament?.salaryCap ?? 50000
            let totalSalary = min(rawTotalSalary, liveSalaryCap)
            Divider().padding(.horizontal, 12)
            HStack(spacing: 0) {
                Text("TOTAL")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                if totalSalary > 0 {
                    Text("$\(viewModel.formatSalary(totalSalary))")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                Spacer()
                Text(String(format: "%.1f", totalFPTS))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(brandPurple)
                    .frame(width: 38, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color.chip.opacity(0.5))
    }

    // MARK: - Games Status

    private var gamesStatusSection: some View {
        let liveInfo = viewModel.liveGameInfo
        let finalCount = viewModel.slateGames.filter { game in
            liveInfo[game.id]?.state == "post" || game.state == "post"
        }.count
        let totalCount = viewModel.slateGames.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Games")
                    .font(.headline)
                Spacer()
                Text("\(finalCount)/\(totalCount) final")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(viewModel.slateGames) { game in
                let info = liveInfo[game.id]
                let isUFCGame = info?.sportType == "ufc"
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(game.awayTeam)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize()
                                .frame(minWidth: 36, alignment: .leading)
                            if let info {
                                if isUFCGame {
                                    if info.awayScore == 1 {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    }
                                } else {
                                    Text("\(info.awayScore)")
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                }
                            }
                        }
                        HStack(spacing: 6) {
                            Text(game.homeTeam)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize()
                                .frame(minWidth: 36, alignment: .leading)
                            if let info {
                                if isUFCGame {
                                    if info.homeScore == 1 {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    }
                                } else {
                                    Text("\(info.homeScore)")
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                }
                            }
                        }
                    }

                    Spacer()

                    let state = info?.state ?? game.state
                    if state == "post" {
                        // UFC: surface the finish method (e.g. "U Dec",
                        // "Sub R3 2:32", "TKO R1 4:30") which we stash in
                        // `info.clock`. Other sports keep the simple "Final".
                        let ufcFinish: String? = {
                            guard info?.sportType == "ufc",
                                  let c = info?.clock, !c.isEmpty else { return nil }
                            return c
                        }()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Final")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                            if let ufcFinish {
                                Text(ufcFinish)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if state == "in", let info {
                        VStack(spacing: 2) {
                            Text(info.displayStatus)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.red)
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 5, height: 5)
                                Text("LIVE")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.red)
                            }
                        }
                    } else {
                        Text(game.startTime.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
            Spacer()
            Button {
                viewModel.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Helpers

    private func lastName(_ fullName: String) -> String {
        let parts = fullName.components(separatedBy: " ").filter { !$0.isEmpty }
        guard parts.count >= 2 else { return fullName.trimmingCharacters(in: .whitespaces) }
        let suffixes: Set<String> = ["Jr.", "Jr", "Sr.", "Sr", "II", "III", "IV", "V"]
        if let last = parts.last, suffixes.contains(last), parts.count >= 3 {
            return parts[parts.count - 2] + " " + last
        }
        return parts.last ?? fullName.trimmingCharacters(in: .whitespaces)
    }

    /// Returns true if the given position is a pitcher (SP or RP).
    private func isPitcher(_ position: String) -> Bool {
        position == "SP" || position == "RP" || position == "P"
    }

    /// Returns true if the given position is an NHL goalie.
    private func isNHLGoalie(_ position: String) -> Bool {
        position == "G"
    }

    /// Compact one-line stats string for the leaderboard box score rows.
    private func mlbCompactStats(stats: DFSPlayerLiveStats, position: String) -> String {
        if isPitcher(position) {
            // Pitcher: IP K ER W
            let ip = stats.minutes
            let k = stats.points
            let er = stats.rebounds
            let w = stats.assists
            var parts = ["\(ip)", "\(k)K", "\(er)ER"]
            if w > 0 { parts.append("W") }
            return parts.joined(separator: " ")
        } else {
            // Batter: H/AB - hit types, extras
            let ab = stats.minutes.replacingOccurrences(of: " AB", with: "")
            let h = stats.points
            let hr = stats.rebounds
            let rbi = stats.assists
            let r = stats.steals
            let bb = stats.blocks
            let sb = stats.turnovers
            let doubles = stats.fga
            let triples = stats.threePM

            var hitTypes: [String] = []
            if doubles > 0 { hitTypes.append(doubles == 1 ? "2B" : "\(doubles)x2B") }
            if triples > 0 { hitTypes.append(triples == 1 ? "3B" : "\(triples)x3B") }
            if hr > 0 { hitTypes.append(hr == 1 ? "HR" : "\(hr)HR") }
            let hitDetail = hitTypes.isEmpty ? "" : " \(hitTypes.joined(separator: " "))"

            var extras: [String] = []
            if rbi > 0 { extras.append("\(rbi)RBI") }
            if r > 0 { extras.append("\(r)R") }
            if bb > 0 { extras.append("\(bb)BB") }
            if sb > 0 { extras.append("\(sb)SB") }
            let extrasStr = extras.isEmpty ? "" : " \(extras.joined(separator: " "))"

            return "\(h)/\(ab)\(hitDetail)\(extrasStr)"
        }
    }

    /// MLB stat line string for "Your Lineup" detail — shows baseball-appropriate stats.
    private func mlbStatLineText(stats: DFSPlayerLiveStats, position: String) -> String {
        if isPitcher(position) {
            // Pitcher: IP, K, ER, W
            // Mapped as: minutes = IP, points = K, rebounds = ER, assists = W
            var parts = [stats.minutes, "\(stats.points) K", "\(stats.rebounds) ER"]
            if stats.assists > 0 { parts.append("W") }
            return parts.joined(separator: "  ")
        } else {
            // Batter: H/AB (hit types)  RBI  R  BB  SB
            let ab = stats.minutes.replacingOccurrences(of: " AB", with: "")
            let h = stats.points
            let hr = stats.rebounds
            let rbi = stats.assists
            let r = stats.steals
            let bb = stats.blocks
            let sb = stats.turnovers
            let singles = stats.fgm
            let doubles = stats.fga
            let triples = stats.threePM

            // Build hit detail: e.g. "1B, 2B, HR"
            var hitParts: [String] = []
            if singles > 0 { hitParts.append(singles == 1 ? "1B" : "\(singles) 1B") }
            if doubles > 0 { hitParts.append(doubles == 1 ? "2B" : "\(doubles) 2B") }
            if triples > 0 { hitParts.append(triples == 1 ? "3B" : "\(triples) 3B") }
            if hr > 0 { hitParts.append(hr == 1 ? "HR" : "\(hr) HR") }
            let hitDetail = hitParts.isEmpty ? "" : " (\(hitParts.joined(separator: ", ")))"

            var extras: [String] = []
            if rbi > 0 { extras.append("\(rbi) RBI") }
            if r > 0 { extras.append("\(r) R") }
            if bb > 0 { extras.append("\(bb) BB") }
            if sb > 0 { extras.append("\(sb) SB") }
            let extrasStr = extras.isEmpty ? "" : "  \(extras.joined(separator: "  "))"

            return "\(h)/\(ab)\(hitDetail)\(extrasStr)"
        }
    }

    /// MLB stat line view for "Your Lineup" detail.
    private func mlbStatLine(stats: DFSPlayerLiveStats, position: String) -> some View {
        Text(mlbStatLineText(stats: stats, position: position))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    // MARK: - NHL Helpers

    /// Compact one-line stats string for the leaderboard box score rows (NHL).
    private func nhlCompactStats(stats: DFSPlayerLiveStats, position: String) -> String {
        if isNHLGoalie(position) {
            // Goalie: SV GA W SO
            let sv = stats.points
            let ga = stats.rebounds
            var parts = ["\(sv)SV", "\(ga)GA"]
            if stats.assists > 0 { parts.append("W") }
            if stats.steals > 0 { parts.append("SO") }
            return parts.joined(separator: " ")
        } else {
            // Skater: G A SOG
            let g = stats.fgm
            let a = stats.fga
            let sog = stats.threePM
            return "\(g)G \(a)A \(sog)SOG"
        }
    }

    /// NHL stat line string for "Your Lineup" detail — shows hockey-appropriate stats.
    private func nhlStatLineText(stats: DFSPlayerLiveStats, position: String) -> String {
        if isNHLGoalie(position) {
            // Goalie: Saves, Goals Against, Win, Shutout
            let sv = stats.points
            let ga = stats.rebounds
            var parts = ["\(sv) SV", "\(ga) GA"]
            if stats.assists > 0 { parts.append("W") }
            if stats.steals > 0 { parts.append("SO") }
            return parts.joined(separator: "  ")
        } else {
            // Skater: Goals, Assists, SOG, BLK
            let g = stats.fgm
            let a = stats.fga
            let sog = stats.threePM
            let blk = stats.threePA
            return "\(g) G  \(a) A  \(sog) SOG  \(blk) BLK"
        }
    }

    /// NHL stat line view for "Your Lineup" detail.
    private func nhlStatLine(stats: DFSPlayerLiveStats, position: String) -> some View {
        Text(nhlStatLineText(stats: stats, position: position))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    // MARK: - Shimmer Placeholder

    /// Skeleton layout shown while `isTournamentReady` is false. Mimics the
    /// real card structure so the layout doesn't jump when data lands.
    private var shimmerPlaceholder: some View {
        VStack(spacing: 16) {
            // Status header skeleton (dark card)
            VStack(spacing: 16) {
                HStack(spacing: 24) {
                    shimmerBox(width: 60, height: 32)
                    shimmerBox(width: 60, height: 32)
                    shimmerBox(width: 60, height: 32)
                }
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(Color(red: 0.10, green: 0.12, blue: 0.22))
            .clipShape(RoundedRectangle(cornerRadius: 16))

            // Your Lineup skeleton
            VStack(alignment: .leading, spacing: 10) {
                shimmerBox(width: 100, height: 18)
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { _ in
                        shimmerBox(width: 60, height: 26)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)

            // Leaderboard skeleton
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    shimmerBox(width: 100, height: 18)
                    Spacer()
                    shimmerBox(width: 60, height: 12)
                }
                ForEach(0..<6, id: \.self) { _ in
                    HStack {
                        shimmerBox(width: 20, height: 14)
                        shimmerBox(width: 140, height: 16)
                        Spacer()
                        shimmerBox(width: 40, height: 14)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(16)
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)

            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.75)
                Text("Loading contest…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
    }

    private func shimmerBox(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color(.systemGray5))
            .frame(width: width, height: height)
            .shimmering()
    }
}

// MARK: - Game score line

/// "Final W 24-17 ARI @ CAL" under a lineup row: game status + score from
/// the player's team's perspective (own score first, W/L/T on finals), then
/// the matchup with the player's team on the left and a touch bolder. Live
/// games read red, finals green, upcoming rows show the kickoff ("Sat 3:30 PM").
/// Shared by the live contest rows and the settled standings rows; renders
/// nothing when neither game info nor a slate game is known.
struct DFSGameScoreLine: View {
    let summary: DFSGameSummary?
    var fontSize: CGFloat = 9

    init(summary: DFSGameSummary?, fontSize: CGFloat = 9) {
        self.summary = summary
        self.fontSize = fontSize
    }

    init(info: DFSGameLiveInfo?, game: DFSSlateGame?, team: String?, fontSize: CGFloat = 9) {
        self.init(summary: DFSGameSummary(info: info, game: game, team: team), fontSize: fontSize)
    }

    var body: some View {
        if let summary {
            let color: Color = summary.isPostponed ? .orange : summary.state == "post" ? .green : summary.state == "in" ? .red : .secondary
            let status = Text(summary.statusAndScore).foregroundStyle(color)
            let matchup: Text = summary.hasKnownSide
                ? Text(summary.team).fontWeight(.bold) + Text(summary.isHome ? " vs \(summary.opponent)" : " @ \(summary.opponent)")
                : Text(summary.matchup)
            (status + (summary.matchup.isEmpty ? Text("") : Text(" ") + matchup))
                .font(.system(size: fontSize, weight: .medium)).monospacedDigit()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DFSLeaderboardHeader: View {
    let entryCount: Int
    let fieldSize: Int
    let friendsOnly: Bool
    let searching: Bool
    let showOptimal: () -> Void
    let toggleFriends: () -> Void
    let toggleSearch: () -> Void
    var isFinal = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                controls
            }
            VStack(alignment: .leading, spacing: 2) {
                heading
                controls
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Leaderboard").font(.headline)
            if !isFinal, fieldSize > 10, entryCount < min(fieldSize, 25) {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Loading field…")
                }.foregroundStyle(.secondary)
            } else {
                Text("\(entryCount) entries").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button(action: showOptimal) {
                Image(systemName: "crown.fill")
                    .frame(width: 34, height: 34)
                    .background(DuelStyle.purple.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Show optimal lineup")
            .accessibilityHint(isFinal ? "See the best roster under the salary cap using final points."
                                      : "See the best roster under the salary cap using live points.")
            .accessibilityIdentifier(isFinal ? "dfs.final.optimalLineup" : "dfs.live.optimalLineup")
            Button(action: toggleFriends) {
                Image(systemName: friendsOnly ? "person.2.fill" : "person.2")
                    .foregroundStyle(friendsOnly ? .white : DuelStyle.purple)
                    .frame(width: 34, height: 34)
                    .background(friendsOnly ? DuelStyle.purple : Color.clear, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(friendsOnly ? "Show all entries" : "Show friends only")
            .accessibilityIdentifier(isFinal ? "dfs.final.friends" : "dfs.live.friends")
            Button(action: toggleSearch) {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(searching ? "Close player search" : "Search players")
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(DuelStyle.purple)
    }
}
