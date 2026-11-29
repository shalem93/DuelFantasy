import Foundation
import SwiftUI

/// Public participation metadata only. Browsing a profile does not request
/// another player's picks, frozen salaries, bot field, or run settlement.
struct DFSProfileParticipationRecord: Decodable, Identifiable {
    let id: String
    let tournamentID: String
    let userID: String
    let submittedAt: Date?
    let lineupTotalPoints: Double?
    let lineupNumber: Int?
    let tournament: DFSTournamentRecord

    enum CodingKeys: String, CodingKey {
        case id, tournament
        case tournamentID = "tournament_id", userID = "user_id", submittedAt = "submitted_at"
        case lineupTotalPoints = "lineup_total_points", lineupNumber = "lineup_number"
    }

    enum Status: String { case active = "Active", upcoming = "Upcoming", pending = "Results pending" }
    func status(at now: Date) -> Status {
        if tournament.lockTime > now { return .upcoming }
        return tournament.isSettled == true ? .pending : .active
    }
}

enum DFSProfileActivity {
    private static func key(_ tid: String, _ number: Int) -> String { "\(tid)|\(number)" }

    static func results(_ rows: [DFSTournamentResultRecord], userID: String,
                        tournaments: [String: DFSTournamentRecord] = [:]) -> [DFSTournamentResultRecord] {
        var latest: [String: DFSTournamentResultRecord] = [:]
        for row in rows where row.userID?.lowercased() == userID.lowercased() && !row.isBot {
            // Batched uploads can leave rows behind before the full field is
            // complete. Keep joined contest metadata authoritative when present.
            guard tournaments[row.tournamentID]?.isSettled != false else { continue }
            // is_current_user describes the client that wrote this result,
            // not the profile owner. The explicit user_id proves ownership.
            let identity = key(row.tournamentID, DFSHistoryFriends.lineupNumber(row.entryName) ?? 1)
            if let old = latest[identity], (old.createdAt ?? .distantPast) > (row.createdAt ?? .distantPast) { continue }
            latest[identity] = row
        }
        return latest.values.sorted {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
            return $0.id < $1.id
        }
    }

    static func participation(_ entries: [DFSProfileParticipationRecord], results: [DFSTournamentResultRecord],
                              userID: String, now: Date, excluded: Set<String>) -> [DFSProfileParticipationRecord] {
        let finalized = Set(Self.results(results, userID: userID).map {
            key($0.tournamentID, DFSHistoryFriends.lineupNumber($0.entryName) ?? 1)
        })
        var latest: [String: DFSProfileParticipationRecord] = [:]
        for entry in entries {
            let tid = entry.tournamentID
            guard entry.userID.lowercased() == userID.lowercased(), entry.tournament.id == tid,
                  !DFSViewModel.isFantasyModeTid(tid), !tid.contains("#group-"), !excluded.contains(tid) else { continue }
            let identity = key(tid, entry.lineupNumber ?? 1)
            guard !finalized.contains(identity) else { continue }
            if let old = latest[identity], (old.submittedAt ?? .distantPast) > (entry.submittedAt ?? .distantPast) { continue }
            latest[identity] = entry
        }
        return latest.values.sorted {
            let a = $0.status(at: now), b = $1.status(at: now)
            if (a == .upcoming) != (b == .upcoming) { return a != .upcoming }
            if $0.tournament.lockTime != $1.tournament.lockTime {
                return a == .upcoming ? $0.tournament.lockTime < $1.tournament.lockTime : $0.tournament.lockTime > $1.tournament.lockTime
            }
            if $0.tournamentID != $1.tournamentID { return $0.tournamentID < $1.tournamentID }
            if ($0.lineupNumber ?? 1) != ($1.lineupNumber ?? 1) { return ($0.lineupNumber ?? 1) < ($1.lineupNumber ?? 1) }
            return $0.id < $1.id
        }
    }
}

struct ProfileDFSParticipationRow: View {
    let entry: DFSProfileParticipationRecord
    let now: Date
    private var status: DFSProfileParticipationRecord.Status { entry.status(at: now) }
    private var color: Color { status == .upcoming ? DuelStyle.purple : status == .active ? .green : .secondary }
    private var count: Int {
        if let stored = entry.tournament.totalEntries, stored > 0 { return stored }
        return DFSViewModel.entryCountFromTournamentID(entry.tournamentID)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ProfileResultStyle.icon(entry.tournament.league))
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(DuelStyle.purple)
                .frame(width: 40, height: 44)
                .background(DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(displaySportLabel(entry.tournament.league)).foregroundStyle(DuelStyle.purple)
                    Text("· \(status.rawValue)").foregroundStyle(color)
                }.font(.caption2.weight(.bold))
                Text(entry.tournament.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Lineup \(entry.lineupNumber ?? 1) · \(count.formatted()) entries")
                    .font(.caption).foregroundStyle(.secondary)
                Text(entry.tournament.lockTime.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if status != .upcoming, let points = entry.lineupTotalPoints {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(points.formatted(.number.precision(.fractionLength(1))))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    Text("FPTS").font(.caption2)
                }.foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
