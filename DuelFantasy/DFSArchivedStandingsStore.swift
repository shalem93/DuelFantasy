import Foundation
import Observation

/// Profile browsing only reads the archive. It must never run settlement or
/// apply another player's rank/RR corrections to the signed-in account.
@MainActor @Observable
final class DFSArchivedStandingsStore {
    struct Client {
        var tournament: (String, String) async throws -> DFSTournamentRecord? = {
            try await SupabaseService.shared.fetchTournamentWithPositions(id: $0, accessToken: $1)
        }
        var results: (String, String) async throws -> [DFSTournamentResultRecord] = {
            try await SupabaseService.shared.fetchTournamentResults(tournamentID: $0, accessToken: $1)
        }
    }

    let tournamentID: String
    let entryID: String
    let viewModel: DFSViewModel
    private(set) var result: DFSResult?
    private(set) var focusedRecord: DFSTournamentResultRecord?
    private(set) var isLoading = false
    private(set) var error: String?
    private let initialRecord: DFSTournamentResultRecord?
    private let initialTournament: DFSTournamentRecord?
    private let client: Client
    private var generation = UUID()
    private var rowIDs: [String: UUID] = [:]

    init(tournamentID: String, entryID: String, initialRecord: DFSTournamentResultRecord? = nil,
         initialTournament: DFSTournamentRecord? = nil, client: Client = .init()) {
        self.tournamentID = tournamentID; self.entryID = entryID
        self.initialRecord = initialRecord; self.initialTournament = initialTournament; self.client = client
        viewModel = DFSViewModel(sport: tournamentID.split(separator: "-").first.map(String.init)?.uppercased() ?? "NBA")
    }

    func load(viewerID: String?, accessToken: String) async {
        let request = UUID()
        generation = request; isLoading = true; error = nil
        viewModel.userID = viewerID
        viewModel.accessToken = accessToken
        defer { if generation == request { isLoading = false } }
        do {
            async let metadata = try? client.tournament(tournamentID, accessToken)
            let records = try await client.results(tournamentID, accessToken)
                .filter { $0.tournamentID == tournamentID }
            let tournament = await metadata ?? initialTournament
            guard generation == request, !Task.isCancelled else { return }
            guard let focused = findFocusedRecord(in: records) else {
                error = "This entry isn't available in the saved standings. Try refreshing."
                return
            }
            let sorted = records.sorted {
                if $0.totalPoints != $1.totalPoints { return $0.totalPoints > $1.totalPoints }
                return $0.id < $1.id
            }
            let expectedCount = max(sorted.count, tournament?.totalEntries ?? DFSViewModel.entryCountFromTournamentID(tournamentID))
            let completeField = sorted.count >= expectedCount
            var leaderboard: [DFSLeaderboardEntry] = []
            var previousPoints: Double?
            var rank = 1
            for (index, record) in sorted.enumerated() {
                if let previousPoints, abs(record.totalPoints - previousPoints) >= 0.001 { rank = index + 1 }
                let id = UUID(uuidString: record.id) ?? rowIDs[record.id] ?? UUID()
                rowIDs[record.id] = id
                // is_current_user was written by the settling client, not this
                // viewer. Only the saved owner ID proves the "You" identity.
                let isViewer = viewerID != nil && record.userID?.lowercased() == viewerID?.lowercased()
                leaderboard.append(.init(id: id, name: record.entryName,
                    rank: completeField ? rank : record.rank,
                    points: record.totalPoints, isCurrentUser: isViewer))
                previousPoints = record.totalPoints
            }
            viewModel.pastTournamentResultRecords = sorted
            viewModel.pastTournamentLeaderboard = leaderboard
            viewModel.pastTournamentSlateSalaries = tournament?.playerSalaries ?? [:]
            viewModel.pastTournamentPlayerPositions = tournament?.playerPositions ?? [:]
            focusedRecord = focused
            let focusedIndex = sorted.firstIndex { $0.id == focused.id }!
            result = DFSResult(id: leaderboard[focusedIndex].id,
                tournamentTitle: tournament?.title ?? "\(viewModel.sport) contest",
                rank: leaderboard[focusedIndex].rank,
                totalEntries: expectedCount,
                lineupPoints: focused.totalPoints, rrDelta: focused.rrDelta,
                loggedAt: tournament?.lockTime ?? focused.createdAt ?? initialRecord?.createdAt ?? .distantPast,
                tournamentId: tournamentID, lineupNumber: DFSHistoryFriends.lineupNumber(focused.entryName))
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            self.error = "Couldn't load the final standings. Please try again."
        }
    }

    private func findFocusedRecord(in records: [DFSTournamentResultRecord]) -> DFSTournamentResultRecord? {
        if let exact = records.first(where: { $0.id.lowercased() == entryID.lowercased() }) { return exact }
        // A regrade can replace row IDs. Keep the same owner and submitted
        // lineup; never fall back to whichever entry is marked current-user.
        guard let initialRecord, let owner = initialRecord.userID else { return nil }
        let number = DFSHistoryFriends.lineupNumber(initialRecord.entryName) ?? 1
        return records.filter {
            $0.userID?.lowercased() == owner.lowercased()
                && (DFSHistoryFriends.lineupNumber($0.entryName) ?? 1) == number
                && $0.lineupPlayerIDs == initialRecord.lineupPlayerIDs
        }.max { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }
}
