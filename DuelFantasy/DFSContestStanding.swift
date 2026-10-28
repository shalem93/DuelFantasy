import Foundation

/// A point-in-time comparison to the actual payout table, not a projection.
struct DFSContestPayoutPosition: Equatable {
    let score: Double
    let rank: Int
    let cutoffRank: Int
    let cutoffScore: Double
    let rrDelta: Int
    let tieCount: Int
    let lowerBound: Double
    let upperBound: Double

    var isPlacing: Bool { rrDelta > 0 }
    var margin: Double { score - cutoffScore }
    var isTiedAtLine: Bool { tieCount > 1 && abs(margin) < 0.000_001 }
    var scoreFraction: Double { fraction(score) }
    var cutoffFraction: Double { fraction(cutoffScore) }
    private func fraction(_ value: Double) -> Double {
        min(1, max(0, (value - lowerBound) / max(0.01, upperBound - lowerBound)))
    }

    init?(score: Double, fieldScores: [Double], entryCount: Int) {
        // Partial fields, unscored fields, and an entry from a different
        // snapshot must not advertise a payout or a misleading #1 rank.
        guard entryCount >= 2, fieldScores.count == entryCount, score.isFinite,
              fieldScores.allSatisfy(\.isFinite), fieldScores.contains(where: { $0 != 0 }),
              fieldScores.contains(score),
              let lastPaid = (1...entryCount).last(where: { DFSEngine.rrDelta(forRank: $0, entryCount: entryCount) > 0 }) else { return nil }
        let sorted = fieldScores.sorted(by: >)
        self.score = score
        rank = fieldScores.filter { $0 > score }.count + 1
        tieCount = fieldScores.filter { $0 == score }.count
        cutoffRank = lastPaid
        cutoffScore = sorted[lastPaid - 1]
        rrDelta = DFSEngine.pooledRRDelta(tiedRank: rank, tieCount: tieCount, entryCount: entryCount)
        lowerBound = min(0, sorted.last ?? 0)
        upperBound = max(0, sorted.first ?? 0)
    }
}

struct DFSContestPlayerPreview: Identifiable {
    enum State { case live, upcoming, final, unknown }
    let id: String
    let name: String
    let team: String
    let position: String
    let points: Double?
    let isMVP: Bool
    let state: State
}

struct DFSActiveContestSnapshot {
    let title: String
    let format: String
    let lineupNumber: Int
    let entryCount: Int
    let score: Double?
    let rank: Int?
    let players: [DFSContestPlayerPreview]
    let payout: DFSContestPayoutPosition?
    var identity: String = ""

    var liveCount: Int { players.filter { $0.state == .live }.count }
    var upcomingCount: Int { players.filter { $0.state == .upcoming }.count }
    var finalCount: Int { players.filter { $0.state == .final }.count }
    var status: String { liveCount > 0 ? "LIVE" : !players.isEmpty && finalCount == players.count ? "FINALIZING" : "IN PROGRESS" }
    var progress: String {
        [(liveCount, "live"), (upcomingCount, "to start"), (finalCount, "final")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }
}

extension DFSViewModel {
    func activeContestSnapshot(tournament: DFSTournament, lineupNumber: Int, savedEntry: DFSEntryRecord? = nil) -> DFSActiveContestSnapshot {
        let entry = savedEntry ?? entryRecord(for: tournament.id, lineupNumber: lineupNumber)
        let pool = Dictionary(((tournament.gameID.flatMap { singleGamePlayers[$0] } ?? []) + players)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let hasCurrentScores = livePointsBelongToSlate(ofParentTournamentID: tournament.id)
        let previews: [DFSContestPlayerPreview] = (entry?.lineupPlayerIDs ?? []).enumerated().map { index, id in
            let player = pool[id]
            let gameID = player?.gameID ?? tournament.gameID
            let gameState = gameID.flatMap { gid in liveGameInfo[gid]?.state ?? slateGames.first(where: { $0.id == gid })?.state }
            let status: DFSContestPlayerPreview.State = gameState == "in" ? .live : gameState == "post" ? .final : gameState == "pre" ? .upcoming : .unknown
            let mvp = tournament.isSingleGame && index == 0
            let rawPoints = hasCurrentScores ? livePlayerPoints[id] : nil
            let points = rawPoints ?? (status == .upcoming ? 0 : nil)
            let savedName = entry?.lineupPlayerNames.flatMap { index < $0.count ? $0[index] : nil }
            return DFSContestPlayerPreview(id: id, name: player?.name ?? savedName ?? decodedStubName(for: id) ?? "Player",
                team: player?.team ?? "", position: player?.position ?? "", points: points.map { $0 * (mvp ? 1.5 : 1) },
                isMVP: mvp, state: status)
        }
        let rows = entry.map { standingRows(for: tournament.id, entry: $0) }
        let liveTotal = !previews.isEmpty && previews.allSatisfy { $0.points != nil }
            ? previews.reduce(0) { $0 + ($1.points ?? 0) } : nil
        let score = liveTotal ?? rows?.own?.points ?? entry?.lineupTotalPoints
        // Compare scores from the same complete field snapshot. Player updates
        // can arrive first; that must not erase the last valid payout position.
        let payout = rows.flatMap { rows -> DFSContestPayoutPosition? in
            guard let own = rows.own,
                  Self.rankIsMeaningful(rows.field, userTotal: own.points, entryCount: tournament.entryCount) else { return nil }
            if own.points == 0, liveTotal == nil, rows.field.contains(where: { $0.points > 0 }) { return nil }
            return DFSContestPayoutPosition(score: own.points, fieldScores: rows.field.map(\.points), entryCount: tournament.entryCount)
        }
        let fieldUnscored = rows?.field.isEmpty == false && rows?.field.allSatisfy { $0.points == 0 } == true
        let rank = fieldUnscored ? nil : payout?.rank ?? cachedLiveRanks["\(tournament.id)-\(lineupNumber)"]
        let size: String = tournament.entryCount == 2 ? "H2H" : tournament.entryCount == 2000 ? "2K" : "\(tournament.entryCount)-Man"
        let slate = tournament.isSingleGame ? "Single game" : tournament.tournamentType == .evening
            ? (DFSTournamentType.windowLabel(for: tournament.id) ?? "Main slate") : "Main slate"
        return DFSActiveContestSnapshot(title: tournament.title, format: "\(size) · \(slate)", lineupNumber: lineupNumber,
            entryCount: tournament.entryCount, score: score, rank: rank, players: previews, payout: payout,
            identity: "\(entry?.userID ?? userID ?? ""):\(tournament.id):\(entry?.id ?? String(lineupNumber))")
    }
}

/// Retain a complete field comparison through partial refreshes, scoped to one
/// account, contest, and entry. Never borrow another lineup's payout position.
struct DFSContestPayoutCache {
    private var identity: String?
    private var position: DFSContestPayoutPosition?

    func value(for identity: String) -> DFSContestPayoutPosition? {
        self.identity == identity ? position : nil
    }

    mutating func update(identity: String, position: DFSContestPayoutPosition?) {
        if self.identity != identity { self.position = nil }
        self.identity = identity
        if let position { self.position = position }
    }
}
