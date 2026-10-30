import SwiftUI

// MARK: - Season-long tournament (shared by NFL and NBA)

struct BBTLobbyView: View {
    @Bindable var viewModel: BestBallTournamentViewModel
    @State private var pollingOwner = UUID()
    @State private var showBuilder = false
    @State private var showRules = false
    private var config: BBTConfig { viewModel.config }
    private var ranked: Bool { viewModel.isLocked && !viewModel.bots.isEmpty }
    private var playerTotals: [String: Double] { BBTSeasonStyle.playerTotals(viewModel.weekPoints) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                BBTSeasonHeader(config: config, status: viewModel.isSettled ? .settled : (viewModel.isLocked ? .live : .open),
                                week: viewModel.currentWeek, fieldSize: viewModel.fieldSize,
                                entryCount: viewModel.myEntries.count, bestRank: viewModel.bestRank)
                if let error = viewModel.error {
                    Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                if viewModel.canAddEntry {
                    Button { showBuilder = true } label: {
                        Label(viewModel.myEntries.isEmpty ? "Build your roster · \(config.entryFeeRR) RR" : "Add entry · \(config.entryFeeRR) RR", systemImage: "plus.circle.fill")
                    }.buttonStyle(DuelPrimaryButtonStyle()).disabled(viewModel.pool.isEmpty)
                    Text("$\(config.budget) draft budget · \(config.rosterSize) players · Entries lock \(viewModel.lockTime.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                myEntries
                rulesCard
                leaderboardCard
            }
            .padding(16).padding(.bottom, 24)
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("\(config.sport) Best Ball")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadAll()
            if !Task.isCancelled { viewModel.startLivePolling(owner: pollingOwner) }
        }
        .onDisappear { viewModel.stopLivePolling(owner: pollingOwner) }
        .pullToRefresh { await viewModel.loadAll(force: true) }
        .navigationDestination(isPresented: $showBuilder) { BBTBuilderView(viewModel: viewModel) }
    }

    @ViewBuilder private var myEntries: some View {
        if !viewModel.myEntries.isEmpty {
            VStack(spacing: 12) {
                HStack {
                    DuelSectionHeading(title: "My entries", subtitle: "Tap a team for its roster and weekly scores")
                    Text("\(viewModel.myEntries.count)").font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple)
                        .padding(8).background(DuelStyle.purple.opacity(0.09), in: Circle())
                }
                let totals = playerTotals
                ForEach(viewModel.myStandings.sorted { $0.entry.entryNumber < $1.entry.entryNumber }) { standing in
                    NavigationLink {
                        BBTEntryDetailView(viewModel: viewModel, standing: standing)
                    } label: {
                        BBTEntryCard(standing: standing, config: config, rankAvailable: ranked, playerTotals: totals,
                                     isBest: ranked && standing.rank == viewModel.bestRank)
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var rulesCard: some View {
        DisclosureGroup(isExpanded: $showRules) {
            VStack(alignment: .leading, spacing: 14) {
                rule("dollarsign.circle", "$\(config.budget) draft budget", "Build a \(config.rosterSize)-player team using each player’s listed draft price.")
                rule("person.3.sequence.fill", "Roster requirements", config.rosterRule)
                rule("bolt.fill", "Your best lineup, automatically", config.lineupRule)
                rule("trophy.fill", "Season-long competition", "\(config.totalWeeks) weeks · \(config.botCount.formatted()) bots · up to \(config.maxEntriesPerUser) entries. Highest season total wins.")
            }.padding(.top, 14)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bolt.shield.fill").font(.title3).foregroundStyle(DuelStyle.purple)
                VStack(alignment: .leading, spacing: 4) {
                    Text("How it works").font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                    Text("Best lineup scores every week").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .tint(DuelStyle.purple).padding(16)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
    }

    private func rule(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(DuelStyle.purple).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var leaderboardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DuelSectionHeading(title: "Leaderboard", subtitle: "\(viewModel.fieldSize.formatted()) entries")
                if viewModel.isScoring { ProgressView().controlSize(.small).accessibilityLabel("Updating scores") }
                NavigationLink { BBTLeaderboardView(viewModel: viewModel) } label: {
                    Text("See all").font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple).frame(minHeight: 44)
                }
            }
            VStack(spacing: 0) {
                if viewModel.standings.isEmpty {
                    Text(viewModel.isLoading ? "Loading the field…" : "Entries will appear here.")
                        .font(.subheadline).foregroundStyle(.secondary).padding(20).frame(maxWidth: .infinity)
                } else {
                    ForEach(viewModel.standings.prefix(10)) { standing in
                        NavigationLink { BBTEntryDetailView(viewModel: viewModel, standing: standing) } label: {
                            BBTStandingRow(standing: standing, rankAvailable: ranked)
                        }.buttonStyle(.plain)
                        if standing.id != viewModel.standings.prefix(10).last?.id { Divider().padding(.horizontal, 14) }
                    }
                }
            }
            .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
        }
    }
}

// MARK: - Full leaderboard

struct BBTLeaderboardView: View {
    @Bindable var viewModel: BestBallTournamentViewModel
    @State private var pollingOwner = UUID()
    @State private var shown = 100
    @State private var search = ""
    private var rows: [BBTStanding] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return query.isEmpty ? Array(viewModel.standings.prefix(shown))
            : viewModel.standings.filter { $0.entry.entryName.lowercased().contains(query) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                DuelSectionHeading(title: "The season race", subtitle: "\(viewModel.fieldSize.formatted()) entries · \(viewModel.config.seasonLabel)")
                if rows.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "No entries yet" : "No matching entries", systemImage: "magnifyingglass")
                }
                ForEach(rows) { standing in
                    NavigationLink { BBTEntryDetailView(viewModel: viewModel, standing: standing) } label: {
                        BBTStandingRow(standing: standing, rankAvailable: viewModel.isLocked && !viewModel.bots.isEmpty)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DuelStyle.border))
                    }.buttonStyle(.plain)
                }
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, shown < viewModel.standings.count {
                    Button("Show more entries") { shown += 200 }.buttonStyle(DuelPrimaryButtonStyle())
                }
            }.padding(16).padding(.bottom, 24)
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .searchable(text: $search, prompt: "Search entries")
        .navigationTitle("\(viewModel.config.sport) leaderboard")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { viewModel.startLivePolling(owner: pollingOwner) }
        .onDisappear { viewModel.stopLivePolling(owner: pollingOwner) }
    }
}

// MARK: - Entry detail

struct BBTEntryDetailView: View {
    @Bindable var viewModel: BestBallTournamentViewModel
    @State private var pollingOwner = UUID()
    let standing: BBTStanding
    @State private var showEditor = false
    @State private var detailPlayer: BBPlayerRef?
    @Environment(\.dynamicTypeSize) private var textSize
    // A pushed detail keeps following live updates rather than freezing the tapped score.
    private var current: BBTStanding { viewModel.standings.first { $0.id == standing.id } ?? standing }
    private var seasonByPlayer: [String: Double] { BBTSeasonStyle.playerTotals(viewModel.weekPoints) }
    private var rosterPositions: [String] {
        viewModel.config.positions + Set(current.entry.picks.map(\.position)).subtracting(viewModel.config.positions).sorted()
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                entryHeader
                VStack(alignment: .leading, spacing: 14) {
                    DuelSectionHeading(title: "Season roster", subtitle: viewModel.ownershipAvailable
                                       ? "Rostered across \(viewModel.ownership.entryCount.formatted()) entries, including bots"
                                       : "Roster percentages appear when the full field loads")
                    let totals = seasonByPlayer
                    ForEach(rosterPositions, id: \.self) { position in
                        let picks = current.entry.picks.filter { $0.position == position }.sorted { $0.price > $1.price }
                        if !picks.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack {
                                    Text(BBTSeasonStyle.positionName(position)).font(.subheadline.weight(.bold))
                                    Text("\(picks.count)").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("SEASON PTS").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                }.padding(.vertical, 12)
                                .overlay(alignment: .bottom) { Divider() }
                                ForEach(picks, id: \.playerID) { pick in
                                    Button {
                                        detailPlayer = BBPlayerRef(playerID: pick.playerID, name: pick.name, team: pick.team, position: pick.position)
                                    } label: {
                                        BBTSeasonRosterRow(pick: pick, points: totals[pick.playerID] ?? 0,
                                                           ownership: viewModel.ownershipLabel(for: pick.playerID), bye: viewModel.byeLabel(pick.team))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    if pick.playerID != picks.last?.playerID { Divider().padding(.leading, 59) }
                                }
                            }.padding(.horizontal, 14)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
                            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
                        }
                    }
                }
                if !current.weeklyPoints.isEmpty {
                    BBTWeeklyScorecard(points: current.weeklyPoints, currentWeek: viewModel.currentWeek, settled: viewModel.isSettled)
                }
            }.padding(16).padding(.bottom, 24)
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("\(viewModel.config.sport) entry")
        .toolbar {
            if !viewModel.isLocked, current.entry.isCurrentUser {
                ToolbarItem(placement: .topBarTrailing) { Button("Edit roster") { showEditor = true }.tint(DuelStyle.purple) }
            }
        }
        .navigationDestination(isPresented: $showEditor) { BBTBuilderView(viewModel: viewModel, editing: current.entry) }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detailPlayer) { ref in
            BestBallPlayerDetailSheet(viewModel: nil, player: ref, sportOverride: viewModel.config.sport)
        }
        .task {
            await viewModel.loadByeWeeksIfNeeded()
            if !Task.isCancelled { viewModel.startLivePolling(owner: pollingOwner) }
        }
        .onDisappear { viewModel.stopLivePolling(owner: pollingOwner) }
    }

    private var entryHeader: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DuelEyebrow(text: "\(viewModel.config.sport) / ENTRY \(String(format: "%02d", current.entry.entryNumber))", color: DuelStyle.lime)
                Spacer(minLength: 4)
                FantasyCompetitionBadge(status: viewModel.isSettled ? .settled : (viewModel.isLocked ? .live : .open), onHero: true)
            }
            Text(current.entry.entryName).font(.title.weight(.heavy)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
            layout {
                BBTSeasonMetric(value: viewModel.isLocked && !viewModel.bots.isEmpty ? "#\(current.rank.formatted())" : "—", label: viewModel.isSettled ? "Final rank" : "Rank", onHero: true, highlighted: true)
                BBTSeasonMetric(value: String(format: "%.1f", current.totalPoints), label: "Season points", onHero: true)
                BBTSeasonMetric(value: "$\(current.entry.spent)", label: "of $\(viewModel.config.budget) budget", onHero: true)
            }
            Label("\(current.entry.picks.count) players · Best lineup scores automatically", systemImage: "bolt.fill")
                .font(.caption2).foregroundStyle(.white.opacity(0.7))
        }.padding(20).background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 24))
    }
}

// MARK: - Roster Builder

struct BBTBuilderView: View {
    @Bindable var viewModel: BestBallTournamentViewModel
    /// Pre-lock edit of an existing entry (nil = new entry).
    var editing: BBTEntry? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [BBTPlayer] = []
    @State private var seededFromEntry = false
    @State private var detailPlayer: BBPlayerRef? = nil
    @FocusState private var searchFocused: Bool
    @State private var positionFilter: String = "ALL"
    @State private var search = ""
    @State private var showSubmitted = false
    private var brandPurple: Color { DuelStyle.purple }

    private var spent: Int { picks.reduce(0) { $0 + $1.price } }
    private var remaining: Int { viewModel.config.budget - spent }
    private var violation: String? { BBTRosterRules.violation(for: picks, config: viewModel.config) }

    private var filtered: [BBTPlayer] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return viewModel.pool.filter { p in
            (positionFilter == "ALL" || p.position == positionFilter)
                && (q.isEmpty || p.name.lowercased().contains(q) || p.team.lowercased().contains(q))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                budgetBar
                rosterStrip
                filterChips
            }
            // Tapping anywhere above the list puts the keyboard away
            // (simultaneous, so chips and roster-strip buttons still work).
            .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
            playerList
            submitBar
                .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(editing == nil ? "Build Roster" : "Edit Roster")
        .onAppear {
            guard let editing, !seededFromEntry else { return }
            seededFromEntry = true
            picks = editing.picks.compactMap { pick in
                viewModel.pool.first { $0.id == pick.playerID }
                    ?? BBTPlayer(id: pick.playerID, name: pick.name, team: pick.team, position: pick.position,
                                 price: pick.price, adp: nil, projectedPoints: 0)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detailPlayer) { ref in
            let selected = picks.contains { $0.id == ref.playerID }
            let player = viewModel.pool.first { $0.id == ref.playerID }
            let canAdd = !selected && player.map { BBTRosterRules.canAdd($0, to: picks, config: viewModel.config) == nil } ?? false
            BestBallPlayerDetailSheet(
                viewModel: nil, player: ref, sportOverride: viewModel.config.sport,
                onDraft: canAdd ? { if let player { picks.append(player) } } : nil
            )
        }
        .task { await viewModel.loadByeWeeksIfNeeded() }
        .alert("Entry submitted", isPresented: $showSubmitted) {
            Button("Done") { dismiss() }
        } message: {
            Text("Your roster is in. Best ball scoring starts Week 1.")
        }
    }

    private var budgetBar: some View {
        VStack(spacing: 6) {
            HStack {
                Text("BUDGET").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                Spacer()
                Text("$\(spent) / $\(viewModel.config.budget)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(remaining < 0 ? .red : .primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.systemGray5))
                    Capsule().fill(remaining < 0 ? Color.red : brandPurple)
                        .frame(width: geo.size.width * min(1, Double(spent) / Double(viewModel.config.budget)))
                }
            }
            .frame(height: 8)
            HStack {
                Text("$\(max(0, remaining)) remaining").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(picks.count)/\(viewModel.config.rosterSize) players").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.card)
    }

    private var rosterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(picks) { player in
                    VStack(spacing: 5) {
                        Button {
                            detailPlayer = BBPlayerRef(playerID: player.id, name: player.name, team: player.team, position: player.position)
                        } label: {
                            VStack(spacing: 6) {
                                PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 40)
                                Text(player.name.split(separator: " ").last.map(String.init) ?? player.name)
                                    .font(.caption2.weight(.bold)).lineLimit(1)
                            }.frame(width: 78).padding(.top, 13)
                        }.buttonStyle(.plain).accessibilityLabel("View \(player.name)")
                        Text("\(player.position) · $\(player.price)").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 10)
                    .background(DuelStyle.page, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DuelStyle.border))
                    .overlay(alignment: .topTrailing) {
                        Button { picks.removeAll { $0.id == player.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 17, weight: .semibold))
                                .symbolRenderingMode(.palette).foregroundStyle(.white, DuelStyle.logoPurple)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).offset(x: 12, y: -10)
                            .accessibilityLabel("Remove \(player.name)")
                    }
                    .padding(.trailing, 3)
                }
                if picks.isEmpty {
                    Label("Your team starts here. Add players below.", systemImage: "person.crop.rectangle.stack")
                        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 14)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Color.card)
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["ALL"] + viewModel.config.positions, id: \.self) { pos in
                    let count = picks.filter { $0.position == pos }.count
                    Button {
                        positionFilter = pos
                    } label: {
                        HStack(spacing: 4) {
                            Text(pos)
                            if pos != "ALL", let min = viewModel.config.minByPosition[pos] {
                                Text("\(count)/\(min)+").font(.caption2)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(positionFilter == pos ? DuelStyle.logoPurple : Color.chip)
                        .foregroundStyle(positionFilter == pos ? .white : .primary)
                        .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private var playerList: some View {
        VStack(spacing: 0) {
            // Inline search — the navigation-bar `.searchable` field was
            // hidden until the list was pulled down, so it read as "no search".
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search players or teams", text: $search)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .submitLabel(.done)
                    .onSubmit { searchFocused = false }
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(Color.chip)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            List {
                ForEach(filtered) { p in
                    let selected = picks.contains { $0.id == p.id }
                    let blocker = selected ? nil : BBTRosterRules.canAdd(p, to: picks, config: viewModel.config)
                    HStack(spacing: 10) {
                        // Name / team: opens the game-log card (like DFS).
                        Button {
                            detailPlayer = BBPlayerRef(playerID: p.id, name: p.name, team: p.team, position: p.position)
                        } label: {
                            HStack(spacing: 10) {
                                PlayerPortrait(playerID: p.id, name: p.name, team: p.team, position: p.position, size: 44)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.name).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Text([p.position, p.team,
                                          p.adp.map { "ADP \(String(format: "%.0f", $0))" },
                                          viewModel.byeLabel(p.team)].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // Price + add/remove: toggles the pick.
                        Button {
                            if selected { picks.removeAll { $0.id == p.id } }
                            else if blocker == nil { picks.append(p) }
                        } label: {
                            HStack(spacing: 8) {
                                Text("$\(p.price)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(blocker == nil || selected ? .primary : .tertiary)
                                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                                    .foregroundStyle(selected ? brandPurple : (blocker == nil ? Color.secondary : Color(.systemGray4)))
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!selected && blocker != nil)
                        .accessibilityLabel(selected ? "Remove \(p.name)" : "Add \(p.name), \(p.price) draft dollars")
                        .accessibilityHint(blocker ?? "")
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(selected ? brandPurple.opacity(0.06) : Color.card)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private var submitBar: some View {
        VStack(spacing: 6) {
            if let v = violation {
                Text(v).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(editing == nil ? "Roster is legal · \(viewModel.config.entryFeeRR) RR entry" : "Roster is legal · edits are free until lock")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                Task {
                    if let editing {
                        if await viewModel.updateEntry(entryID: editing.id, picks: picks) { dismiss() }
                    } else if await viewModel.submitEntry(picks: picks) {
                        showSubmitted = true
                    }
                }
            } label: {
                Text(viewModel.isSubmitting ? (editing == nil ? "Submitting…" : "Saving…")
                     : (editing == nil ? "Submit Entry #\(viewModel.myEntries.count + 1)" : "Save Changes"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(violation == nil && !viewModel.isSubmitting ? DuelStyle.logoPurple : Color(.systemGray4))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(violation != nil || viewModel.isSubmitting)
            if let error = viewModel.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(Color.card)
    }
}
