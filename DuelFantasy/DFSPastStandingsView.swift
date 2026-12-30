import SwiftUI

struct DFSPastStandingsView: View {
    @Bindable var viewModel: DFSViewModel
    let result: DFSResult
    @Environment(\.dynamicTypeSize) private var textSize
    /// Profile archives supply a specific entry and a read-only refresh.
    /// The signed-in viewer remains the owner of the friends context.
    var archivedEntryID: String? = nil
    var archivedEntryName: String? = nil
    var archiveError: String? = nil
    var refreshArchive: (() async -> Void)? = nil

    private var archivedRecord: DFSTournamentResultRecord? {
        guard let archivedEntryID else { return nil }
        return viewModel.pastTournamentResultRecords.first { $0.id == archivedEntryID }
    }

    /// Live result: re-reads from dfsHistory after sync repairs lineupNumber.
    /// Falls back to the original result if no match is found.
    private var liveResult: DFSResult {
        guard archivedEntryID == nil, result.tournamentId != nil else { return result }
        // Find the matching entry in the live history by ID first, then by tournamentId + lineupNumber
        if let match = viewModel.dfsHistory.first(where: { $0.id == result.id }) {
            return match
        }
        return result
    }

    private var brandPurple: Color {
        DuelStyle.purple
    }

    /// Detect sport from tournament ID prefix
    private var isGolf: Bool {
        result.tournamentId?.hasPrefix("pga-") == true
    }
    private var isMLB: Bool {
        result.tournamentId?.hasPrefix("mlb-") == true
    }
    private var isNHL: Bool {
        result.tournamentId?.hasPrefix("nhl-") == true
    }
    private var isFootball: Bool {
        result.tournamentId?.hasPrefix("nfl-") == true || result.tournamentId?.hasPrefix("cfb-") == true
    }
    private var isSingleGameTournament: Bool {
        if let board = viewModel.pastTournamentBoard, board.tournamentID == result.tournamentId {
            return board.singleGame
        }
        return result.tournamentId?.contains("-sg-") == true
            || result.tournamentId?.hasPrefix("ufc-") == true
    }
    private var isSoccer: Bool {
        result.tournamentId?.hasPrefix("epl-") == true
            || result.tournamentId?.hasPrefix("ucl-") == true
            || result.tournamentId?.hasPrefix("wc-") == true
    }

    /// Resolve a player's roster position for the slot badge. Live pool first
    /// (works for today's contest); a two-way "-sp" id is always the pitcher;
    /// MLB falls back to batter/pitcher from the box-score stat shape. Empty
    /// when unknown (caller falls back to a numeric label).
    private func slotPosition(for playerID: String) -> String {
        if playerID.hasSuffix("-sp") { return "SP" }
        if let p = viewModel.activePlayers.first(where: { $0.id == playerID }), !p.position.isEmpty {
            return p.position
        }
        if let stored = viewModel.pastTournamentPlayerPositions[playerID], !stored.isEmpty {
            return stored
        }
        if isMLB {
            return isMLBPitcher(viewModel.pastTournamentPlayerStats[playerID]) ? "SP" : ""
        }
        return ""
    }
    private var isUFC: Bool {
        result.tournamentId?.hasPrefix("ufc-") == true
    }
    private var isNASCAR: Bool {
        result.tournamentId?.hasPrefix("nascar-") == true
    }
    private var sportLabel: String {
        if isGolf { return "PGA" }
        if isMLB { return "MLB" }
        if isNHL { return "NHL" }
        if isUFC { return "UFC" }
        if result.tournamentId?.hasPrefix("nascar-") == true { return "NASCAR" }
        if result.tournamentId?.hasPrefix("ncaam-") == true { return "NCAAM" }
        if result.tournamentId?.hasPrefix("wnba-") == true { return "WNBA" }
        if result.tournamentId?.hasPrefix("epl-") == true { return "EPL" }
        if result.tournamentId?.hasPrefix("ucl-") == true { return "UCL" }
        if result.tournamentId?.hasPrefix("wc-") == true { return "WC" }
        if result.tournamentId?.hasPrefix("nfl-") == true { return "NFL" }
        if result.tournamentId?.hasPrefix("cfb-") == true { return "CFB" }
        return "NBA"
    }

    /// Use server leaderboard data for the header when available (avoids stale local rank)
    /// For multi-lineup tournaments, match the specific lineup by entry name containing the lineup number
    /// Match a specific lineup entry by checking the name ends with " #N"
    private func matchesLineup(_ name: String, lineupNum: Int) -> Bool {
        name.hasSuffix(" #\(lineupNum)")
    }

    /// Find the specific leaderboard entry for the current result's lineup.
    /// Uses lineup number from liveResult (which may have been repaired by sync).
    private var matchedUserEntry: DFSLeaderboardEntry? {
        if archivedEntryID != nil {
            return viewModel.pastTournamentLeaderboard.first { $0.id == result.id }
        }
        let userEntries = viewModel.pastTournamentLeaderboard.filter { $0.isCurrentUser }
        guard userEntries.count > 1 else { return userEntries.first }
        let r = liveResult

        print("[DFS-Match] userEntries=\(userEntries.count) lineupNum=\(r.lineupNumber as Any) pts=\(r.lineupPoints) rank=\(r.rank)")
        for ue in userEntries {
            print("[DFS-Match]   entry: name=\(ue.name) rank=\(ue.rank) pts=\(ue.points)")
        }

        // Strategy 1: Match by lineup number in entry name
        if let lineupNum = r.lineupNumber {
            if let match = userEntries.first(where: { matchesLineup($0.name, lineupNum: lineupNum) }) {
                print("[DFS-Match] Matched by lineup# \(lineupNum): \(match.name) rank=\(match.rank)")
                return match
            }
            // Fallback: use the nth entry sorted by rank
            if lineupNum <= userEntries.count {
                let sorted = userEntries.sorted(by: { $0.rank < $1.rank })
                let match = sorted[lineupNum - 1]
                print("[DFS-Match] Matched by nth entry (\(lineupNum)): \(match.name) rank=\(match.rank)")
                return match
            }
        }

        // Strategy 2: Match by points (for entries where lineupNumber was lost)
        if r.lineupPoints > 0 {
            let closest = userEntries.min(by: {
                abs($0.points - r.lineupPoints) < abs($1.points - r.lineupPoints)
            })
            if let closest, abs(closest.points - r.lineupPoints) < 0.5 {
                print("[DFS-Match] Matched by points: \(closest.name) rank=\(closest.rank)")
                return closest
            }
        }

        // Strategy 3: Match by stored rank
        if let match = userEntries.first(where: { $0.rank == r.rank }) {
            print("[DFS-Match] Matched by rank: \(match.name) rank=\(match.rank)")
            return match
        }

        print("[DFS-Match] No match found, returning first entry")
        return userEntries.first
    }

    private var displayRank: Int {
        matchedUserEntry?.rank ?? liveResult.rank
    }
    private var displayPoints: Double {
        matchedUserEntry?.points ?? liveResult.lineupPoints
    }
    private var displayTotalEntries: Int {
        let count = viewModel.pastTournamentLeaderboard.count
        // Use the expected entry count from the tournament ID (e.g., 2000 for "-2000")
        // to avoid showing stale counts from partially re-settled data
        let expectedFromID = result.tournamentId.map { DFSViewModel.entryCountFromTournamentID($0) } ?? 0
        let best = max(count, max(liveResult.totalEntries, expectedFromID))
        return best > 0 ? best : liveResult.totalEntries
    }
    /// Fix titles from a prior bug where multi-game slates were incorrectly labeled "Single Game"
    private var correctedTitle: String {
        let title = result.tournamentTitle
        guard title.hasPrefix("Single Game:") else { return title }
        // If the user's lineup has != 6 players, it wasn't actually a single-game slate
        if let userRecord = archivedRecord ?? viewModel.pastTournamentResultRecords.first(where: { $0.isCurrentUser }),
           userRecord.lineupPlayerIDs.count != 6 {
            return "Free Tournament of the Day"
        }
        return title
    }
    private var displayRRDelta: Int {
        if archivedEntryID != nil { return archivedRecord?.rrDelta ?? result.rrDelta }
        let userRecords = viewModel.pastTournamentResultRecords.filter { $0.isCurrentUser }
        let r = liveResult
        guard userRecords.count > 1 else { return userRecords.first?.rrDelta ?? r.rrDelta }

        // Match by lineup number in entry name
        if let lineupNum = r.lineupNumber {
            if let match = userRecords.first(where: { matchesLineup($0.entryName, lineupNum: lineupNum) }) {
                return match.rrDelta
            }
        }

        // Fallback: match by points
        if r.lineupPoints > 0 {
            let closest = userRecords.min(by: {
                abs($0.totalPoints - r.lineupPoints) < abs($1.totalPoints - r.lineupPoints)
            })
            if let closest, abs(closest.totalPoints - r.lineupPoints) < 0.5 {
                return closest.rrDelta
            }
        }

        // Fallback: match by rank
        if let match = userRecords.first(where: { $0.rank == r.rank }) {
            return match.rrDelta
        }

        return userRecords.first?.rrDelta ?? r.rrDelta
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                resultHeader
                if let archiveError {
                    HStack(spacing: 10) {
                        Text(archiveError).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Retry") { Task { await refreshArchive?() } }.font(.caption.weight(.bold))
                    }.profileSurface()
                }
                if let tournamentID = result.tournamentId {
                    DFSHistoryFriendsSection(viewModel: viewModel, tournamentID: tournamentID, refreshID: friendsRefreshID,
                        preferStoredRanks: archivedEntryID != nil && viewModel.pastTournamentLeaderboard.count < displayTotalEntries,
                        store: historyFriends) { record in
                        expandedLineup(record: record)
                    }
                }
                if let record = archivedRecord { archivedLineupSection(record) }
                leaderboardSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Standings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showOptimalLineup) {
            let id = result.tournamentId ?? ""
            DFSOptimalLineupSheet(viewModel: viewModel, tournamentID: id, finalTitle: correctedTitle,
                                  finalInput: viewModel.finalOptimalLineupInput(for: id),
                                  fieldOwnership: ownershipByPlayerID)
                .id(id)
        }
        .sheet(item: $inspectedPlayer) { player in
            DFSPlayerDetailView(player: player, isSelected: false, showsToggle: false,
                                contestStats: viewModel.pastTournamentPlayerStats[player.id]) {}
        }
        .task(id: result.tournamentId) {
            if let tournamentId = result.tournamentId {
                if archivedEntryID == nil {
                    await viewModel.loadPastTournamentStandings(tournamentId: tournamentId)
                }
                rebuildCachesIfNeeded()
                await viewModel.loadPastTournamentBoxScores(tournamentId: tournamentId)
                if tournamentId.hasPrefix("nfl-") || tournamentId.hasPrefix("cfb-") {
                    for delay in [3, 10, 20] {
                        guard !viewModel.hasCompleteFootballBoxScore(tournamentId) else { break }
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        await viewModel.loadPastTournamentBoxScores(tournamentId: tournamentId)
                    }
                }
            }
        }
        .pullToRefresh {
            if let tournamentId = result.tournamentId {
                if archivedEntryID != nil { await refreshArchive?() }
                else { await viewModel.loadPastTournamentStandings(tournamentId: tournamentId, forceRefresh: true) }
                rebuildCachesIfNeeded()
                friendsRefreshID += 1
                await viewModel.loadPastTournamentBoxScores(tournamentId: tournamentId)
            }
        }
        .onChange(of: standingsDataVersion) {
            rebuildCachesIfNeeded()
        }
    }

    @State private var showsArchivedLineup = false

    private func archivedLineupSection(_ record: DFSTournamentResultRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showsArchivedLineup.toggle() }
            } label: {
                HStack(spacing: 10) {
                    ProfileSectionTitle(title: record.entryName, icon: "person.crop.rectangle",
                                        subtitle: "Selected entry · Final lineup")
                    Image(systemName: showsArchivedLineup ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold)).foregroundStyle(brandPurple)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("\(record.entryName)'s final lineup")
                .accessibilityHint(showsArchivedLineup ? "Collapse player details" : "Show players and final box scores")
            if showsArchivedLineup {
                expandedLineup(record: record)
            } else {
                let points = resolvePlayerPoints(for: record)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(record.lineupPlayerIDs.enumerated()), id: \.offset) { index, id in
                            let stored = index < record.lineupPlayerNames.count ? record.lineupPlayerNames[index] : id
                            let name = resolvePlayerName(storedName: stored, playerID: id)
                            VStack(spacing: 4) {
                                PlayerPortrait(playerID: id, name: name, team: viewModel.teamForPastPlayer(id) ?? "",
                                               position: slotPosition(for: id), size: 34, appearance: viewModel.pastTournamentPlayerStats[id]?.portraitIdentity)
                                Text(lastName(name)).font(textSize.isAccessibilitySize ? .caption2 : .system(size: 9, weight: .medium)).lineLimit(1)
                                Text(String(format: "%.1f", points[id] ?? 0)).font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(brandPurple).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            }.frame(width: textSize.isAccessibilitySize ? 100 : 48).accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(name), \(String(format: "%.1f", points[id] ?? 0)) fantasy points")
                        }
                    }.padding(.vertical, 3)
                }
            }
        }.profileSurface()
    }

    // MARK: - Result Header

    private var resultHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("FINAL", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.heavy)).foregroundStyle(DuelStyle.lime)
                Text(displaySportLabel(sportLabel)).font(.caption2.weight(.bold))
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: Capsule()).foregroundStyle(.white)
                Spacer()
                Text(result.loggedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2).foregroundStyle(.white.opacity(0.7))
            }
            Text(correctedTitle).font(.duelDisplay(26)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            let metricLayout = textSize >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            metricLayout {
                DFSScoreMetric(title: "Rank", value: "#\(displayRank.formatted())", detail: "of \(displayTotalEntries.formatted())")
                DFSScoreMetric(title: "Final score", value: String(format: "%.1f", displayPoints), detail: "FPTS", color: DuelStyle.lime)
                DFSScoreMetric(title: "Result", value: "\(displayRRDelta > 0 ? "+" : "")\(displayRRDelta)", detail: "RR change",
                               color: displayRRDelta < 0 ? Color(red: 1, green: 0.65, blue: 0.7) : .white)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))
    }

    // MARK: - Leaderboard

    @State private var expandedEntryID: UUID? = nil
    @State private var leaderboardPageSize: Int = 25
    /// Player whose game log sheet is open (tap a name in an expanded lineup).
    @State private var inspectedPlayer: DFSPlayer? = nil
    /// Basketball box-score page in expanded lineups (see DFSHoopsBox).
    @State private var hoopsStatPage = 0

    // Cached maps — rebuilt only when the underlying data changes
    @State private var cachedResultByEntryID: [UUID: DFSTournamentResultRecord] = [:]
    @State private var ownershipByPlayerID: DFSFieldOwnership?
    @State private var cachedDataVersion: Int = -1
    @State private var friendsRefreshID = 0
    @State private var historyFriends = DFSHistoryFriendsStore()
    @State private var showFriendsOnly = false
    @State private var showOptimalLineup = false

    // Standings search: players (ownership % + FPTS) and entries (rank lookup)
    @State private var showStandingsSearch = false
    @State private var standingsSearchText = ""
    @State private var cachedSearchPlayers: [PastSearchPlayer] = []

    private struct PastSearchPlayer: Identifiable {
        let id: String          // representative player ID (for stats lookup)
        let name: String
        let pct: Double
        let fallbackPoints: Double
    }

    /// Rebuild cached maps only when leaderboard/result data actually changes
    private var standingsDataVersion: Int {
        var hash = Hasher()
        hash.combine(isSingleGameTournament)
        for record in viewModel.pastTournamentResultRecords {
            hash.combine(record.id); hash.combine(record.userID); hash.combine(record.entryName)
            hash.combine(record.totalPoints); hash.combine(record.lineupPlayerIDs)
        }
        for entry in viewModel.pastTournamentLeaderboard {
            hash.combine(entry.id); hash.combine(entry.name); hash.combine(entry.points); hash.combine(entry.rank)
        }
        return hash.finalize()
    }

    private func rebuildCachesIfNeeded() {
        let version = standingsDataVersion
        guard version != cachedDataVersion else { return }
        cachedDataVersion = version
        // New data means the previously-expanded row's UUID no longer
        // matches; clear so the next tap re-expands cleanly.
        expandedEntryID = nil

        // Pair by entry NAME first (unique after dedup) — the positional
        // fallback silently attaches the wrong lineup whenever the records
        // array order drifts from the leaderboard sort (e.g. after the
        // zero-point repair promotes an entry).
        var recordsByID: [UUID: DFSTournamentResultRecord] = [:]
        for record in viewModel.pastTournamentResultRecords {
            if let id = UUID(uuidString: record.id) { recordsByID[id] = record }
        }
        var recordsByName: [String: DFSTournamentResultRecord] = [:]
        for record in viewModel.pastTournamentResultRecords where recordsByName[record.entryName] == nil {
            recordsByName[record.entryName] = record
        }
        var map: [UUID: DFSTournamentResultRecord] = [:]
        for (index, entry) in viewModel.pastTournamentLeaderboard.enumerated() {
            if let exact = recordsByID[entry.id] {
                map[entry.id] = exact
            } else if let named = recordsByName[entry.name] {
                map[entry.id] = named
            } else if index < viewModel.pastTournamentResultRecords.count {
                map[entry.id] = viewModel.pastTournamentResultRecords[index]
            }
        }
        cachedResultByEntryID = map

        let records = viewModel.pastTournamentResultRecords
        // Count by canonical NAME key, not raw ID — dk-slug lineups (early-week
        // DK-only pools) carry IDs the rest of the field doesn't, and ID-keyed
        // counts left every player in those lineups at 0% ownership.
        var counter = DFSOwnershipCounter(hasMVP: isSingleGameTournament)
        var nameKeyByID: [String: String] = [:]
        // Per-name display info for the standings search: representative
        // pid, display name, and a fallback FPTS from stored record points
        // (non-MVP rows only — MVP rows carry the 1.5x multiplier).
        var displayNameByKey: [String: String] = [:]
        var pidByKey: [String: String] = [:]
        var pointsByKey: [String: Double] = [:]
        let sgTournament = isSingleGameTournament
        for record in records {
            let names = record.lineupPlayerNames
            var lineupKeys: [String] = []
            for (index, pid) in record.lineupPlayerIDs.enumerated() {
                let key: String
                if index < names.count, !names[index].isEmpty {
                    key = dfsOwnershipNameKey(names[index])
                } else {
                    key = pid
                }
                lineupKeys.append(key)
                if nameKeyByID[pid] == nil { nameKeyByID[pid] = key }
                if displayNameByKey[key] == nil, index < names.count, !names[index].isEmpty {
                    displayNameByKey[key] = names[index]
                }
                if pidByKey[key] == nil { pidByKey[key] = pid }
                if pointsByKey[key] == nil, !(sgTournament && index == 0),
                   let pts = record.playerPoints?[pid] {
                    pointsByKey[key] = pts
                }
            }
            counter.record(lineup: lineupKeys)
        }
        ownershipByPlayerID = records.first.map {
            DFSFieldOwnership(tournamentID: $0.tournamentID, counter: counter, nameKeyByID: nameKeyByID)
        }
        cachedSearchPlayers = Set(nameKeyByID.values).compactMap { key in
            guard let pid = pidByKey[key], let ownership = counter.ownership(for: key) else { return nil }
            return PastSearchPlayer(
                id: pid,
                name: displayNameByKey[key] ?? pid,
                pct: ownership.total,
                fallbackPoints: pointsByKey[key] ?? 0
            )
        }.sorted { $0.pct != $1.pct ? $0.pct > $1.pct : $0.name < $1.name }
    }

    /// Map from leaderboard entry ID → result record (for lineup details)
    private var resultByEntryID: [UUID: DFSTournamentResultRecord] {
        cachedResultByEntryID
    }

    /// Entries to display: top N entries plus the specific user lineup that was clicked.
    /// For multi-lineup, only show the matched entry (the one the user navigated from).
    private var visibleEntries: [DFSLeaderboardEntry] {
        let all = viewModel.pastTournamentLeaderboard
        if showFriendsOnly, let id = result.tournamentId {
            return DFSHistoryFriends.leaderboard(all, tournamentID: id, recordsByID: resultByEntryID,
                accepted: DFSViewModel.acceptedFriendIDs, friends: historyFriends.friends, submissions: historyFriends.entries)
        }
        let topSlice = Array(all.prefix(leaderboardPageSize))

        // Determine which user entry to pin at the bottom
        let pinnedEntry: DFSLeaderboardEntry? = {
            if let matched = matchedUserEntry {
                // Check if it's already in the top slice
                if topSlice.contains(where: { $0.id == matched.id }) {
                    return nil // already visible
                }
                return matched
            }
            // If no match in leaderboard, create synthetic entry from result data
            let r = liveResult
            if r.lineupPoints > 0 || r.rank > 0 {
                return DFSLeaderboardEntry(
                    id: r.id,
                    name: archivedEntryName ?? "You",
                    rank: r.rank,
                    points: r.lineupPoints,
                    isCurrentUser: archivedEntryID == nil
                )
            }
            return nil
        }()

        // Also include other user entries that are in the top slice
        // (they're already there, no need to add)
        if let pinned = pinnedEntry {
            return topSlice + [pinned]
        }
        return topSlice
    }

    private var standingsSearchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search players or entries…", text: $standingsSearchText)
                    .font(.subheadline)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !standingsSearchText.isEmpty {
                    Button {
                        standingsSearchText = ""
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

            if !standingsSearchText.isEmpty {
                let query = standingsSearchText.lowercased()

                // Entry (user) matches — find a friend's placement.
                let matchingEntries = viewModel.pastTournamentLeaderboard
                    .filter { $0.name.lowercased().contains(query) }
                    .prefix(10)
                if !matchingEntries.isEmpty {
                    ForEach(Array(matchingEntries)) { entry in
                        HStack(spacing: 8) {
                            Text("#\(entry.rank)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(entry.rank <= 3 ? .yellow : .secondary)
                                .frame(minWidth: 40, alignment: .leading)
                            Text(entry.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            if entry.isCurrentUser {
                                Text("You")
                                    .font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(brandPurple.opacity(0.15))
                                    .foregroundStyle(brandPurple)
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            Text(String(format: "%.1f", entry.points))
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.chip.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }

                // Player matches — ownership % across the field + FPTS.
                let matchingPlayers = cachedSearchPlayers
                    .filter { $0.name.lowercased().contains(query) }
                    .prefix(15)
                if !matchingPlayers.isEmpty {
                    ForEach(Array(matchingPlayers)) { player in
                        let fpts = viewModel.pastTournamentPlayerStats[player.id]?.fantasyPoints
                            ?? player.fallbackPoints
                        HStack(spacing: 8) {
                            Text(player.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            DFSOwnershipLabel(ownership: .init(total: player.pct, mvp: nil))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.8))
                                .clipShape(Capsule())
                            Spacer()
                            Text(String(format: "%.1f", fpts))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(brandPurple)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.chip.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }

                if matchingEntries.isEmpty && matchingPlayers.isEmpty {
                    Text("No players or entries found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private var leaderboardSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DFSLeaderboardHeader(
                entryCount: displayTotalEntries, fieldSize: displayTotalEntries,
                friendsOnly: showFriendsOnly, searching: showStandingsSearch,
                showOptimal: { showOptimalLineup = true },
                toggleFriends: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expandedEntryID = nil
                        showFriendsOnly.toggle()
                    }
                },
                toggleSearch: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showStandingsSearch.toggle()
                        if !showStandingsSearch { standingsSearchText = "" }
                    }
                },
                isFinal: true
            )

            if showStandingsSearch {
                standingsSearchBar
            }

            if viewModel.isLoadingPastTournament {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading standings...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else if viewModel.pastTournamentLeaderboard.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.3")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No standings available")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                let entries = visibleEntries
                if showFriendsOnly && !entries.contains(where: { !$0.isCurrentUser }) {
                    if historyFriends.isLoading {
                        ProgressView("Loading friends…").font(.caption)
                    } else {
                        Text(historyFriends.error ?? "No friends have final results in this contest.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !entries.isEmpty && !textSize.isAccessibilitySize {
                    HStack {
                        Text("RANK").lineLimit(1).minimumScaleFactor(0.7).frame(width: 40, alignment: .leading)
                        Text("ENTRY")
                        Spacer()
                        Text("FPTS").frame(width: 60, alignment: .trailing)
                        Color.clear.frame(width: 16, height: 1)
                    }
                    .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                }

                ForEach(entries) { entry in
                    // Show a separator before the user entry if they're outside the top slice
                    if !showFriendsOnly && entry.id == matchedUserEntry?.id && entry.rank > leaderboardPageSize {
                        HStack {
                            Spacer()
                            Text("···")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                    leaderboardRow(entry)
                }

                if !showFriendsOnly && viewModel.pastTournamentLeaderboard.count > leaderboardPageSize {
                    let remaining = max(0, viewModel.pastTournamentLeaderboard.count - leaderboardPageSize)
                    Button("Show More (\(remaining) remaining)") {
                        leaderboardPageSize += 50
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(brandPurple)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
    }

    private func leaderboardRow(_ entry: DFSLeaderboardEntry) -> some View {
        let isExpanded = expandedEntryID == entry.id
        let isHighlighted = entry.isCurrentUser || entry.id == matchedUserEntry?.id
        let record = resultByEntryID[entry.id]
        let hasLineup = record?.lineupPlayerIDs.isEmpty == false
        return VStack(spacing: 0) {
            Button {
                guard hasLineup else { return }
                withAnimation(.easeInOut(duration: 0.2)) { expandedEntryID = isExpanded ? nil : entry.id }
            } label: {
                HStack(spacing: 8) {
                    Text(entry.rank.formatted())
                        .font(.caption.weight(.heavy).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(entry.rank <= 3 ? DuelStyle.ink : .secondary)
                        .frame(width: textSize.isAccessibilitySize ? 60 : 40, height: textSize.isAccessibilitySize ? 52 : 34)
                        .background(entry.rank <= 3 ? DuelStyle.lime : Color.chip.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            if entry.isCurrentUser { Image(systemName: "star.fill").font(.system(size: 9)) }
                            Text(entry.name).font(.subheadline.weight(isHighlighted ? .bold : .semibold)).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                        }.foregroundStyle(isHighlighted ? brandPurple : .primary)
                        Text(entryDetail(entry, record: record)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        if textSize.isAccessibilitySize {
                            Text(String(format: "%.1f FPTS", entry.points))
                                .font(.headline.weight(.bold).monospacedDigit()).foregroundStyle(brandPurple)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !textSize.isAccessibilitySize {
                        Text(String(format: "%.1f", entry.points))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(isHighlighted ? brandPurple : .primary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .frame(width: 16).opacity(hasLineup ? 1 : 0)
                }.padding(.horizontal, 8).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pastEntry-\(entry.id.uuidString)")
            .accessibilityHint(hasLineup ? (isExpanded ? "Collapse lineup" : "Show players and final box scores") : "")
            if isExpanded, let record {
                expandedLineup(record: record)
                    .padding(10)
                    .background(Color.chip.opacity(0.28), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .background(isHighlighted ? brandPurple.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 14))
    }

    private func entryDetail(_ entry: DFSLeaderboardEntry, record: DFSTournamentResultRecord?) -> String {
        if isGolf, let par = golfEntryScoreToPar(entry) {
            return "\(par == 0 ? "E" : "\(par > 0 ? "+" : "")\(par)") · Final"
        }
        guard let record else { return "Final" }
        let total = record.lineupPlayerIDs.reduce(0) { $0 + (salaryForPlayer($1, in: record) ?? 0) }
        let salary = record.isBot ? total : min(total, 50000)
        return salary > 0 ? "$\(viewModel.formatSalary(salary)) salary" : "Final"
    }

    // MARK: - Final lineup

    private var isBasketball: Bool { ["NBA", "WNBA", "NCAAM"].contains(sportLabel) }

    private func expandedLineup(record: DFSTournamentResultRecord) -> some View {
        let points = resolvePlayerPoints(for: record)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("FINAL LINEUP").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                Spacer()
                if isBasketball {
                    Menu {
                        Button("PTS · REB · AST · STL · BLK") { hoopsStatPage = 0 }
                        Button("3PM · TO · DD · TD") { hoopsStatPage = 1 }
                    } label: {
                        Label(hoopsStatPage == 0 ? "Box score" : "3PM · TO · Bonuses", systemImage: "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(brandPurple).frame(minHeight: 36)
                    }.accessibilityLabel("Choose box score statistics")
                }
            }
            let rows = finalRows(record)
            if sportLabel == "CFB" && !isSingleGameTournament {
                CFBRosterNotice(slots: rows.map(\.slot))
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { offset, row in
                let id = record.lineupPlayerIDs[row.index]
                finalPlayerRow(id: id, index: row.index, slot: row.slot, record: record, points: points[id] ?? 0)
                if offset < rows.count - 1 { Divider().padding(.leading, isGolf ? 0 : 45) }
            }
            lineupTotalsRow(record: record)
        }
    }

    private func finalRows(_ record: DFSTournamentResultRecord) -> [(index: Int, slot: String)] {
        let ids = record.lineupPlayerIDs
        if sportLabel == "CFB", !isSingleGameTournament {
            let positions = viewModel.pastTournamentPlayerPositions
            return CFBRosterSlots.displayRows(ids.map { positions[$0] ?? slotPosition(for: $0) })
        }
        return ids.enumerated().map { ($0.offset, finalSlot(id: $0.element, index: $0.offset, count: ids.count)) }
    }

    private func finalPlayerRow(id: String, index: Int, slot: String, record: DFSTournamentResultRecord, points: Double) -> some View {
        let stored = index < record.lineupPlayerNames.count ? record.lineupPlayerNames[index] : id
        let name = resolvePlayerName(storedName: stored, playerID: id)
        let raw = viewModel.pastTournamentPlayerStats[id]
        let stats = DFSViewModel.isNameOnlyStatRow(raw) ? nil : raw
        let team = viewModel.teamForPastPlayer(id) ?? ""
        let mvp = isSingleGameTournament && index == 0
        let position = slotPosition(for: id)
        let portraitPosition = position.isEmpty ? (isNASCAR ? "D" : isGolf ? "G" : slot) : position
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                PlayerPortrait(playerID: id, name: name, team: team, position: portraitPosition, size: 36, appearance: raw?.portraitIdentity)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        nameButton(name, fullName: name, playerID: id, record: record)
                            .font(isGolf ? .body.weight(.semibold) : .subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .lineLimit(isGolf ? nil : 1).accessibilityIdentifier("pastPlayer-\(id)")
                        if isGolf { DFSGolfStatusBadge(stats: stats) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if isGolf {
                        DFSGolfPlayerMetadata(salary: salaryForPlayer(id, in: record), ownership: ownershipByPlayerID?[id])
                    } else {
                        DFSOwnershipMetadata(ownership: ownershipByPlayerID?[id]) {
                            Text(slot).font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(mvp ? DuelStyle.ink : brandPurple)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(mvp ? DuelStyle.lime : brandPurple.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                            if isSoccer, stats?.extraStats?["XI"] == 1 {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    .accessibilityLabel("Starting eleven")
                            }
                            if !team.isEmpty { Text(team) }
                            if let salary = salaryForPlayer(id, in: record) { Text("$\(viewModel.formatSalary(salary))") }
                            if isMLB, let order = stats?.extraStats?["BO"], order > 0 {
                                Text("#\(order)").foregroundStyle(.green).accessibilityLabel("Batting order \(order)")
                            }
                        }.font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                VStack(alignment: .trailing, spacing: 3) {
                    Text(String(format: "%.1f", points)).font(isGolf ? .title2.weight(.bold).monospacedDigit() : .headline.weight(.bold).monospacedDigit()).foregroundStyle(brandPurple)
                    Text(mvp ? "1.5× FPTS" : "FPTS").font(isGolf ? .caption2.weight(.semibold) : .system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                }.fixedSize(horizontal: true, vertical: false)
            }
            if isGolf, let stats {
                DFSGolfScorecard(stats: stats, showsFinishBonus: true).padding(.top, 6)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if let gid = raw?.gameID, let info = viewModel.pastTournamentGameInfo[gid] {
                        DFSGameScoreLine(info: info, game: nil, team: team, fontSize: 10)
                    } else if let stats, !stats.gameStatus.isEmpty {
                        Text(stats.gameStatus).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    }
                    if let stats {
                        DFSStatChipsRow(chips: finalStatChips(stats), emptyText: "No recorded stats")
                    } else {
                        Text(isFootball ? viewModel.missingFootballStatsText(tournamentID: record.tournamentID, fantasyPoints: points) : "Box score unavailable")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(.leading, 45)
            }
        }.padding(.vertical, isGolf ? 10 : 4)
    }

    private func finalSlot(id: String, index: Int, count: Int) -> String {
        if isSingleGameTournament { return index == 0 ? "MVP" : "FLEX" }
        if sportLabel == "NFL" {
            let slots = ["QB", "RB", "RB", "WR", "WR", "WR", "TE", "FLEX", "DST"]
            if count == slots.count, index < slots.count { return slots[index] }
        }
        if isMLB, isMLBPitcher(viewModel.pastTournamentPlayerStats[id]) { return "SP" }
        if isNHL, viewModel.pastTournamentPlayerStats[id]?.minutes == "G" { return "G" }
        if isSoccer, viewModel.pastTournamentPlayerStats[id]?.minutes.contains("GK") == true { return "GK" }
        let position = slotPosition(for: id)
        // A two-way batter must not inherit his pitching sibling's position.
        if isMLB, position == "SP" { return "1B" }
        if !position.isEmpty { return position }
        return isGolf ? "GOLF" : (isNASCAR ? "DRIVER" : "FLEX")
    }

    private func finalStatChips(_ stats: DFSPlayerLiveStats) -> [DFSStatChip] {
        if isFootball { return DFSStatChipBuilder.football(stats) }
        if isSoccer { return DFSStatChipBuilder.soccer(stats) }
        if isNHL { return DFSStatChipBuilder.hockey(stats, isGoalie: stats.minutes == "G") }
        if isMLB { return DFSStatChipBuilder.baseball(stats, isPitcher: isMLBPitcher(stats)) }
        if isGolf { return DFSStatChipBuilder.golf(stats) }
        if isNASCAR { return DFSStatChipBuilder.racing(stats) }
        if isUFC { return DFSStatChipBuilder.mma(stats) }
        return DFSHoopsBox.columns(page: hoopsStatPage).map { DFSStatChip(value: DFSHoopsBox.value($0.label, stats), label: $0.label) }
    }

    private func isMLBPitcher(_ stats: DFSPlayerLiveStats?) -> Bool {
        guard let stats else { return false }
        let m = stats.minutes.trimmingCharacters(in: .whitespaces)
        // Explicitly a batter if minutes contains "AB"
        if m.contains("AB") { return false }
        // Empty or blank minutes = resolved-only player with no box score → default to batter
        if m.isEmpty { return false }
        // Contains IP marker → pitcher
        if m.contains("IP") { return true }
        // Numeric-only value (e.g. "5.2") → likely innings pitched
        let cleaned = m.replacingOccurrences(of: ".", with: "")
        return cleaned.allSatisfy(\.isNumber)
    }

    @ViewBuilder
    private func lineupTotalsRow(record: DFSTournamentResultRecord) -> some View {
        let playerIDs = record.lineupPlayerIDs
        let totalSalary = playerIDs.reduce(0) { sum, pid in
            sum + (salaryForPlayer(pid, in: record) ?? 0)
        }
        // BOTS: show the REAL salary sum, not `min(sum, cap)` — the clamp was
        // hiding over-cap bot lineups (stale prices, showdown conversion
        // drift); red makes the bug visible. USER entries: clamp to the cap
        // like the collapsed header row does. A user build passed cap
        // validation at submit, so a post-settlement price drift (NASCAR
        // re-canonicalization moved a $50,000 build to "$50,300") is display
        // noise, and header/expanded disagreeing looks broken.
        let capLimit = 50000
        let displaySalary = record.isBot ? totalSalary : min(totalSalary, capLimit)
        let isOverCap = displaySalary > capLimit
        Divider().padding(.horizontal, 12)
        HStack(spacing: 0) {
            Text("TOTAL")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            if displaySalary > 0 {
                Text("$\(viewModel.formatSalary(displaySalary))")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isOverCap ? .red : .secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 4)
            }
            Spacer()
            Text(String(format: "%.1f", record.totalPoints))
                .font(.subheadline.weight(.heavy).monospacedDigit())
                .foregroundStyle(brandPurple)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// Compute aggregate score-to-par for a golf leaderboard entry
    private func golfEntryScoreToPar(_ entry: DFSLeaderboardEntry) -> Int? {
        guard let record = resultByEntryID[entry.id] else { return nil }
        var total = 0
        var hasAny = false
        for pid in record.lineupPlayerIDs {
            if let stats = viewModel.pastTournamentPlayerStats[pid] {
                total += stats.points
                hasAny = true
            }
        }
        return hasAny ? total : nil
    }

    // MARK: - Helpers

    /// Resolve per-player fantasy points for a result record.
    /// When `playerPoints` is nil (synthetic entries), try to find a matching result
    /// record (e.g., a bot with the same lineup) and copy its per-player points.
    /// Falls back to computing from pastTournamentPlayerStats (box scores).
    private func resolvePlayerPoints(for record: DFSTournamentResultRecord) -> [String: Double] {
        if let pts = record.playerPoints, !pts.isEmpty {
            // Backfill players whose persisted points are zero but whose
            // stat row resolved after settlement (e.g. a NASCAR driver
            // stored under a dead dk-slug id who actually raced).
            var merged = pts
            for (index, pid) in record.lineupPlayerIDs.enumerated() where (merged[pid] ?? 0) == 0 {
                guard let stats = viewModel.pastTournamentPlayerStats[pid],
                      stats.gameFinal, stats.fantasyPoints > 0 else { continue }
                var value = stats.fantasyPoints
                if isSingleGameTournament && index == 0 { value *= 1.5 }
                merged[pid] = value
            }
            return merged
        }
        // Try to find another result record with the same lineup player IDs
        let targetSet = Set(record.lineupPlayerIDs)
        for other in viewModel.pastTournamentResultRecords {
            guard other.id != record.id else { continue }
            guard let otherPts = other.playerPoints, !otherPts.isEmpty else { continue }
            if Set(other.lineupPlayerIDs) == targetSet {
                return otherPts
            }
        }
        // Fall back to box score fantasy points
        var computed: [String: Double] = [:]
        for (index, pid) in record.lineupPlayerIDs.enumerated() {
            if let stats = viewModel.pastTournamentPlayerStats[pid] {
                var pts = stats.fantasyPoints
                // Apply MVP multiplier for single game first slot
                if isSingleGameTournament && index == 0 { pts *= 1.5 }
                computed[pid] = pts
            }
        }
        return computed
    }

    /// Resolve player name from stored name, falling back to box score stats
    /// and then to other result records that may have this player's name resolved.
    private func resolvePlayerName(storedName: String, playerID: String) -> String {
        let rawPrefixes = ["nba-", "pga-", "ncaam-", "mlb-", "nhl-", "epl-", "ucl-", "wc-", "nfl-", "cfb-", "wnba-", "ufc-", "nascar-"]
        let needsResolution = rawPrefixes.contains(where: { storedName.hasPrefix($0) })
            || storedName == "Unknown" || storedName.isEmpty

        if needsResolution {
            // Try box score / live stats lookup
            if let name = viewModel.pastTournamentPlayerStats[playerID]?.name,
               !name.isEmpty,
               !rawPrefixes.contains(where: { name.hasPrefix($0) }) {
                return name
            }
            // Try other result records — another entry may have this player's name resolved
            for record in viewModel.pastTournamentResultRecords {
                if let idx = record.lineupPlayerIDs.firstIndex(of: playerID),
                   idx < record.lineupPlayerNames.count {
                    let otherName = record.lineupPlayerNames[idx]
                    if !otherName.isEmpty,
                       !rawPrefixes.contains(where: { otherName.hasPrefix($0) }),
                       otherName != "Unknown" {
                        return otherName
                    }
                }
            }
            // Last chance: cached preloaded player info — survives pool refresh /
            // DNP filtering, so a player who never played still has their name.
            if let cached = viewModel.cachedPlayerName(for: playerID) {
                return cached
            }
            return "Unknown"
        }
        return storedName
    }

    private func lastName(_ fullName: String) -> String {
        let parts = fullName.components(separatedBy: " ").filter { !$0.isEmpty }
        guard parts.count >= 2 else { return fullName.trimmingCharacters(in: .whitespaces) }
        let suffixes: Set<String> = ["Jr.", "Jr", "Sr.", "Sr", "II", "III", "IV", "V"]
        if let last = parts.last, suffixes.contains(last), parts.count >= 3 {
            return parts[parts.count - 2] + " " + last
        }
        return parts.last ?? fullName.trimmingCharacters(in: .whitespaces)
    }

    private func salaryForPlayer(_ playerID: String, in record: DFSTournamentResultRecord) -> Int? {
        let direct = rawSalary(playerID, in: record)
        // MLB two-way player (Ohtani): the lineup carries TWO entries for the
        // same person — one scored as a batter, one as a pitcher — and the
        // per-id salaries stored at submit time were sometimes swapped, so the
        // batter row showed the pitcher's price and vice versa. Matching by id
        // suffix isn't reliable (the stored ids/keys vary), so detect the pair
        // the same way the section split does: same last name + OPPOSITE role
        // (role read from the box-score stat shape). DK always prices the
        // pitcher higher than the hitter, so assign max→pitcher, min→batter.
        if isMLB, let mySal = direct {
            let ids = record.lineupPlayerIDs
            let names = record.lineupPlayerNames
            func lastNameForLineupID(_ id: String) -> String {
                let idx = ids.firstIndex(of: id)
                let stored = (idx != nil && idx! < names.count) ? names[idx!] : id
                return lastName(resolvePlayerName(storedName: stored, playerID: id)).lowercased()
            }
            let myName = lastNameForLineupID(playerID)
            let myIsPitcher = isMLBPitcher(viewModel.pastTournamentPlayerStats[playerID])
            if !myName.isEmpty {
                for otherID in ids where otherID != playerID {
                    guard lastNameForLineupID(otherID) == myName else { continue }
                    let otherIsPitcher = isMLBPitcher(viewModel.pastTournamentPlayerStats[otherID])
                    guard otherIsPitcher != myIsPitcher, let otherSal = rawSalary(otherID, in: record) else { continue }
                    return myIsPitcher ? max(mySal, otherSal) : min(mySal, otherSal)
                }
            }
        }
        if let direct { return direct }
        // Last resort: show minimum salary floor for the sport so no player is priceless
        if isNHL { return 4500 }
        if isMLB { return 2000 }
        return 3500
    }

    /// Direct salary lookup (per-entry record, then tournament slate). Treats
    /// $0 as missing. No floor fallback — callers add that.
    /// Tappable player name: opens the same game-log / news sheet the lineup
    /// builder uses, rebuilt from the settled row (id, stored name, box-score
    /// team, salary) since the live pool is gone once a contest settles.
    private func nameButton(_ display: String, fullName: String, playerID: String, record: DFSTournamentResultRecord) -> some View {
        Button {
            let stats = viewModel.pastTournamentPlayerStats[playerID]
            var position = slotPosition(for: playerID)
            if position.isEmpty, let stats {
                if isFootball {
                    position = (stats.fgm > 0 || stats.fga > 0) ? "QB" : "FLEX"
                } else if isSoccer, stats.minutes.contains("GK") {
                    position = "GK"
                }
            }
            inspectedPlayer = DFSPlayer(
                id: playerID,
                name: resolvePlayerName(storedName: fullName, playerID: playerID),
                team: viewModel.teamForPastPlayer(playerID) ?? "",
                position: position,
                salary: salaryForPlayer(playerID, in: record) ?? 0,
                projectedPoints: 0,
                gameID: stats?.gameID
            )
            if viewModel.teamForPastPlayer(playerID) == nil {
                Task {
                    await viewModel.resolvePastPlayerTeamIfNeeded(playerID)
                    if let team = viewModel.teamForPastPlayer(playerID), var p = inspectedPlayer, p.id == playerID, p.team.isEmpty {
                        p = DFSPlayer(id: p.id, name: p.name, team: team, position: p.position, salary: p.salary,
                                      projectedPoints: p.projectedPoints, gameID: p.gameID, injuryStatus: p.injuryStatus)
                        inspectedPlayer = p
                    }
                }
            }
        } label: {
            Text(display)
        }
        .buttonStyle(.plain)
    }

    private func rawSalary(_ playerID: String, in record: DFSTournamentResultRecord) -> Int? {
        if let sal = record.playerSalaries?[playerID], sal > 0 { return sal }
        if let sal = viewModel.pastTournamentSlateSalaries[playerID], sal > 0 { return sal }
        return nil
    }

}
