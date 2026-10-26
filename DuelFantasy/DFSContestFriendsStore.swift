import Foundation
import Observation

struct DFSContestFriend: Identifiable {
    let id: String
    let name: String
    let avatarURL: URL?
    let entries: Int
}

@MainActor
@Observable
final class DFSContestFriendsStore {
    private var participants: [String: [DFSContestParticipant]] = [:]
    private var profiles: [DFSProfileRecord] = []
    private var friendIDs: Set<String> = []
    private var ownerID: String?
    private var loadedAt: [String: Date] = [:]
    private var loadingIDs: Set<String> = []
    private var friendshipsTask: Task<Set<String>, Error>?
    private var friendshipsLoadedAt = Date.distantPast
    private var generation = UUID()

    func reset() {
        generation = UUID()
        friendshipsTask?.cancel()
        friendshipsTask = nil
        friendshipsLoadedAt = .distantPast
        participants = [:]
        profiles = []
        friendIDs = []
        ownerID = nil
        loadedAt = [:]
        loadingIDs = []
    }

    func friends(in tournamentIDs: [String]) -> [DFSContestFriend] {
        Self.roster(participants: tournamentIDs.flatMap { participants[$0] ?? [] },
                    profiles: profiles, friendIDs: friendIDs, currentUserID: ownerID ?? "",
                    tournamentIDs: Set(tournamentIDs))
    }

    /// Deduplicate people and lineup numbers, but never combine a different
    /// small-field instance merely because it shares the same slate.
    static func roster(participants: [DFSContestParticipant], profiles: [DFSProfileRecord],
                       friendIDs: Set<String>, currentUserID: String, tournamentIDs: Set<String>) -> [DFSContestFriend] {
        let accepted = Set(friendIDs.map { $0.lowercased() })
        var entriesByFriend: [String: Set<String>] = [:]
        for participant in participants {
            let uid = participant.userID.lowercased()
            guard uid != currentUserID.lowercased(), accepted.contains(uid),
                  tournamentIDs.contains(participant.tournamentID) else { continue }
            entriesByFriend[uid, default: []].insert("\(participant.tournamentID):\(participant.lineupNumber ?? 1)")
        }
        let profileMap = Dictionary(profiles.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        return entriesByFriend.map { uid, entries in
            DFSContestFriend(id: uid, name: profileMap[uid]?.username ?? "Friend",
                             avatarURL: profileMap[uid]?.avatarUrl.flatMap(URL.init(string:)), entries: entries.count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func load(tournamentIDs: [String], userID: String?, accessToken: String?, force: Bool = false) async throws {
        guard let userID, let accessToken, !tournamentIDs.isEmpty else { return }
        if ownerID != userID.lowercased() {
            reset()
            ownerID = userID.lowercased()
        }
        let currentGeneration = generation
        let ids = Array(Set(tournamentIDs)).sorted().filter {
            !loadingIDs.contains($0) && (force || Date().timeIntervalSince(loadedAt[$0] ?? .distantPast) >= 45)
        }
        guard !ids.isEmpty else { return }
        loadingIDs.formUnion(ids)
        defer { if generation == currentGeneration { loadingIDs.subtract(ids) } }

        if friendshipsTask == nil || Date().timeIntervalSince(friendshipsLoadedAt) >= 45 {
            friendshipsLoadedAt = Date()
            friendshipsTask = Task {
                let rows = try await SupabaseService.shared.fetchFriendships(userID: userID, accessToken: accessToken)
                return Set(rows.filter { $0.status == "accepted" }.map {
                    ($0.requesterID.lowercased() == userID.lowercased() ? $0.addresseeID : $0.requesterID).lowercased()
                })
            }
        }
        let accepted: Set<String>
        do { accepted = try await friendshipsTask!.value }
        catch {
            if generation == currentGeneration { friendshipsTask = nil }
            throw error
        }
        let entries = try await SupabaseService.shared.fetchContestParticipants(
            tournamentIDs: ids, userIDs: Array(accepted).sorted(), accessToken: accessToken)
        let enteredIDs = Array(Set(entries.map { $0.userID.lowercased() }))
        let fetchedProfiles = enteredIDs.isEmpty ? [] : try await SupabaseService.shared.fetchProfiles(userIDs: enteredIDs, accessToken: accessToken)
        guard generation == currentGeneration, !Task.isCancelled else { return }
        friendIDs = accepted
        let updatedIDs = Set(fetchedProfiles.map { $0.id.lowercased() })
        profiles.removeAll { updatedIDs.contains($0.id.lowercased()) }
        profiles += fetchedProfiles
        for id in ids {
            participants[id] = entries.filter { $0.tournamentID == id }
            loadedAt[id] = Date()
        }
    }
}
