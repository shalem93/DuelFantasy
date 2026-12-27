import SwiftUI

struct DFSPlayerOwnership: Equatable {
    let total: Double
    /// Share of the entire field with this player in slot zero, not the
    /// share of this player's owners who chose them as captain.
    let mvp: Double?

    // One lineup in a 2,000-entry contest is 0.05%. Reserve zero for
    // players who genuinely weren't rostered in the field or MVP slot.
    private func percentage(_ value: Double, spoken: Bool = false) -> String {
        if value > 0 && value < 0.005 {
            return spoken ? "less than 0.01 percent" : "<0.01%"
        }
        let digits = value > 0 && value < 1
            ? value.formatted(.number.precision(.fractionLength(0...2)))
            : String(Int(value.rounded()))
        return digits + (spoken ? " percent" : "%")
    }

    var text: String {
        guard let mvp else { return percentage(total) }
        return "\(percentage(total)) · \(percentage(mvp)) MVP"
    }
    var accessibilityLabel: String {
        let overall = "\(percentage(total, spoken: true)) total ownership"
        guard let mvp else { return overall }
        return "\(overall), \(percentage(mvp, spoken: true)) MVP ownership"
    }
}

/// Inputs use the same canonical athlete keys as the existing ownership
/// display so DK aliases and ESPN IDs count as one player per entry.
struct DFSOwnershipCounter {
    let hasMVP: Bool
    private(set) var entryCount = 0
    private var totalCounts: [String: Int] = [:]
    private var mvpCounts: [String: Int] = [:]

    init(hasMVP: Bool) { self.hasMVP = hasMVP }

    mutating func record(lineup: [String]) {
        entryCount += 1
        for key in Set(lineup) { totalCounts[key, default: 0] += 1 }
        if hasMVP, let key = lineup.first { mvpCounts[key, default: 0] += 1 }
    }

    func ownership(for key: String) -> DFSPlayerOwnership? {
        guard entryCount > 0 else { return nil }
        let denominator = Double(entryCount)
        return .init(total: Double(totalCounts[key] ?? 0) / denominator * 100,
                     mvp: hasMVP ? Double(mvpCounts[key] ?? 0) / denominator * 100 : nil)
    }
}

/// Keep the full-field counter so the optimizer can also look up athletes
/// absent from the leaderboard's ID list (aliases and undrafted players).
struct DFSFieldOwnership {
    let tournamentID: String
    let counter: DFSOwnershipCounter
    let nameKeyByID: [String: String]

    subscript(id: String) -> DFSPlayerOwnership? {
        nameKeyByID[id].flatMap { counter.ownership(for: $0) }
    }

    func ownership(for player: DFSPlayer, in contestID: String) -> DFSPlayerOwnership? {
        guard tournamentID == contestID else { return nil }
        return self[player.id] ?? counter.ownership(for: dfsOwnershipNameKey(player.name))
    }
}

struct DFSOwnershipLabel: View {
    let ownership: DFSPlayerOwnership
    var body: some View {
        Text(ownership.text).monospacedDigit()
            .accessibilityLabel(ownership.accessibilityLabel)
    }
}

/// Keep both percentages readable alongside position/team/salary. On narrow
/// layouts, move the complete ownership label below the other metadata.
struct DFSOwnershipMetadata<Details: View>: View {
    let ownership: DFSPlayerOwnership?
    private let details: Details

    init(ownership: DFSPlayerOwnership?, @ViewBuilder details: () -> Details) {
        self.ownership = ownership
        self.details = details()
    }

    var body: some View {
        if ownership == nil {
            HStack(spacing: 5) { details }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { details; ownershipLabel }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) { details }
                    ownershipLabel
                }
            }
        }
    }

    @ViewBuilder private var ownershipLabel: some View {
        if let ownership {
            DFSOwnershipLabel(ownership: ownership)
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(DuelStyle.purple)
        }
    }
}
