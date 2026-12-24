import SwiftUI

struct DFSLineupBuilderView: View {
    @Bindable var viewModel: DFSViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draftContext: DFSLineupDraftContext?
    @State private var showSortOptions = false
    /// Waiting on the entry save; the builder stays open until it lands.
    @State private var isSubmitting = false
    @State private var confirmWithdraw = false
    @State private var submitError: String?
    @State private var inspectedPlayer: DFSPlayer?
    @State private var showSearch = false

    private var brandPurple: Color {
        DuelStyle.logoPurple
    }

    var body: some View {
        VStack(spacing: 0) {
            salaryBar
            lineupSlots
            if !viewModel.selectedPlayersNeedingReview.isEmpty {
                Label("Review saved picks — check their current availability before lock.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if viewModel.tournament?.isSingleGame != true && viewModel.sport != "PGA" && viewModel.sport != "UFC" && viewModel.sport != "NASCAR" {
                positionFilters
            }
            if !viewModel.gameMatchupLabels.isEmpty && viewModel.tournament?.isSingleGame != true && viewModel.sport != "PGA" && viewModel.sport != "NASCAR" {
                gameFilters
            }

            if showSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search players…", text: $viewModel.searchText)
                        .font(.subheadline)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.chip)
            }

            Divider()

            playerList

            submitFooter
        }
        .onAppear { draftContext = viewModel.beginLineupEditing() }
        .onChange(of: viewModel.selectedPlayerIDs) { viewModel.saveLineupDraft(draftContext) }
        .onChange(of: viewModel.mvpPlayerID) { viewModel.saveLineupDraft(draftContext) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { viewModel.saveLineupDraft(draftContext) }
        }
        .task { await viewModel.reprobeSoccerConfirmedXIIfNeeded() }
        .task(id: viewModel.averagePointsContextKey) {
            await viewModel.loadAveragePoints()
        }
        .onDisappear { viewModel.endLineupEditing(draftContext) }
        .navigationTitle("Build Lineup")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                let allSlateEntries: [DFSEntryRecord] = {
                    guard let current = viewModel.tournament else { return [] }
                    let currentBase = viewModel.baseTournamentID(current.id)
                    let currentType = current.tournamentType
                    var entries: [DFSEntryRecord] = []

                    // Slate identity = tournament ID minus the trailing field
                    // size (and any -iN instance suffix). "pga-401811949-2000"
                    // → "pga-401811949", "mlb-20260610-eve-5" → "mlb-20260610-eve".
                    @MainActor func slateIdentity(_ id: String) -> String {
                        let base = viewModel.baseTournamentID(id)
                        let parts = base.components(separatedBy: "-")
                        if let last = parts.last, Int(last) != nil, parts.count > 1 {
                            return parts.dropLast().joined(separator: "-")
                        }
                        return base
                    }
                    let currentIdentity = slateIdentity(current.id)

                    // 1. Public entries from `userEntryRecords` — the original
                    //    behavior.
                    for (tid, records) in viewModel.userEntryRecords {
                        let entryBase = viewModel.baseTournamentID(tid)
                        if current.isSingleGame {
                            // For single-game: only show lineups from the same game
                            // Single-game IDs encode the matchup, so strip the type suffix
                            // e.g. "mlb-20260511-sg-LAA@CLE-h2h" → game part is "mlb-20260511-sg-LAA@CLE"
                            let currentGamePart = currentBase.components(separatedBy: "-").dropLast().joined(separator: "-")
                            let entryGamePart = entryBase.components(separatedBy: "-").dropLast().joined(separator: "-")
                            if currentGamePart == entryGamePart {
                                entries.append(contentsOf: records)
                            }
                        } else {
                            // Same type AND same slate. Matching on type alone
                            // offered LAST week's PGA lineups (both events are
                            // `.main`) — importing those fills the builder with
                            // $0 stubs for players not in this week's field.
                            if DFSTournamentType.from(tournamentID: tid) == currentType,
                               slateIdentity(tid) == currentIdentity {
                                entries.append(contentsOf: records)
                            }
                        }
                    }

                    // 2. Private contest entries submitted by the user that
                    //    share the same slate/game as the builder. Converted
                    //    into synthetic DFSEntryRecord rows so they slot into
                    //    the same import menu and `loadLineupFromEntry` path.
                    guard let myUUID = viewModel.userID.flatMap(UUID.init(uuidString:)) else { return entries }
                    // Extract the 8-digit YYYYMMDD date prefix from a
                    // tournament ID (e.g. `mlb-20260606-2000` → `20260606`).
                    // Used to gate import suggestions to the same slate date —
                    // yesterday's private MLB main slate shouldn't get offered
                    // for import into today's main slate builder.
                    func dateKey(_ tid: String) -> String? {
                        let parts = tid.components(separatedBy: "-")
                        return parts.first(where: { $0.count == 8 && Int($0) != nil })
                    }
                    let currentDateKey = dateKey(currentBase)
                    for contest in viewModel.myPrivateContests {
                        let parentBase = viewModel.baseTournamentID(contest.parentTournamentID)
                        let parentType = DFSTournamentType.from(tournamentID: contest.parentTournamentID)
                        let matches: Bool = {
                            if current.isSingleGame {
                                let currentGamePart = currentBase.components(separatedBy: "-").dropLast().joined(separator: "-")
                                let parentGamePart = parentBase.components(separatedBy: "-").dropLast().joined(separator: "-")
                                return parentGamePart == currentGamePart
                            }
                            // Main/evening: same type AND same date. Without
                            // the date check, yesterday's main slate private
                            // contest shows up as importable into today's
                            // builder — and the player IDs may not even
                            // exist in today's slate.
                            guard parentType == currentType else { return false }
                            guard let cdk = currentDateKey, let pdk = dateKey(parentBase) else { return false }
                            return cdk == pdk
                        }()
                        guard matches else { continue }
                        guard let entry = (viewModel.privateContestEntries[contest.id] ?? []).first(where: { $0.userID == myUUID }) else { continue }
                        // Skip if we'd re-import the lineup the user is already editing
                        guard entry.lineupPlayerIDs != viewModel.selectedPlayers.map(\.id) else { continue }
                        let synthetic = DFSEntryRecord(
                            id: "priv-\(contest.id.uuidString)",
                            tournamentID: contest.parentTournamentID,
                            userID: viewModel.userID ?? "",
                            lineupPlayerIDs: entry.lineupPlayerIDs,
                            submittedAt: entry.submittedAt,
                            lineupTotalPoints: entry.lineupTotalPoints,
                            displayName: "Private: \(contest.name)",
                            lineupPlayerSalaries: nil,
                            lineupPlayerNames: nil,
                            lineupNumber: nil
                        )
                        entries.append(synthetic)
                    }
                    // Dedup by lineup-player-ID set: if a user submitted the
                    // same 6/10 players to multiple sibling tournaments
                    // (H2H + 5-Man + 2000-person, or main + evening), they
                    // shouldn't see the same lineup listed N times in the
                    // import menu — one entry per unique lineup is enough.
                    var seenLineups = Set<String>()
                    var deduped: [DFSEntryRecord] = []
                    for entry in entries {
                        let key = entry.lineupPlayerIDs.sorted().joined(separator: "|")
                        if seenLineups.insert(key).inserted {
                            deduped.append(entry)
                        }
                    }
                    return deduped
                }()
                // Hide Import during the late-swap window (slate locked): loading
                // a different saved lineup would overwrite the already-locked,
                // in-progress players and break the lineup the user is swapping.
                if !allSlateEntries.isEmpty && !viewModel.isTournamentLocked {
                    Menu {
                        ForEach(Array(allSlateEntries.enumerated()), id: \.offset) { idx, entry in
                            Button {
                                viewModel.loadLineupFromEntry(entry)
                            } label: {
                                let isPrivate = entry.id.hasPrefix("priv-")
                                let label: String = {
                                    if isPrivate, let name = entry.displayName {
                                        return name
                                    }
                                    let num = entry.lineupNumber ?? (idx + 1)
                                    let names = (entry.lineupPlayerNames ?? []).prefix(3).map {
                                        $0.components(separatedBy: " ").last ?? $0
                                    }.joined(separator: ", ")
                                    return "Lineup #\(num) — \(names)…"
                                }()
                                Label(label, systemImage: isPrivate ? "lock.shield" : "doc.on.clipboard")
                            }
                        }
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                            .font(.subheadline)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    Button {
                        showSearch.toggle()
                        if !showSearch { viewModel.searchText = "" }
                    } label: {
                        Image(systemName: showSearch ? "xmark" : "magnifyingglass")
                    }

                    Menu {
                        Button {
                            viewModel.sortOrder = .salary
                        } label: {
                            Label("Salary", systemImage: viewModel.sortOrder == .salary ? "checkmark" : "")
                        }
                        Button {
                            viewModel.sortOrder = .average
                        } label: {
                            Label("Average Pts", systemImage: viewModel.sortOrder == .average ? "checkmark" : "")
                        }
                        Button {
                            viewModel.sortOrder = .name
                        } label: {
                            Label("Name", systemImage: viewModel.sortOrder == .name ? "checkmark" : "")
                        }
                        Button {
                            viewModel.sortOrder = .position
                        } label: {
                            Label("Position", systemImage: viewModel.sortOrder == .position ? "checkmark" : "")
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
            }
        }
        .searchable(text: $viewModel.searchText, prompt: "Search players")
    }

    // MARK: - Salary Bar

    private var salaryBar: some View {
        let count = viewModel.selectedPlayers.count
        let spent = viewModel.selectedSalary
        let remaining = viewModel.salaryCap - spent
        let slots = viewModel.lineupSize - count
        let progress = viewModel.salaryCap > 0 ? Double(spent) / Double(viewModel.salaryCap) : 0
        let over = remaining < 0
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("$\(viewModel.formatSalary(abs(remaining)))")
                    .font(.duelScore(.title2))
                    .foregroundStyle(over ? Color(red: 1, green: 0.62, blue: 0.68) : DuelStyle.lime)
                Text(over ? "over cap" : "left")
                Spacer(minLength: 0)
                Text("\(count)/\(viewModel.lineupSize) players").monospacedDigit()
            }
            .font(.subheadline.weight(.bold))
            GeometryReader { geo in
                Capsule().fill(.white.opacity(0.18))
                    .overlay(alignment: .leading) {
                        Capsule().fill(over ? Color.red : DuelStyle.lime)
                            .frame(width: geo.size.width * min(1, max(0, progress)))
                    }
            }.frame(height: 6)
            HStack {
                Text("$\(viewModel.formatSalary(spent)) / $\(viewModel.formatSalary(viewModel.salaryCap))")
                Spacer(minLength: 4)
                if slots > 0 && !over {
                    Text("$\(viewModel.formatSalary(remaining / slots)) avg / spot")
                        .accessibilityLabel("\(remaining / slots) dollars per open spot")
                }
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(DuelHeroBackground())
    }

    // MARK: - Lineup Slots

    private var lineupSlots: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                let status = viewModel.slotStatus
                let isSG = viewModel.tournament?.isSingleGame == true
                ForEach(0..<status.count, id: \.self) { index in
                    let slot = status[index]
                    let slotLabel = isSG ? (index == 0 ? "MVP" : "FLEX") : slot.label
                    if let player = slot.player {
                        let playerIsMVP = isSG && viewModel.mvpPlayerID == player.id
                        filledSlot(player: player, slotLabel: slotLabel, isMVP: playerIsMVP, isSingleGame: isSG)
                    } else {
                        emptySlot(index: index, label: slotLabel, isMVP: isSG && index == 0)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(DuelStyle.page)
    }

    private func filledSlot(player: DFSPlayer, slotLabel: String, isMVP: Bool, isSingleGame: Bool) -> some View {
        let locked = viewModel.isPlayerLocked(player)
        // selectedPlayers already applies the frozen/canonical salary. Multiply
        // only the captain here, just as the budget bar and submit path do.
        let salary = Int(Double(player.salary) * (isMVP ? 1.5 : 1))
        let canPromote = isSingleGame && !isMVP && !locked && !viewModel.isTournamentLocked
        return ZStack(alignment: .topTrailing) {
            Button {
                if canPromote {
                    Haptics.light()
                    viewModel.setMVP(player)
                } else {
                    inspectedPlayer = player
                }
            } label: {
                DFSLineupPlayerTile(playerID: player.id, name: player.name, team: player.team,
                                    position: slotLabel, value: "$\(viewModel.formatSalary(salary))",
                                    isMVP: isMVP, compact: true, portraitPosition: player.position)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("builderSlot-\(player.id)")
            .accessibilityHint(canPromote ? "Make this player your MVP" : "View player details")

            // A separate sibling control with a generous target: removing a
            // player must never fall through to the captain-selection button.
            if locked {
                Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary).frame(width: 32, height: 32)
                    .background(Color.card, in: Circle()).accessibilityLabel("Locked")
            } else {
                Button {
                    Haptics.light()
                    viewModel.removePlayer(player)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.primary).frame(width: 20, height: 20)
                        .background(Color.card, in: Circle())
                        .overlay(Circle().strokeBorder(DuelStyle.border))
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(player.name)")
                .accessibilityIdentifier("removeSlot-\(player.id)")
            }
        }
    }

    private func emptySlot(index: Int, label: String? = nil, isMVP: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: isMVP ? "crown" : "plus.circle.dashed")
                .font(.title3).frame(height: 34)
            Text(label ?? "SLOT \(index + 1)").font(.caption2.weight(.bold))
            Text("OPEN").font(.system(size: 9, weight: .semibold))
            Text("—").font(.caption2)
        }
        .foregroundStyle(isMVP ? brandPurple : .secondary)
        .frame(width: 80).padding(.vertical, 8)
        .background(Color.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(DuelStyle.border, style: StrokeStyle(lineWidth: 1, dash: [4])))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open \(label ?? "roster") slot")
    }

    // MARK: - Position Filters

    private var positionFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                positionPill(label: "ALL", position: nil)
                ForEach(positionList, id: \.self) { pos in
                    positionPill(label: pos, position: pos)
                }
            }
            .padding(.horizontal, 16)
        }
        .background(Color.card)
    }

    /// Unique positions from the current player pool, in a logical order.
    /// "UTIL" is a virtual pill that shows all batters (MLB) or all skaters (NHL).
    private var positionList: [String] {
        let order: [String: Int] = [
            "PG": 0, "SG": 1, "SF": 2, "PF": 3, "C": 4, "G": 5, "F": 6,  // NBA
            "SP": 3, "RP": 11, "1B": 12, "2B": 13, "3B": 14, "SS": 15, "OF": 16, "UTIL": 17,  // MLB (SP before C)
            "W": 20, "D": 21,  // NHL
            "GK": 30, "DEF": 31, "MID": 32, "FWD": 33,  // Soccer
            "QB": 40, "RB": 41, "WR": 42, "TE": 43, "FLEX": 44, "SFLEX": 45, "DST": 46, "K": 47,  // Football
        ]
        // NBA positions are DK combos ("PG/SF"); pill by DK's slots instead.
        if viewModel.sport == "NBA" { return NBARosterSlots.filterPills }
        if viewModel.sport == "NCAAM" { return NBARosterSlots.collegeFilterPills }
        let excluded: Set<String> = ["—"]
        var unique = Set(viewModel.activePlayers.map(\.position)).subtracting(excluded)
        // Always include UTIL for MLB and NHL so users can browse all batters/skaters
        if viewModel.sport == "MLB" || viewModel.sport == "NHL" {
            unique.insert("UTIL")
        }
        // Virtual FLEX pill for football (RB/WR/TE) — matches the DK slot.
        // CFB also gets SFLEX (QB-eligible superflex, DK college classic).
        // Only for the positional classic slate — showdown's FLEX-anyone
        // slots don't need position pills beyond the real positions.
        if (viewModel.sport == "NFL" || viewModel.sport == "CFB"),
           viewModel.tournament?.isSingleGame != true {
            unique.insert("FLEX")
            if viewModel.sport == "CFB" {
                unique.insert("SFLEX")
                unique = unique.filter { !["K", "PK"].contains($0.uppercased()) }
            }
        }
        // NHL reads C, W, D, G like the roster, with UTIL (all skaters) last.
        let nhlOrder: [String: Int] = ["C": 0, "W": 1, "D": 2, "G": 3, "UTIL": 9]
        let rank: (String) -> Int = viewModel.sport == "NHL"
            ? { nhlOrder[$0] ?? 8 }
            : { order[$0] ?? 99 }
        return unique.sorted { rank($0) < rank($1) }
    }

    private func positionPill(label: String, position: String?) -> some View {
        let isActive = viewModel.selectedPositionFilter == position
        return Button {
            Haptics.light()
            viewModel.selectedPositionFilter = position
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(isActive ? DuelStyle.ink : Color.chip)
                .foregroundStyle(isActive ? DuelStyle.lime : .primary)
                .clipShape(Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    // MARK: - Game Filters

    private var gameFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                gameFilterChip(label: "ALL", gameID: nil)
                ForEach(viewModel.gameMatchupLabels, id: \.id) { game in
                    gameFilterChip(label: game.label, gameID: game.id)
                }
            }
            .padding(.horizontal, 16)
        }
        .background(Color.card)
    }

    private func gameFilterChip(label: String, gameID: String?) -> some View {
        let isActive = viewModel.selectedGameFilter == gameID
        return Button {
            Haptics.light()
            viewModel.selectedGameFilter = gameID
        } label: {
            Text(label)
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isActive ? brandPurple.opacity(0.15) : Color.chip)
                .foregroundStyle(isActive ? DuelStyle.purple : .secondary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isActive ? brandPurple : Color.clear, lineWidth: 1.5)
                )
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    // MARK: - Player List

    private var isSingleGame: Bool {
        viewModel.tournament?.isSingleGame == true
    }

    private var playerList: some View {
        // Hoisted out of the rows: `canFillSlot` and `confirmedXITeams` each
        // rebuild the full active player pool per call. Computing them once per
        // render (instead of once per row) is what keeps this list scrollable
        // on big slates — see fillablePositions in DFSViewModel.
        let _ = PerfBreadcrumb.set("builder.playerList render \(viewModel.sport)")
        let players = viewModel.filteredPlayers
        let fillable = viewModel.fillablePositions(among: Set(players.map(\.position)))
        let confirmedTeams = viewModel.confirmedXITeams
        return List {
            ForEach(players) { player in
                let isSelected = viewModel.selectedPlayerIDs.contains(player.id)
                let canAdd = isSelected || fillable.contains(player.position)
                let playerIsMVP = isSingleGame && viewModel.mvpPlayerID == player.id
                HStack(spacing: 12) {
                    // Tappable area: position badge + player info → opens detail sheet
                    Button {
                        inspectedPlayer = player
                    } label: {
                        HStack(spacing: 12) {
                            PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 42)
                                .overlay(alignment: .bottom) {
                                    if playerIsMVP {
                                        Text("MVP").font(.system(size: 8, weight: .heavy)).foregroundStyle(.black)
                                            .padding(.horizontal, 5).padding(.vertical, 2).background(.yellow, in: Capsule()).offset(y: 5)
                                    }
                                }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(player.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if let order = player.battingOrder {
                                        Text("\(order)")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(brandPurple)
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                    }
                                    if player.isStartingGoalie {
                                        Text("GS")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green)
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                    }
                                    // Single-game MLB: flag the starting pitchers —
                                    // the most important picks on a showdown slate.
                                    if isSingleGame && viewModel.sport == "MLB" && player.position == "SP" {
                                        Label("SP", systemImage: "baseball.fill")
                                            .labelStyle(.titleAndIcon)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green)
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                    }
                                    if viewModel.sport == "EPL" || viewModel.sport == "UCL" || viewModel.sport == "WC" {
                                        if player.isConfirmedActive {
                                            // Confirmed starter — XI announced
                                            Label("CS", systemImage: "checkmark.circle.fill")
                                                .labelStyle(.titleAndIcon)
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.green)
                                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                        } else if player.playedRecently,
                                                  !confirmedTeams.contains(player.team) {
                                            // Projected starter — started or subbed
                                            // into a recent match AND their team's
                                            // XI isn't out yet. Once the XI drops,
                                            // unconfirmed players are benched, so
                                            // PS would be misleading.
                                            Label("PS", systemImage: "clock.fill")
                                                .labelStyle(.titleAndIcon)
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.orange)
                                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                        }
                                    }
                                    if let status = player.injuryStatus {
                                        Text(status)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(injuryColor(for: status))
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                    }
                                }
                                HStack(spacing: 0) {
                                    if viewModel.sport == "PGA" {
                                        Text(player.team)  // country only for golf
                                    } else if viewModel.sport == "NASCAR" {
                                        Text("Driver")     // no team concept for drivers
                                    } else {
                                        Text("\(player.team) · \(player.position)")
                                        if let opp = viewModel.opponentLabel(for: player) {
                                            Text(" · \(opp)")
                                                .foregroundStyle(brandPurple)
                                        }
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    // Stats
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("$\(viewModel.formatSalary(player.salary))")
                            .font(.duelScore(.subheadline))
                            .foregroundStyle(.primary)
                        Text("\(viewModel.averagePlayerPoints[player.id].map { String(format: "%.1f", $0) } ?? "—") \(DFSBasketballSeason.sports.contains(viewModel.sport) ? "SZN AVG" : "AVG")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DuelStyle.purple)
                            .accessibilityLabel(viewModel.averagePlayerPoints[player.id].map {
                                String(format: DFSBasketballSeason.sports.contains(viewModel.sport)
                                    ? "This season average %.1f fantasy points per game" : "Average %.1f fantasy points per game", $0)
                            } ?? "Average fantasy points unavailable")
                    }

                    // MVP crown button — tap to set as MVP (single-game only)
                    if isSingleGame && isSelected {
                        Button {
                            Haptics.medium()
                            withAnimation(.easeInOut(duration: 0.15)) {
                                viewModel.setMVP(player)
                            }
                        } label: {
                            Image(systemName: playerIsMVP ? "crown.fill" : "crown")
                                .font(.system(size: 16))
                                .foregroundStyle(playerIsMVP ? .yellow : .gray)
                        }
                        .buttonStyle(.plain)
                    }

                    // Selection toggle button
                    Button {
                        Haptics.light()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            viewModel.togglePlayer(player)
                        }
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? brandPurple : canAdd ? Color.secondary : Color.gray.opacity(0.3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSelected ? "Remove \(player.name)" : "Add \(player.name)")
                    // Late swap: lock per-player by his game's start, not the
                    // whole slate. Non-late-swap slates fall back to the
                    // whole-slate lock inside isPlayerLocked().
                    .disabled(viewModel.isPlayerLocked(player) || (!isSelected && !canAdd))
                }
                .padding(.vertical, 4)
                .listRowBackground(playerIsMVP ? Color.yellow.opacity(0.08) : isSelected ? brandPurple.opacity(0.06) : Color.clear)
            }
        }
        .listStyle(.plain)
        .sheet(item: $inspectedPlayer) { player in
            let isSelected = viewModel.selectedPlayerIDs.contains(player.id)
            if viewModel.sport == "PGA" {
                GolfPlayerDetailView(player: player, isSelected: isSelected) {
                    viewModel.togglePlayer(player)
                }
            } else {
                DFSPlayerDetailView(player: player, isSelected: isSelected) {
                    viewModel.togglePlayer(player)
                }
            }
        }
    }

    // MARK: - Submit Footer

    private var submitFooter: some View {
        VStack(spacing: 6) {
            if let message = viewModel.lineupValidationMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(viewModel.selectedSalary > viewModel.salaryCap ? .red : .secondary)
            }

            // Entry fee and entries counter
            HStack {
                if let fee = viewModel.tournament?.entryFee, fee > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "ticket.fill")
                            .font(.caption2)
                            .foregroundStyle(brandPurple)
                        Text("\(fee) RR entry fee")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if viewModel.activePrivateContest == nil, let tournament = viewModel.tournament {
                    Text("\(viewModel.lineupsInTournament(tournament.id))/\(viewModel.maxLineupsPerTournament) entries in this format")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                Haptics.medium()
                guard !isSubmitting else { return }
                submitError = nil
                guard let task = viewModel.submitLineup() else {
                    // Rejected before saving (limits, sign-in) — say why here.
                    submitError = viewModel.error
                    return
                }
                isSubmitting = true
                Task {
                    let saved = await task.value
                    isSubmitting = false
                    if saved {
                        dismiss()
                    } else {
                        submitError = viewModel.error ?? "Couldn't save your lineup. Check your connection and try again."
                        viewModel.error = nil
                    }
                }
            } label: {
                Text({
                    // Routing to a private contest? Use a clearer label that
                    // mentions the private contest rather than a public
                    // "Lineup #N" — the two flows store entries separately.
                    if let priv = viewModel.activePrivateContest {
                        let n = viewModel.activePrivateContestLineupNumber
                        let hasExisting: Bool = {
                            guard let me = viewModel.userID.flatMap(UUID.init(uuidString:)) else { return false }
                            return (viewModel.privateContestEntries[priv.id] ?? []).contains(where: { $0.userID == me && $0.lineupNumber == n })
                        }()
                        return hasExisting ? "Save Private Lineup #\(n)" : "Submit Private Lineup #\(n)"
                    }
                    if let editNum = viewModel.editingLineupNumber {
                        return "Save Lineup #\(editNum)"
                    }
                    if let t = viewModel.tournament {
                        let lineupCount = viewModel.lineupsInTournament(t.id)
                        if lineupCount > 0 {
                            return "Submit Lineup #\(lineupCount + 1)"
                        }
                    }
                    return "Join Tournament"
                }())
                    .font(.headline)
                    .opacity(isSubmitting ? 0 : 1)
                    .overlay { if isSubmitting { ProgressView().tint(DuelStyle.ink) } }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(viewModel.canSubmitLineup ? DuelStyle.lime : Color.chip)
                    .foregroundStyle(viewModel.canSubmitLineup ? DuelStyle.ink : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!viewModel.canSubmitLineup || isSubmitting)

            // Editing a submitted public lineup before lock → offer to pull it.
            if viewModel.activePrivateContest == nil,
               let editNum = viewModel.editingLineupNumber,
               let tid = viewModel.tournament?.id,
               viewModel.entryRecord(for: tid, lineupNumber: editNum) != nil,
               !viewModel.isTournamentLocked {
                Button(role: .destructive) {
                    Haptics.light()
                    confirmWithdraw = true
                } label: {
                    Text("Withdraw Lineup #\(editNum)")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .confirmationDialog("Withdraw this lineup?", isPresented: $confirmWithdraw, titleVisibility: .visible) {
                    Button("Withdraw & Refund Entry", role: .destructive) {
                        Haptics.medium()
                        Task {
                            await viewModel.unregisterEntry(tournamentID: tid, lineupNumber: editNum)
                            dismiss()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your entry fee is refunded. You can enter again any time before lock.")
                }
            }

            if let submitError {
                Label(submitError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.systemBackground))
        .shadow(color: .black.opacity(0.08), radius: 8, y: -4)
    }

    // MARK: - Helpers

    private func injuryColor(for status: String) -> Color {
        switch status {
        case "O", "IL10", "IL15", "IL60": return .red
        case "D": return .red.opacity(0.8)
        case "Q": return .orange
        case "GTD": return .orange
        case "P": return .green
        default: return .gray
        }
    }
}
