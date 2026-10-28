import Foundation
import Observation

extension Notification.Name {
    /// Push delivery and successful social writes wake the foreground inbox.
    nonisolated static let socialInboxChanged = Notification.Name("socialInboxChanged")
}

/// A stable session key: login/token readiness and foregrounding start the
/// listener immediately; routine token rotation doesn't cancel active reads.
struct SocialInboxSession: Equatable {
    let userID: String?
    let hasToken: Bool
    let isActive: Bool
    var canRefresh: Bool { userID?.isEmpty == false && hasToken && isActive }
}

@MainActor @Observable
final class SocialInboxStore {
    struct Client {
        var friendships: (String, String) async throws -> [FriendshipRecord]
        var invites: (String, String) async throws -> [DFSTournamentInviteRecord]
        var profiles: ([String], String) async throws -> [DFSProfileRecord]
        var send: (String, String, String) async throws -> Void
        var accept: (String, String) async throws -> Void
        var decline: (String, String) async throws -> Void

        static let live = Self(
            friendships: { try await SupabaseService.shared.fetchFriendships(userID: $0, accessToken: $1) },
            invites: { try await SupabaseService.shared.fetchPendingInvites(userID: $0, accessToken: $1) },
            profiles: { try await SupabaseService.shared.fetchProfiles(userIDs: $0, accessToken: $1) },
            send: { try await SupabaseService.shared.sendFriendRequest(fromUserID: $0, toUserID: $1, accessToken: $2) },
            accept: { try await SupabaseService.shared.acceptFriendRequest(friendshipID: $0, accessToken: $1) },
            decline: { try await SupabaseService.shared.removeFriend(friendshipID: $0, accessToken: $1) })
    }

    private(set) var userID: String?
    private(set) var friendships: [FriendshipRecord] = []
    private(set) var profiles: [String: DFSProfileRecord] = [:]
    private(set) var invites: [DFSTournamentInviteRecord] = []
    private(set) var workingIDs: Set<String> = []
    private(set) var errors: [String: String] = [:]
    @ObservationIgnored private let client: Client
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var friendRead = UUID()
    @ObservationIgnored private var inviteRead = UUID()
    @ObservationIgnored private var mutationVersion = 0

    init(client: Client? = nil) { self.client = client ?? .live }

    func reset(userID: String? = nil) {
        generation = UUID()
        self.userID = userID
        friendships = []; profiles = [:]; invites = []; workingIDs = []; errors = [:]
    }

    func prepare(userID: String) {
        if self.userID != userID { reset(userID: userID) }
    }

    /// Separate loops prevent a slow invite lookup from holding up friendship
    /// acceptance (or chat/history/slate work from holding up either inbox).
    func run(userID: String, token: @escaping () -> String?,
             receiveInvites: @escaping ([DFSTournamentInviteRecord]) async -> Void = { _ in },
             sleep: @escaping () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }) async {
        prepare(userID: userID)
        async let friends: Void = poll(sleep: sleep) {
            guard let value = token(), !value.isEmpty else { return }
            await self.refreshFriends(userID: userID, token: value)
        }
        async let invitations: Void = poll(sleep: sleep) {
            guard let value = token(), !value.isEmpty else { return }
            await self.refreshInvites(userID: userID, token: value, receive: receiveInvites)
        }
        _ = await (friends, invitations)
    }

    private func poll(sleep: () async throws -> Void, refresh: () async -> Void) async {
        while !Task.isCancelled {
            await refresh()
            do { try await sleep() } catch { return }
        }
    }

    func refreshFriends(userID: String, token: String) async {
        guard self.userID == userID, workingIDs.isEmpty else { return }
        let owner = generation, version = mutationVersion, read = UUID()
        friendRead = read
        do {
            let rows = try await client.friendships(userID, token)
            guard generation == owner, friendRead == read, mutationVersion == version,
                  workingIDs.isEmpty, !Task.isCancelled else { return }
            friendships = rows
            let related = Set(rows.map { $0.requesterID.lowercased() == userID.lowercased() ? $0.addresseeID : $0.requesterID })
            let missing = related.filter { profiles[$0.lowercased()] == nil }
            if !missing.isEmpty {
                let fetched = try await client.profiles(Array(missing), token)
                guard generation == owner, !Task.isCancelled else { return }
                for profile in fetched { profiles[profile.id.lowercased()] = profile }
            }
        } catch { /* Keep the last good snapshot; the next pass retries. */ }
    }

    func refreshInvites(userID: String, token: String,
                        receive: ([DFSTournamentInviteRecord]) async -> Void = { _ in }) async {
        guard self.userID == userID else { return }
        let owner = generation, read = UUID()
        inviteRead = read
        do {
            let rows = try await client.invites(userID, token)
            guard generation == owner, inviteRead == read, !Task.isCancelled else { return }
            invites = rows
            // Reapply even unchanged rows: contest lock times and retryable
            // metadata lookups can change while the inbox remains open.
            await receive(rows)
        } catch { /* A failed read must not erase an unread invitation. */ }
    }

    func relationship(with otherID: String) -> PlayerProfilePreviewModel.Relationship {
        guard let userID else { return .unavailable }
        return PlayerProfilePreviewModel.relationship(in: friendships, viewerID: userID, userID: otherID)
    }

    func addOrAccept(otherID: String, token: String) async {
        guard let userID, !token.isEmpty, otherID.lowercased() != userID.lowercased(),
              workingIDs.insert(otherID).inserted else { return }
        let owner = generation
        mutationVersion += 1
        errors[otherID] = nil
        defer {
            if generation == owner { workingIDs.remove(otherID); mutationVersion += 1 }
        }
        do {
            // Catch incoming/accepted requests that arrived since search.
            let rows = try await client.friendships(userID, token)
            guard generation == owner else { return }
            let current = PlayerProfilePreviewModel.relationship(in: rows, viewerID: userID, userID: otherID)
            switch current {
            case .none:
                try await client.send(userID, otherID, token)
                guard generation == owner else { return }
                replacePair(otherID, with: FriendshipRecord(id: "local-\(UUID())", requesterID: userID,
                    addresseeID: otherID, status: "pending", createdAt: Date()))
            case .incoming(let id):
                try await client.accept(id, token)
                guard generation == owner else { return }
                replacePair(otherID, with: FriendshipRecord(id: id, requesterID: otherID,
                    addresseeID: userID, status: "accepted", createdAt: rows.first { $0.id == id }?.createdAt))
            default:
                if let row = rows.first(where: { Self.connects($0, userID, otherID) && (current != .friends || $0.status == "accepted") }) { replacePair(otherID, with: row) }
            }
        } catch {
            guard generation == owner else { return }
            // A duplicate POST may mean the first request succeeded. Confirm it
            // before showing success; never silently swallow a failed write.
            if let rows = try? await client.friendships(userID, token), generation == owner,
               let row = rows.first(where: { Self.connects($0, userID, otherID) && ($0.status == "accepted" || $0.status == "pending") }) {
                replacePair(otherID, with: row)
                if relationship(with: otherID) == .friends || relationship(with: otherID) == .outgoing { return }
            }
            if generation == owner { errors[otherID] = "Couldn’t send your request. Tap to try again." }
        }
    }

    func decline(_ request: FriendshipRecord, token: String) async {
        let otherID = request.requesterID
        guard let userID, request.addresseeID.lowercased() == userID.lowercased(),
              workingIDs.insert(otherID).inserted else { return }
        let owner = generation
        mutationVersion += 1; errors[otherID] = nil
        defer { if generation == owner { workingIDs.remove(otherID); mutationVersion += 1 } }
        do {
            try await client.decline(request.id, token)
            guard generation == owner else { return }
            friendships.removeAll { $0.id == request.id }
        } catch {
            if generation == owner { errors[otherID] = "Couldn’t decline the request. Please try again." }
        }
    }

    private func replacePair(_ otherID: String, with record: FriendshipRecord) {
        guard let userID else { return }
        friendships.removeAll { Self.connects($0, userID, otherID) }
        friendships.append(record)
    }

    private static func connects(_ row: FriendshipRecord, _ first: String, _ second: String) -> Bool {
        Set([row.requesterID.lowercased(), row.addresseeID.lowercased()]) == Set([first.lowercased(), second.lowercased()])
    }
}
