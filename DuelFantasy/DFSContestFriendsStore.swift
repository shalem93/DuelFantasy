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
    /// Injectable reads keep participation tests independent of real accounts.
    struct Client {
        var friendships: (String, String) async throws -> [FriendshipRecord]
        var invites: ([String], String, String) async throws -> [DFSTournamentInviteRecord]
        var participants: ([String], [String], String) async throws -> [DFSContestParticipant]
        var profiles: ([String], String) async throws -> [DFSProfileRecord]
        var lineups: ([String], String, String) async throws -> [DFSEntryRecord] = {
            try await SupabaseService.shared.fetchFriendContestEntries(tournamentIDs: $0, userID: $1, accessToken: $2)
        }

        static let live = Client(
            friendships: { try await SupabaseService.shared.fetchFriendships(userID: $0, accessToken: $1) },
            invites: { try await SupabaseService.shared.fetchContestInvites(tournamentIDs: $0, userID: $1, accessToken: $2) },
            participants: { try await SupabaseService.shared.fetchContestParticipants(tournamentIDs: $0, userIDs: $1, accessToken: $2) },
            profiles: { try await SupabaseService.shared.fetchProfiles(userIDs: $0, accessToken: $1) })
    }

    private let client: Client
    private var invites: [DFSTournamentInviteRecord] = []
    init(client: Client? = nil) { self.client = client ?? .live }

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
        invites = []
        profiles = []
        friendIDs = []
        ownerID = nil
        loadedAt = [:]
        loadingIDs = []
    }

    func friends(in tournamentIDs: [String]) -> [DFSContestFriend] {
        Self.roster(participants: tournamentIDs.flatMap { participants[$0] ?? [] },
                    profiles: profiles, friendIDs: friendIDs, currentUserID: ownerID ?? "",
                    tournamentIDs: Set(tournamentIDs), invites: invites)
    }

    func lineups(in tournamentIDs: [String], friendID: String, accessToken: String) async throws -> [DFSEntryRecord] {
        let enteredIDs = tournamentIDs.filter { tid in
            friends(in: [tid]).contains { $0.id.lowercased() == friendID.lowercased() }
        }
        guard !enteredIDs.isEmpty else { return [] }
        let currentGeneration = generation
        let entries = try await client.lineups(enteredIDs, friendID, accessToken)
        guard currentGeneration == generation, !Task.isCancelled else { throw CancellationError() }
        return entries.filter {
            $0.userID.lowercased() == friendID.lowercased() && enteredIDs.contains($0.tournamentID) && !$0.lineupPlayerIDs.isEmpty
        }.sorted { ($0.tournamentID, $0.lineupNumber ?? 1, $0.id) < ($1.tournamentID, $1.lineupNumber ?? 1, $1.id) }
    }

    /// Challenge relationships are scoped to their exact contest and work in
    /// both directions, including people invited through username search.
    /// Invite status alone never proves that a lineup was submitted.
    static func challengeContacts(_ invites: [DFSTournamentInviteRecord], currentUserID: String,
                                  tournamentIDs: Set<String>) -> [String: Set<String>] {
        let me = currentUserID.lowercased()
        var contacts: [String: Set<String>] = [:]
        for invite in invites where tournamentIDs.contains(invite.tournamentID)
            && (invite.status == "pending" || invite.status == "accepted") {
            let sender = invite.inviterID.lowercased(), recipient = invite.inviteeID.lowercased()
            if sender == me, recipient != me { contacts[invite.tournamentID, default: []].insert(recipient) }
            if recipient == me, sender != me { contacts[invite.tournamentID, default: []].insert(sender) }
        }
        return contacts
    }

    /// Deduplicate people and lineup numbers, but never combine a different
    /// small-field instance merely because it shares the same slate.
    static func roster(participants: [DFSContestParticipant], profiles: [DFSProfileRecord],
                       friendIDs: Set<String>, currentUserID: String, tournamentIDs: Set<String>,
                       invites: [DFSTournamentInviteRecord] = []) -> [DFSContestFriend] {
        let accepted = Set(friendIDs.map { $0.lowercased() })
        let contacts = challengeContacts(invites, currentUserID: currentUserID, tournamentIDs: tournamentIDs)
        var entriesByFriend: [String: Set<String>] = [:]
        for participant in participants {
            let uid = participant.userID.lowercased()
            guard uid != currentUserID.lowercased(),
                  accepted.contains(uid) || contacts[participant.tournamentID, default: []].contains(uid),
                  tournamentIDs.contains(participant.tournamentID) else { continue }
            entriesByFriend[uid, default: []].insert("\(participant.tournamentID):\(participant.lineupNumber ?? 1)")
        }
        let profileMap = Dictionary(profiles.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        return entriesByFriend.map { uid, entries in
            DFSContestFriend(id: uid, name: profileMap[uid]?.username ?? "Friend",
                             avatarURL: profileMap[uid]?.avatarUrl.flatMap(URL.init(string:)), entries: entries.count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func load(tournamentIDs: [String], userID: String?, accessToken: String?, force: Bool = false,
              submittedParticipants: [DFSContestParticipant]? = nil,
              archivedParticipants: [DFSContestParticipant] = []) async throws {
        guard let userID, let accessToken, !tournamentIDs.isEmpty else { return }
        if ownerID != userID.lowercased() {
            reset()
            ownerID = userID.lowercased()
        }
        let currentGeneration = generation
        let ids = Array(Set(tournamentIDs)).sorted().filter {
            !loadingIDs.contains($0) && (force || Date().timeIntervalSince(loadedAt[$0] ?? .distantPast) >= 25)
        }
        guard !ids.isEmpty else { return }
        loadingIDs.formUnion(ids)
        defer { if generation == currentGeneration { loadingIDs.subtract(ids) } }

        if friendshipsTask == nil || Date().timeIntervalSince(friendshipsLoadedAt) >= 45 {
            friendshipsLoadedAt = Date()
            friendshipsTask = Task {
                let rows = try await client.friendships(userID, accessToken)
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
        let fetchedInvites = try await client.invites(ids, userID, accessToken)
        let contacts = Self.challengeContacts(fetchedInvites, currentUserID: userID, tournamentIDs: Set(ids))
        let candidateIDs = accepted.union(contacts.values.flatMap { $0 })
        let submitted: [DFSContestParticipant]
        if let submittedParticipants { submitted = submittedParticipants }
        else { submitted = try await client.participants(ids, Array(candidateIDs).sorted(), accessToken) }
        let entries = (submitted + archivedParticipants).filter {
            ids.contains($0.tournamentID) && candidateIDs.contains($0.userID.lowercased())
        }
        let enteredIDs = Array(Set(entries.map { $0.userID.lowercased() }))
        let fetchedProfiles = enteredIDs.isEmpty ? [] : try await client.profiles(enteredIDs, accessToken)
        guard generation == currentGeneration, !Task.isCancelled else { return }
        friendIDs = accepted
        invites.removeAll { ids.contains($0.tournamentID) }
        invites += fetchedInvites
        let updatedIDs = Set(fetchedProfiles.map { $0.id.lowercased() })
        profiles.removeAll { updatedIDs.contains($0.id.lowercased()) }
        profiles += fetchedProfiles
        for id in ids {
            participants[id] = entries.filter { $0.tournamentID == id }
            loadedAt[id] = Date()
        }
    }
}
