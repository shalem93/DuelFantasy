import Foundation

/// Identity and base salary only. Starting status always comes from current
/// match data; saving a projected starter must never freeze a confirmed badge.
nonisolated struct DFSSubmittedPlayer: Codable, Hashable, Sendable {
    let id, name, team, position: String
    let salary: Int
    let gameID: String?
    enum CodingKeys: String, CodingKey {
        case id, name, team, position, salary
        case gameID = "game_id"
    }

    init(id: String, name: String, team: String, position: String, salary: Int, gameID: String?) {
        self.id = id; self.name = name; self.team = team; self.position = position
        self.salary = salary; self.gameID = gameID
    }
    init(_ player: DFSPlayer, salary: Int? = nil) {
        self.init(id: player.id, name: player.name, team: player.team, position: player.position,
            salary: salary ?? player.salary, gameID: player.gameID)
    }
    static func hasName(_ name: String) -> Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, !["player", "unknown", "player unavailable"].contains(value),
              value.contains(where: \.isLetter) else { return false }
        if value.hasPrefix("golfer "), value.dropFirst(7).allSatisfy({ $0.isNumber || $0 == "#" }) { return false }
        return !["player #", "golfer #", "nba-", "wnba-", "ncaam-", "nhl-", "mlb-", "nfl-", "cfb-", "pga-", "epl-", "ucl-", "wc-", "ufc-", "nascar-"].contains(where: value.hasPrefix)
    }
    static func displayName(_ candidates: [String?]) -> String {
        candidates.compactMap { $0 }.first(where: hasName) ?? "Player unavailable"
    }
    var isComplete: Bool {
        Self.hasName(name) && salary > 0 && !position.isEmpty && position != "UTIL" && gameID != nil
    }
    var player: DFSPlayer {
        .init(id: id, name: name, team: team, position: position, salary: salary, projectedPoints: 0,
            gameID: gameID, isConfirmedActive: false, playedRecently: false)
    }
}

/// Small, account- and contest-scoped cache of submitted picks. The server's
/// frozen player board supplies the same identities after reinstall/on another
/// device; this cache also survives a temporary failure to read that board.
@MainActor final class DFSSubmittedPlayerStore {
    static let shared = DFSSubmittedPlayerStore()
    private let defaults: UserDefaults
    private var cache: [String: [String: DFSSubmittedPlayer]] = [:]
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(userID: String, tournamentID: String) -> String {
        "dfs_submitted_players_v1|\(userID.lowercased())|\(tournamentID)"
    }
    func players(userID: String, tournamentID: String) -> [String: DFSSubmittedPlayer] {
        let key = key(userID: userID, tournamentID: tournamentID)
        if let value = cache[key] { return value }
        let value = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: DFSSubmittedPlayer].self, from: $0) } ?? [:]
        cache[key] = value
        return value
    }
    func save(_ players: [DFSSubmittedPlayer], userID: String, tournamentID: String) {
        var saved = self.players(userID: userID, tournamentID: tournamentID)
        for player in players where DFSSubmittedPlayer.hasName(player.name) && player.salary > 0 {
            // A partial recovery cannot overwrite a complete submitted identity.
            if saved[player.id]?.isComplete == true && !player.isComplete { continue }
            saved[player.id] = player
        }
        let key = key(userID: userID, tournamentID: tournamentID)
        cache[key] = saved
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: key) }
    }
}

extension DFSViewModel {
    func submittedGameID(for tournamentID: String) -> String? {
        if let id = tournaments.first(where: { $0.id == tournamentID })?.gameID { return id }
        let parts = tournamentID.split(separator: "-")
        if let i = parts.firstIndex(of: "sg"), i + 1 < parts.count { return String(parts[i + 1]) }
        if sport == "PGA", parts.count > 1 { return String(parts[1]) }
        return nil
    }

    func submittedGameIDs(for tournamentID: String) -> Set<String>? {
        if let game = submittedGameID(for: tournamentID) { return [game] }
        if let window = tournaments.first(where: { $0.id == tournamentID })?.windowGameIDs { return Set(window) }
        if let day = Self.embeddedSlateDay(from: tournamentID) {
            return Set(slateGames.filter { DFSSlateDateScope.slateDay($0.startTime) == day }.map(\.id))
        }
        return nil
    }

    /// Read only the original game's pool. A player appearing on tomorrow's
    /// roster must not overwrite the event/price belonging to today's entry.
    func seedSubmittedPlayers(_ entry: DFSEntryRecord) {
        guard let userID, entry.userID.caseInsensitiveCompare(userID) == .orderedSame,
              entry.tournamentID.hasPrefix(sport.lowercased() + "-") else { return }
        let gameID = submittedGameID(for: entry.tournamentID)
        let scope = submittedGameIDs(for: entry.tournamentID)
        let source = (gameID.flatMap { singleGamePlayers[$0] } ?? players)
            .filter { scope?.contains($0.gameID ?? "") ?? true }
        let byID = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var saved = submittedPlayerStore.players(userID: userID, tournamentID: entry.tournamentID)
        for (index, id) in entry.lineupPlayerIDs.enumerated() {
            let salary = entry.lineupPlayerSalaries?[id] ?? tournamentPlayerSalaries[entry.tournamentID]?[id] ?? saved[id]?.salary ?? byID[id]?.salary ?? 0
            if let player = byID[id], DFSSubmittedPlayer.hasName(player.name), gameID == nil || player.gameID == gameID {
                let detail = DFSSubmittedPlayer(player, salary: salary)
                if detail.isComplete || saved[id] == nil { saved[id] = detail }
            }
            if saved[id] == nil, let names = entry.lineupPlayerNames, names.indices.contains(index), DFSSubmittedPlayer.hasName(names[index]) {
                saved[id] = .init(id: id, name: names[index], team: "—", position: sport == "PGA" ? "G" : "UTIL", salary: salary, gameID: gameID)
            }
        }
        submittedPlayerStore.save(Array(saved.values), userID: userID, tournamentID: entry.tournamentID)
        if activeTournamentID == entry.tournamentID, activeLineupNumber == (entry.lineupNumber ?? 1) {
            selectedSubmittedPlayers.merge(saved.filter { entry.lineupPlayerIDs.contains($0.key) }) { _, recovered in recovered }
        }
    }

    func rememberSubmittedPlayers(_ players: [DFSPlayer], tournamentID: String, ownerID: String? = nil) {
        guard let userID, ownerID == nil || ownerID == userID else { return }
        submittedPlayerStore.save(players.map { DFSSubmittedPlayer($0) }, userID: userID, tournamentID: tournamentID)
    }

    func rememberLoadedEntryPlayers() {
        for entries in userEntryRecords.values { for entry in entries { seedSubmittedPlayers(entry) } }
    }

    /// Restores by exact saved ID, never by fuzzy name or by picking a new
    /// athlete. Fetches only when saved metadata is incomplete; no browse-pool,
    /// roster, score, result or RR mutations.
    func restoreSubmittedPlayers(_ entry: DFSEntryRecord,
        loadBoard: @escaping @Sendable (String, String) async throws -> [DFSSubmittedPlayer] = { id, token in
            try await SupabaseService.shared.fetchSubmittedPlayerBoard(tournamentID: id, accessToken: token)
        },
        legacyLookup: (@MainActor @Sendable (String, String?, Int) async -> DFSPlayer)? = nil
    ) async {
        guard let userID, entry.userID.caseInsensitiveCompare(userID) == .orderedSame,
              entry.tournamentID.hasPrefix(sport.lowercased() + "-") else { return }
        let session = submittedPlayerSession
        seedSubmittedPlayers(entry)
        func missing() -> [String] {
            let saved = submittedPlayerStore.players(userID: userID, tournamentID: entry.tournamentID)
            return entry.lineupPlayerIDs.filter { saved[$0]?.isComplete != true }
        }
        guard !missing().isEmpty, let token = accessToken else { return }
        let board = (try? await withDFSTimeout(seconds: 4) { try await loadBoard(entry.tournamentID, token) }) ?? []
        guard self.userID == userID, submittedPlayerSession == session, !Task.isCancelled else { return }
        let gameID = submittedGameID(for: entry.tournamentID)
        let selected = Set(entry.lineupPlayerIDs)
        let details = board.filter { selected.contains($0.id) && (gameID == nil || $0.gameID == gameID) }.map { detail in
            DFSSubmittedPlayer(id: detail.id, name: detail.name, team: detail.team, position: detail.position,
                salary: entry.lineupPlayerSalaries?[detail.id] ?? detail.salary, gameID: detail.gameID)
        }
        submittedPlayerStore.save(details, userID: userID, tournamentID: entry.tournamentID)
        // Older entries may predate frozen boards. The athlete lookup also
        // supports soccer; never replace its saved price with a guessed floor.
        let unresolved = missing()
        let canonicalPrices = tournamentPlayerSalaries[entry.tournamentID] ?? [:]
        let gameScope = submittedGameIDs(for: entry.tournamentID)
        if !unresolved.isEmpty {
            let lookups = unresolved.map { id -> (String, String?, Int) in
                let i = entry.lineupPlayerIDs.firstIndex(of: id)!
                let name = entry.lineupPlayerNames.flatMap { $0.indices.contains(i) ? $0[i] : nil }
                return (id, name, entry.lineupPlayerSalaries?[id] ?? canonicalPrices[id] ?? 0)
            }
            let recovered: [DFSPlayer] = (try? await withDFSTimeout(seconds: 5) { [self] in
                await withTaskGroup(of: DFSPlayer.self, returning: [DFSPlayer].self) { group in
                    for (id, name, salary) in lookups {
                        group.addTask {
                            if let legacyLookup { return await legacyLookup(id, name, salary) }
                            return await self.fetchMissingPlayer(pid: id, fallbackName: name, salary: salary)
                        }
                    }
                    var players: [DFSPlayer] = []
                    for await player in group { players.append(player) }
                    return players
                }
            }) ?? []
            guard self.userID == userID, submittedPlayerSession == session, !Task.isCancelled else { return }
            submittedPlayerStore.save(recovered.map { p in
                DFSSubmittedPlayer(id: p.id, name: p.name, team: p.team, position: p.position,
                    salary: entry.lineupPlayerSalaries?[p.id] ?? canonicalPrices[p.id] ?? 0,
                    gameID: gameID ?? p.gameID.flatMap { gameScope?.contains($0) == true ? $0 : nil })
            }, userID: userID, tournamentID: entry.tournamentID)
        }
        seedSubmittedPlayers(entry)
    }

    var selectedPlayersNeedingReview: [DFSPlayer] {
        let current = Set(activePlayers.map(\.id))
        let confirmedTeams = confirmedXITeams
        return selectedPlayers.filter { player in
            !current.contains(player.id) || (["EPL", "UCL", "WC"].contains(sport) && confirmedTeams.contains(player.team) && !player.isConfirmedActive)
        }
    }
}
