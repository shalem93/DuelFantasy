import Foundation
import Observation

extension Notification.Name {
    nonisolated static let accountResultsChanged = Notification.Name("accountResultsChanged")
}

/// Only this small, owner-tagged snapshot is needed to render both headers.
/// It is independent of the size, loading order and lifetime of the DFS views.
nonisolated struct AccountRR: Codable, Equatable, Sendable {
    let user_id: String
    let pickem: Int
    let dfs: Int
    let fantasy: Int
    let total: Int
    let dfs_count: Int

    var breakdown: [(String, Int)] { [("Pick’em", pickem), ("DFS", dfs), ("Fantasy", fantasy)] }

    func valid(for owner: String) -> Bool {
        !owner.isEmpty && user_id.lowercased() == owner.lowercased() && dfs_count >= 0
            && total == rrBaselineScore + pickem + dfs + fantasy
    }
}

nonisolated struct AccountRRResponse: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        let id: UUID
        let tid: String
        let slot: Int
        let title: String?
        let entries: Int?
        let played: TimeInterval
        let rank: Int
        let points: Double
        let rr: Int
    }

    let summary: AccountRR
    let history: [Row]

    init(from decoder: Decoder) throws {
        summary = try AccountRR(from: decoder)
        history = try decoder.container(keyedBy: CodingKeys.self).decode([Row].self, forKey: .history)
    }

    private enum CodingKeys: CodingKey { case history }

    @MainActor
    func validatedHistory(owner: String) throws -> [DFSResult] {
        let cap = DFSViewModel.historyRowCap
        guard summary.valid(for: owner), history.count == min(summary.dfs_count, cap),
              summary.dfs_count > cap || history.reduce(0, { $0 + $1.rr }) == summary.dfs
        else { throw URLError(.cannotParseResponse) }

        var seen = Set<String>()
        return try history.map { row in
            guard !row.tid.isEmpty, row.slot > 0, seen.insert("\(row.tid)#\(row.slot)").inserted else {
                throw URLError(.cannotParseResponse)
            }
            return DFSResult(id: row.id, tournamentTitle: row.title ?? "Tournament", rank: row.rank,
                totalEntries: row.entries ?? DFSViewModel.entryCountFromTournamentID(row.tid),
                lineupPoints: row.points, rrDelta: row.rr, loggedAt: Date(timeIntervalSince1970: row.played),
                tournamentId: row.tid, lineupNumber: row.slot)
        }
    }
}

@MainActor @Observable
final class AccountRRStore {
    typealias Fetch = (String) async throws -> AccountRRResponse
    private var current: AccountRR?
    private var resultIDs: Set<String>?

    /// The detail screen fetches full rosters separately. Only filter those
    /// rows when the snapshot includes every result (no display cap).
    func completeResultIDs(for owner: String) -> Set<String>? {
        guard let summary = snapshot(for: owner), resultIDs?.count == summary.dfs_count else { return nil }
        return resultIDs
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var inFlight: (id: UUID, owner: String, task: Task<AccountRRResponse, Error>)?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    private static let key = "account_rr_snapshot_v1"

    init(defaults: UserDefaults = .standard, fetch: @escaping Fetch = {
        try await SupabaseService.shared.fetchAccountRR(accessToken: $0)
    }) {
        self.defaults = defaults
        self.fetch = fetch
        if let data = defaults.data(forKey: Self.key) {
            current = try? JSONDecoder().decode(AccountRR.self, from: data)
        }
    }

    func snapshot(for owner: String?) -> AccountRR? {
        guard let owner, let current, current.valid(for: owner) else { return nil }
        return current
    }

    /// A launch, tab appearance and pull can overlap. Join the current read,
    /// but allow a confirmed new settlement to supersede an earlier read.
    func refresh(owner: String, token: String, force: Bool = false,
                 activeUser: () -> String?, apply: ([DFSResult], AccountRR) -> Void) async {
        if let pending = inFlight, pending.owner == owner, !force {
            _ = await pending.task.result
            return
        }
        if !force, snapshot(for: owner) != nil, Date().timeIntervalSince(lastRefresh) < 30 { return }
        inFlight?.task.cancel()
        let id = UUID()
        let task = Task { try await fetch(token) }
        inFlight = (id, owner, task)
        defer { if inFlight?.id == id { inFlight = nil } }
        do {
            let response = try await task.value
            guard inFlight?.id == id, activeUser() == owner else { return }
            let rows = try response.validatedHistory(owner: owner)
            let summary = response.summary
            if current != summary {
                defaults.set(try JSONEncoder().encode(summary), forKey: Self.key)
                current = summary
            }
            let ids = Set(rows.map { $0.id.uuidString.lowercased() })
            if resultIDs != ids { resultIDs = ids }
            lastRefresh = Date()
            apply(rows, summary)
        } catch {
            // Never replace a complete balance with a partial/offline response.
            if !task.isCancelled { print("[RR] Snapshot unavailable (\(error.localizedDescription))") }
        }
    }
}
