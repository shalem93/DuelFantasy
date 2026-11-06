import SwiftUI

struct DFSPlayerOwnership: Equatable {
    let total: Double
    /// Share of the entire field with this player in slot zero, not the
    /// share of this player's owners who chose them as captain.
    let mvp: Double?

    var text: String {
        let total = Int(total.rounded())
        guard let mvp else { return "\(total)%" }
        return "\(total)% · \(Int(mvp.rounded()))% MVP"
    }
    var accessibilityLabel: String {
        let total = "\(Int(total.rounded())) percent total ownership"
        guard let mvp else { return total }
        return "\(total), \(Int(mvp.rounded())) percent MVP ownership"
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
