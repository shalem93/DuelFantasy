import SwiftUI

struct BestBallDraftView: View {
    @Bindable var viewModel: BestBallViewModel
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchText: String = ""
    @State private var selectedPosition: String? = nil
    @State private var selectedTeam: String? = nil
    @State private var showRoster: Bool = false
    /// Available vs already-drafted list.
    private enum DraftListMode { case available, drafted }
    @State private var listMode: DraftListMode = .available
    /// Tappable column sort. nil = the board's default order.
    private enum DraftSortColumn { case adp, avg, proj }
    /// Preselected on appear so the board opens ranked (and the header
    /// shows which column is driving it) instead of in roster-fetch
    /// order — an NHL draft used to open on every Florida player.
    @State private var sortColumn: DraftSortColumn? = nil
    @State private var sortAscending = false
    @State private var didPresetSort = false
    @State private var showTeamPicker = false
    @State private var teamPickerSearch = ""
    @FocusState private var searchFocused: Bool
    @State private var pickTimer: Int = 30
    @State private var timerTask: Task<Void, Never>? = nil
    /// Set when the user taps a team pill in the recent-picks ticker —
    /// presents a sheet listing that member's drafted players so far.
    @State private var inspectMemberID: String? = nil
    /// Player game-log sheets. One state per presentation context —
    /// the roster/inspect sheets must present the detail from within
    /// their own sheet, not from the root view.
    @State private var listDetail: BBPlayerRef? = nil
    @State private var rosterDetail: BBPlayerRef? = nil
    @State private var inspectDetail: BBPlayerRef? = nil

    private var brandPurple: Color {
        DuelStyle.purple
    }

    private var state: BestBallDraftState? { viewModel.draftState }

    var body: some View {
        VStack(spacing: 0) {
            if let state {
                // Draft header — tapping it (or the ticker) resigns the
                // search keyboard; simultaneous so its buttons still work.
                // (Not on the whole screen: that would dismiss when tapping
                // inside the search field itself.)
                draftHeader(state)

                // Recent picks ticker
                recentPicksTicker(state)
                    .simultaneousGesture(TapGesture().onEnded {
                        if searchFocused { searchFocused = false }
                    })

                Divider()

                // Player list
                playerList(state)
            } else {
                ProgressView("Loading draft...")
            }
        }
        .tint(DuelStyle.purple)
        .sheet(isPresented: $showRoster) {
            rosterSheet
        }
        .sheet(isPresented: $showTeamPicker) {
            teamPickerSheet
        }
        .sheet(item: Binding(
            get: { inspectMemberID.map(InspectMemberID.init(id:)) },
            set: { inspectMemberID = $0?.id }
        )) { wrapper in
            inspectTeamSheet(memberID: wrapper.id)
        }
        .sheet(item: $listDetail) { ref in
            let canDraft = viewModel.isMyTurn && state?.isDraftComplete == false && viewModel.draftHasOpened
            BestBallPlayerDetailSheet(
                viewModel: viewModel, player: ref,
                onDraft: canDraft ? {
                    if let player = viewModel.availablePlayers.first(where: { $0.id == ref.playerID }) {
                        Task { await viewModel.makePick(player: player) }
                    }
                } : nil
            )
        }
        .onAppear {
            if let league = viewModel.currentLeague {
                viewModel.startDraftPolling(leagueID: league.id)
            }
            startTimer()
            // Open the board on the ranking column, not roster order.
            // NFL boards are built on market ADP; every other sport
            // ranks on projection.
            presetSortIfNeeded()
        }
        .onChange(of: viewModel.currentLeague?.id) { _, _ in
            // The league can still be loading when the board first appears;
            // the sport decides which column ranks it.
            presetSortIfNeeded()
        }
        .onChange(of: viewModel.draftQueue) { _, _ in
            Task { await viewModel.saveDraftPreferences() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await viewModel.saveDraftPreferences(autoPick: true) } }
            if phase == .active, let league = viewModel.currentLeague { viewModel.startDraftPolling(leagueID: league.id) }
        }
        .onDisappear {
            Task { await viewModel.saveDraftPreferences(autoPick: true) }
            viewModel.stopDraftPolling()
            timerTask?.cancel()
        }
    }

    // MARK: - Draft Header

    private func draftHeader(_ state: BestBallDraftState) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    DuelEyebrow(text: "ROUND \(state.currentRound) / \(state.league.rosterSize) · PICK \(state.currentPickNumber)", color: DuelStyle.lime)
                    Text(viewModel.isMyTurn ? "You're on the clock." : viewModel.memberName(for: state.onTheClockMemberID ?? ""))
                        .font(.title3.weight(.heavy)).lineLimit(1)
                    Text(!viewModel.draftHasOpened ? "Get ready. The draft starts shortly." :
                            viewModel.isMyTurn ? "Find your next difference maker." :
                            picksUntilMyTurn(state).map { "Your turn in \($0) \($0 == 1 ? "pick" : "picks")" } ?? "Draft in progress")
                        .font(.caption).foregroundStyle(.white.opacity(0.65))
                }
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    Text(String(format: "0:%02d", pickTimer))
                        .font(.system(size: 32, weight: .black, design: .rounded).monospacedDigit())
                    Text(!viewModel.draftHasOpened ? "STARTS IN" : pickTimer == 0 ? "PICKING…" : "SECONDS")
                        .font(.system(size: 8, weight: .heavy)).tracking(1)
                }
                .foregroundStyle(pickTimer <= 5 && viewModel.draftHasOpened ? .orange : DuelStyle.lime)
                .frame(width: 84, height: 66)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("\(pickTimer) seconds remaining")
            }
            HStack {
                Button { searchFocused = false; showRoster = true } label: {
                    Label("My team · \(viewModel.myMemberID.map { state.roster(for: $0).count } ?? 0)/\(state.league.rosterSize)", systemImage: "person.3.sequence.fill")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("draft-my-roster")
                Spacer()
                Button {
                    Task { await viewModel.saveDraftPreferences(autoPick: !viewModel.isDraftAutoPick) }
                } label: {
                    Label(viewModel.isDraftAutoPick ? "Auto-pick ON" : "Auto-pick OFF", systemImage: viewModel.isDraftAutoPick ? "bolt.fill" : "bolt.slash")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(viewModel.isSavingDraftPreferences)
                .accessibilityIdentifier("draft-auto-pick")
            }
            .font(.caption.weight(.bold)).foregroundStyle(.white)
            .buttonStyle(.plain)
            .frame(minHeight: 30)
            if viewModel.isDraftAutoPick {
                Text("We'll draft from your queue, then the best healthy fit. Turn Auto-pick off to choose yourself.")
                    .font(.caption2).foregroundStyle(.white.opacity(0.75)).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16).foregroundStyle(.white).background(DuelHeroBackground().allowsHitTesting(false)).clipped()
    }

    private func recentPicksTicker(_ state: BestBallDraftState) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if state.picks.isEmpty {
                    Label("30-second picks · Leaving turns on Auto-pick", systemImage: "bolt.shield.fill")
                        .font(.caption2).foregroundStyle(.secondary).padding(.vertical, 10)
                }
                ForEach(Array(state.picks.suffix(16).reversed())) { pick in
                    Button { inspectMemberID = pick.memberID } label: {
                        HStack(spacing: 7) {
                            PlayerPortrait(playerID: pick.playerID, name: pick.playerName, team: pick.playerTeam, position: pick.playerPosition, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pick.playerName).font(.caption.weight(.bold)).lineLimit(1)
                                Text("#\(pick.pickNumber) · \(viewModel.memberName(for: pick.memberID))")
                                    .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .padding(7).background(Color.card, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 12).padding(.vertical, 6)
        }.background(DuelStyle.page)
    }

    private func playerList(_ state: BestBallDraftState) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search players", text: $searchText).font(.subheadline).focused($searchFocused)
                        .autocorrectionDisabled().accessibilityIdentifier("draft-player-search")
                    if !searchText.isEmpty { Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) } }
                }.padding(10).background(Color.chip, in: RoundedRectangle(cornerRadius: 12))
                Menu {
                    Button("All positions") { selectedPosition = nil }
                    ForEach(positionsForSport, id: \.self) { position in Button(position) { selectedPosition = position } }
                } label: {
                    Text(selectedPosition ?? "POS").font(.caption.weight(.bold))
                        .frame(minWidth: 42, minHeight: 44).background(Color.chip, in: RoundedRectangle(cornerRadius: 12))
                }
                Button { searchFocused = false; showTeamPicker = true } label: {
                    Text(selectedTeam ?? "TEAM").font(.caption.weight(.bold))
                        .frame(minWidth: 48, minHeight: 44).background(Color.chip, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            HStack {
                Picker("Player list", selection: $listMode) {
                    Text("Players").tag(DraftListMode.available)
                    Text("Draft board").tag(DraftListMode.drafted)
                }.pickerStyle(.segmented)
                Menu {
                    Button("Projected points") { sortColumn = .proj; sortAscending = false }
                    if state.league.sport == "NFL" { Button("Average draft position") { sortColumn = .adp; sortAscending = true } }
                    if ["EPL", "CFB"].contains(state.league.sport) { Button("Average per game") { sortColumn = .avg; sortAscending = false } }
                    Button("Reverse order") { sortAscending.toggle() }
                } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 32) }
                .accessibilityLabel("Sort players")
            }.padding(.horizontal, 12).padding(.bottom, 8)
            let queue = queuedAvailablePlayers(state)
            if !queue.isEmpty { queueStrip(queue) }
            if let error = viewModel.error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 12).padding(.bottom, 6)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if listMode == .drafted {
                        draftedRows(state)
                        if state.picks.isEmpty { ContentUnavailableView("First pick coming up", systemImage: "list.number", description: Text("Every selection will appear here.")) }
                    } else {
                        let players = filteredPlayers(state)
                        if players.isEmpty {
                            ContentUnavailableView {
                                Label("No matching players", systemImage: "magnifyingglass")
                            } actions: {
                                Button("Clear filters") { searchText = ""; selectedPosition = nil; selectedTeam = nil }
                            }
                        }
                        ForEach(players) { player in
                            playerRow(player, state: state)
                            Divider().padding(.leading, 66)
                        }
                    }
                }.padding(.bottom, 12)
            }.scrollDismissesKeyboard(.immediately)
        }.background(DuelStyle.page)
    }

    private func playerRow(_ player: BestBallPlayer, state: BestBallDraftState) -> some View {
        HStack(spacing: 0) {
            Button {
                searchFocused = false
                listDetail = BBPlayerRef(playerID: player.id, name: player.name, team: player.team, position: player.position)
            } label: {
                HStack(spacing: 10) {
                    PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(player.name).font(.system(size: 14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                        HStack(spacing: 4) {
                            Text("\(player.position) · \(player.team)")
                            if let bye = viewModel.byeLabel(forTeam: player.team) { Text("· BYE \(bye)") }
                            if let injury = BestBallDraftAvailability.label(player.injuryStatus) {
                                Text(injury).fontWeight(.heavy).foregroundStyle(.red)
                            }
                        }.font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(state.league.isDingersOnly ? "\(player.lastSeasonHR)" : String(format: "%.0f", BestBallSeasonHelper.seasonProjection(player.projectedPoints, sport: player.sport)))
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                        Text(state.league.isDingersOnly ? "HR" : "PROJ")
                            .font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                        if let adp = player.adp(superflex: isSuperflexLeague), player.sport == "NFL" {
                            Text(String(format: "ADP %.1f", adp)).font(.system(size: 9)).foregroundStyle(DuelStyle.purple)
                        } else if let avg = player.avgPointsPerMatch {
                            Text(String(format: "%.1f AVG", avg)).font(.system(size: 9)).foregroundStyle(DuelStyle.purple)
                        }
                    }
                }.padding(.leading, 12).padding(.vertical, 10)
            }.buttonStyle(.plain)
            let queued = viewModel.draftQueue.contains(player.id)
            Button {
                Haptics.light()
                if queued { viewModel.draftQueue.removeAll { $0 == player.id } }
                else if viewModel.draftQueue.count < 100 { viewModel.draftQueue.append(player.id) }
            } label: {
                Image(systemName: queued ? "star.fill" : "star").foregroundStyle(queued ? .orange : .secondary)
                    .frame(width: 40, height: 48)
            }.buttonStyle(.plain).accessibilityLabel("\(queued ? "Remove" : "Queue") \(player.name)")
            let canDraft = viewModel.isMyTurn && viewModel.draftHasOpened && !state.isDraftComplete && viewModel.pickKeepsLineupFillable(player) && !viewModel.isSubmittingPick
            Button {
                Haptics.medium()
                Task { await viewModel.makePick(player: player) }
            } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(canDraft ? .white : .secondary)
                    .frame(width: 30, height: 30)
                    .background(canDraft ? DuelStyle.logoPurple : Color.chip, in: RoundedRectangle(cornerRadius: 9))
                    .frame(width: 40, height: 48)
            }.buttonStyle(.plain).disabled(!canDraft).accessibilityLabel("Draft \(player.name)")
        }.padding(.trailing, 6).background(Color.card)
    }

    /// Drafted picks run through the same search / POS / TEAM filters as
    /// the available list, newest first.
    private func filteredPicks(_ state: BestBallDraftState) -> [BestBallPick] {
        var picks = Array(state.picks.reversed())
        if let pos = selectedPosition { picks = picks.filter { BestBallLineupConfig.matchesFilter($0.playerPosition, pos, sport: state.league.sport) } }
        if let team = selectedTeam { picks = picks.filter { $0.playerTeam == team } }
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            picks = picks.filter {
                $0.playerName.lowercased().contains(query)
                    || $0.playerTeam.lowercased().contains(query)
                    || viewModel.memberName(for: $0.memberID).lowercased().contains(query)
            }
        }
        return picks
    }

    /// The drafted-so-far list: who took whom, and where. Rows open the
    /// player's card (game logs) like the available list.
    @ViewBuilder
    private func draftedRows(_ state: BestBallDraftState) -> some View {
        ForEach(filteredPicks(state), id: \.id) { pick in
            Button {
                Haptics.light()
                listDetail = BBPlayerRef(
                    playerID: pick.playerID, name: pick.playerName,
                    team: pick.playerTeam, position: pick.playerPosition
                )
            } label: {
                HStack(spacing: 8) {
                    PlayerPortrait(playerID: pick.playerID, name: pick.playerName, team: pick.playerTeam, position: pick.playerPosition, size: 32)
                    Text("R\(pick.round)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 20)
                        .background(brandPurple.opacity(0.7))
                        .clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pick.playerName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("\(pick.playerPosition) • \(pick.playerTeam)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(viewModel.memberName(for: pick.memberID))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(pick.memberID == viewModel.myMemberID ? brandPurple : .primary)
                            .lineLimit(1)
                        Text("Pick \(pick.pickNumber)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 16)
        }
    }

    /// Scrollable, searchable team picker — a Menu re-rendered by the 2s
    /// draft poll kept snapping back to the top of the alphabet.
    private var teamPickerSheet: some View {
        NavigationStack {
            List {
                Button {
                    selectedTeam = nil
                    showTeamPicker = false
                } label: {
                    HStack {
                        Text("All Teams")
                        Spacer()
                        if selectedTeam == nil {
                            Image(systemName: "checkmark").foregroundStyle(brandPurple)
                        }
                    }
                }
                let teams = teamsInPool().filter {
                    teamPickerSearch.isEmpty || $0.lowercased().contains(teamPickerSearch.lowercased())
                }
                ForEach(teams, id: \.self) { team in
                    Button {
                        selectedTeam = team
                        showTeamPicker = false
                    } label: {
                        HStack {
                            Text(team)
                            Spacer()
                            if selectedTeam == team {
                                Image(systemName: "checkmark").foregroundStyle(brandPurple)
                            }
                        }
                    }
                }
            }
            .searchable(text: $teamPickerSearch, prompt: "Search teams")
            .navigationTitle("Filter by Team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showTeamPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Queued players still on the board, in priority order.
    private func queuedAvailablePlayers(_ state: BestBallDraftState) -> [BestBallPlayer] {
        let pickedIDs = state.pickedPlayerIDs()
        return viewModel.draftQueue.compactMap { id in
            guard !pickedIDs.contains(id) else { return nil }
            return viewModel.availablePlayers.first(where: { $0.id == id })
        }
    }

    private func queueStrip(_ queue: [BestBallPlayer]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                ForEach(Array(queue.enumerated()), id: \.element.id) { index, player in
                    HStack(spacing: 4) {
                        // Chip tap opens the player card (game logs), same as
                        // tapping the player's row; the x removes from queue.
                        Button {
                            Haptics.light()
                            listDetail = BBPlayerRef(
                                playerID: player.id, name: player.name,
                                team: player.team, position: player.position
                            )
                        } label: {
                            Text("\(index + 1). \(tickerLastName(player.name))")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        Button {
                            viewModel.draftQueue.removeAll { $0 == player.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.yellow.opacity(0.12))
                    .clipShape(Capsule())
                    // Long-press a pill and drop it on another to re-prioritize
                    // the queue (auto-pick takes from the front).
                    .draggable(player.id)
                    .dropDestination(for: String.self) { items, _ in
                        guard let dragged = items.first, dragged != player.id else { return false }
                        moveQueuedPlayer(dragged, before: player.id)
                        return true
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    /// Reorder the VM-held queue: place `draggedID` at `targetID`'s slot.
    /// Operates on the RAW queue (which can hold already-picked ids that the
    /// strip hides) by anchoring on the target's position in it.
    private func moveQueuedPlayer(_ draggedID: String, before targetID: String) {
        var queue = viewModel.draftQueue
        guard let from = queue.firstIndex(of: draggedID),
              queue.contains(targetID) else { return }
        queue.remove(at: from)
        guard let to = queue.firstIndex(of: targetID) else { return }
        // Dragging left→right lands AFTER the target; right→left lands before.
        queue.insert(draggedID, at: from <= to ? to + 1 : to)
        viewModel.draftQueue = queue
        Haptics.light()
    }

    private func teamsInPool() -> [String] {
        Set(viewModel.availablePlayers.map(\.team)).subtracting([""]).sorted()
    }

    /// Tappable sort header: first tap sorts best-first, second flips,
    /// Open the board on the column it is actually ranked by, so the
    /// first screen is a ranking rather than roster-fetch order and the
    /// header shows which column is driving it.
    private func presetSortIfNeeded() {
        guard !didPresetSort, let sport = viewModel.currentLeague?.sport else { return }
        didPresetSort = true
        if sport == "NFL" {
            sortColumn = .adp
            sortAscending = true       // low ADP = best
        } else {
            sortColumn = .proj
            sortAscending = false      // high projection = best
        }
    }

    /// third returns to the board's default order.
    private func sortableHeader(_ title: String, column: DraftSortColumn, width: CGFloat) -> some View {
        Button {
            Haptics.light()
            let bestFirstAscending = (column == .adp)   // low ADP = best
            if sortColumn != column {
                sortColumn = column
                sortAscending = bestFirstAscending
            } else if sortAscending == bestFirstAscending {
                sortAscending = !bestFirstAscending
            } else {
                sortColumn = nil
            }
        } label: {
            HStack(spacing: 1) {
                Text(title)
                if sortColumn == column {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
            }
            .foregroundStyle(sortColumn == column ? brandPurple : .secondary)
            .frame(width: width, alignment: .trailing)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Inspect Other Member Sheet

    /// Wrapper around a memberID so it can drive a SwiftUI `.sheet(item:)`.
    private struct InspectMemberID: Identifiable, Hashable { let id: String }

    @ViewBuilder
    private func inspectTeamSheet(memberID: String) -> some View {
        NavigationStack {
            let name = viewModel.memberName(for: memberID)
            let picks = state?.roster(for: memberID) ?? []
            let sport = viewModel.currentLeague?.sport ?? "NFL"
            let sortOrder: [String] = {
                switch sport {
                case "NFL", "CFB": return ["QB", "RB", "FB", "WR", "TE", "K"]
                case "NBA", "NCAAB": return ["PG", "SG", "G", "SF", "PF", "F", "C"]
                case "NHL": return ["C", "W", "D", "G"]
                case "MLB": return ["SP", "RP", "P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "OF", "DH"]
                case "EPL": return ["GK", "DEF", "MID", "FWD"]
                default:    return []
                }
            }()
            let sorted = picks.sorted { a, b in
                let aRank = sortOrder.firstIndex(of: a.playerPosition) ?? Int.max
                let bRank = sortOrder.firstIndex(of: b.playerPosition) ?? Int.max
                if aRank != bRank { return aRank < bRank }
                return a.pickNumber < b.pickNumber
            }
            Group {
                if sorted.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "person")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("\(name) hasn't drafted yet")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    List(sorted) { pick in
                        HStack {
                            PlayerPortrait(playerID: pick.playerID, name: pick.playerName, team: pick.playerTeam, position: pick.playerPosition, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pick.playerName)
                                    .font(.subheadline.weight(.medium))
                                Text(posTeamLine(pick))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("R\(pick.round) P\(pick.pickNumber)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            Haptics.light()
                            inspectDetail = BBPlayerRef(
                                playerID: pick.playerID, name: pick.playerName,
                                team: pick.playerTeam, position: pick.playerPosition
                            )
                        }
                    }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { inspectMemberID = nil }
                }
            }
        }
        .sheet(item: $inspectDetail) { ref in
            BestBallPlayerDetailSheet(viewModel: viewModel, player: ref)
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Roster Sheet

    /// Fills the league's lineup slots with drafted players (dedicated
    /// slots first, FLEX-style slots after — the constraints array is
    /// already in that order) and returns the leftovers as bench. Earlier
    /// picks fill first, so slot assignment mirrors draft priority.
    private func slotAssignments(
        _ state: BestBallDraftState, roster: [BestBallPick]
    ) -> (starters: [(slot: String, pick: BestBallPick?)], bench: [BestBallPick]) {
        let (_, constraints) = BestBallLineupConfig.requirements(for: state.league)
        let ordered = roster.sorted { $0.pickNumber < $1.pickNumber }
        // Matching (earlier picks take open slots first), so an NBA combo
        // player slides to his other position instead of blocking a slot.
        let slots = constraints.flatMap { c in Array(repeating: c, count: c.count) }
        let positions = Dictionary(ordered.map { ($0.playerID, $0.playerPosition) }, uniquingKeysWith: { a, _ in a })
        let owner = BestBallScoringEngine.matchSlots(players: ordered.map(\.playerID), positions: positions, slots: slots)
        let starters: [(String, BestBallPick?)] = slots.enumerated().map { i, slot in (slot.label, owner[i].map { ordered[$0] }) }
        let placed = Set(owner.compactMap { $0 })
        return (starters, ordered.indices.filter { !placed.contains($0) }.map { ordered[$0] })
    }

    /// "1/3 WR"-style chips: drafted count vs the league's draft minimum
    /// for each constrained position.
    private func positionCountChips(_ state: BestBallDraftState, roster: [BestBallPick]) -> some View {
        let league = state.league
        let minimums = BestBallLineupConfig.groupedMinimums(BestBallLineupConfig.draftMinimums(for: league), sport: league.sport)
        // A combo player counts toward each group he can fill; "met" comes
        // from the matching, so one PF/C can't satisfy F and C at once.
        var counts: [String: Int] = [:]
        for pick in roster {
            for group in BestBallLineupConfig.draftGroups(pick.playerPosition, sport: league.sport) { counts[group, default: 0] += 1 }
        }
        let unmet = BestBallLineupConfig.unmetMinimums(positions: roster.map(\.playerPosition),
                                                       minimums: BestBallLineupConfig.draftMinimums(for: league), sport: league.sport)
        let ordered = minimums.sorted { a, b in
            let order = ["QB", "RB", "WR", "TE", "SP", "PG", "SG", "G", "SF", "PF", "F", "C", "W", "D", "G", "GK", "DEF", "MID", "FWD"]
            return (order.firstIndex(of: a.key) ?? 99) < (order.firstIndex(of: b.key) ?? 99)
        }
        return HStack(spacing: 8) {
            ForEach(ordered, id: \.key) { position, need in
                let have = counts[position] ?? 0
                let met = (unmet[position] ?? 0) == 0
                Text("\(have)/\(need) \(position)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(met ? Color.green : Color.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((met ? Color.green : Color.orange).opacity(0.12))
                    .clipShape(Capsule())
            }
            Spacer()
            Text("\(roster.count)/\(league.rosterSize) drafted")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var rosterSheet: some View {
        NavigationStack {
            Group {
                if let state, let myID = viewModel.myMemberID {
                    let roster = state.roster(for: myID)
                    let (starters, bench) = slotAssignments(state, roster: roster)
                    let benchSlots = max(0, state.league.rosterSize - starters.count)
                    List {
                        Section("Starters") {
                            ForEach(Array(starters.enumerated()), id: \.offset) { _, entry in
                                rosterSlotRow(slot: entry.slot, pick: entry.pick)
                            }
                        }
                        Section("Bench") {
                            ForEach(bench) { pick in
                                rosterSlotRow(slot: "BN", pick: pick)
                            }
                            ForEach(0..<max(0, benchSlots - bench.count), id: \.self) { _ in
                                rosterSlotRow(slot: "BN", pick: nil)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .safeAreaInset(edge: .bottom) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            positionCountChips(state, roster: roster)
                                .padding(.horizontal, 16)
                        }
                        .padding(.vertical, 10)
                        .background(.thinMaterial)
                    }
                } else {
                    Text("Loading...")
                }
            }
            .navigationTitle("My Roster")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showRoster = false }
                }
            }
        }
        .sheet(item: $rosterDetail) { ref in
            BestBallPlayerDetailSheet(viewModel: viewModel, player: ref)
        }
    }

    private func rosterSlotRow(slot: String, pick: BestBallPick?) -> some View {
        rosterSlotRowContent(slot: slot, pick: pick)
            .contentShape(Rectangle())
            .onTapGesture {
                guard let pick else { return }
                Haptics.light()
                rosterDetail = BBPlayerRef(
                    playerID: pick.playerID, name: pick.playerName,
                    team: pick.playerTeam, position: pick.playerPosition
                )
            }
    }

    private func rosterSlotRowContent(slot: String, pick: BestBallPick?) -> some View {
        HStack(spacing: 12) {
            Text(slot)
                .font(.caption.weight(.bold))
                .foregroundStyle(pick == nil ? Color.secondary : .white)
                .frame(width: 46, height: 24)
                .background(pick == nil ? Color(.systemGray5) : brandPurple)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            if let pick {
                PlayerPortrait(playerID: pick.playerID, name: pick.playerName, team: pick.playerTeam, position: pick.playerPosition, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pick.playerName)
                        .font(.subheadline.weight(.medium))
                    Text(posTeamLine(pick))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("R\(pick.round)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Text("Empty")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
    }

    // MARK: - Helpers

    /// Surname for the ticker pill, skipping generational suffixes so
    /// "Deebo Samuel Sr." shows "Samuel", not "Sr.".
    private func tickerLastName(_ fullName: String) -> String {
        let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv", "v"]
        let parts = fullName.split(separator: " ")
        if let surname = parts.last(where: { part in
            let cleaned = String(part).lowercased().trimmingCharacters(in: .punctuationCharacters)
            return !suffixes.contains(cleaned)
        }) {
            return String(surname)
        }
        return fullName
    }

    /// "RB • PHI • Bye 10" — the bye segment appears for NFL/CFB teams
    /// with a loaded bye table (CFB can list several: "Bye 6,12").
    private func posTeamLine(_ pick: BestBallPick) -> String {
        var line = "\(pick.playerPosition) • \(pick.playerTeam)"
        if let bye = viewModel.byeLabel(forTeam: pick.playerTeam) {
            line += " • Bye \(bye)"
        }
        return line
    }

    /// Number of picks before the user's next turn (1 = up next). nil when
    /// the user has no remaining pick. Walks the snake order forward from
    /// the current pick using the same order logic as onTheClockMemberID.
    private func picksUntilMyTurn(_ state: BestBallDraftState) -> Int? {
        guard let myID = viewModel.myMemberID, !state.isDraftComplete else { return nil }
        let memberCount = state.members.count
        guard memberCount > 0 else { return nil }
        func memberID(forPick pickNumber: Int) -> String? {
            let round = ((pickNumber - 1) / memberCount) + 1
            let indexInRound = (pickNumber - 1) % memberCount
            let position = (round % 2 == 0) ? (memberCount - 1 - indexInRound) : indexInRound
            if !state.league.draftOrder.isEmpty, position < state.league.draftOrder.count {
                return state.league.draftOrder[position]
            }
            return state.members.first(where: { $0.slotIndex == position })?.id
        }
        // A full snake cycle (there and back) is the farthest a next turn
        // can be; scanning two rounds' worth covers it.
        for offset in 0..<(2 * memberCount) {
            let pick = state.currentPickNumber + offset
            guard pick <= state.totalPicks else { return nil }
            if memberID(forPick: pick) == myID { return offset }
        }
        return nil
    }

    private var positionsForSport: [String] {
        guard let league = viewModel.currentLeague else { return [] }
        switch league.sport {
        // NBA players carry ESPN fantasy's PG/SG/SF/PF/C eligibility; the
        // NCAAB pool is G / F / C only (see nbaEligible).
        case "NBA": return ["PG", "SG", "SF", "PF", "C"]
        case "NCAAB": return ["G", "F", "C"]
        case "NHL": return ["C", "W", "D", "G"]
        case "MLB":
            if league.isDingersOnly {
                return ["C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "OF", "DH"]
            }
            return ["SP", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "OF", "DH"]
        // Best Ball lineups have no kicker slot, so K is removed from
        // the filter dropdown. The player pool already filters them out
        // upstream — the dropdown is the only place a leftover "K"
        // option could appear.
        case "NFL", "CFB": return ["QB", "RB", "WR", "TE"]
        case "EPL": return ["GK", "DEF", "MID", "FWD"]
        default: return []
        }
    }

    /// 2+ QB starters (dedicated or superflex) reorder the draft board —
    /// QBs rise dramatically on the 2QB ADP market.
    private var isSuperflexLeague: Bool {
        guard let league = viewModel.currentLeague else { return false }
        return league.nflSflexStarters >= 1 || league.nflQbStarters >= 2
    }

    private func filteredPlayers(_ state: BestBallDraftState) -> [BestBallPlayer] {
        let pickedIDs = state.pickedPlayerIDs()
        var players = viewModel.availablePlayers.filter { !pickedIDs.contains($0.id) }

        if let pos = selectedPosition {
            if pos == "OF" {
                players = players.filter { ["OF", "LF", "CF", "RF"].contains($0.position) }
            } else {
                players = players.filter { BestBallLineupConfig.matchesFilter($0.position, pos, sport: state.league.sport) }
            }
        }

        if let team = selectedTeam {
            players = players.filter { $0.team == team }
        }

        if !searchText.isEmpty {
            let query = searchText.lowercased()
            players = players.filter {
                $0.name.lowercased().contains(query) ||
                $0.team.lowercased().contains(query)
            }
        }

        // NFL: order by the league-format market ADP (2QB board for
        // superflex), projections for anyone the market doesn't draft.
        if viewModel.currentLeague?.sport == "NFL" {
            let superflex = isSuperflexLeague
            players.sort { a, b in
                switch (a.adp(superflex: superflex), b.adp(superflex: superflex)) {
                case let (x?, y?): return x < y
                case (.some, .none): return true
                case (.none, .some): return false
                default: return a.projectedPoints > b.projectedPoints
                }
            }
        }

        // Sort by last season HR for dingers-only drafts
        if viewModel.currentLeague?.isDingersOnly == true {
            players.sort { $0.lastSeasonHR > $1.lastSeasonHR }
        }

        // Tapped-column sort overrides the board's default order.
        if let column = sortColumn {
            switch column {
            case .adp:
                let superflex = isSuperflexLeague
                players.sort { a, b in
                    switch (a.adp(superflex: superflex), b.adp(superflex: superflex)) {
                    case let (x?, y?): return sortAscending ? x < y : x > y
                    case (.some, .none): return true
                    case (.none, .some): return false
                    default: return a.projectedPoints > b.projectedPoints
                    }
                }
            case .avg:
                players.sort { a, b in
                    let x = a.avgPointsPerMatch ?? -1
                    let y = b.avgPointsPerMatch ?? -1
                    return sortAscending ? x < y : x > y
                }
            case .proj:
                players.sort {
                    sortAscending
                        ? $0.projectedPoints < $1.projectedPoints
                        : $0.projectedPoints > $1.projectedPoints
                }
            }
        }

        return players
    }

    /// Seconds left on the current pick, derived from the VM's pick
    /// clock (last pick landing, or draft-open time during the pre-pick
    /// countdown) — so backing out of the draft and re-entering doesn't
    /// restart the countdown, and pick 1 gets its full clock after the
    /// in-draft countdown.
    private func remainingSeconds() -> Int {
        if let start = viewModel.currentLeague?.draftStartTime, start > Date() {
            return max(0, Int(ceil(start.timeIntervalSinceNow)))
        }
        return viewModel.draftSecondsRemaining()
    }

    private func startTimer() {
        pickTimer = remainingSeconds()
        timerTask?.cancel()
        timerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.25))
                guard !Task.isCancelled else { break }
                pickTimer = remainingSeconds()
            }
        }
    }
}
