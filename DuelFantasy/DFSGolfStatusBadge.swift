import SwiftUI

struct DFSGolfStatusBadge: View {
    let stats: DFSPlayerLiveStats?
    @Environment(\.colorScheme) private var colorScheme
    private var cutColor: Color { colorScheme == .dark ? .orange : Color(red: 0.62, green: 0.26, blue: 0) }
    private var label: String? {
        switch stats?.golfProgress?.status {
        case .cut: return "MC"
        case .withdrawn: return "WD"
        case .disqualified: return "DQ"
        default:
            if stats?.steals == 1 { return "MC" }
            if stats?.blocks == 1 { return "WD" }
            return nil
        }
    }
    var body: some View {
        if let label {
            HStack(spacing: 2) {
                if label == "MC" { Image(systemName: "scissors") }
                Text(label)
            }
            .font(.system(size: 8, weight: .heavy))
            .foregroundStyle(label == "MC" ? cutColor : Color.secondary)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background((label == "MC" ? cutColor : Color.secondary).opacity(0.12), in: Capsule())
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label == "MC" ? "Missed cut" : label == "DQ" ? "Disqualified" : "Withdrawn")
        }
    }
}
