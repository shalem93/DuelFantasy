import SwiftUI

/// Latest player notes (Rotowire, or ESPN-tagged stories for leagues without
/// a fantasy feed) for the DFS and Best Ball player sheets. The sheet loads
/// `items` (`fetchPlayerNotes`) and only shows the card when there are any —
/// a `.task` on an empty view never runs, so the card can't load itself.
struct PlayerNewsCard: View {
    let items: [ESPNPlayerNews]

    @State private var expanded: Set<UUID> = []

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    var body: some View {
        card
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "newspaper")
                    .foregroundStyle(brandPurple)
                Text("Player News")
                    .font(.headline)
            }

            ForEach(items) { item in
                let isExpanded = expanded.contains(item.id)
                let body = item.story ?? item.description
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.headline)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let body {
                        Text(body)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(isExpanded ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !item.published.isEmpty {
                        Text(item.published)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard body != nil else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isExpanded { expanded.remove(item.id) } else { expanded.insert(item.id) }
                    }
                }
                if item.id != items.last?.id {
                    Divider()
                }
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
    }
}
