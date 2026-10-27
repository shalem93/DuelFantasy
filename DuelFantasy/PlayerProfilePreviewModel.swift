import Foundation
import Observation

struct PlayerProfileTarget: Identifiable {
    let id: String
    let name: String
    var avatarURL: String = ""

    static func member(_ member: BestBallMember, viewerID: String?, avatarURL: String = "") -> Self? {
        guard !member.isBot, let id = member.userID, !id.isEmpty,
              id.lowercased() != viewerID?.lowercased() else { return nil }
        return Self(id: id, name: member.displayName, avatarURL: avatarURL)
    }
}

struct PlayerRRBreakdown: Equatable {
    let pickem: Int
    let dfs: Int
    let fantasy: Int

    /// Same split as the full profile: regraded contests count once per lineup;
    /// Fantasy and private-group results never leak into the public DFS total.
    static func calculate(totalRR: Int, picks: [SettledPickRecord], results: [DFSTournamentResultRecord],
                          excluded: Set<String>? = nil) -> Self {
        let excluded = excluded ?? DFSViewModel.excludedTournamentIDs
        let pickem = picks.reduce(0) { $0 + $1.rrDelta }
        var latest: [String: DFSTournamentResultRecord] = [:]
        for row in results {
            let tid = row.tournamentID
            let base = tid.components(separatedBy: "#group-").first ?? tid
            guard !DFSViewModel.isFantasyModeTid(base), !tid.contains("#group-"), !excluded.contains(tid) else { continue }
            let ordinal = row.entryName.range(of: "#", options: .backwards)
                .flatMap { Int(row.entryName[$0.upperBound...].trimmingCharacters(in: .whitespaces)) } ?? 1
            let key = "\(tid)|\(ordinal)"
            if let previous = latest[key], (previous.createdAt ?? .distantPast) >= (row.createdAt ?? .distantPast) { continue }
            latest[key] = row
        }
        let dfs = latest.values.reduce(0) { $0 + $1.rrDelta }
        return Self(pickem: pickem, dfs: dfs, fantasy: totalRR - rrBaselineScore - pickem - dfs)
    }
}

extension SupabaseService {
    @MainActor func fetchPlayerRRBreakdown(userID: String, totalRR: Int, accessToken: String) async throws -> PlayerRRBreakdown {
        let pageSize = 200
        var picks: [SettledPickRecord] = []
        while true {
            try Task.checkCancellation()
            let page = try await fetchSettledPicks(userID: userID, limit: pageSize, offset: picks.count, accessToken: accessToken)
            picks += page
            if page.count < pageSize { break }
        }
        var results: [DFSTournamentResultRecord] = []
        while true {
            try Task.checkCancellation()
            let page = try await fetchUserDFSHistory(userID: userID, limit: pageSize, offset: results.count, accessToken: accessToken)
            results += page
            if page.count < pageSize { break }
        }
        return PlayerRRBreakdown.calculate(totalRR: totalRR, picks: picks, results: results)
    }
}

@MainActor protocol PlayerProfilePreviewService {
    func profile(userID: String, token: String) async throws -> DFSProfileRecord?
    func breakdown(userID: String, totalRR: Int, token: String) async throws -> PlayerRRBreakdown
    func friendships(viewerID: String, token: String) async throws -> [FriendshipRecord]
    func send(viewerID: String, userID: String, token: String) async throws
    func accept(id: String, token: String) async throws
}

struct LivePlayerProfilePreviewService: PlayerProfilePreviewService {
    func profile(userID: String, token: String) async throws -> DFSProfileRecord? {
        try await SupabaseService.shared.fetchProfiles(userIDs: [userID], accessToken: token).first
    }
    func breakdown(userID: String, totalRR: Int, token: String) async throws -> PlayerRRBreakdown {
        try await SupabaseService.shared.fetchPlayerRRBreakdown(userID: userID, totalRR: totalRR, accessToken: token)
    }
    func friendships(viewerID: String, token: String) async throws -> [FriendshipRecord] {
        try await SupabaseService.shared.fetchFriendships(userID: viewerID, accessToken: token)
    }
    func send(viewerID: String, userID: String, token: String) async throws {
        try await SupabaseService.shared.sendFriendRequest(fromUserID: viewerID, toUserID: userID, accessToken: token)
    }
    func accept(id: String, token: String) async throws {
        try await SupabaseService.shared.acceptFriendRequest(friendshipID: id, accessToken: token)
    }
}

@MainActor @Observable
final class PlayerProfilePreviewModel {
    enum Relationship: Equatable { case loading, unavailable, none, outgoing, incoming(String), friends, yourself }
    private(set) var profile: DFSProfileRecord?
    private(set) var breakdown: PlayerRRBreakdown?
    private(set) var isLoadingScores = true
    private(set) var scoreError: String?
    private(set) var relationship: Relationship = .loading
    private(set) var isWorking = false
    private(set) var friendError: String?
    @ObservationIgnored private let service: any PlayerProfilePreviewService

    init(service: (any PlayerProfilePreviewService)? = nil) {
        self.service = service ?? LivePlayerProfilePreviewService()
    }

    static func relationship(in rows: [FriendshipRecord], viewerID: String, userID: String) -> Relationship {
        let viewer = viewerID.lowercased(), target = userID.lowercased()
        if viewer == target { return .yourself }
        let pair = rows.filter {
            ($0.requesterID.lowercased() == viewer && $0.addresseeID.lowercased() == target)
                || ($0.requesterID.lowercased() == target && $0.addresseeID.lowercased() == viewer)
        }
        if pair.contains(where: { $0.status == "accepted" }) { return .friends }
        if let incoming = pair.first(where: { $0.status == "pending" && $0.addresseeID.lowercased() == viewer }) {
            return .incoming(incoming.id)
        }
        if pair.contains(where: { $0.status == "pending" }) { return .outgoing }
        return .none
    }

    func load(userID: String, viewerID: String?, token: String?) async {
        async let scores: () = loadScores(userID: userID, token: token)
        async let friendship: () = loadFriendship(userID: userID, viewerID: viewerID, token: token)
        await scores
        await friendship
    }

    func loadScores(userID: String, token: String?) async {
        isLoadingScores = true; scoreError = nil
        defer { isLoadingScores = false }
        guard let token, !token.isEmpty else { scoreError = "Sign in again to load this player’s scores."; return }
        do {
            guard let result = try await service.profile(userID: userID, token: token) else {
                scoreError = "This player’s profile is unavailable."; return
            }
            profile = result
            guard let total = result.rrScore else { scoreError = "Scores are unavailable right now."; return }
            breakdown = try await service.breakdown(userID: userID, totalRR: total, token: token)
        } catch {
            if !Task.isCancelled { scoreError = "Couldn’t load the scores. Please try again." }
        }
    }

    func loadFriendship(userID: String, viewerID: String?, token: String?) async {
        guard !isWorking else { return }
        friendError = nil
        guard let viewerID, !viewerID.isEmpty, let token, !token.isEmpty else {
            relationship = .unavailable; friendError = "Sign in again to manage friends."; return
        }
        if viewerID.lowercased() == userID.lowercased() { relationship = .yourself; return }
        relationship = .loading
        do {
            relationship = Self.relationship(in: try await service.friendships(viewerID: viewerID, token: token), viewerID: viewerID, userID: userID)
        } catch {
            relationship = .unavailable
            if !Task.isCancelled { friendError = "Couldn’t check your friend status. Tap to retry." }
        }
    }

    func addOrAccept(userID: String, viewerID: String?, token: String?) async {
        guard !isWorking, let viewerID, !viewerID.isEmpty, let token, !token.isEmpty,
              !userID.isEmpty, viewerID.lowercased() != userID.lowercased() else { return }
        guard relationship == .none || { if case .incoming = relationship { return true }; return false }() else { return }
        isWorking = true; friendError = nil
        defer { isWorking = false }
        do {
            // Re-read before writing: the other person may have sent or accepted
            // a request since this sheet opened. Never submit duplicate requests.
            let rows = try await service.friendships(viewerID: viewerID, token: token)
            relationship = Self.relationship(in: rows, viewerID: viewerID, userID: userID)
            switch relationship {
            case .none:
                try await service.send(viewerID: viewerID, userID: userID, token: token)
                relationship = .outgoing
            case .incoming(let id):
                try await service.accept(id: id, token: token)
                relationship = Self.relationship(in: try await service.friendships(viewerID: viewerID, token: token), viewerID: viewerID, userID: userID)
                if relationship != .friends { friendError = "This request changed. Please try again." }
            default: break
            }
        } catch {
            // A simultaneous request can produce a conflict. Only show success
            // when the follow-up read confirms a real relationship.
            if let rows = try? await service.friendships(viewerID: viewerID, token: token) {
                let current = Self.relationship(in: rows, viewerID: viewerID, userID: userID)
                relationship = current
                if current == .outgoing || current == .friends { return }
            }
            if !Task.isCancelled { friendError = "Couldn’t update your friend request. Please try again." }
        }
    }
}
