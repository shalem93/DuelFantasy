import Foundation
import Observation

struct DFSHistoryFriendResult: Identifiable {
    let friend: DFSContestFriend
    let record: DFSTournamentResultRecord?
    let submitted: DFSEntryRecord?
    let lineupNumber: Int
    let rank: Int?
    var id: String { "\(friend.id):\(record?.id ?? submitted?.id ?? String(lineupNumber))" }
    var points: Double? { record?.totalPoints ?? submitted?.lineupTotalPoints }
}

/// Saved results retain ownership even after the live entry is archived. Older
/// builds mislabeled other humans as bots; recover those rows only with a
/// matching submitted lineup AND its owner's saved name, never by picks alone.
@MainActor
enum DFSHistoryFriends {
    static func lineupNumber(_ name: String) -> Int? {
        guard let suffix = name.split(separator: "#").last, name.contains("#"),
              let number = Int(suffix.trimmingCharacters(in: .whitespaces)), (1...20).contains(number) else { return nil }
        return number
    }

    static func participants(_ records: [DFSTournamentResultRecord]) -> [DFSContestParticipant] {
        records.compactMap { record in
            guard let userID = record.userID, !record.lineupPlayerIDs.isEmpty else { return nil }
            return .init(tournamentID: record.tournamentID, userID: userID, lineupNumber: lineupNumber(record.entryName))
        }
    }

    static func rows(tournamentID: String, friends: [DFSContestFriend], records: [DFSTournamentResultRecord],
                     entries: [DFSEntryRecord], preferStoredRanks: Bool = false) -> [DFSHistoryFriendResult] {
        let field = records.filter { $0.tournamentID == tournamentID }
        let submitted = entries.filter { $0.tournamentID == tournamentID && !$0.lineupPlayerIDs.isEmpty }
        var rows: [DFSHistoryFriendResult] = []
        var used = Set<String>()
        for friend in friends {
            let uid = friend.id.lowercased()
            let owned = field.filter { $0.userID?.lowercased() == uid }
            let ownEntries = submitted.filter { $0.userID.lowercased() == uid }
                .sorted { ($0.lineupNumber ?? 1, $0.id) < ($1.lineupNumber ?? 1, $1.id) }
            for entry in ownEntries {
                let number = entry.lineupNumber ?? 1
                let names = Set([friend.name, entry.displayName ?? ""].filter { !$0.isEmpty }.map { $0.lowercased() })
                let match = owned.first {
                    !used.contains($0.id) && lineupNumber($0.entryName) == number
                } ?? owned.first {
                    !used.contains($0.id) && $0.lineupPlayerIDs == entry.lineupPlayerIDs && lineupNumber($0.entryName) == nil
                } ?? field.first {
                    guard $0.userID == nil, !used.contains($0.id), $0.lineupPlayerIDs == entry.lineupPlayerIDs else { return false }
                    let label = $0.entryName.lowercased()
                    return names.contains { name in
                        label == "\(name) #\(number)"
                            || (number > 1 && ["\(name) \(number)", "\(name) (\(number))"].contains(label))
                            || (label == name && (lineupNumber(name) == number || ownEntries.count == 1 || number == 1))
                    }
                }
                if let match { used.insert(match.id) }
                rows.append(.init(friend: friend, record: match, submitted: entry, lineupNumber: number,
                    rank: match.map { finalRank($0, field: field, preferStored: preferStoredRanks) }))
            }
            for record in owned where !used.contains(record.id) {
                used.insert(record.id)
                rows.append(.init(friend: friend, record: record, submitted: nil,
                    lineupNumber: lineupNumber(record.entryName) ?? 1, rank: finalRank(record, field: field, preferStored: preferStoredRanks)))
            }
        }
        return rows.sorted {
            if $0.rank != $1.rank { return ($0.rank ?? Int.max) < ($1.rank ?? Int.max) }
            if $0.friend.id == $1.friend.id { return $0.lineupNumber < $1.lineupNumber }
            return $0.friend.name.localizedCaseInsensitiveCompare($1.friend.name) == .orderedAscending
        }
    }

    /// Filter the full ranked field, including all of the viewer's lineups.
    /// Older results without an owner need the verified submission match from rows().
    static func leaderboard(_ entries: [DFSLeaderboardEntry], tournamentID: String,
                            recordsByID: [UUID: DFSTournamentResultRecord], accepted: Set<String>,
                            friends: [DFSContestFriend], submissions: [DFSEntryRecord]) -> [DFSLeaderboardEntry] {
        let contacts = Set(accepted.map { $0.lowercased() }).union(friends.map { $0.id.lowercased() })
        let matched = rows(tournamentID: tournamentID, friends: friends, records: Array(recordsByID.values),
                           entries: submissions, preferStoredRanks: true)
        let verified = Set(matched.compactMap { $0.record?.id })
        // Older fields can have only dfs_entries, keyed by the submission ID.
        let submittedIDs = Set(submissions.compactMap { entry -> UUID? in
            guard entry.tournamentID == tournamentID, contacts.contains(entry.userID.lowercased()) else { return nil }
            return UUID(uuidString: entry.id)
        })
        return entries.filter { entry in
            if entry.isCurrentUser { return true }
            guard let record = recordsByID[entry.id] else { return submittedIDs.contains(entry.id) }
            guard record.tournamentID == tournamentID else { return false }
            if let owner = record.userID { return contacts.contains(owner.lowercased()) }
            return verified.contains(record.id)
        }
    }

    private static func finalRank(_ record: DFSTournamentResultRecord, field: [DFSTournamentResultRecord], preferStored: Bool) -> Int {
        if preferStored, record.rank > 0 { return record.rank }
        // Match the full leaderboard's competition ranking, including ties.
        return field.filter { $0.totalPoints > record.totalPoints + 0.001 }.count + 1
    }
}

@MainActor
@Observable
final class DFSHistoryFriendsStore {
    struct Client {
        var entries: (String, String) async throws -> [DFSEntryRecord] = {
            try await SupabaseService.shared.fetchEntries(tournamentID: $0, accessToken: $1)
        }
        var contacts: DFSContestFriendsStore.Client = .live
    }
    private let client: Client
    private let contacts: DFSContestFriendsStore
    private var generation = UUID()
    private(set) var friends: [DFSContestFriend] = []
    private(set) var entries: [DFSEntryRecord] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private var owner: String?
    private var tournament: String?

    init(client: Client = .init()) {
        self.client = client
        contacts = DFSContestFriendsStore(client: client.contacts)
    }

    func load(tournamentID: String, records: [DFSTournamentResultRecord], userID: String?, accessToken: String?) async {
        let request = UUID()
        generation = request
        guard let userID, let accessToken else {
            friends = []; entries = []; error = nil; isLoading = false; owner = nil; tournament = nil
            return
        }
        if owner != userID || tournament != tournamentID { friends = []; entries = [] }
        owner = userID; tournament = tournamentID
        isLoading = true; error = nil
        defer { if generation == request { isLoading = false } }
        do {
            // Archived result rows alone can prove entry; a live-row read failing
            // must not hide friends whose final results are already available.
            let submitted: [DFSEntryRecord]
            var entriesUnavailable = false
            do { submitted = try await client.entries(tournamentID, accessToken) }
            catch { if records.isEmpty { throw error }; submitted = []; entriesUnavailable = true }
            guard generation == request, !Task.isCancelled else { return }
            try await contacts.load(tournamentIDs: [tournamentID], userID: userID, accessToken: accessToken, force: true,
                submittedParticipants: submitted.map { .init(tournamentID: $0.tournamentID, userID: $0.userID, lineupNumber: $0.lineupNumber) },
                archivedParticipants: DFSHistoryFriends.participants(records.filter { $0.tournamentID == tournamentID }))
            guard generation == request, !Task.isCancelled else { return }
            entries = submitted
            friends = contacts.friends(in: [tournamentID])
            if entriesUnavailable { error = "Couldn't refresh all friends' results. Try again." }
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            self.error = "Couldn't load friends' results. Try again."
        }
    }
}
